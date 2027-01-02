import Foundation
import Yams
import CryptoKit

/// Represents a parsed docker-compose.yml file.
public struct ComposeFile: Sendable {
    public var services: [String: ComposeService]
    /// Services of inactive profiles. Their containers are left alone.
    public internal(set) var disabledServices: [String: ComposeService] = [:]
    public var networks: [String: ComposeNetwork]
    public var volumes: [String: ComposeVolume]
    /// Top-level `name:` key — one of the project-name sources (see `resolveProjectName`).
    public var name: String?
    /// Variables the file uses that have neither a value nor a default; they became empty text.
    public private(set) var unsetVariables: Set<String> = []
    var unreadKeys = ComposeUnreadKeys()
    /// Set by `filtering(services:)`, so a subset (`up web`) still knows which volumes the
    /// whole project shares.
    private var projectSharedVolumes: Set<String>?

    public init(
        services: [String: ComposeService] = [:],
        networks: [String: ComposeNetwork] = [:],
        volumes: [String: ComposeVolume] = [:],
        name: String? = nil
    ) {
        self.services = services
        self.networks = networks
        self.volumes = volumes
        self.name = name
    }

    /// Top-level volume keys that more than one service mounts.
    public var sharedVolumeKeys: Set<String> {
        if let projectSharedVolumes { return projectSharedVolumes }
        let users = services.values.flatMap { service in
            Set(service.volumes.compactMap { try? VolumeMount.parse($0).source })
        }
        return Set(volumes.keys.filter { key in users.filter { $0 == key }.count > 1 })
    }

