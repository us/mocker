import Foundation

/// The keys a Compose file sets, kept so that `up`, `create` and `run` can name the ones without
/// effect. The list is of what is honoured, so a new key of the specification is never silent.
public struct ComposeUnreadKeys: Sendable {
    var services: [String: Set<String>] = [:]
    /// Whole YAML paths outside `services`, all of them without effect.
    var project: Set<String> = []

    /// Service keys that change how `up` runs a container. A mapping is looked into when a key
    /// below it is listed here. Add a line when mocker starts to honour one.
    static let honoured: Set<String> = [
        "image",
        "build", "build.context", "build.dockerfile", "build.target", "build.args",
        "command", "entrypoint", "environment", "ports", "labels", "working_dir", "platform",
        "networks", "env_file", "user", "cap_add", "cap_drop", "init", "ulimits",
        "depends_on", "depends_on.required", "depends_on.condition: service_healthy", "profiles",
        "volumes", "volumes.type", "volumes.source", "volumes.target", "volumes.read_only",
        // These two ask for what mocker does anyway.
        "volumes.consistency", "volumes.volume.nocopy",
        // Refused with an error of its own.
        "volumes.volume.subpath",
        "mem_limit", "shm_size", "cpus", "deploy.resources.limits.memory", "deploy.resources.limits.cpus",
        // Publishes nothing, in Docker too.
        "expose",
    ]

    /// Values that give the same result as leaving the key out. `false` and empty do too.
    private static let defaults: [String: Set<String>] = [
        "restart": ["no"],
        "scale": ["1"],
        "deploy.replicas": ["1"],
        "deploy.mode": ["replicated"],
        "pull_policy": ["missing", "if_not_present"],
        "stop_grace_period": ["10s"],
        "attach": ["true"],
        "volumes.bind.create_host_path": ["true"],
    ]

    private static let consequences: [String: String] = [
        "build.dockerfile_inline": "the Dockerfile of the context is built",
        "configs": "the files are missing in the container",
        "container_name": "the container is named <project>-<service>-1",
        "deploy.replicas": "one container is started",
        "deploy.restart_policy": "a container that stops is not started again",
        "extends": "nothing is taken over from the other service",
        "healthcheck": "nothing waits for it",
        "network_mode": "the service joins the project network",
        "restart": "a container that stops is not started again",
        "scale": "one container is started",
        "secrets": "the files are missing in the container",
        "tmpfs": "nothing is mounted there",
        "volumes_from": "those volumes are not mounted",
    ]

    init() {}

    init(_ file: [String: Any]) {
        for (name, value) in file["services"] as? [String: Any] ?? [:] {
            for (key, item) in value as? [String: Any] ?? [:] {
                Self.collect(item, at: key, into: &services[name, default: []])
            }
        }
        for (key, value) in file where !["services", "networks", "volumes", "include", "name", "version",
                                          // Named at the services that use them.
                                          "secrets", "configs"].contains(key)
            && !key.hasPrefix("x-") && !Self.isUnset(value) {
            project.insert(key)
        }
        // A network driver other than `bridge` is named when the network is created.
        for (section, read) in [("networks", ["name", "external", "driver"]), ("volumes", ["name", "external"])] {
            for (name, value) in file[section] as? [String: Any] ?? [:] {
                for (key, item) in value as? [String: Any] ?? [:]
                where !read.contains(key) && !key.hasPrefix("x-") && !Self.isUnset(item)
                    && !(section == "volumes" && key == "driver" && "\(item)" == "local") {
                    project.insert("\(section).\(name).\(key)")
                }
            }
        }
        for entry in file["include"] as? [Any] ?? [] {
            for key in (entry as? [String: Any] ?? [:]).keys
            where !["path", "project_directory", "env_file"].contains(key) && !key.hasPrefix("x-") {
                project.insert("include.\(key)")
            }
        }
    }

    mutating func formUnion(_ other: ComposeUnreadKeys) {
        // ponytail: a later file that sets a key back to its default does not take the line away.
        services.merge(other.services) { $0.union($1) }
        project.formUnion(other.project)
    }

