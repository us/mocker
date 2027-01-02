import ArgumentParser
import Foundation
import MockerKit

struct ComposeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compose",
        abstract: "Manage multi-container applications",
        subcommands: [
            ComposeUp.self,
            ComposeDown.self,
            ComposePS.self,
            ComposeLogs.self,
            ComposeRestart.self,
            ComposeKill.self,
            ComposeBuildCommand.self,
            ComposePull.self,
            ComposePush.self,
            ComposeExec.self,
            ComposeRun.self,
            ComposeStop.self,
            ComposeStart.self,
            ComposeRm.self,
            ComposeConfig.self,
            ComposeCreate.self,
            ComposeImages.self,
            ComposeTop.self,
            ComposePort.self,
            ComposePause.self,
            ComposeUnpause.self,
            ComposeLs.self,
            ComposeCp.self,
            ComposeEvents.self,
            ComposeAttach.self,
            ComposeCommit.self,
            ComposeExport.self,
            ComposeScale.self,
            ComposeStats.self,
            ComposeVersion.self,
            ComposeVolumes.self,
            ComposeWait.self,
            ComposeWatch.self,
            ComposeBridge.self,
            ComposePublish.self,
        ]
    )
}

// MARK: - Shared Options

struct ComposeOptions: ParsableArguments {
    @Option(name: [.customShort("f"), .long, .customLong("file")], parsing: .singleValue,
            help: "Compose file path (repeatable; later files override earlier)")
    var files: [String] = []

    @Option(name: [.customShort("p"), .customLong("project-name")], help: "Project name")
    var projectName: String?

    @Option(name: .customLong("project-directory"), help: "Specify an alternate working directory")
    var projectDirectory: String?

    @Option(name: .customLong("profile"), parsing: .singleValue,
            help: "Specify a profile to enable (repeatable; \"*\" enables all)")
    var profiles: [String] = []

    /// Declared once here rather than per subcommand: every compose subcommand accepts
    /// `--dry-run`, and each mutating one returns early instead of touching the runtime.
    @Flag(name: .customLong("dry-run"), help: "Execute command in dry run mode")
    var dryRun = false

    /// `targets` are the services named on the command line: they are enabled whatever their profile.
    func loadCompose(targets: [String] = []) throws -> (ComposeFile, projectName: String, projectDir: URL) {
        let cwd = FileManager.default.currentDirectoryPath
        let projectDir = ComposeFile.resolveProjectDirectory(
            explicit: projectDirectory, files: files, cwd: cwd
        )

        let paths: [String]
        if files.isEmpty {
            guard let def = ComposeFile.findDefault(in: projectDir.path) else {
                let searched = ComposeFile.defaultFileNames.joined(separator: ", ")
                throw MockerError.composeFileNotFound("No compose file found. Searched for: \(searched)")
            }
            paths = [def]
        } else {
            paths = files
        }

        // The name must be known before parsing so the file can interpolate
        // `${COMPOSE_PROJECT_NAME}`, but the file's own `name:` is one of its sources.
        // Parse with what is known, and if the file named the project something else,
        // parse again so the value it interpolates is the one actually used.
        func parse(withProjectName name: String) throws -> ComposeFile {
            let variables = ["COMPOSE_PROJECT_NAME": name]
            let loaded = try paths.map { entry -> ComposeFile in
                if entry == "-" {
                    let data = try FileHandle.standardInput.readToEnd() ?? Data()
                    let content = String(decoding: data, as: UTF8.self)
                    return try ComposeFile.load(content: content, projectDir: projectDir, variables: variables)
                }
                return try ComposeFile.load(from: entry, projectDir: projectDir, variables: variables)
            }
            return ComposeFile.merge(loaded)
        }

        // The folder may give no name while the file does: only the second look decides. A file
        // that builds its `name:` from the missing one gives none either.
        let noName = "mocker-no-project-name"
        var project = (try? ComposeFile.resolveProjectName(explicit: projectName, projectDir: projectDir)) ?? noName
        var composeFile = try parse(withProjectName: project)

        let resolved = try ComposeFile.resolveProjectName(
            explicit: projectName,
            composeFileName: composeFile.name.flatMap { $0.contains(noName) ? nil : $0 },
            projectDir: projectDir
        )
        if resolved != project {
            project = resolved
            // stdin is consumed by the first read, so a piped file keeps the first parse.
            if !paths.contains("-") {
                composeFile = try parse(withProjectName: project)
            }
        }

        let active = ComposeFile.activeProfiles(explicit: profiles, projectDir: projectDir)
        var selected = try composeFile.selecting(profiles: active, targets: targets)
        // As in docker compose, the env_file of a service that is not used is not read.
        try selected.resolveEnvFiles(projectDir: projectDir)
        for name in selected.unsetVariables.sorted() {
            FileHandle.standardError.write(Data("WARNING: the variable \(name) is not set, an empty text is used\n".utf8))
        }
        return (selected, project, projectDir)
    }
}

// MARK: - Dry Run

enum ComposeDryRun {
    /// Report what a mutating subcommand would have done and change nothing, matching
    /// `docker compose --dry-run`'s contract that no state is touched.
    static func report(_ action: String, targets: [String]) {
        print("DRY-RUN MODE - no changes will be made")
        for target in targets {
            print("DRY-RUN MODE - \(action): \(target)")
        }
    }
}

// MARK: - Compose Event Formatting

enum ComposeFormatter {
    static func printEvents(_ events: [ComposeEvent], total: Int) {
        print("[+] Running \(events.count)/\(total)")
        for event in events {
            let (name, action) = describe(event)
            print(" \u{2714} \(name.padding(toLength: 40, withPad: " ", startingAt: 0)) \(action)")
        }
    }

    private static func describe(_ event: ComposeEvent) -> (String, String) {
        switch event {
        case .networkCreated(let name): ("Network \(name)", "Created")
        case .volumeCreated(let name): ("Volume \(name)", "Created")
        case .containerCreated(let name): ("Container \(name)", "Created")
        case .containerStarted(let name): ("Container \(name)", "Started")
        case .containerRunning(let name): ("Container \(name)", "Running")
        case .containerStopped(let name): ("Container \(name)", "Stopped")
        case .containerRemoved(let name): ("Container \(name)", "Removed")
        case .networkRemoved(let name): ("Network \(name)", "Removed")
        case .volumeRemoved(let name): ("Volume \(name)", "Removed")
        case .imageRemoved(let name): ("Image \(name)", "Removed")
        case .containerNotRemoved(let reason): ("Container", reason)
        }
    }
}

// MARK: - Subcommands