    /// Default compose file names searched in order, matching Docker Compose V2 behaviour.
    public static let defaultFileNames = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]

    /// Resolve the Docker Compose project directory: explicit flag → dir of first non-'-' '-f' entry → cwd.
    public static func resolveProjectDirectory(explicit: String?, files: [String], cwd: String) -> URL {
        let cwdURL = URL(fileURLWithPath: cwd, isDirectory: true)
        if let explicit, !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, relativeTo: cwdURL).standardizedFileURL
        }
        if let firstReal = files.first(where: { $0 != "-" }) {
            return URL(fileURLWithPath: firstReal, relativeTo: cwdURL).standardizedFileURL.deletingLastPathComponent()
        }
        return cwdURL
    }

    /// Normalize a string to a valid compose project name: lowercase, only
    /// `[a-z0-9_-]`, and starting with an alphanumeric — the character set Docker
    /// Compose enforces. Anything else becomes a dash.
    public static func normalizeProjectName(_ s: String) -> String {
        // A given name of only invalid characters leaves nothing to work with; keep the
        // placeholder rather than emitting resource names starting with `-`.
        usableProjectName(s) ?? "default"
    }

    private static func usableProjectName(_ s: String) -> String? {
        var chars = s.lowercased().map { ch -> Character in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-") ? ch : "-"
        }
        while let first = chars.first, !(first.isLetter || first.isNumber) {
            chars.removeFirst()
        }
        return chars.isEmpty ? nil : String(chars)
    }

    /// Return the path of the first default compose file found in `directory`.
    public static func findDefault(in directory: String = FileManager.default.currentDirectoryPath) -> String? {
        for name in defaultFileNames {
            let path = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// Parse a compose file at 'path'. '.env' auto-discovery uses 'projectDir/.env'.
    /// Top-level `include:` entries are resolved relative to the file's own directory.
    /// - Parameter variables: values the caller resolved before parsing, exposed to
    ///   `${VAR}` interpolation. Compose uses this for `COMPOSE_PROJECT_NAME`.
    public static func load(
        from path: String,
        projectDir: URL,
        variables: [String: String] = [:]
    ) throws -> ComposeFile {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            throw MockerError.composeFileNotFound(path)
        }

        let content = try String(contentsOf: url, encoding: .utf8)
        return try parseFile(
            content: content,
            fileDir: url.standardizedFileURL.deletingLastPathComponent(),
            envFiles: [projectDir.appendingPathComponent(".env").path],
            variables: variables,
            visited: [url.resolvingSymlinksInPath().path],
            depth: 0
        )
    }

    /// Parse a compose file from an in-memory string (stdin `-f -`).
    /// '.env' auto-discovery uses 'projectDir/.env'. Throws if content is empty.
    /// `include:` paths resolve relative to `projectDir`, which is all the location
    /// context a piped file has.
    public static func load(
        content: String,
        projectDir: URL,
        variables: [String: String] = [:]
    ) throws -> ComposeFile {
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MockerError.composeParseError("compose file content is empty")
        }
        return try parseFile(
            content: content,
            fileDir: projectDir,
            envFiles: [projectDir.appendingPathComponent(".env").path],
            variables: variables,
            visited: [],
            depth: 0
        )
    }

    /// Maximum `include:` nesting depth — a cheap backstop next to the cycle guard.
    private static let maxIncludeDepth = 10

    /// Parse one compose file and recursively resolve its `include:` entries.
    ///
    /// - `fileDir`: directory of the file being parsed; `include` paths resolve against it.
    /// - `envFiles`: env files driving `${VAR}` interpolation for this file and what it includes;
    ///   an include's env never leaks into its parent or siblings.
    /// - `variables`: values that win over `envFiles`.
    /// - `visited`: canonical paths on the current include chain, for cycle detection.
    private static func parseFile(
        content: String,
        fileDir: URL,
        envFiles: [String],
        variables: [String: String] = [:],
        visited: Set<String>,
        depth: Int
    ) throws -> ComposeFile {
        guard depth <= maxIncludeDepth else {
            throw MockerError.composeParseError("include: nesting deeper than \(maxIncludeDepth) levels")
        }

        // Env files are the weakest, then the shell, then whatever the caller resolved.
        var known = ComposeVariables(
            fixed: ProcessInfo.processInfo.environment.merging(variables) { _, new in new })
        for file in envFiles {
            try loadDotEnv(from: file, into: &known)
        }

        // Variables are filled in after the YAML is read, so a value can never change the
        // structure of the file, and a comment is never looked at.
        guard let raw = try loadYAML(content) as? [String: Any],
              let expanded = try known.expandTree(raw) as? [String: Any] else {
            throw MockerError.composeParseError("Invalid YAML structure")
        }
        var own = try parse(known.fillInherited(expanded), replaced: try replacedKeys(in: content))
        own.unsetVariables = known.unset
        // An `env_file` is read after the merge, with the variables of the file that names it.
        for (name, service) in own.services {
            own.services[name]?.envFiles = service.envFiles.map { file in
                var file = file
                file.variables = known.all
                return file
            }
        }

        guard let includes = try parseIncludes(expanded["include"]), !includes.isEmpty else {
            return own
        }

        var included: [ComposeFile] = []
        for entry in includes {
            for rawPath in entry.paths {
                let url = URL(fileURLWithPath: rawPath, relativeTo: fileDir).standardizedFileURL
                let canonical = url.resolvingSymlinksInPath().path
                guard !visited.contains(canonical) else {
                    throw MockerError.composeParseError("include: cycle detected at \(url.path)")
                }
                guard let body = try? String(contentsOf: url, encoding: .utf8) else {
                    throw MockerError.composeFileNotFound(url.path)
                }

                // Per the spec, an entry's project_directory defaults to the included
                // file's own directory, and its env_file to `.env` beneath that.
                let entryDir = entry.projectDirectory
                    .map { URL(fileURLWithPath: $0, relativeTo: fileDir).standardizedFileURL }
                    ?? url.deletingLastPathComponent()
                let entryEnvFiles = entry.envFiles.isEmpty
                    ? [entryDir.appendingPathComponent(".env").path]
                    : entry.envFiles.map { URL(fileURLWithPath: $0, relativeTo: entryDir).path }

                var model = try parseFile(
                    content: body,
                    fileDir: url.deletingLastPathComponent(),
                    envFiles: entryEnvFiles,
                    variables: known.all,
                    visited: visited.union([canonical]),
                    depth: depth + 1
                )
                // The orchestrator only knows the top-level project directory, so an
                // included service's relative paths are anchored to the include's own
                // directory here instead.
                model.anchorRelativePaths(to: entryDir)
                // An include contributes resources, not identity: its `name:` must not
                // become the including project's name.
                model.name = nil
                included.append(model)
            }
        }

        // Parent last: its own inline definitions override anything it includes.
        return merge(included + [own])
    }

    /// One `include:` entry, in either the short (`- path/to/file.yml`) or long
    /// (`- {path, project_directory, env_file}`) form.
    private struct IncludeEntry {
        var paths: [String]
        var projectDirectory: String?
        var envFiles: [String]
    }

    /// Decode the top-level `include:` list. Returns nil when the key is absent.
    /// A malformed entry is an error: silently dropping it is the very failure this
    /// element was added to fix.
    private static func parseIncludes(_ value: Any?) throws -> [IncludeEntry]? {
        guard let value else { return nil }
        guard let list = value as? [Any] else {
            throw MockerError.composeParseError("include: must be a list of entries")
        }
        return try list.map { item in
            if let path = item as? String {
                return IncludeEntry(paths: [path], projectDirectory: nil, envFiles: [])
            }
            guard let dict = item as? [String: Any] else {
                throw MockerError.composeParseError("include: entry must be a path or a mapping")
            }
            let paths: [String]
            if let path = dict["path"] as? String {
                paths = [path]
            } else if let list = dict["path"] as? [Any] {
                paths = list.map { "\($0)" }
            } else {
                throw MockerError.composeParseError("include: entry is missing a `path`")
            }
            guard !paths.isEmpty else {
                throw MockerError.composeParseError("include: entry has an empty `path`")
            }
            let envFiles: [String]
            if let file = dict["env_file"] as? String {
                envFiles = [file]
            } else if let list = dict["env_file"] as? [Any] {
                // Entries are either a path or the long form `{path, required}`.
                envFiles = try list.map { item in
                    if let path = item as? String { return path }
                    guard let path = (item as? [String: Any])?["path"] as? String else {
                        throw MockerError.composeParseError("include: env_file entry is missing a `path`")
                    }
                    return path
                }
            } else {
                envFiles = []
            }
            return IncludeEntry(
                paths: paths,
                projectDirectory: dict["project_directory"] as? String,
                envFiles: envFiles
            )
        }
    }

    /// Rewrite every service's relative bind-mount sources, env files and build context to
    /// absolute paths under `dir`. Named volumes, anonymous volumes and
    /// already-absolute paths are left untouched.
    public mutating func anchorRelativePaths(to dir: URL) {
        for (name, service) in services {
            services[name]?.volumes = service.volumes.map { Self.anchorVolumeSpec($0, to: dir) }
            services[name]?.envFiles = service.envFiles.map { file in
                var file = file
                file.path = Self.path(file.path, in: dir)
                return file
            }
            // `build.dockerfile` needs no anchoring of its own: it is resolved against
            // the build context, which is absolute once this runs.
            guard var build = service.build, !build.context.hasPrefix("/"),
                  !build.context.contains("://"), !build.context.hasPrefix("git@") else { continue }
            build.context = dir.appendingPathComponent(build.context).standardized.path
            services[name]?.build = build
        }
    }

    /// Absolutize the source of a `source:target[:mode]` spec when it is a relative
    /// bind mount. Mirrors the branch conditions in `ComposeOrchestrator.resolveVolumeMounts`.
    static func anchorVolumeSpec(_ spec: String, to dir: URL) -> String {
        let parts = spec.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return spec }  // anonymous volume: "/data"
        let source = String(parts[0])
        guard !source.isEmpty, !source.hasPrefix("/"), !source.hasPrefix("~"),
              source.hasPrefix(".") || source.contains("/") else {
            return spec  // absolute, home-relative, or a named volume
        }
        return dir.appendingPathComponent(source).standardized.path + ":" + String(parts[1])
    }

    private static func path(_ path: String, in dir: URL) -> String {
        (path.hasPrefix("/") ? URL(fileURLWithPath: path) : dir.appendingPathComponent(path)).standardized.path
    }

    /// Read every service's `env_file` into its environment, which wins over the files; a later
    /// file wins over an earlier one. Paths are relative to `projectDir`. Call after `merge`.
    /// A file that cannot be read is only noted: `down` and `ps` must work without it.
    public mutating func resolveEnvFiles(projectDir: URL) throws {
        for name in services.keys.sorted() {
            guard var service = services[name], !service.envFiles.isEmpty else { continue }
            // A value in a file may use what `environment` says.
            var read = service.environment
            service.envFileError = nil
            for file in service.envFiles {
                let path = Self.path(file.path, in: projectDir)
                guard FileManager.default.fileExists(atPath: path) else {
                    if !file.required { continue }
                    service.envFileError = "service \"\(name)\": env file \(path) not found"
                    continue
                }
                guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
                    service.envFileError = "service \"\(name)\": env file \(path) cannot be read"
                    continue
                }
                if file.raw {
                    for line in content.split(whereSeparator: \.isNewline) {
                        let pair = line.drop { $0 == " " || $0 == "\t" || $0 == "\u{FEFF}" }
                            .split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                        if pair.count == 2, !pair[0].hasPrefix("#") { read[String(pair[0])] = String(pair[1]) }
                    }
                    continue
                }
                var variables = ComposeVariables(fixed: file.variables, fromFiles: read)
                try variables.read(envFile: content)
                read = variables.fromFiles
                unsetVariables.formUnion(variables.unset)
            }
            service.environment = read.merging(service.environment) { _, own in own }
            service.envFiles = []
            services[name] = service
        }
    }

    /// For the commands that make containers or show the file. `names` nil checks every service.
    public func checkEnvFiles(_ names: [String]? = nil) throws {
        for name in names ?? services.keys.sorted() {
            if let error = services[name]?.envFileError { throw MockerError.composeParseError(error) }
        }
    }

    /// Read an env file; one that does not exist defines nothing.
    private static func loadDotEnv(from path: String, into variables: inout ComposeVariables) throws {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        try variables.read(envFile: content)
    }

    /// Parse a docker-compose.yml string. `include:` is not resolved here — it needs
    /// the file's location, so it is handled by `load(from:projectDir:)`.
    public static func parse(_ yaml: String) throws -> ComposeFile {
        guard let dict = try loadYAML(yaml) as? [String: Any] else {
            throw MockerError.composeParseError("Invalid YAML structure")
        }
        return try parse(dict, replaced: try replacedKeys(in: yaml))
    }

    /// The keys of each service tagged `!reset` or `!override`. Yams loads a tagged value as if
    /// it had no tag, so they are looked up in the node tree.
    private static func replacedKeys(in yaml: String) throws -> [String: (reset: Set<String>, override: Set<String>)] {
        guard yaml.contains("!reset") || yaml.contains("!override"), let root = try Yams.compose(yaml: yaml) else {
            return [:]
        }
        var found: [String: (reset: Set<String>, override: Set<String>)] = [:]
        func visit(_ node: Node, _ path: [String]) throws {
            let tag = node.tag.description
            if tag == "!reset" || tag == "!override" {
                guard path.count == 3, path[0] == "services" else {
                    throw MockerError.composeParseError(
                        "\(path.joined(separator: ".")): \(tag) is supported only on a whole key of a service")
                }
                if tag == "!reset" {
                    found[path[1], default: ([], [])].reset.insert(path[2])
                } else {
                    found[path[1], default: ([], [])].override.insert(path[2])
                }
            }
            for (key, value) in node.mapping.map(Array.init) ?? [] {
                try visit(value, path + [key.string ?? ""])
            }
            for (index, value) in (node.sequence.map(Array.init) ?? []).enumerated() {
                try visit(value, path + ["\(index)"])
            }
        }
        try visit(root, [])
        return found
    }

    /// YAML 1.1 reads `53:53` as a number of base 60 (3233). Docker keeps the text.
    private static func loadYAML(_ yaml: String) throws -> Any? {
        let resolver = try Resolver.default
            .replacing(.int, with: "^(?:[-+]?0b[0-1_]+|[-+]?0o?[0-7_]+|[-+]?(?:0|[1-9][0-9_]*)|[-+]?0x[0-9a-fA-F_]+)$")
            .replacing(.float, with: #"^(?:[-+]?(?:[0-9][0-9_]*)(?:\.[0-9_]*)?(?:[eE][-+]?[0-9]+)?|\.[0-9_]+(?:[eE][-+][0-9]+)?|[-+]?\.(?:inf|Inf|INF)|\.(?:nan|NaN|NAN))$"#)
        return try Yams.load(yaml: yaml, resolver)
    }

    private static func parse(
        _ dict: [String: Any], replaced: [String: (reset: Set<String>, override: Set<String>)]
    ) throws -> ComposeFile {
        var definitions = dict["services"] as? [String: Any] ?? [:]
        for (name, keys) in replaced {
            guard var service = definitions[name] as? [String: Any] else { continue }
            keys.reset.forEach { service[$0] = nil }
            definitions[name] = service
        }
        var services = try parseServices(definitions)
        for (name, keys) in replaced {
            services[name]?.replacedKeys.formUnion(keys.reset.union(keys.override))
        }
        let networks = parseNetworks(dict["networks"] as? [String: Any] ?? [:])
        let volumes = parseVolumes(dict["volumes"] as? [String: Any] ?? [:])

        var file = ComposeFile(
            services: services, networks: networks, volumes: volumes,
            name: text(dict["name"])
        )
        file.unreadKeys = ComposeUnreadKeys(dict)
        return file
    }

    /// A text that is there and not empty: an empty variable means the field is not set.
    static func text(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A YAML boolean, or the text a variable left in its place.
    static func bool(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        switch (value as? String)?.lowercased() {
        case "true", "yes", "on": return true
        case "false", "no", "off": return false
        default: return nil
        }
    }

    private static func parseServices(_ dict: [String: Any]) throws -> [String: ComposeService] {
        var services: [String: ComposeService] = [:]
        for (name, value) in dict {
            guard let serviceDict = value as? [String: Any] else { continue }
            services[name] = try ComposeService.parse(name: name, from: serviceDict)
        }
        return services
    }

    private static func parseNetworks(_ dict: [String: Any]) -> [String: ComposeNetwork] {
        var networks: [String: ComposeNetwork] = [:]
        for (name, value) in dict {
            let netDict = value as? [String: Any] ?? [:]
            // `external` is either a bool or, in the legacy long form, a mapping
            // (`external: {name: shared}`) — both mean "not owned by this project".
            let externalDict = netDict["external"] as? [String: Any]
            let external = bool(netDict["external"]) ?? (netDict["external"] != nil)
            networks[name] = ComposeNetwork(
                name: name,
                driver: text(netDict["driver"]) ?? "bridge",
                external: external,
                customName: text(netDict["name"]) ?? text(externalDict?["name"])
            )
        }
        return networks
    }

    private static func parseVolumes(_ dict: [String: Any]) -> [String: ComposeVolume] {
        var volumes: [String: ComposeVolume] = [:]
        for (name, value) in dict {
            let volDict = value as? [String: Any] ?? [:]
            // `external` is either a bool or, in the legacy long form, a mapping
            // (`external: {name: shared}`) — both mean "not owned by this project".
            let externalDict = volDict["external"] as? [String: Any]
            let external = bool(volDict["external"]) ?? (volDict["external"] != nil)
            volumes[name] = ComposeVolume(
                name: name,
                driver: text(volDict["driver"]) ?? "local",
                external: external,
                customName: text(volDict["name"]) ?? text(externalDict?["name"])
            )
        }
        return volumes
    }

    /// Get services in dependency order (topological sort).
    public func serviceOrder() -> [String] {
        var visited = Set<String>()
        var order: [String] = []

        func visit(_ name: String) {
            guard !visited.contains(name) else { return }
            visited.insert(name)
            if let service = services[name] {
                for dep in service.dependsOn {
                    visit(dep)
                }
            }
            order.append(name)
        }

        for name in services.keys.sorted() {
            visit(name)
        }
        return order
    }

    /// Return a new ComposeFile containing only the requested services
    /// and their transitive dependencies.
    public func filtering(services requested: [String]) -> ComposeFile {
        var included = Set<String>()

        func include(_ name: String) {
            guard !included.contains(name), let svc = services[name] else { return }
            included.insert(name)
            for dep in svc.dependsOn { include(dep) }
        }

        for name in requested { include(name) }

        let filteredServices = services.filter { included.contains($0.key) }
        var filtered = ComposeFile(services: filteredServices, networks: networks, volumes: volumes, name: self.name)
        filtered.projectSharedVolumes = sharedVolumeKeys
        filtered.disabledServices = disabledServices
        filtered.unreadKeys = unreadKeys
        return filtered
    }

    /// Throw when a service joins a network the file never declares — the container
    /// would otherwise be started against a network nothing creates.
    public func validateNetworkReferences() throws {
        for service in services.values.sorted(by: { $0.name < $1.name }) {
            for network in service.networks where networks[network] == nil {
                throw MockerError.composeParseError(
                    "service \(service.name) refers to undefined network \(network)")
            }
        }
    }

    /// Throw when a volume entry cannot be honoured, or names a volume the file never
    /// declares: the service would run without it and write into its own container.
    public func validateVolumes() throws {
        for service in services.values.sorted(by: { $0.name < $1.name }) {
            if let error = service.volumeErrors.first {
                throw MockerError.composeParseError("service \"\(service.name)\": \(error)")
            }
            for spec in service.volumes {
                let mount = try VolumeMount.parse(spec)
                let source = mount.source
                guard !source.isEmpty, !source.contains("/"), !source.hasPrefix("."), !source.hasPrefix("~"),
                      volumes[source] == nil else { continue }
                // Declaring it is not enough: the service's hash stays the same, so a plain
                // `up` would keep the old container and leave the new volume empty. And not
                // `cp`: the runtime's copy into a mounted volume reports success but writes
                // beneath the mount (apple/container#2535).
                throw MockerError.composeParseError("""
                    service "\(service.name)" refers to undefined volume \(source)
                    Declare it under the top-level "volumes:". If "\(service.name)" has run before, its data is \
                    inside the container. For a database use its own dump and restore. Other files:
                      mocker compose exec \(service.name) tar -cf - -C \(mount.destination) . > \(source).tar
                      (declare the volume)
                      mocker compose up -d --force-recreate \(service.name)
                      mocker compose exec -i \(service.name) tar -xf - -C \(mount.destination) < \(source).tar
                    """)
            }
        }
    }

    /// One line for each volume entry that has no effect.
    public var volumeWarnings: [String] {
        services.values.sorted { $0.name < $1.name }.flatMap { service in
            service.volumeWarnings.map { "\($0) (\(service.name))" }
        }
    }

    /// Throw `no such service: <name>` for any requested name absent from the project,
    /// matching `docker compose`'s behaviour of erroring instead of silently doing nothing.
    /// Only literal, user-typed names are checked — transitive dependencies are resolved
    /// afterwards by `filtering(services:)`.
    public func validateServiceNames(_ requested: [String]) throws {
        for name in requested where services[name] == nil && disabledServices[name] == nil {
            throw MockerError.operationFailed("no such service: \(name)")
        }
    }

    /// Merge multiple compose files in order, matching `docker compose -f a -f b`
    /// overlay semantics. A new service is inserted; an existing one is field-merged (see `ComposeService.merged`).
    /// Networks and volumes are unioned with later definitions winning on key
    /// collision. A single-file input is returned unchanged.
    public static func merge(_ files: [ComposeFile]) -> ComposeFile {
        guard var result = files.first else { return ComposeFile() }
        for overlay in files.dropFirst() {
            for (name, service) in overlay.services {
                if let base = result.services[name] {
                    result.services[name] = base.merged(with: service)
                } else {
                    result.services[name] = service
                }
            }
            result.networks.merge(overlay.networks) { _, new in new }
            result.volumes.merge(overlay.volumes) { _, new in new }
            result.name = overlay.name ?? result.name
            result.unsetVariables.formUnion(overlay.unsetVariables)
            result.unreadKeys.formUnion(overlay.unreadKeys)
        }
        return result
    }

    /// `--profile`, else `COMPOSE_PROFILES` of the shell, else of `projectDir/.env`, as in Docker.
    public static func activeProfiles(
        explicit: [String],
        projectDir: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Set<String> {
        if !explicit.isEmpty { return Set(explicit) }
        var known = ComposeVariables(fixed: environment)
        try? loadDotEnv(from: projectDir.appendingPathComponent(".env").path, into: &known)
        let list = environment["COMPOSE_PROFILES"] ?? known.fromFiles["COMPOSE_PROFILES"] ?? ""
        return Set(list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// The project as the active profiles leave it. `targets`, the services named on the command
    /// line, bring their own profiles with them, but not those of what they depend on.
    public func selecting(profiles: Set<String>, targets: [String] = []) throws -> ComposeFile {
        func isEnabled(_ service: ComposeService, _ active: Set<String>) -> Bool {
            service.profiles.isEmpty || active.contains("*") || !active.isDisjoint(with: service.profiles)
        }

        // Docker checks this before it looks at the command line.
        for (name, service) in services.sorted(by: { $0.key < $1.key }) where isEnabled(service, profiles) {
            for dependency in service.dependsOn.sorted() where !service.optionalDependsOn.contains(dependency) {
                if let other = services[dependency], !isEnabled(other, profiles) {
                    throw MockerError.composeParseError(
                        "service \"\(name)\" depends on undefined service \"\(dependency)\": invalid compose project")
                }
            }
        }

        // Only a target that is not enabled yet brings its profiles along.
        let active = profiles.union(
            targets.compactMap { services[$0] }.filter { !isEnabled($0, profiles) }.flatMap(\.profiles))
        var result = self
        // A volume stays shared when one of its services is disabled today.
        result.projectSharedVolumes = sharedVolumeKeys
        result.services = services.filter { isEnabled($0.value, active) }
        result.disabledServices = services.filter { !isEnabled($0.value, active) }

        // As Docker, leave out what only disabled services use: `down -v` must not delete it.
        func used(_ services: [String: ComposeService]) -> (volumes: Set<String>, networks: Set<String>) {
            let all = services.values
            var networks = Set(all.flatMap(\.networks))
            if all.contains(where: { $0.networks.isEmpty }) { networks.insert("default") }
            return (Set(all.flatMap(\.volumes).compactMap { try? VolumeMount.parse($0).source }), networks)
        }
        let (on, off) = (used(result.services), used(result.disabledServices))
        result.volumes = volumes.filter { on.volumes.contains($0.key) || !off.volumes.contains($0.key) }
        result.networks = networks.filter { on.networks.contains($0.key) || !off.networks.contains($0.key) }

        var needed = targets
        var seen = Set<String>()
        while let name = needed.popLast() {
            guard seen.insert(name).inserted, let service = result.services[name] else { continue }
            for dependency in service.dependsOn {
                if result.disabledServices[dependency] != nil && !service.optionalDependsOn.contains(dependency) {
                    throw MockerError.operationFailed("no such service: \(dependency)")
                }
                needed.append(dependency)
            }
        }
        for name in result.services.keys {
            result.services[name]?.dependsOn.removeAll { result.disabledServices[$0] != nil }
        }
        return result
    }

    /// Resolve the effective Compose project name, matching upstream precedence:
    /// `-p` flag → `COMPOSE_PROJECT_NAME` in the environment → `COMPOSE_PROJECT_NAME`
    /// in `projectDir/.env` → top-level `name:` in the compose file → directory basename.
    /// A directory that gives no name is an error, as in Docker: with one placeholder for all
    /// of them, `down` in one removed the containers of another.
    public static func resolveProjectName(
        explicit: String?,
        composeFileName: String? = nil,
        projectDir: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String {
        // An env file that cannot be read stops the command when the Compose file is loaded.
        var known = ComposeVariables(fixed: environment)
        try? loadDotEnv(from: projectDir.appendingPathComponent(".env").path, into: &known)
        let candidates = [
            explicit,
            environment["COMPOSE_PROJECT_NAME"],
            known.fromFiles["COMPOSE_PROJECT_NAME"],
            composeFileName,
        ]
        if let given = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            return normalizeProjectName(given)
        }
        guard let name = usableProjectName(projectDir.lastPathComponent) else {
            throw MockerError.composeParseError("""
                no project name can be made from the folder "\(projectDir.lastPathComponent)": it has no letter a to z \
                and no digit. Give one with --project-name, COMPOSE_PROJECT_NAME or `name:` in the Compose file. \
                What was started here before is in the project "default".
                """)
        }
        return name
    }
}

/// A service definition in a compose file.
public struct ComposeService: Sendable {
    public var name: String
    public var image: String?
    public var build: ComposeBuild?
    public var command: [String]
    public var entrypoint: [String] = []
    public var environment: [String: String]
    public var ports: [String]
    public var volumes: [String]
    public var networks: [String]
    public var dependsOn: [String]
    /// The entries of `dependsOn` with `required: false`.
    var optionalDependsOn: Set<String> = []
    /// Dependencies whose `required` this file says, the list form for all: only they change it.
    var requiredSaid: Set<String> = []
    /// The entries of `dependsOn` with `condition: service_healthy`.
    var healthyDependsOn: Set<String> = []
    /// Not part of the hash: it changes nothing about the container.
    public var healthcheck: ComposeHealthcheck?
    public var profiles: [String] = []
    public var restart: String?
    public var labels: [String: String]
    public var hostname: String?
    public var workingDir: String?
    /// `platform:` (e.g. `linux/amd64`), forwarded to the pull and the run.
    public var platform: String?
    public var user: String?

    /// `env_file:` entries that `resolveEnvFiles` has not read yet. Not part of the hash:
    /// what they hold arrives in `environment`.
    var envFiles: [ComposeEnvFile] = []
    /// Why `resolveEnvFiles` could not read one of them.
    var envFileError: String?
    /// Keys this file tagged `!reset` or `!override`: the earlier files' values are dropped.
    var replacedKeys: Set<String> = []
    /// `build:` named no context, so a merge keeps the earlier one.
    var buildContextDefaulted = false

    // Resource limits — Docker Compose spec (legacy top-level + deploy.resources)
    public var memLimit: String?
    public var cpus: String?
    public var memReservation: String?
    public var cpusReservation: String?
    public var memSwapLimit: String?
    public var shmSize: String?
    public var pidsLimit: Int?
    public var capAdd: [String] = []
    public var capDrop: [String] = []
    /// `init:`; nil when the file does not say.
    public var useInit: Bool?
    /// `ulimits:` by name, each `soft:hard` or one number for both.
    public var ulimits: [String: String] = [:]

    // deploy.restart_policy — Docker Compose deploy spec
    public var restartPolicyDelay: String?
    public var restartPolicyMaxAttempts: Int?
    public var restartPolicyWindow: String?

    // Volume entries that are not in `volumes`: refused by `validateVolumes`, or left out
    // and named by `volumeWarnings`. Not part of the hash.
    var volumeErrors: [String] = []
    var volumeWarnings: [String] = []

    private enum HashCodingKeys: String, CodingKey {
        case name, image, command, entrypoint, environment, ports, volumes, networks
        case restart, labels, hostname, workingDir, platform, user
        case memLimit, cpus, memReservation, cpusReservation, memSwapLimit
        case shmSize, pidsLimit, capAdd, capDrop, useInit, ulimits
        case restartPolicyDelay, restartPolicyMaxAttempts, restartPolicyWindow
    }

    /// Compute a stable `sha256:<hex>` hash of the normalized service config.
    ///
    /// `sortedKeys` is mandatory: without it, two services with identical content but
    /// different source-field order would hash differently. Mirrors Docker's
    /// `ServiceHash` algorithm at `pkg/compose/hash.go:27-43`.
    public static func hash(of service: ComposeService) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(service)) ?? Data()
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "sha256:" + hex
    }

    public static func parse(name: String, from dict: [String: Any]) throws -> ComposeService {
        let environment = parseEnvironment(dict["environment"])
        let ports = try parsePorts(dict["ports"], service: name)
        let volumes = parseVolumes(dict["volumes"])
        // Both spellings are valid: a list of names, or a mapping whose keys are the
        // names and whose values carry per-network options such as `aliases`.
        let networks: [String]
        if let list = dict["networks"] as? [Any] {
            networks = list.compactMap { "\($0)" }
        } else if let mapping = dict["networks"] as? [String: Any] {
            networks = mapping.keys.sorted()
        } else {
            networks = []
        }
        let dependsOn = parseDependsOn(dict["depends_on"])
        let command = try parseCommand(dict["command"], at: "services.\(name).command")
        let entrypoint = try parseCommand(dict["entrypoint"], at: "services.\(name).entrypoint")
        let labels = parseLabels(dict["labels"])

        var build: ComposeBuild?
        if let buildVal = dict["build"] {
            if let buildStr = buildVal as? String {
                build = ComposeBuild(context: buildStr.isEmpty ? "." : buildStr)
            } else if let buildDict = buildVal as? [String: Any] {
                build = ComposeBuild(
                    context: ComposeFile.text(buildDict["context"]) ?? ".",
                    dockerfile: ComposeFile.text(buildDict["dockerfile"]),
                    target: ComposeFile.text(buildDict["target"]),
                    args: parseBuildArgs(buildDict["args"])
                )
            }
        }

        // Parse resource limits: deploy.resources overrides legacy top-level fields
        let memLimit = parseStringValue(deployLeaf(dict["deploy"], "resources", "limits", "memory")) ?? parseStringValue(dict["mem_limit"])
        let cpus = parseStringValue(deployLeaf(dict["deploy"], "resources", "limits", "cpus")) ?? parseStringValue(dict["cpus"])
        let memReservation = parseStringValue(deployLeaf(dict["deploy"], "resources", "reservations", "memory")) ?? parseStringValue(dict["mem_reservation"])
        let cpusReservation = parseStringValue(deployLeaf(dict["deploy"], "resources", "reservations", "cpus"))
        let memSwapLimit = parseStringValue(dict["memswap_limit"])
        let shmSize = parseStringValue(dict["shm_size"])
        let pidsLimit = parseIntValue(deployLeaf(dict["deploy"], "resources", "limits", "pids")) ?? parseIntValue(dict["pids_limit"])

        // Parse deploy.restart_policy — overrides legacy `restart` field per Compose spec
        let restartPolicy = parseRestartPolicy(dict["deploy"])
        let restartValue: String?
        let restartPolicyDelay: String?
        let restartPolicyMaxAttempts: Int?
        let restartPolicyWindow: String?
        if let rp = restartPolicy {
            // A restart_policy without a `condition` still honors the legacy `restart` field.
            restartValue = rp.condition.map { mapRestartCondition($0) } ?? (ComposeFile.text(dict["restart"]))
            restartPolicyDelay = rp.delay
            restartPolicyMaxAttempts = rp.maxAttempts
            restartPolicyWindow = rp.window
        } else {
            restartValue = ComposeFile.text(dict["restart"])
            restartPolicyDelay = nil
            restartPolicyMaxAttempts = nil
            restartPolicyWindow = nil
        }

        var service = ComposeService(
            name: name,
            image: ComposeFile.text(dict["image"]),
            build: build,
            command: command,
            entrypoint: entrypoint,
            environment: environment,
            ports: ports,
            volumes: volumes.specs,
            networks: networks,
            dependsOn: dependsOn,
            restart: restartValue,
            labels: labels,
            hostname: ComposeFile.text(dict["hostname"]),
            workingDir: ComposeFile.text(dict["working_dir"]),
            platform: ComposeFile.text(dict["platform"]),
            memLimit: memLimit,
            cpus: cpus,
            memReservation: memReservation,
            cpusReservation: cpusReservation,
            memSwapLimit: memSwapLimit,
            shmSize: shmSize,
            pidsLimit: pidsLimit,
            restartPolicyDelay: restartPolicyDelay,
            restartPolicyMaxAttempts: restartPolicyMaxAttempts,
            restartPolicyWindow: restartPolicyWindow
        )
        service.capAdd = (dict["cap_add"] as? [Any] ?? []).map { "\($0)" }
        service.capDrop = (dict["cap_drop"] as? [Any] ?? []).map { "\($0)" }
        service.useInit = ComposeFile.bool(dict["init"])
        service.ulimits = try parseUlimits(dict["ulimits"], service: name)
        let dependencies = dict["depends_on"] as? [String: Any]
        service.requiredSaid = Set(service.dependsOn.filter {
            dependencies == nil || (dependencies?[$0] as? [String: Any])?["required"] != nil
        })
        service.optionalDependsOn = Set((dict["depends_on"] as? [String: Any] ?? [:])
            .filter { ComposeFile.bool(($0.value as? [String: Any])?["required"]) == false }.keys)
        for (dependency, options) in dict["depends_on"] as? [String: Any] ?? [:] {
            switch ComposeFile.text((options as? [String: Any])?["condition"]) {
            case "service_healthy": service.healthyDependsOn.insert(dependency)
            case nil, "service_started", "service_completed_successfully": break
            case let condition?:
                throw MockerError.composeParseError(
                    "service \"\(name)\": unknown condition \"\(condition)\" in depends_on \"\(dependency)\"")
            }
        }
        service.healthcheck = try (dict["healthcheck"] as? [String: Any]).map {
            try ComposeHealthcheck($0, service: name)
        }
        service.profiles = (dict["profiles"] as? [Any] ?? []).map { "\($0)" }
        service.user = parseStringValue(dict["user"])
        // Written at all, also empty or null, they take the place of an earlier file's.
        service.replacedKeys = Set(["command", "entrypoint"].filter { dict[$0] != nil })
        service.envFiles = try parseEnvFiles(dict["env_file"], service: name)
        service.buildContextDefaulted = (dict["build"] as? [String: Any]).map { ComposeFile.text($0["context"]) == nil } ?? false
        service.volumeErrors = volumes.errors
        service.volumeWarnings = volumes.warnings
        return service
    }

    /// Default tag for an image built from this service's `build` config.
    public func buildTag(projectName: String) -> String {
        image ?? "\(projectName)-\(name):latest"
    }

    /// Overlay `other` onto `self` the way `docker compose -f a -f b` does (compose-go
    /// `override/merge.go` and `uncity.go`). Single values take the later one, `command` and
    /// `entrypoint` are replaced whole, maps merge by key, `volumes` by container path, `ports`
    /// by what they publish, and the other lists are joined.
    func merged(with other: ComposeService) -> ComposeService {
        var result = self
        result.drop(other.replacedKeys)
        result.replacedKeys.formUnion(other.replacedKeys)
        result.image = other.image ?? result.image
        if var build = other.build {
            if let base = result.build {
                if other.buildContextDefaulted { build.context = base.context }
                build.dockerfile = build.dockerfile ?? base.dockerfile
                build.target = build.target ?? base.target
                build.args = base.args.merging(build.args) { _, new in new }
                result.buildContextDefaulted = result.buildContextDefaulted && other.buildContextDefaulted
            } else {
                result.buildContextDefaulted = other.buildContextDefaulted
            }
            result.build = build
        }
        if !other.command.isEmpty { result.command = other.command }
        if !other.entrypoint.isEmpty { result.entrypoint = other.entrypoint }
        result.environment.merge(other.environment) { _, new in new }
        result.labels.merge(other.labels) { _, new in new }
        result.envFiles = Self.union(result.envFiles, other.envFiles, by: \.path)
        result.ports = Self.union(result.ports, other.ports, by: Self.portKey)
        result.volumes = Self.union(result.volumes, other.volumes, by: Self.volumeTarget)
        result.networks = Self.union(result.networks, other.networks, by: { $0 })
        result.dependsOn = Self.union(result.dependsOn, other.dependsOn, by: { $0 })
        result.restart = other.restart ?? result.restart
        result.hostname = other.hostname ?? result.hostname
        result.workingDir = other.workingDir ?? result.workingDir
        result.platform = other.platform ?? result.platform
        result.user = other.user ?? result.user
        result.memLimit = other.memLimit ?? result.memLimit
        result.cpus = other.cpus ?? result.cpus
        result.memReservation = other.memReservation ?? result.memReservation
        result.cpusReservation = other.cpusReservation ?? result.cpusReservation
        result.memSwapLimit = other.memSwapLimit ?? result.memSwapLimit
        result.shmSize = other.shmSize ?? result.shmSize
        result.pidsLimit = other.pidsLimit ?? result.pidsLimit
        result.capAdd = Self.union(result.capAdd, other.capAdd, by: { $0 })
        result.capDrop = Self.union(result.capDrop, other.capDrop, by: { $0 })
        result.useInit = other.useInit ?? result.useInit
        result.ulimits.merge(other.ulimits) { _, new in new }
        result.restartPolicyDelay = other.restartPolicyDelay ?? result.restartPolicyDelay
        result.restartPolicyMaxAttempts = other.restartPolicyMaxAttempts ?? result.restartPolicyMaxAttempts
        result.restartPolicyWindow = other.restartPolicyWindow ?? result.restartPolicyWindow
        // A later entry for a dependency also says whether it is required.
        result.optionalDependsOn = optionalDependsOn.subtracting(other.requiredSaid).union(other.optionalDependsOn)
        result.requiredSaid.formUnion(other.requiredSaid)
        // Every later entry for a dependency states its condition, the list form `service_started`.
        result.healthyDependsOn = result.healthyDependsOn.subtracting(other.dependsOn).union(other.healthyDependsOn)
        result.healthcheck = result.healthcheck.flatMap { base in other.healthcheck.map { base.merged(with: $0) } }
            ?? other.healthcheck ?? result.healthcheck
        result.profiles = Self.union(result.profiles, other.profiles, by: { $0 })
        // What was wrong with a mount the later file defines anew no longer matters.
        let redefined = Set(other.volumes.map(Self.volumeTarget).flatMap { [$0, ":\($0)"] })
        func stands(_ message: String) -> Bool {
            !message.split(separator: " ").contains { redefined.contains(String($0)) }
        }
        result.volumeErrors = result.volumeErrors.filter(stands) + other.volumeErrors
        result.volumeWarnings = result.volumeWarnings.filter(stands) + other.volumeWarnings
        return result
    }

    /// Forget what a later file tagged `!reset` or `!override`.
    private mutating func drop(_ keys: Set<String>) {
        for key in keys {
            switch key {
            case "image": image = nil
            case "build": build = nil
            case "command": command = []
            case "entrypoint": entrypoint = []
            case "environment": environment = [:]
            case "env_file": envFiles = []
            case "labels": labels = [:]
            case "ports": ports = []
            case "volumes": (volumes, volumeErrors, volumeWarnings) = ([], [], [])
            case "networks": networks = []
            case "depends_on": (dependsOn, optionalDependsOn, requiredSaid, healthyDependsOn) = ([], [], [], [])
            case "healthcheck": healthcheck = nil
            case "profiles": profiles = []
            case "restart": restart = nil
            case "hostname": hostname = nil
            case "working_dir": workingDir = nil
            case "platform": platform = nil
            case "user": user = nil
            case "mem_limit": memLimit = nil
            case "cpus": cpus = nil
            case "mem_reservation": memReservation = nil
            case "memswap_limit": memSwapLimit = nil
            case "shm_size": shmSize = nil
            case "pids_limit": pidsLimit = nil
            case "cap_add": capAdd = []
            case "cap_drop": capDrop = []
            case "init": useInit = nil
            case "ulimits": ulimits = [:]
            case "deploy":
                (memLimit, cpus, memReservation, cpusReservation, pidsLimit) = (nil, nil, nil, nil, nil)
                (restartPolicyDelay, restartPolicyMaxAttempts, restartPolicyWindow) = (nil, nil, nil)
            default: break
            }
        }
    }

    /// Both lists, one entry per key: the later entry takes the place of the earlier one.
    private static func union<Element>(
        _ base: [Element], _ other: [Element], by key: (Element) -> String
    ) -> [Element] {
        var result: [Element] = [], places: [String: Int] = [:]
        for entry in base + other {
            if let place = places[key(entry)] {
                result[place] = entry
            } else {
                places[key(entry)] = result.count
                result.append(entry)
            }
        }
        return result
    }

    private static func portKey(_ spec: String) -> String {
        guard let port = try? PortMapping.parse(spec) else { return spec }
        return "\(port.hostAddress):\(port.containerPort)/\(port.portProtocol.rawValue)"
    }

    private static func volumeTarget(_ spec: String) -> String {
        (try? VolumeMount.parse(spec))?.destination ?? spec
    }

    /// Decide how this service's image should be obtained, per the Compose spec.
    ///
    /// When `build:` is present (and not disabled via `--no-build`) the image is
    /// built from the Dockerfile context and tagged with `image:` if specified —
    /// it is never pulled. Only when there is no buildable config does `image:`
    /// trigger a registry pull. This is a pure function so it can be unit-tested
    /// without the container runtime.
    public func resolveImageSource(projectName: String, noBuild: Bool = false) -> ComposeImageSource {
        if let build, !noBuild {
            return .build(tag: buildTag(projectName: projectName), build: build)
        } else if let image {
            return .pull(image: image)
        } else {
            return .none
        }
    }

    /// Whether an existing image is the one `tag` names, used to skip rebuilds when `--build`
    /// was not requested. `app`, `library/app` and `docker.io/library/app` are one image; a bare
    /// suffix match would also take `my-app-web` for `app-web`.
    public static func imageMatches(_ info: ImageInfo, tag: String) -> Bool {
        guard let ref = try? ImageReference.parse(tag) else { return false }
        func short(_ name: String) -> Substring {
            var name = name[...]
            for prefix in ["docker.io/", "index.docker.io/", "registry-1.docker.io/", "library/"]
            where name.hasPrefix(prefix) {
                name = name.dropFirst(prefix.count)
            }
            return name
        }
        let wanted = ref.registry.map { "\($0)/\(ref.repository)" } ?? ref.repository
        return info.tag == ref.tag && short(info.repository) == short(wanted)
    }

    /// Read `volumes:` into the short form (`source:target[:ro]`) the rest of the code uses.
    /// A mapping must never be printed as text instead: the order of its keys differs in
    /// each process, and with it the config hash.
    private static func parseVolumes(_ value: Any?) -> (specs: [String], errors: [String], warnings: [String]) {
        var specs: [String] = [], errors: [String] = [], warnings: [String] = []
        func add(anonymous target: String) {
            specs.append(target)
            warnings.append("volume \(target) has no name and is not mounted, its data is lost with the container")
        }
        for entry in value as? [Any] ?? [] {
            guard let dict = entry as? [String: Any] else {
                let spec = "\(entry)"
                if spec.isEmpty || spec.hasPrefix(":") {
                    errors.append("volume \(spec) has no source, is a variable empty?")
                } else if spec.contains(":") {
                    specs.append(spec)
                } else {
                    add(anonymous: spec)
                }
                continue
            }
            // `source:` without a value is NSNull, an empty variable an empty text.
            let source = (dict["source"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard let target = dict["target"] as? String, !target.isEmpty else {
                errors.append("a volume entry has no target")
                continue
            }
            // The short form could not tell where the source ends.
            guard !"\(source ?? "")\(target)".contains(":") else {
                errors.append("volume \(target) has a colon in its source or target, which is not supported")
                continue
            }
            let mode = ComposeFile.bool(dict["read_only"]) == true ? ":ro" : ""
            switch dict["type"] as? String {
            case "volume":
                if (dict["volume"] as? [String: Any])?["subpath"] != nil {
                    errors.append("volume \(target) uses subpath, which is not supported")
                } else if let source {
                    specs.append("\(source):\(target)\(mode)")
                } else {
                    add(anonymous: target)
                }
            case "bind":
                if let source {
                    // A bare word would read as the name of a volume.
                    let isPath = source.contains("/") || source.hasPrefix(".") || source.hasPrefix("~")
                    specs.append("\(isPath ? source : "./\(source)"):\(target)\(mode)")
                } else {
                    errors.append("bind mount \(target) has no source")
                }
            case let type?:
                warnings.append("volume \(target) of type \(type) is not supported and not mounted")
            case nil:
                errors.append("volume \(target) has no type")
            }
        }
        return (specs, errors, warnings)
    }

    private static func parseEnvironment(_ value: Any?) -> [String: String] {
        var env: [String: String] = [:]
        if let dict = value as? [String: Any] {
            for (k, v) in dict { env[k] = "\(v)" }
        } else if let list = value as? [String] {
            for item in list {
                // `KEY=` sets an empty value.
                let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    env[String(parts[0])] = String(parts[1])
                }
            }
        }
        return env
    }

    /// Parse `build.args`, accepting both the map form (`KEY: value`) and the
    /// list form (`- KEY=value`). A bare `KEY` (no `=`) inherits the value from
    /// the host environment, matching Docker Compose semantics. An explicit empty
    /// value (`KEY=`) is preserved as an empty string rather than dropped.
    static func parseBuildArgs(_ value: Any?) -> [String: String] {
        var args: [String: String] = [:]
        if let dict = value as? [String: Any] {
            for (k, v) in dict { args[k] = "\(v)" }
        } else if let list = value as? [Any] {
            for item in list {
                let str = "\(item)"
                if let eq = str.firstIndex(of: "=") {
                    let key = String(str[str.startIndex..<eq])
                    let val = String(str[str.index(after: eq)...])
                    args[key] = val
                } else {
                    args[str] = ProcessInfo.processInfo.environment[str] ?? ""
                }
            }
        }
        return args
    }

    private static func parseDependsOn(_ value: Any?) -> [String] {
        if let list = value as? [String] {
            return list
        }
        if let dict = value as? [String: Any] {
            return Array(dict.keys)
        }
        return []
    }

    private static func parseCommand(_ value: Any?, at path: String) throws -> [String] {
        if let str = value as? String {
            guard let words = shellWords(str) else {
                throw MockerError.composeParseError("\(path): a quote or a backslash is never closed")
            }
            return words
        }
        // `[sleep, 3600]` holds a number: casting to [String] dropped the whole command.
        return (value as? [Any])?.map { "\($0)" } ?? []
    }

    /// Split a string `command` into words as Docker does (mattn/go-shellwords, without
    /// expansion). `nil` when a quote or an escape is left open.
    // ponytail: `;`, `&` and `|` stay part of a word, Docker cuts the command off there.
    static func shellWords(_ text: String) -> [String]? {
        var words: [String] = [], word = String.UnicodeScalarView()
        var started = false, escaped = false
        var quote: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if escaped {
                escaped = false
                if scalar == "\n" { continue }
                word.append(scalar == "n" ? "\n" : scalar == "t" ? "\t" : scalar)
                started = true
            } else if scalar == "\\", quote != "'" {
                escaped = true
            } else if let open = quote {
                if scalar == open { quote = nil } else { word.append(scalar) }
            } else if scalar == "\"" || scalar == "'" {
                quote = scalar
                started = true
            } else if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                if started { words.append(String(word)) }
                word = String.UnicodeScalarView()
                started = false
            } else {
                word.append(scalar)
                started = true
            }
        }
        guard quote == nil, !escaped else { return nil }
        if started { words.append(String(word)) }
        return words
    }

    /// Read `ports:`; the long form becomes the short one, `[host_ip:]published:target[/protocol]`.
    private static func parsePorts(_ value: Any?, service: String) throws -> [String] {
        try (value as? [Any] ?? []).map { entry in
            guard let dict = entry as? [String: Any] else { return "\(entry)" }
            guard let target = parseStringValue(dict["target"]) else {
                throw MockerError.composeParseError("service \"\(service)\": a port entry has no target")
            }
            let hostIp = parseStringValue(dict["host_ip"])
            // With a host address the short form needs both ports.
            let published = parseStringValue(dict["published"]) ?? (hostIp == nil ? nil : target)
            let spec = [hostIp, published, target].compactMap { $0 }.joined(separator: ":")
            let transport = parseStringValue(dict["protocol"])?.lowercased() ?? "tcp"
            return transport == "tcp" ? spec : "\(spec)/\(transport)"
        }
    }

    /// `env_file:` is a path, or a list of paths and `{path, required}` mappings.
    private static func parseEnvFiles(_ value: Any?, service: String) throws -> [ComposeEnvFile] {
        guard let value, !(value is NSNull) else { return [] }
        return try (value as? [Any] ?? [value]).map { entry in
            let dict = entry as? [String: Any]
            guard let path = ComposeFile.text(dict == nil ? entry : dict?["path"]) else {
                throw MockerError.composeParseError("service \"\(service)\": an env_file entry has no path")
            }
            let format = ComposeFile.text(dict?["format"]) ?? ""
            guard format.isEmpty || format == "raw" else {
                throw MockerError.composeParseError("service \"\(service)\": env_file format \(format) is unsupported")
            }
            return ComposeEnvFile(path: path, required: ComposeFile.bool(dict?["required"]) ?? true, raw: format == "raw")
        }
    }

    /// Read `labels:`, a map or a list of `key=value`. A label without a value is empty.
    private static func parseLabels(_ value: Any?) -> [String: String] {
        if let dict = value as? [String: Any] {
            return dict.mapValues { $0 is NSNull ? "" : "\($0)" }
        }
        let pairs = (value as? [Any] ?? []).map { item -> (String, String) in
            let parts = "\(item)".split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
        }
        return Dictionary(pairs) { _, last in last }
    }

    /// `nofile: 1024` or `nofile: {soft: 1024, hard: 2048}`.
    private static func parseUlimits(_ value: Any?, service: String) throws -> [String: String] {
        var limits: [String: String] = [:]
        for (name, item) in value as? [String: Any] ?? [:] {
            if let limit = parseIntValue(item) {
                limits[name] = "\(limit)"
            } else if let pair = item as? [String: Any],
                let soft = parseIntValue(pair["soft"]), let hard = parseIntValue(pair["hard"]) {
                limits[name] = "\(soft):\(hard)"
            } else {
                throw MockerError.composeParseError(
                    "service \"\(service)\": ulimits.\(name) needs a number, or soft and hard")
            }
        }
        return limits
    }

    // MARK: - Resource limit parsing

    /// Extract a string value from a YAML node (string or number).
    private static func parseStringValue(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let str = value as? String { return str.isEmpty ? nil : str }
        if let num = value as? Int { return String(num) }
        if let num = value as? Double { return String(num) }
        return nil
    }

    /// Extract an integer value from a YAML node.
    private static func parseIntValue(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let int = value as? Int { return int }
        if let str = value as? String, let int = Int(str) { return int }
        return nil
    }

    /// Walk a nested deploy path like `deploy.resources.limits.memory` and return the raw leaf node.
    /// Callers apply `parseStringValue`/`parseIntValue` to coerce it to the type they need.
    private static func deployLeaf(_ value: Any?, _ path: String...) -> Any? {
        guard let dict = value as? [String: Any] else { return nil }
        var current: Any? = dict
        for key in path {
            guard let d = current as? [String: Any] else { return nil }
            current = d[key]
        }
        return current
    }

    // MARK: - Restart policy parsing

    /// Parse `deploy.restart_policy` section.
    private static func parseRestartPolicy(_ deployValue: Any?) -> RestartPolicyConfig? {
        guard let deploy = deployValue as? [String: Any],
              let rp = deploy["restart_policy"] as? [String: Any] else { return nil }
        return RestartPolicyConfig(
            condition: ComposeFile.text(rp["condition"]),
            delay: ComposeFile.text(rp["delay"]),
            maxAttempts: ComposeService.parseIntValue(rp["max_attempts"]),
            window: ComposeFile.text(rp["window"])
        )
    }

    /// Map Docker Compose restart_policy.condition to Docker/mocker restart values.
    /// - `none` → `no`
    /// - `any` → `always`
    /// - `on-failure` → `on-failure`
    private static func mapRestartCondition(_ condition: String) -> String {
        switch condition {
        case "none": return "no"
        case "any": return "always"
        default: return condition
        }
    }
}

/// Parsed `deploy.restart_policy` section from a compose file.
struct RestartPolicyConfig: Sendable {
    var condition: String?
    var delay: String?
    var maxAttempts: Int?
    var window: String?
}

extension ComposeService: Encodable {
    /// Emits only the hash-relevant fields per `HashCodingKeys`, excluding
    /// Docker-normalized fields (`Build`, `DependsOn`, etc.). Used by
    /// `hash(of:)`; not intended as a general-purpose service serializer.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: HashCodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(image, forKey: .image)
        try c.encode(command, forKey: .command)
        try c.encode(entrypoint, forKey: .entrypoint)
        try c.encode(environment, forKey: .environment)
        try c.encode(ports, forKey: .ports)
        try c.encode(volumes, forKey: .volumes)
        try c.encode(networks, forKey: .networks)
        try c.encodeIfPresent(restart, forKey: .restart)
        try c.encode(labels, forKey: .labels)
        try c.encodeIfPresent(hostname, forKey: .hostname)
        try c.encodeIfPresent(workingDir, forKey: .workingDir)
        try c.encodeIfPresent(platform, forKey: .platform)
        try c.encodeIfPresent(user, forKey: .user)
        try c.encodeIfPresent(memLimit, forKey: .memLimit)
        try c.encodeIfPresent(cpus, forKey: .cpus)
        try c.encodeIfPresent(memReservation, forKey: .memReservation)
        try c.encodeIfPresent(cpusReservation, forKey: .cpusReservation)
        try c.encodeIfPresent(memSwapLimit, forKey: .memSwapLimit)
        try c.encodeIfPresent(shmSize, forKey: .shmSize)
        try c.encodeIfPresent(pidsLimit, forKey: .pidsLimit)
        // Only when set, so that other containers of an earlier release are not recreated.
        if !capAdd.isEmpty { try c.encode(capAdd, forKey: .capAdd) }
        if !capDrop.isEmpty { try c.encode(capDrop, forKey: .capDrop) }
        if useInit == true { try c.encode(true, forKey: .useInit) }
        if !ulimits.isEmpty { try c.encode(ulimits, forKey: .ulimits) }
        try c.encodeIfPresent(restartPolicyDelay, forKey: .restartPolicyDelay)
        try c.encodeIfPresent(restartPolicyMaxAttempts, forKey: .restartPolicyMaxAttempts)
        try c.encodeIfPresent(restartPolicyWindow, forKey: .restartPolicyWindow)
    }
}