    private static func isUnset(_ value: Any) -> Bool {
        if value is NSNull { return true }
        if let list = value as? [Any] { return list.isEmpty }
        if let map = value as? [String: Any] { return map.isEmpty }
        return ComposeFile.bool(value) == false || value as? String == ""
    }

    private static func collect(_ value: Any, at path: String, into keys: inout Set<String>) {
        let name = String(path.split(separator: ".").last ?? "")
        // `create_host_path` is on by default, so `false` is the one value that asks for something.
        guard !name.hasPrefix("x-"), path == "volumes.bind.create_host_path" || !isUnset(value),
              defaults[path]?.contains("\(value)".lowercased()) != true else { return }
        let map = value as? [String: Any]
        switch path {
        case "healthcheck" where ComposeFile.bool(map?["disable"]) == true || map?["test"] as? [String] == ["NONE"]:
            return
        case "deploy.restart_policy" where map?["condition"] as? String == "none":
            return
        case "networks":
            keys.insert(path)
            for (network, options) in map ?? [:] {
                for (key, item) in options as? [String: Any] ?? [:] where !isUnset(item) {
                    keys.insert("networks.\(network).\(key)")
                }
            }
        case "depends_on":
            keys.insert(path)
            for options in (map ?? [:]).values {
                for (key, item) in options as? [String: Any] ?? [:] where !isUnset(item) {
                    if key != "condition" {
                        keys.insert("depends_on.\(key)")
                    } else if item as? String != "service_started" {
                        keys.insert("depends_on.condition: \(item)")
                    }
                }
            }
        case "volumes":
            keys.insert(path)
            for case let entry as [String: Any] in value as? [Any] ?? [] {
                // Other types are not mounted at all, which `volumeWarnings` says.
                guard ["volume", "bind"].contains(entry["type"] as? String) else { continue }
                for (key, item) in entry { collect(item, at: "volumes.\(key)", into: &keys) }
            }
        default:
            if let map, honoured.union(defaults.keys).contains(where: { $0.hasPrefix(path + ".") }) {
                for (key, item) in map { collect(item, at: "\(path).\(key)", into: &keys) }
            } else {
                keys.insert(path)
            }
        }
    }

    private static func consequence(of key: String) -> String? {
        if key.hasPrefix("depends_on.condition: ") { return "the service starts without waiting for it" }
        return consequences[key]
    }

    /// One line per key, with all the services that set it.
    func warnings(for names: [String]) -> [String] {
        var users: [String: [String]] = [:]
        for name in names.sorted() {
            for key in services[name, default: []] where !Self.honoured.contains(key) {
                users[key, default: []].append(name)
            }
        }
        return users.sorted { $0.key < $1.key }.map { key, names in
            let effect = Self.consequence(of: key).map { ", \($0)" } ?? ""
            return "\(key) is ignored\(effect) (\(names.joined(separator: ", ")))"
        }
    }
}

extension ComposeFile {
    /// What `up` and `create` say about the keys without effect, for the services they start.
    public var unreadKeyWarnings: [String] {
        let names = Array(services.keys)
        return unreadKeys.project.sorted().map { "\($0) is ignored" }
            + withoutWaitedChecks(unreadKeys, names).warnings(for: names)
    }

    /// A healthcheck has an effect where one of the services waits for it.
    private func withoutWaitedChecks(_ keys: ComposeUnreadKeys, _ names: [String]) -> ComposeUnreadKeys {
        var keys = keys
        for name in names.flatMap({ services[$0]?.healthyDependsOn ?? [] }) {
            keys.services[name]?.remove("healthcheck")
        }
        return keys
    }

    /// The same for `compose run`, which also starts the dependencies. `replaced` are the keys its
    /// command line gives a value of its own.
    public func unreadKeyWarnings(run service: String, replaced: Set<String>) -> [String] {
        var keys = unreadKeys
        keys.services[service] = keys.services[service]?.filter { key in
            !replaced.contains { key == $0 || key.hasPrefix($0 + ".") }
        }
        let names = replaced.contains("depends_on") ? [service] : Array(filtering(services: [service]).services.keys)
        return withoutWaitedChecks(keys, names).warnings(for: names)
    }
}