struct ComposeUp: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "up",
        abstract: "Create and start containers"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .shortAndLong, help: "Run containers in the background")
    var detach = false

    @Flag(name: .customLong("abort-on-container-exit"), help: "Not supported yet: up stops with an error")
    var abortOnContainerExit = false

    @Flag(name: .customLong("abort-on-container-failure"), help: "Not supported yet: up stops with an error")
    var abortOnContainerFailure = false

    @Flag(name: .customLong("always-recreate-deps"), help: "Recreate dependent containers")
    var alwaysRecreateDeps = false

    @Option(name: .customLong("attach"), parsing: .singleValue, help: "Restrict attaching to the specified services")
    var attachServices: [String] = []

    @Flag(name: .customLong("attach-dependencies"), help: "Automatically attach to log output of dependent services")
    var attachDependencies = false

    @Flag(name: .long, help: "Build images before starting containers")
    var build = false

    @Option(name: .customLong("exit-code-from"), help: "Not supported yet: up stops with an error")
    var exitCodeFrom: String?

    @Flag(name: .customLong("force-recreate"), help: "Recreate containers even if configuration hasn't changed")
    var forceRecreate = false

    @Flag(name: .long, help: "Enable interactive shortcuts")
    var menu = false

    @Option(name: .customLong("no-attach"), parsing: .singleValue, help: "Do not attach to the specified services")
    var noAttach: [String] = []

    @Flag(name: .customLong("no-build"), help: "Don't build an image, even if it's policy")
    var noBuild = false

    @Flag(name: .customLong("no-color"), help: "Produce monochrome output")
    var noColor = false

    @Flag(name: .customLong("no-deps"), help: "Don't start linked services")
    var noDeps = false

    @Flag(name: .customLong("no-log-prefix"), help: "Don't print prefix in logs")
    var noLogPrefix = false

    @Flag(name: .customLong("no-recreate"), help: "If containers already exist, don't recreate them")
    var noRecreate = false

    @Flag(name: .customLong("no-start"), help: "Don't start the services after creating them")
    var noStart = false

    @Option(name: .customLong("pull"), help: "Pull image before running (always|missing|never)")
    var pullPolicy: String?

    @Flag(name: .customLong("quiet-build"), help: "Suppress build output")
    var quietBuild = false

    @Flag(name: .customLong("quiet-pull"), help: "Pull without printing progress information")
    var quietPull = false

    @Flag(name: .customLong("remove-orphans"), help: "Remove containers for services not defined in the Compose file")
    var removeOrphans = false

    @Flag(name: [.customShort("V"), .customLong("renew-anon-volumes")], help: "Recreate anonymous volumes")
    var renewAnonVolumes = false

    @Option(name: .long, parsing: .singleValue, help: "Scale SERVICE to NUM instances")
    var scale: [String] = []

    @Option(name: .shortAndLong, help: "Use this timeout in seconds for container shutdown")
    var timeout: Int?

    @Flag(name: .long, help: "Add timestamps to log output")
    var timestamps = false

    @Flag(name: .shortAndLong, help: "Wait for services to be running|healthy")
    var wait = false

    @Option(name: .customLong("wait-timeout"), help: "Maximum duration to wait for the project to be running|healthy")
    var waitTimeout: Int?

    @Flag(name: .long, help: "Watch source code and rebuild/refresh containers when files are updated")
    var watch = false

    @Flag(name: .shortAndLong, help: "Assume yes to all prompts")
    var yes = false

    @Argument(help: "Services to start (starts all if omitted)")
    var services: [String] = []

    mutating func validate() throws {
        if forceRecreate && noRecreate {
            throw ValidationError("--force-recreate and --no-recreate are mutually exclusive")
        }
        // `up` does not watch its containers, so it would answer 0 whatever they did: a test
        // run in CI would be green with failing tests.
        let unsupported = (exitCodeFrom != nil ? ["--exit-code-from"] : [])
            + (abortOnContainerExit ? ["--abort-on-container-exit"] : [])
            + (abortOnContainerFailure ? ["--abort-on-container-failure"] : [])
        guard unsupported.isEmpty else {
            throw ValidationError("""
                not supported yet by mocker compose up: \(unsupported.joined(separator: ", ")). \
                It would report success even if the container failed, so nothing was started.
                """)
        }
    }

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if alwaysRecreateDeps { ignored.append("--always-recreate-deps") }
        if !attachServices.isEmpty { ignored.append("--attach") }
        if attachDependencies { ignored.append("--attach-dependencies") }
        if !noAttach.isEmpty { ignored.append("--no-attach") }
        if noDeps { ignored.append("--no-deps") }
        if pullPolicy != nil && pullPolicy != "missing" { ignored.append("--pull") }
        if removeOrphans { ignored.append("--remove-orphans") }
        if renewAnonVolumes { ignored.append("--renew-anon-volumes") }
        if !scale.isEmpty { ignored.append("--scale") }
        if timeout != nil { ignored.append("--timeout") }
        if wait { ignored.append("--wait") }
        if waitTimeout != nil { ignored.append("--wait-timeout") }
        if watch { ignored.append("--watch") }
        return ignored
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        var (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()

        // Filter to requested services only
        if !services.isEmpty {
            try composeFile.validateServiceNames(services)
            composeFile = composeFile.filtering(services: services)
        }

        // Guard before `ensureDirectories`: a dry run must not write anything at all.
        if options.dryRun {
            ComposeDryRun.report("up", targets: composeFile.serviceOrder().map { "\(project)-\($0)-1" })
            return
        }

        for warning in composeFile.volumeWarnings + composeFile.unreadKeyWarnings {
            FileHandle.standardError.write(Data("WARNING: \(warning)\n".utf8))
        }

        try config.ensureDirectories()

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let events = try await orchestrator.up(
            composeFile: composeFile,
            detach: detach,
            build: build,
            noBuild: noBuild,
            forceRecreate: forceRecreate,
            noRecreate: noRecreate,
            start: !noStart
        )
        // Total is the work actually performed, matching `down`: counting declared
        // resources instead reported `1/2` whenever a volume already existed.
        ComposeFormatter.printEvents(events, total: events.count)
    }
}

struct ComposeDown: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "down",
        abstract: "Stop and remove containers, networks"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .customLong("remove-orphans"), help: "Remove containers for services not defined in the Compose file")
    var removeOrphans = false

    @Flag(name: .shortAndLong, help: "Remove named volumes")
    var volumes = false

    @Option(name: .shortAndLong, help: "Timeout in seconds for stopping containers")
    var timeout: Int = 10

    @Option(name: .long, help: "Remove images used by services (all|local)")
    var rmi: String?

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose()
        let config = MockerConfig()
        let removeImages = try Self.parseRemoveImages(rmi)

        if options.dryRun {
            var targets = composeFile.services.keys.sorted().map { "\(project)-\($0)-1" }
            if volumes {
                targets += ComposeOrchestrator.volumesToRemove(composeFile: composeFile, projectName: project)
            }
            if let removeImages {
                targets += ComposeOrchestrator.imagesToRemove(
                    composeFile: composeFile, projectName: project, mode: removeImages
                )
            }
            ComposeDryRun.report("down", targets: targets)
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let events = try await orchestrator.down(
            composeFile: composeFile, removeVolumes: volumes,
            removeImages: removeImages, timeout: timeout,
            removeOrphans: removeOrphans
        )
        var refused = false
        let done = events.filter { event in
            guard case .containerNotRemoved(let reason) = event else { return true }
            FileHandle.standardError.write(Data("Error: \(reason)\n".utf8))
            refused = true
            return false
        }
        ComposeFormatter.printEvents(done, total: done.count)
        if refused { throw ExitCode.failure }
    }

    /// Validate `--rmi`. An unrecognized value used to be accepted and ignored, which
    /// looks identical to a teardown that removed the images.
    static func parseRemoveImages(_ value: String?) throws -> ComposeImageRemoval? {
        guard let value else { return nil }
        guard let mode = ComposeImageRemoval(rawValue: value) else {
            let valid = ComposeImageRemoval.allCases.map(\.rawValue).joined(separator: "|")
            throw MockerError.operationFailed("invalid --rmi value: \(value) (expected \(valid))")
        }
        return mode
    }
}

struct ComposePS: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ps",
        abstract: "List containers for a compose project"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .shortAndLong, help: "Show all stopped containers")
    var all = false

    @Option(name: .long, parsing: .singleValue, help: "Filter services by a property")
    var filter: [String] = []

    @Option(name: .long, help: "Format output using a custom template")
    var format: String?

    @Flag(name: .customLong("no-trunc"), help: "Don't truncate output")
    var noTrunc = false

    @Flag(name: .long, help: "Include orphaned containers")
    var orphans = false

    @Flag(name: .shortAndLong, help: "Only display IDs")
    var quiet = false

    @Flag(name: .customLong("services"), help: "Display the services")
    var servicesOnly = false

    @Option(name: .long, parsing: .singleValue, help: "Filter services by status")
    var status: [String] = []

    @Argument(help: "Services to show (shows all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose()
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        // As in Docker, `-a` also shows the one-off containers of `compose run`.
        var containers = try await orchestrator.ps(includeOneOffs: all)

        if !services.isEmpty {
            // Not `belongs(to:)`, which leaves the one-offs out.
            containers = containers.filter { services.contains($0.labels["com.mocker.compose.service"] ?? "") }
        }

        if quiet {
            for c in containers { print(c.id) }
            return
        }

        if servicesOnly {
            var seen = Set<String>()
            for c in containers {
                let svc = c.labels["com.mocker.compose.service"] ?? ""
                if !svc.isEmpty && seen.insert(svc).inserted { print(svc) }
            }
            return
        }

        let headers = ["Name", "Image", "Command", "Service", "Created", "Status", "Ports"]
        let rows = containers.map { c in
            [
                c.name,
                c.image,
                c.command.isEmpty ? "" : "\"\(c.command)\"",
                c.labels["com.mocker.compose.service"] ?? "",
                c.createdAgo,
                c.status,
                c.ports.map(\.description).joined(separator: ", "),
            ]
        }
        TableFormatter.print(headers: headers, rows: rows)
    }
}