/// One `env_file:` entry of a service.
struct ComposeEnvFile: Sendable {
    var path: String
    var required: Bool
    /// `format: raw`: a value is taken as it is written.
    var raw = false
    /// What `${VAR}` in the file is filled from first: the shell and the project's `.env`.
    var variables: [String: String] = [:]
}

/// Build configuration for a compose service.
public struct ComposeBuild: Sendable, Equatable {
    public var context: String
    public var dockerfile: String?
    /// Target stage to build (maps to `container build --target <stage>`).
    public var target: String?
    /// Build-time ARG values declared under `build.args` in the compose file.
    public var args: [String: String]

    public init(
        context: String,
        dockerfile: String? = nil,
        target: String? = nil,
        args: [String: String] = [:]
    ) {
        self.context = context
        self.dockerfile = dockerfile
        self.target = target
        self.args = args
    }

    /// Build args formatted as `KEY=VALUE` strings for the `container build --build-arg` flag.
    public var argList: [String] {
        args.map { "\($0.key)=\($0.value)" }
    }
}

/// How a service's image should be obtained during `compose up`.
public enum ComposeImageSource: Sendable, Equatable {
    /// Pull `image` from a registry.
    case pull(image: String)
    /// Build from the Dockerfile context and tag the result with `tag`.
    case build(tag: String, build: ComposeBuild)
    /// Nothing to do (no image and no build config).
    case none
}