struct ComposeLogs: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "View output from containers"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Service name (shows all if omitted)")
    var service: String?

    @Flag(name: .long, help: "Follow log output")
    var follow = false

    @Option(name: .long, help: "Show logs for a specific container index")
    var index: Int?

    @Flag(name: .customLong("no-color"), help: "Produce monochrome output")
    var noColor = false

    @Flag(name: .customLong("no-log-prefix"), help: "Don't print prefix in logs")
    var noLogPrefix = false

    @Option(name: .long, help: "Show logs since timestamp")
    var since: String?

    @Option(name: [.customShort("n"), .long], help: "Number of lines to show from the end of the logs")
    var tail: TailCount?

    @Flag(name: .shortAndLong, help: "Show timestamps")
    var timestamps = false

    @Option(name: .long, help: "Show logs before a timestamp")
    var until: String?

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if index != nil { ignored.append("--index") }
        if since != nil { ignored.append("--since") }
        if timestamps { ignored.append("--timestamps") }
        if until != nil { ignored.append("--until") }
        return ignored
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        let (composeFile, project, projectDir) = try options.loadCompose(targets: service.map { [$0] } ?? [])
        let config = MockerConfig()
        if let service { try composeFile.validateServiceNames([service]) }
        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps(actingOn: composeFile)
        let targets: [ContainerInfo]
        if let service {
            targets = containers.filter { ComposeOrchestrator.belongs($0, to: service, projectName: project) }
        } else {
            targets = containers
        }

        let lines = tail?.lines
        guard follow else {
            return try await forEachName(targets.map(\.id)) { id in
                for line in try await engine.logs(id, tail: lines) { print(line) }
            }
        }
        // All at once, as Docker does: one after another, the second waits for the first to stop.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in targets.map(\.id) {
                group.addTask { try await forEachName([id]) { try await engine.followLogs($0, tail: lines) } }
            }
            try await group.waitForAll()
        }
    }
}

struct ComposeKill: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kill",
        abstract: "Force stop service containers"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Service name (kills all if omitted)")
    var service: String?

    @Flag(name: .customLong("remove-orphans"), help: "Remove containers for services not defined in the Compose file")
    var removeOrphans = false

    @Option(name: .shortAndLong, help: "SIGNAL to send to the container")
    var signal: String = "KILL"

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose(targets: service.map { [$0] } ?? [])
        let config = MockerConfig()
        if let service { try composeFile.validateServiceNames([service]) }

        if options.dryRun {
            let names = service.map { [$0] } ?? composeFile.services.keys.sorted()
            ComposeDryRun.report("kill", targets: names.map { "\(project)-\($0)-1" })
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps(actingOn: composeFile)
        let targets = service.map { s in containers.filter { ComposeOrchestrator.belongs($0, to: s, projectName: project) } } ?? containers
        try await forEachName(targets.filter { $0.state == .running }.map(\.name)) { name in
            try await engine.kill(name, signal: signal)
            print(name)
        }
    }
}

struct ComposeRestart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restart",
        abstract: "Restart service containers"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Service name (restarts all if omitted)")
    var service: String?

    @Flag(name: .customLong("no-deps"), help: "Don't restart dependent services")
    var noDeps = false

    @Option(name: .shortAndLong, help: "Specify a shutdown timeout in seconds")
    var timeout: Int?

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose(targets: service.map { [$0] } ?? [])
        let config = MockerConfig()
        if let service { try composeFile.validateServiceNames([service]) }

        if options.dryRun {
            let names = service.map { [$0] } ?? composeFile.serviceOrder()
            ComposeDryRun.report("restart", targets: names.map { "\(project)-\($0)-1" })
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let events = try await orchestrator.restart(composeFile: composeFile, service: service, timeout: timeout)
        ComposeFormatter.printEvents(events, total: events.count)
    }
}

// MARK: - Compose Build

struct ComposeBuildCommand: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Build or rebuild services"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .customLong("no-cache"), help: "Do not use cache when building the image")
    var noCache = false

    @Flag(name: .long, help: "Always attempt to pull a newer version of the image")
    var pull = false

    @Option(name: .customLong("build-arg"), parsing: .singleValue, help: "Set build-time variables")
    var buildArg: [String] = []

    @Flag(name: .shortAndLong, help: "Suppress the build output")
    var quiet = false

    @Option(name: .long, help: "Set builder to use")
    var builder: String?

    @Flag(name: .long, help: "Check build configuration and exit")
    var check = false

    @Option(name: .shortAndLong, help: "Set memory limit for the build container")
    var memory: String?

    @Flag(name: .customLong("print"), help: "Print equivalent bake file")
    var printBakeFile = false

    @Option(name: .long, help: "Set type of provenance attestation")
    var provenance: String?

    @Flag(name: .customLong("push"), help: "Push service images after build")
    var pushAfterBuild = false

    @Option(name: .long, help: "Set type of SBOM attestation")
    var sbom: String?

    @Option(name: .long, help: "Set SSH authentications used during build")
    var ssh: String?

    @Flag(name: .customLong("with-dependencies"), help: "Also build dependencies")
    var withDependencies = false

    @Argument(help: "Services to build (builds all if omitted)")
    var services: [String] = []

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if builder != nil { ignored.append("--builder") }
        if check { ignored.append("--check") }
        if memory != nil { ignored.append("--memory") }
        if printBakeFile { ignored.append("--print") }
        if provenance != nil && provenance != "false" { ignored.append("--provenance") }
        if pull { ignored.append("--pull") }
        if pushAfterBuild { ignored.append("--push") }
        if sbom != nil && sbom != "false" { ignored.append("--sbom") }
        if ssh != nil { ignored.append("--ssh") }
        if withDependencies { ignored.append("--with-dependencies") }
        return ignored
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        let (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        let plan = Self.buildPlan(composeFile: composeFile, project: project, services: services)

        if options.dryRun {
            ComposeDryRun.report("build", targets: plan.map(\.tag))
            return
        }

        let manager = try ImageManager(config: config)
        for (name, service, tag) in plan {
            guard let buildConfig = service.build else { continue }
            if !quiet { print("Building \(name)...") }
            let absContext = ImageManager.resolveContextPath(context: buildConfig.context, cwd: projectDir.path)
            let dockerfilePath = ImageManager.composeDockerfilePath(
                context: absContext,
                dockerfile: buildConfig.dockerfile ?? "Dockerfile",
                cwd: projectDir.path
            )
            _ = try await manager.build(
                tags: [tag], context: absContext,
                dockerfile: dockerfilePath,
                noCache: noCache, buildArgs: buildConfig.argList + buildArg,
                platforms: service.platform.map { [$0] } ?? [],
                target: buildConfig.target
            )
            if !quiet { print("Successfully built \(name)") }
        }
    }

    /// Services with a `build:` section and the tag each one is built under.
    ///
    /// The tag must be `ComposeService.buildTag` — the same value the runtime looks up
    /// when starting the service. Computing it here as a bare `<service>:latest` made
    /// builds self-referential: a Dockerfile saying `FROM caddy:latest` then resolved to
    /// mocker's own previous build instead of the official base image.
    static func buildPlan(
        composeFile: ComposeFile,
        project: String,
        services: [String]
    ) -> [(name: String, service: ComposeService, tag: String)] {
        composeFile.services
            .filter { $0.value.build != nil && (services.isEmpty || services.contains($0.key)) }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value, $0.value.buildTag(projectName: project)) }
    }
}

// MARK: - Compose Pull

struct ComposePull: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pull",
        abstract: "Pull service images"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .shortAndLong, help: "Suppress pull output")
    var quiet = false

    @Flag(name: .customLong("ignore-pull-failures"), help: "Pull what it can and ignores images with pull failures")
    var ignorePullFailures = false

    @Flag(name: .customLong("ignore-buildable"), help: "Ignore images that can be built")
    var ignoreBuildable = false

    @Flag(name: .customLong("include-deps"), help: "Also pull services declared as dependencies")
    var includeDeps = false

    @Option(name: .long, help: "Apply pull policy (missing|always)")
    var policy: String?

    @Argument(help: "Services to pull (pulls all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, _, _) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        let servicesToPull = services.isEmpty
            ? composeFile.services
            : composeFile.services.filter { services.contains($0.key) }

        if options.dryRun {
            ComposeDryRun.report("pull", targets: servicesToPull.values.compactMap(\.image).sorted())
            return
        }

        let manager = try ImageManager(config: config)

        var notPulled: [String] = []
        for (name, service) in servicesToPull.sorted(by: { $0.key < $1.key }) {
            guard let image = service.image, !(ignoreBuildable && service.build != nil) else { continue }
            do {
                if !quiet { print("Pulling \(name) (\(image))...") }
                if policy == "missing" {
                    try await manager.pullIfMissing(image, platform: service.platform)
                } else {
                    _ = try await manager.pull(image, platform: service.platform)
                }
                if !quiet { print("Pulled \(name)") }
            } catch {
                if ignorePullFailures {
                    if !quiet { print("WARNING: pull failed for \(name): \(error.localizedDescription)") }
                } else if service.build != nil {
                    // Its image may exist only where it is built, so the others are still pulled.
                    notPulled.append("\(name): \(error.localizedDescription) (build it with `mocker compose build \(name)`)")
                } else {
                    throw error
                }
            }
        }
        guard notPulled.isEmpty else { throw MockerError.operationFailed(notPulled.joined(separator: "\n")) }
    }
}

// MARK: - Compose Push

struct ComposePush: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "push",
        abstract: "Push service images"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .customLong("ignore-push-failures"), help: "Push what it can and ignores images with push failures")
    var ignorePushFailures = false

    @Flag(name: .customLong("include-deps"), help: "Also push images of services declared as dependencies")
    var includeDeps = false

    @Flag(name: .shortAndLong, help: "Push without printing progress information")
    var quiet = false

    @Argument(help: "Services to push (pushes all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, _, _) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        let servicesToPush = services.isEmpty
            ? composeFile.services
            : composeFile.services.filter { services.contains($0.key) }

        if options.dryRun {
            ComposeDryRun.report("push", targets: servicesToPush.values.compactMap(\.image).sorted())
            return
        }

        let manager = try ImageManager(config: config)

        for (name, service) in servicesToPush {
            guard let image = service.image else { continue }
            do {
                print("Pushing \(name) (\(image))...")
                try await manager.push(image)
                print("Pushed \(name)")
            } catch {
                if ignorePushFailures {
                    print("WARNING: push failed for \(name): \(error.localizedDescription)")
                } else {
                    throw error
                }
            }
        }
    }
}

// MARK: - Compose Exec

struct ComposeExec: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "exec",
        abstract: "Execute a command in a running service container",
        discussion: "Usage: mocker compose exec [OPTIONS] SERVICE COMMAND [ARG...]"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Service name")
    var service: String

    @Argument(parsing: .captureForPassthrough, help: "Command to execute")
    var command: [String]

    @Flag(name: .shortAndLong, help: "Detached mode")
    var detach = false

    @Flag(name: .short, help: "Keep STDIN open")
    var interactive = false

    @Flag(name: .short, help: "Allocate a pseudo-TTY")
    var tty = false

    @Option(name: .shortAndLong, parsing: .singleValue, help: "Set environment variables")
    var env: [String] = []

    @Option(name: .shortAndLong, help: "Username or UID")
    var user: String?

    @Option(name: .shortAndLong, help: "Working directory inside the container")
    var workdir: String?

    @Option(name: .long, help: "Index of the container if service is scaled")
    var index: Int = 1

    @Flag(name: [.customShort("T"), .customLong("no-tty")], help: "Disable pseudo-TTY allocation")
    var noTty = false

    @Flag(name: .long, help: "Give extended privileges to the process")
    var privileged = false

    mutating func validate() throws {
        if command.first == "--" {
            command.removeFirst()
        }
    }

    func run() async throws {
        let (composeFile, project, _) = try options.loadCompose()
        let config = MockerConfig()
        try composeFile.validateServiceNames([service])

        let containerName = "\(project)-\(service)-\(index)"
        if options.dryRun {
            ComposeDryRun.report("exec", targets: [containerName])
            return
        }

        let engine = try ContainerEngine(config: config)
        let status = try await engine.exec(
            containerName, command: command, interactive: interactive, tty: tty, detach: detach,
            env: env, user: user, workdir: workdir
        )
        if status != 0 { throw ExitCode(status) }
    }
}

// MARK: - Compose Run

struct ComposeRun: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a one-off command on a service",
        discussion: "Usage: mocker compose run [OPTIONS] SERVICE [COMMAND] [ARG...]"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Service name")
    var service: String

    @Argument(parsing: .captureForPassthrough, help: "Command to execute")
    var command: [String] = []

    @Flag(name: .shortAndLong, help: "Run container in background")
    var detach = false

    @Flag(name: .long, help: "Remove container after run")
    var rm = false

    @Option(name: .shortAndLong, parsing: .singleValue, help: "Set environment variables")
    var env: [String] = []

    @Option(name: .shortAndLong, help: "Username or UID")
    var user: String?

    @Option(name: .shortAndLong, parsing: .singleValue, help: "Bind mount a volume")
    var volume: [String] = []

    @Option(name: .long, parsing: .singleValue, help: "Publish a container's port")
    var publish: [String] = []

    @Option(name: .shortAndLong, help: "Working directory inside the container")
    var workdir: String?

    @Option(name: .long, help: "Override the entrypoint")
    var entrypoint: String?

    @Flag(name: .customLong("no-deps"), help: "Don't start linked services")
    var noDeps = false

    @Flag(name: .long, help: "Build images before starting containers")
    var build = false

    @Option(name: .customLong("cap-add"), parsing: .singleValue, help: "Add Linux capabilities")
    var capAdd: [String] = []

    @Option(name: .customLong("cap-drop"), parsing: .singleValue, help: "Drop Linux capabilities")
    var capDrop: [String] = []

    @Option(name: .customLong("env-from-file"), parsing: .singleValue, help: "Set environment variables from file")
    var envFromFile: [String] = []

    @Flag(name: .shortAndLong, help: "Keep STDIN open even if not attached")
    var interactive = false

    @Option(name: .shortAndLong, parsing: .singleValue, help: "Add or override a label")
    var label: [String] = []

    @Option(name: .long, help: "Assign a name to the container")
    var name: String?

    @Flag(name: [.customShort("T"), .customLong("no-tty")], help: "Disable pseudo-TTY allocation")
    var noTty = false

    @Option(name: .customLong("pull"), help: "Pull image before running (always|missing|never)")
    var pullPolicy: String?

    @Flag(name: .shortAndLong, help: "Suppress run output")
    var quiet = false

    @Flag(name: .customLong("quiet-build"), help: "Suppress build output")
    var quietBuild = false

    @Flag(name: .customLong("quiet-pull"), help: "Pull without printing progress information")
    var quietPull = false

    @Flag(name: .customLong("remove-orphans"), help: "Remove containers for services not defined in the Compose file")
    var removeOrphans = false

    @Flag(name: .customLong("service-ports"), help: "Run command with all service's ports enabled and mapped to the host")
    var servicePorts = false

    @Flag(name: .shortAndLong, help: "Allocate a pseudo-TTY")
    var tty = false

    @Flag(name: .customLong("use-aliases"), help: "Use the service's network useAliases in the network(s) the container connects to")
    var useAliases = false

    @Flag(name: [.customShort("P"), .customLong("publish-all")], help: "Publish all exposed ports to random host ports")
    var publishAll = false

    mutating func validate() throws {
        if command.first == "--" {
            command.removeFirst()
        }
        if servicePorts && !publish.isEmpty {
            throw ValidationError("--service-ports and --publish are incompatible")
        }
        if let item = label.first(where: { !$0.contains("=") }) {
            throw ValidationError("label must be set as KEY=VALUE: \(item)")
        }
    }

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if !capAdd.isEmpty { ignored.append("--cap-add") }
        if !capDrop.isEmpty { ignored.append("--cap-drop") }
        if !envFromFile.isEmpty { ignored.append("--env-from-file") }
        if let pullPolicy, !["missing", "always"].contains(pullPolicy) { ignored.append("--pull") }
        if removeOrphans { ignored.append("--remove-orphans") }
        if useAliases { ignored.append("--use-aliases") }
        if publishAll { ignored.append("--publish-all") }
        return ignored
    }

    /// The service with what the command line says in place of the file.
    func overriding(_ service: ComposeService, environment shell: [String: String]) -> ComposeService {
        var result = service
        for item in env {
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            // A bare name takes the shell's value.
            if let value = parts.count == 2 ? parts[1] : shell[item] { result.environment[parts[0]] = value }
        }
        for item in label {
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            result.labels[parts[0]] = parts[parts.count - 1]
        }
        if !command.isEmpty { result.command = command }
        if let entrypoint {
            // A new entrypoint drops the file's command, as in Docker.
            result.entrypoint = entrypoint.split(separator: " ").map(String.init)
            result.command = command
        }
        if let workdir { result.workingDir = workdir }
        // Published only on request, unlike `up`.
        if !servicePorts { result.ports = publish }
        return result
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        let (composeFile, project, projectDir) = try options.loadCompose(targets: [service])
        let config = MockerConfig()

        guard let svc = composeFile.services[service] else {
            throw MockerError.operationFailed("no such service: \(service)")
        }

        guard svc.image != nil || svc.build != nil else {
            throw MockerError.operationFailed("service \(service) has neither image nor build")
        }

        if options.dryRun {
            ComposeDryRun.report("run", targets: [svc.buildTag(projectName: project)])
            return
        }

        var replaced: Set<String> = noDeps ? ["depends_on"] : []
        if !command.isEmpty || entrypoint != nil { replaced.insert("command") }
        if entrypoint != nil { replaced.insert("entrypoint") }
        if workdir != nil { replaced.insert("working_dir") }
        if user != nil { replaced.insert("user") }
        for warning in composeFile.filtering(services: [service]).volumeWarnings
            + composeFile.unreadKeyWarnings(run: service, replaced: replaced) {
            FileHandle.standardError.write(Data("WARNING: \(warning)\n".utf8))
        }

        try config.ensureDirectories()
        let engine = try ContainerEngine(config: config)
        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: try ImageManager(config: config),
            networkManager: try NetworkManager(config: config),
            volumeManager: try VolumeManager(config: config),
            buildOutput: .standardError
        )

        // Before the dependencies are started.
        try composeFile.checkEnvFiles([service])
        let oneOff = overriding(svc, environment: ProcessInfo.processInfo.environment)
        try await orchestrator.checkVolumesFree(oneOff, composeFile: composeFile, volumes: volume)

        // Nothing is printed for them: stdout belongs to the command.
        if !noDeps && !svc.dependsOn.isEmpty {
            var dependencies = composeFile.filtering(services: svc.dependsOn)
            dependencies.services[service] = nil
            _ = try await orchestrator.up(composeFile: dependencies, detach: true)
            try await orchestrator.waitForDependencies(of: svc, in: composeFile)
        }

        var containerConfig = try await orchestrator.oneOffConfig(
            oneOff,
            composeFile: composeFile, volumes: volume, build: build, pull: pullPolicy == "always")
        if let name { containerConfig.name = name }
        if let user { containerConfig.user = user }
        containerConfig.detach = detach
        containerConfig.interactive = interactive
        containerConfig.tty = tty && !noTty
        containerConfig.rm = rm

        if detach {
            print(try await engine.run(containerConfig).id)
            await orchestrator.injectServiceHostnames()
            return
        }
        // Foreground: the runtime streams output, honours --rm and returns the exit code.
        // ponytail: /etc/hosts is written into a running container, which is too late for the
        // command here, so it gets no service names.
        let status = try await engine.runAttached(containerConfig)
        if status != 0 { throw ExitCode(status) }
    }
}