/// Network definition in a compose file.
public struct ComposeNetwork: Sendable {
    /// The key this network is declared under in the compose file.
    public var name: String
    public var driver: String
    /// `external: true` — the network lives outside the project lifecycle: it is
    /// neither created nor removed by the project, only joined.
    public var external: Bool
    /// Explicit `name:` override — used verbatim, without the project prefix.
    public var customName: String?

    public init(name: String, driver: String = "bridge", external: Bool = false, customName: String? = nil) {
        self.name = name
        self.driver = driver
        self.external = external
        self.customName = customName
    }

    /// The network's real name in the runtime: an explicit `name:` wins, an external
    /// network keeps its declared key, and everything else is project-namespaced.
    public func runtimeName(projectName: String) -> String {
        if let customName { return customName }
        return external ? name : "\(projectName)-\(name)"
    }
}

/// Volume definition in a compose file.
public struct ComposeVolume: Sendable {
    /// The key this volume is declared under in the compose file.
    public var name: String
    public var driver: String
    /// `external: true` — the volume lives outside the project lifecycle: it is
    /// neither created by `up` nor removed by `down --volumes`.
    public var external: Bool
    /// Explicit `name:` override — used verbatim, without the project prefix.
    public var customName: String?

    public init(name: String, driver: String = "local", external: Bool = false, customName: String? = nil) {
        self.name = name
        self.driver = driver
        self.external = external
        self.customName = customName
    }

    /// The volume's real name in the runtime: an explicit `name:` wins, an external
    /// volume keeps its declared key, and everything else is project-namespaced.
    public func runtimeName(projectName: String) -> String {
        if let customName { return customName }
        return external ? name : "\(projectName)-\(name)"
    }
}