// MARK: - Compose Stop

struct ComposeStop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop services"
    )

    @OptionGroup var options: ComposeOptions

    @Option(name: .shortAndLong, help: "Specify a shutdown timeout in seconds")
    var timeout: Int = 10

    @Argument(help: "Services to stop (stops all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        if options.dryRun {
            ComposeDryRun.report("stop", targets: Self.dryRunTargets(composeFile, project, services))
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps(actingOn: composeFile)
        let targets = services.isEmpty
            ? containers
            : containers.filter { c in services.contains { ComposeOrchestrator.belongs(c, to: $0, projectName: project) } }

        for group in ComposeOrchestrator.stopOrder(targets, composeFile: composeFile) {
            let results = await engine.stop(group.map(\.id), timeout: timeout)
            for c in group {
                if case .success = results[c.id] {
                    print("Container \(c.name)  Stopped")
                } else {
                    FileHandle.standardError.write(Data("WARNING: could not stop \(c.name)\n".utf8))
                }
            }
        }
    }

    /// Container names a service-scoped subcommand would act on. Shared by the
    /// `--dry-run` branches of stop/start/rm, which select the same way.
    static func dryRunTargets(_ composeFile: ComposeFile, _ project: String, _ services: [String]) -> [String] {
        let names = services.isEmpty ? composeFile.services.keys.sorted() : services.sorted()
        return names.map { "\(project)-\($0)-1" }
    }
}

// MARK: - Compose Start

struct ComposeStart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "start",
        abstract: "Start services"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .long, help: "Wait for services to be running|healthy")
    var wait = false

    @Option(name: .customLong("wait-timeout"), help: "Maximum duration to wait for the project to be running|healthy")
    var waitTimeout: Int?

    @Argument(help: "Services to start (starts all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        if options.dryRun {
            ComposeDryRun.report("start", targets: ComposeStop.dryRunTargets(composeFile, project, services))
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps(actingOn: composeFile)
        let targets = services.isEmpty
            ? containers
            : containers.filter { c in services.contains { ComposeOrchestrator.belongs(c, to: $0, projectName: project) } }

        // Reversed, the stop order starts a service after those it depends on.
        var failure: (any Error)?
        for c in ComposeOrchestrator.stopOrder(targets, composeFile: composeFile).reversed().joined() {
            do {
                _ = try await engine.start(c.id)
            } catch {
                failure = error
                break
            }
            print("Container \(c.name)  Started")
        }
        // Also after a failure: what did start may have a new address.
        await orchestrator.injectServiceHostnames()
        if let failure { throw failure }
    }
}

// MARK: - Compose Rm

struct ComposeRm: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rm",
        abstract: "Remove stopped service containers"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .long, help: "Don't ask to confirm removal")
    var force = false

    @Flag(name: [.customShort("s"), .customLong("stop")], help: "Stop the containers, if required, before removing")
    var stopBeforeRemove = false

    @Flag(name: [.customShort("v"), .long], help: "Remove any anonymous volumes attached to containers")
    var volumes = false

    @Argument(help: "Services to remove (removes all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        // Upstream removes the anonymous volumes attached to the removed containers.
        // mocker never creates one — an anonymous mount is dropped before it reaches the
        // runtime — so there is nothing to remove. Say so, but still remove the containers
        // the user asked for rather than failing the whole command over the flag.
        if volumes {
            FileHandle.standardError.write(Data(
                ("WARNING: --volumes has no effect — mocker does not create anonymous volumes, "
                 + "so there is nothing to remove\n").utf8))
        }

        if options.dryRun {
            ComposeDryRun.report("rm", targets: ComposeStop.dryRunTargets(composeFile, project, services))
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let targets = ComposeOrchestrator.containers(
            try await orchestrator.ps(), of: services.isEmpty ? Array(composeFile.services.keys) : services,
            projectName: project)
        let removable = ComposeOrchestrator.removable(targets, stopFirst: stopBeforeRemove)
        if removable.isEmpty {
            FileHandle.standardError.write(Data("No stopped containers\n".utf8))
        }
        // One that ended by itself is fine; `remove` refuses one that still runs.
        for group in ComposeOrchestrator.stopOrder(removable.filter(\.state.isActive), composeFile: composeFile) {
            _ = await engine.stop(group.map(\.id))
        }
        var failed = false
        for c in removable {
            do {
                _ = try await engine.remove(c.id)
                print("Container \(c.name)  Removed")
            } catch {
                failed = true
                FileHandle.standardError.write(Data("Container \(c.name)  Error: \(error.localizedDescription)\n".utf8))
            }
        }
        if failed { throw ExitCode.failure }
    }
}

// MARK: - Compose Config

struct ComposeConfig: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Validate and view the Compose file"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .long, help: "Print the service names, one per line")
    var services = false

    @Flag(name: .customLong("volumes"), help: "Print the volume names, one per line")
    var volumesList = false

    @Flag(name: .shortAndLong, help: "Only validate the configuration, don't print anything")
    var quiet = false

    @Flag(name: .long, help: "Print the environment variables")
    var environment = false

    @Option(name: .long, help: "Format the output (yaml|json)")
    var format: String?

    @Option(name: .long, help: "Print the service config hash")
    var hash: String?

    @Flag(name: .customLong("images"), help: "Print the image names, one per line")
    var imagesList = false

    @Flag(name: .customLong("lock-image-digests"), help: "Pin image tags to digests")
    var lockImageDigests = false

    @Flag(name: .long, help: "Print the model names, one per line")
    var models = false

    @Flag(name: .customLong("networks"), help: "Print the network names, one per line")
    var networksList = false

    @Flag(name: .customLong("no-consistency"), help: "Don't check model consistency")
    var noConsistency = false

    @Flag(name: .customLong("no-env-resolution"), help: "Don't resolve environment variables")
    var noEnvResolution = false

    @Flag(name: .customLong("no-interpolate"), help: "Don't interpolate environment variables")
    var noInterpolate = false

    @Flag(name: .customLong("no-normalize"), help: "Don't normalize compose model")
    var noNormalize = false

    @Flag(name: .customLong("no-path-resolution"), help: "Don't resolve file paths")
    var noPathResolution = false

    @Option(name: .shortAndLong, help: "Save to file")
    var output: String?

    @Flag(name: .long, help: "Print the profile names, one per line")
    var profiles = false

    @Flag(name: .customLong("resolve-image-digests"), help: "Pin image tags to digests")
    var resolveImageDigests = false

    @Flag(name: .long, help: "Print the variable names, one per line")
    var variables = false

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if environment { ignored.append("--environment") }
        if format != nil && format != "yaml" { ignored.append("--format") }
        if hash != nil { ignored.append("--hash") }
        if imagesList { ignored.append("--images") }
        if lockImageDigests { ignored.append("--lock-image-digests") }
        if models { ignored.append("--models") }
        if networksList { ignored.append("--networks") }
        if noEnvResolution { ignored.append("--no-env-resolution") }
        if noInterpolate { ignored.append("--no-interpolate") }
        if noNormalize { ignored.append("--no-normalize") }
        if output != nil { ignored.append("--output") }
        if resolveImageDigests { ignored.append("--resolve-image-digests") }
        if variables { ignored.append("--variables") }
        return ignored
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        let (loaded, project, projectDir) = try options.loadCompose()
        var composeFile = loaded

        // What `up` refuses must not pass here: scripts use `config -q` as the check before it.
        if !noConsistency { try composeFile.validateNetworkReferences() }
        try composeFile.checkEnvFiles()
        // Always: a volume that cannot be honoured would be missing in the output.
        try composeFile.validateVolumes()
        for warning in composeFile.volumeWarnings {
            FileHandle.standardError.write(Data("WARNING: \(warning)\n".utf8))
        }
        // The output may be saved in another folder.
        if !noPathResolution { composeFile.anchorRelativePaths(to: projectDir) }
        if quiet { return }

        if profiles {
            let all = Array(composeFile.services.values) + Array(composeFile.disabledServices.values)
            for name in Set(all.flatMap(\.profiles)).sorted() {
                print(name)
            }
            return
        }

        if services {
            for name in composeFile.services.keys.sorted() {
                print(name)
            }
            return
        }

        if volumesList {
            for name in composeFile.volumes.keys.sorted() {
                print(name)
            }
            return
        }

        print(Self.renderConfig(composeFile: composeFile, projectName: project))
    }

    /// Render the resolved Compose file as YAML-like output, mirroring what `up`
    /// will actually apply. Extracted as a pure function (rather than inline
    /// `print` calls) so it's directly unit-testable without capturing stdout.
    ///
    /// Resource limits (`mem_limit`/`cpus` and their `deploy.resources` equivalents)
    /// are wired into the container's `-m`/`-c` flags by `ComposeOrchestrator.
    /// startService` — this must surface them too, or `config` misleadingly implies
    /// they're dropped (see #62).
    /// Quote a whole scalar when leaving it bare would change how YAML reads it — a `#`
    /// starts a comment, a `:` splits a mapping, and surrounding spaces are stripped.
    /// Must be applied to the entire scalar: quoting only the tail of `KEY=value` still
    /// leaves the `#` outside the quotes and the rest of the line commented out.
    static func yamlScalar(_ value: String) -> String {
        let needsQuoting = value.contains("#") || value.contains(":") || hasControl(value)
            || value != value.trimmingCharacters(in: .whitespaces)
            // A number (`3.10` would come back as 3.1), or a sign YAML gives a meaning.
            || value.first.map { !$0.isLetter && $0 != "/" } ?? true
            || ["true", "false", "yes", "no", "on", "off", "null", "y", "n"].contains(value.lowercased())
        return needsQuoting ? quoted(value) : value
    }

    /// For text that may look like a number, a bool or a list when it is bare.
    private static func quoted(_ value: String) -> String {
        let escaped = value.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "\\": return "\\\\"
            case "\"": return "\\\""
            case "\n": return "\\n"
            default: return isControl(scalar) ? String(format: "\\u%04X", scalar.value) : String(scalar)
            }
        }
        return "\"\(escaped.joined())\""
    }

    /// As it is, unless it would reach the terminal as a control sequence or break the line.
    private static func plain(_ value: String) -> String {
        hasControl(value) ? quoted(value) : value
    }

    private static func hasControl(_ value: String) -> Bool {
        value.unicodeScalars.contains(where: isControl)
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        [.control, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
    }

    static func renderConfig(composeFile: ComposeFile, projectName: String) -> String {
        var lines: [String] = []
        // Non-optional on purpose: this printed a literal `default` for years because the
        // resolved name was available at the call site and simply not passed in.
        lines.append("name: \(yamlScalar(projectName))")
        lines.append("services:")
        for (name, svc) in composeFile.services.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(plain(name)):")
            if let image = svc.image { lines.append("    image: \(plain(image))") }
            if let build = svc.build {
                // Rendered as the Compose long form; interpolating the struct printed
                // Swift's own description (`ComposeBuild(context: "...", ...)`).
                lines.append("    build:")
                lines.append("      context: \(plain(build.context))")
                if let dockerfile = build.dockerfile { lines.append("      dockerfile: \(plain(dockerfile))") }
                if let target = build.target { lines.append("      target: \(plain(target))") }
                if !build.args.isEmpty {
                    lines.append("      args:")
                    build.args.sorted { $0.key < $1.key }.forEach {
                        lines.append("        \(plain($0.key)): \(yamlScalar($0.value))")
                    }
                }
            }
            if !svc.ports.isEmpty {
                lines.append("    ports:")
                svc.ports.forEach { lines.append("      - \(plain($0))") }
            }
            if !svc.environment.isEmpty {
                lines.append("    environment:")
                // Interpolating the pair printed Swift's tuple syntax, `(key: "FOO", value: "bar")`.
                svc.environment.sorted { $0.key < $1.key }.forEach {
                    lines.append("      - \(yamlScalar("\($0.key)=\($0.value)"))")
                }
            }
            func list(_ key: String, _ values: [String]) {
                guard !values.isEmpty else { return }
                lines.append("    \(key):")
                values.forEach { lines.append("      - \(quoted($0))") }
            }
            func scalar(_ key: String, _ value: String?) {
                if let value { lines.append("    \(key): \(quoted(value))") }
            }
            list("entrypoint", svc.entrypoint)
            list("command", svc.command)
            list("volumes", svc.volumes)
            list("networks", svc.networks)
            list("profiles", svc.profiles)
            list("depends_on", svc.dependsOn.sorted())
            list("labels", svc.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
            scalar("restart", svc.restart)
            scalar("hostname", svc.hostname)
            scalar("working_dir", svc.workingDir)
            scalar("platform", svc.platform)
            scalar("user", svc.user)
            scalar("memswap_limit", svc.memSwapLimit)
            scalar("shm_size", svc.shmSize)
            list("cap_add", svc.capAdd)
            list("cap_drop", svc.capDrop)
            if let useInit = svc.useInit { lines.append("    init: \(useInit)") }
            if !svc.ulimits.isEmpty { lines.append("    ulimits:") }
            for (name, limit) in svc.ulimits.sorted(by: { $0.key < $1.key }) {
                let parts = limit.split(separator: ":")
                lines.append("      \(quoted(name)): " + (parts.count == 2
                    ? "{soft: \(parts[0]), hard: \(parts[1])}" : limit))
            }
            let hasLimits = svc.memLimit != nil || svc.cpus != nil || svc.pidsLimit != nil
            let hasReservations = svc.memReservation != nil || svc.cpusReservation != nil
            let hasRestartPolicy = svc.restartPolicyDelay != nil || svc.restartPolicyMaxAttempts != nil
                || svc.restartPolicyWindow != nil
            if hasLimits || hasReservations || hasRestartPolicy { lines.append("    deploy:") }
            if hasRestartPolicy {
                // Without a condition: `restart` above carries it.
                lines.append("      restart_policy:")
                if let delay = svc.restartPolicyDelay { lines.append("        delay: \(quoted(delay))") }
                if let attempts = svc.restartPolicyMaxAttempts { lines.append("        max_attempts: \(attempts)") }
                if let window = svc.restartPolicyWindow { lines.append("        window: \(quoted(window))") }
            }
            if hasLimits || hasReservations {
                lines.append("      resources:")
                if hasLimits {
                    lines.append("        limits:")
                    if let cpus = svc.cpus { lines.append("          cpus: \"\(cpus)\"") }
                    if let mem = svc.memLimit { lines.append("          memory: \(plain(mem))") }
                    if let pids = svc.pidsLimit { lines.append("          pids: \(pids)") }
                }
                if hasReservations {
                    lines.append("        reservations:")
                    if let cpus = svc.cpusReservation { lines.append("          cpus: \"\(cpus)\"") }
                    if let mem = svc.memReservation { lines.append("          memory: \(plain(mem))") }
                }
            }
        }
        func declared(_ key: String, _ entries: [(name: String, driver: String?, external: Bool, customName: String?)]) {
            guard !entries.isEmpty else { return }
            lines.append("\(key):")
            for entry in entries.sorted(by: { $0.name < $1.name }) {
                lines.append("  \(plain(entry.name)):")
                if let driver = entry.driver { lines.append("    driver: \(quoted(driver))") }
                if entry.external { lines.append("    external: true") }
                if let name = entry.customName { lines.append("    name: \(quoted(name))") }
            }
        }
        declared("networks", composeFile.networks.values.map {
            ($0.name, $0.driver == "bridge" ? nil : $0.driver, $0.external, $0.customName)
        })
        declared("volumes", composeFile.volumes.values.map {
            ($0.name, $0.driver == "local" ? nil : $0.driver, $0.external, $0.customName)
        })
        // The output is a Compose file again, where a plain `$` is written `$$`.
        return lines.joined(separator: "\n").replacingOccurrences(of: "$", with: "$$")
    }
}

// MARK: - Compose Create

struct ComposeCreate: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create containers for a service"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .long, help: "Build images before starting containers")
    var build = false

    @Flag(name: .customLong("force-recreate"), help: "Recreate containers even if configuration hasn't changed")
    var forceRecreate = false

    @Flag(name: .customLong("no-build"), help: "Don't build an image, even if it's policy")
    var noBuild = false

    @Flag(name: .customLong("no-recreate"), help: "If containers already exist, don't recreate them")
    var noRecreate = false

    @Option(name: .long, help: "Pull image before running (always|missing|never)")
    var pull: String?

    @Flag(name: .customLong("quiet-pull"), help: "Pull without printing progress information")
    var quietPull = false

    @Flag(name: .customLong("remove-orphans"), help: "Remove containers for services not defined in the Compose file")
    var removeOrphans = false

    @Option(name: .long, parsing: .singleValue, help: "Scale SERVICE to NUM instances")
    var scale: [String] = []

    @Flag(name: .shortAndLong, help: "Assume yes to all prompts")
    var yes = false

    @Argument(help: "Services to create (creates all if omitted)")
    var services: [String] = []

    mutating func validate() throws {
        if forceRecreate && noRecreate {
            throw ValidationError("--force-recreate and --no-recreate are mutually exclusive")
        }
    }

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if pull != nil && pull != "missing" { ignored.append("--pull") }
        if removeOrphans { ignored.append("--remove-orphans") }
        if !scale.isEmpty { ignored.append("--scale") }
        return ignored
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        var (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()

        if !services.isEmpty {
            try composeFile.validateServiceNames(services)
            composeFile = composeFile.filtering(services: services)
        }

        // Guard before `ensureDirectories`: a dry run must not write anything at all.
        if options.dryRun {
            ComposeDryRun.report("create", targets: composeFile.serviceOrder().map { "\(project)-\($0)-1" })
            return
        }

        for warning in composeFile.volumeWarnings + composeFile.unreadKeyWarnings {
            FileHandle.standardError.write(Data("WARNING: \(warning)\n".utf8))
        }

        try config.ensureDirectories()

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let events = try await orchestrator.up(
            composeFile: composeFile,
            detach: true,
            build: build,
            noBuild: noBuild,
            forceRecreate: forceRecreate,
            noRecreate: noRecreate,
            start: false
        )
        ComposeFormatter.printEvents(events, total: events.count)
    }
}

// MARK: - Compose Images

struct ComposeImages: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "images",
        abstract: "List images used by created containers"
    )

    @OptionGroup var options: ComposeOptions

    @Option(name: .long, help: "Format the output (table|json)")
    var format: String?

    @Flag(name: .shortAndLong, help: "Only display IDs")
    var quiet = false

    func run() async throws {
        let (_, project, projectDir) = try options.loadCompose()
        let config = MockerConfig()
        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps()
        let headers = ["Container", "Repository", "Tag", "Image Id", "Size"]
        let rows = containers.map { c in
            let parts = c.image.split(separator: ":")
            let repo = String(parts.first ?? "")
            let tag = parts.count > 1 ? String(parts[1]) : "latest"
            return [c.name, repo, tag, c.id, "N/A"]
        }
        TableFormatter.print(headers: headers, rows: rows)
    }
}

// MARK: - Compose Top

struct ComposeTop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "top",
        abstract: "Display the running processes"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Services to show (shows all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose()
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)
        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps()
        let targets = services.isEmpty
            ? containers
            : containers.filter { c in services.contains { ComposeOrchestrator.belongs(c, to: $0, projectName: project) } }

        for c in targets {
            print("\(c.name)")
            let output = try await engine.top(c.id)
            print(output)
            print("")
        }
    }
}

// MARK: - Compose Port

struct ComposePort: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "port",
        abstract: "Print the public port for a port binding"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Service name")
    var service: String

    @Argument(help: "Private port")
    var privatePort: Int

    @Option(name: .long, help: "Protocol (tcp or udp)")
    var proto: String = "tcp"

    @Option(name: .long, help: "Index of the container if service is scaled")
    var index: Int = 1

    @Option(name: .long, help: "Protocol (tcp or udp)")
    var `protocol`: String?

    func run() async throws {
        let (composeFile, project, _) = try options.loadCompose()
        let config = MockerConfig()
        try composeFile.validateServiceNames([service])
        let engine = try ContainerEngine(config: config)

        let containerName = "\(project)-\(service)-\(index)"
        let info = try await engine.inspect(containerName)
        if let port = info.ports.first(where: { $0.containerPort == UInt16(privatePort) }) {
            print(port.hostAddress)
        }
    }
}

// MARK: - Compose Pause / Unpause

struct ComposePause: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pause",
        abstract: "Pause services"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Services to pause (pauses all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        if options.dryRun {
            ComposeDryRun.report("pause", targets: ComposeStop.dryRunTargets(composeFile, project, services))
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps(actingOn: composeFile)
        let targets = services.isEmpty
            ? containers
            : containers.filter { c in services.contains { ComposeOrchestrator.belongs(c, to: $0, projectName: project) } }

        for c in targets {
            try await engine.pause(c.id)
            print("Container \(c.name)  Paused")
        }
    }
}

struct ComposeUnpause: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "unpause",
        abstract: "Unpause services"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Services to unpause (unpauses all if omitted)")
    var services: [String] = []

    func run() async throws {
        let (composeFile, project, projectDir) = try options.loadCompose(targets: services)
        let config = MockerConfig()
        try composeFile.validateServiceNames(services)

        if options.dryRun {
            ComposeDryRun.report("unpause", targets: ComposeStop.dryRunTargets(composeFile, project, services))
            return
        }

        let engine = try ContainerEngine(config: config)
        let imageManager = try ImageManager(config: config)
        let networkManager = try NetworkManager(config: config)
        let volumeManager = try VolumeManager(config: config)

        let orchestrator = ComposeOrchestrator(
            projectName: project,
            projectDir: projectDir,
            engine: engine,
            imageManager: imageManager,
            networkManager: networkManager,
            volumeManager: volumeManager
        )

        let containers = try await orchestrator.ps(actingOn: composeFile)
        let targets = services.isEmpty
            ? containers
            : containers.filter { c in services.contains { ComposeOrchestrator.belongs(c, to: $0, projectName: project) } }

        for c in targets {
            try await engine.unpause(c.id)
            print("Container \(c.name)  Unpaused")
        }
    }
}

// MARK: - Compose Ls

struct ComposeLs: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ls",
        abstract: "List running compose projects"
    )

    @Flag(name: .shortAndLong, help: "Show all stopped compose projects")
    var all = false

    @Option(name: .long, help: "Format output using a custom template")
    var format: String?

    @Flag(name: .shortAndLong, help: "Only display project names")
    var quiet = false

    @Option(name: .long, parsing: .singleValue, help: "Filter output based on conditions provided")
    var filter: [String] = []

    /// `ls` has no ComposeOptions group, so it declares the shared flag itself.
    /// Listing changes nothing, so there is nothing for a dry run to skip.
    @Flag(name: .customLong("dry-run"), help: "Execute command in dry run mode")
    var dryRun = false

    func run() async throws {
        let config = MockerConfig()
        let engine = try ContainerEngine(config: config)
        let containers = try await engine.list(all: all)

        // Group by compose project label
        var projects: [String: (status: String, count: Int)] = [:]
        for c in containers {
            if let project = c.labels["com.mocker.compose.project"] {
                let existing = projects[project] ?? (status: "running", count: 0)
                projects[project] = (status: existing.status, count: existing.count + 1)
            }
        }

        if quiet {
            for name in projects.keys.sorted() { print(name) }
            return
        }

        let headers = ["NAME", "STATUS", "CONFIG FILES"]
        let rows = projects.sorted(by: { $0.key < $1.key }).map { (name, info) in
            [name, "\(info.status)(\(info.count))", ""]
        }
        TableFormatter.print(headers: headers, rows: rows)
    }
}

// MARK: - Compose Cp

struct ComposeCp: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cp",
        abstract: "Copy files/folders between a service container and the local filesystem"
    )

    @OptionGroup var options: ComposeOptions

    @Argument(help: "Source path (service:path or local path)")
    var source: String

    @Argument(help: "Destination path (service:path or local path)")
    var destination: String

    @Option(name: .long, help: "Index of the container if service is scaled")
    var index: Int = 1

    @Flag(name: .shortAndLong, help: "Copy to all containers of the service")
    var all = false

    @Flag(name: .long, help: "Archive mode (copy all uid/gid information)")
    var archive = false

    @Flag(name: [.customShort("L"), .customLong("follow-link")], help: "Always follow symbol link in source path")
    var followLink = false

    func run() async throws {
        let (_, project, _) = try options.loadCompose()
        let config = MockerConfig()

        // `service:path` on either side; the service maps to its `<index>` container.
        let (srcService, srcPath) = Cp.parseCpArg(source)
        let (dstService, dstPath) = Cp.parseCpArg(destination)
        guard srcService != nil || dstService != nil else {
            throw MockerError.operationFailed("copying requires one of source or destination to be a service")
        }
        guard srcService == nil || dstService == nil else {
            throw MockerError.operationFailed("copying between containers is not supported")
        }

        if options.dryRun {
            ComposeDryRun.report("cp", targets: ["\(source) -> \(destination)"])
            return
        }

        let engine = try ContainerEngine(config: config)
        func side(_ service: String?, _ path: String) async throws -> String {
            guard let service else { return path }
            let containerName = "\(project)-\(service)-\(index)"
            return "\(try await engine.inspect(containerName).name):\(path)"
        }
        try await engine.copy(from: try await side(srcService, srcPath), to: try await side(dstService, dstPath))
    }
}

// MARK: - Compose Events

struct ComposeEvents: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "events",
        abstract: "Receive real time events from containers"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .long, help: "Output events as a stream of json objects")
    var json = false

    @Option(name: .long, help: "Show all events created since timestamp")
    var since: String?

    @Option(name: .long, help: "Stream events until this timestamp")
    var until: String?

    @Argument(help: "Service names")
    var services: [String] = []

    func run() async throws {
        throw MockerError.operationFailed("compose events is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Attach

struct ComposeAttach: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attach",
        abstract: "Attach local standard input, output, and error streams to a service's running container"
    )

    @OptionGroup var options: ComposeOptions

    @Option(name: .customLong("detach-keys"), help: "Override the key sequence for detaching from a container")
    var detachKeys: String?

    @Option(name: .long, help: "Index of the container if service has multiple replicas")
    var index: Int?

    @Flag(name: .customLong("no-stdin"), help: "Do not attach STDIN")
    var noStdin = false

    @Flag(name: .customLong("sig-proxy"), help: "Proxy all received signals to the process")
    var sigProxy = false

    @Argument(help: "Service name")
    var service: String

    func run() async throws {
        let (composeFile, project, _) = try options.loadCompose()
        let config = MockerConfig()
        try composeFile.validateServiceNames([service])
        let idx = index ?? 1
        let containerName = "\(project)-\(service)-\(idx)"

        if options.dryRun {
            ComposeDryRun.report("attach", targets: [containerName])
            return
        }

        let engine = try ContainerEngine(config: config)
        let status = try await engine.exec(containerName, command: [])
        if status != 0 { throw ExitCode(status) }
    }
}

// MARK: - Compose Commit

struct ComposeCommit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "commit",
        abstract: "Create a new image from a service container's changes"
    )

    @OptionGroup var options: ComposeOptions

    @Option(name: [.customShort("a"), .long], help: "Author (e.g., \"John Hannibal Smith <hannibal@a-team.com>\")")
    var author: String?

    @Option(name: [.customShort("c"), .long], parsing: .singleValue, help: "Apply Dockerfile instruction to the created image")
    var change: [String] = []

    @Option(name: .long, help: "Index of the container if service has multiple replicas")
    var index: Int?

    @Option(name: [.customShort("m"), .long], help: "Commit message")
    var message: String?

    @Flag(name: .long, help: "Pause container during commit")
    var pause = false

    @Argument(help: "Service name")
    var service: String

    @Argument(help: "Repository[:tag]")
    var repository: String?

    func run() async throws {
        throw MockerError.operationFailed("compose commit is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Export

struct ComposeExport: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export a service container's filesystem as a tar archive"
    )

    @OptionGroup var options: ComposeOptions

    @Option(name: .long, help: "Index of the container if service has multiple replicas")
    var index: Int?

    @Option(name: [.customShort("o"), .long], help: "Write to a file, instead of STDOUT")
    var output: String?

    @Argument(help: "Service name")
    var service: String

    func run() async throws {
        throw MockerError.operationFailed("compose export is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Scale

struct ComposeScale: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scale",
        abstract: "Scale services"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .customLong("no-deps"), help: "Don't start linked services")
    var noDeps = false

    @Argument(help: "Service=num pairs (e.g. web=3)")
    var scales: [String] = []

    func run() async throws {
        throw MockerError.operationFailed("compose scale is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Stats

struct ComposeStats: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stats",
        abstract: "Display a live stream of container(s) resource usage statistics"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .shortAndLong, help: "Show all containers (default shows just running)")
    var all = false

    @Option(name: .long, help: "Format output using a custom template")
    var format: String?

    @Flag(name: .customLong("no-stream"), help: "Disable streaming stats and only pull the first result")
    var noStream = false

    @Flag(name: .customLong("no-trunc"), help: "Do not truncate output")
    var noTrunc = false

    @Argument(help: "Service names")
    var services: [String] = []

    func run() async throws {
        throw MockerError.operationFailed("compose stats is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Version

struct ComposeVersion: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "version",
        abstract: "Show the Docker Compose version information"
    )

    @Option(name: .shortAndLong, help: "Format the output (pretty|json)")
    var format: String?

    @Flag(name: .long, help: "Shows only Compose's version number")
    var short = false

    /// `version` has no ComposeOptions group, so it declares the shared flag itself.
    /// Printing a version changes nothing, so a dry run has nothing to skip.
    @Flag(name: .customLong("dry-run"), help: "Execute command in dry run mode")
    var dryRun = false

    func run() async throws {
        print("Mocker Compose version v\(Version.currentVersion)")
    }
}

// MARK: - Compose Volumes

struct ComposeVolumes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "volumes",
        abstract: "List volumes"
    )

    @OptionGroup var options: ComposeOptions

    @Option(name: .long, help: "Format output using a custom template")
    var format: String?

    @Flag(name: .shortAndLong, help: "Only display volume names")
    var quiet = false

    func run() async throws {
        let (composeFile, _, _) = try options.loadCompose()
        for (name, _) in composeFile.volumes {
            print(name)
        }
    }
}

// MARK: - Compose Wait

struct ComposeWait: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait",
        abstract: "Block until containers of all (or specified) services stop"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .customLong("down-project"), help: "Drops project when the first container stops")
    var downProject = false

    @Argument(help: "Service names")
    var services: [String] = []

    func run() async throws {
        throw MockerError.operationFailed("compose wait is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Watch

struct ComposeWatch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "watch",
        abstract: "Watch build context for service and rebuild/refresh containers when files are updated"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .customLong("no-up"), help: "Do not build & start services before watching")
    var noUp = false

    @Flag(name: .long, help: "Prune dangling images on rebuild")
    var prune = false

    @Flag(name: .shortAndLong, help: "Hide build output")
    var quiet = false

    @Argument(help: "Service names")
    var services: [String] = []

    func run() async throws {
        throw MockerError.operationFailed("compose watch is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Bridge

struct ComposeBridge: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bridge",
        abstract: "Convert compose files into another model"
    )

    @OptionGroup var options: ComposeOptions

    func run() async throws {
        throw MockerError.operationFailed("compose bridge is not yet supported with Apple Containerization")
    }
}

// MARK: - Compose Publish

struct ComposePublish: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "publish",
        abstract: "Publish compose application"
    )

    @OptionGroup var options: ComposeOptions

    @Flag(name: .long, help: "Published compose application (includes env)")
    var app = false

    @Option(name: .customLong("oci-version"), help: "OCI image/artifact specification version")
    var ociVersion: String?

    @Flag(name: .customLong("resolve-image-digests"), help: "Pin image tags to digests")
    var resolveImageDigests = false

    @Flag(name: .customLong("with-env"), help: "Include environment variables in the published application")
    var withEnv = false

    @Flag(name: [.customShort("y"), .long], help: "Assume \"yes\" as answer to all prompts")
    var yes = false

    @Argument(help: "Repository for the published image")
    var repository: String

    func run() async throws {
        throw MockerError.operationFailed("compose publish is not yet supported with Apple Containerization")
    }
}
