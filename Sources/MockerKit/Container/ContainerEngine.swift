import Foundation

/// Manages container lifecycle by delegating to Apple's `container` CLI.
/// Image operations use Containerization.ImageStore directly.
/// Container lifecycle uses `container` CLI subprocess (which has the required
/// com.apple.security.virtualization entitlement via its own signing).
///
/// Note: Direct `LinuxContainer`/`ContainerManager` integration was attempted but requires
/// a vminit image that matches the open-source framework version (0.26.x). Apple's public
/// container CLI uses vminit:0.1.0 which is incompatible with the main branch framework.
/// See PROGRESS.md for details.
public actor ContainerEngine {
    private let config: MockerConfig
    private let store: ContainerStore
    private let portProxy: PortProxy
    private let cli: String

    private static let containerCLI = CLIResolver.resolve()

    public init(config: MockerConfig = MockerConfig()) throws {
        try self.init(config: config, cli: Self.containerCLI)
    }

    /// - Parameter cli: the runtime's command, another one in tests.
    init(config: MockerConfig, cli: String) throws {
        self.config = config
        self.cli = cli
        self.store = try ContainerStore(path: config.containersPath)
        self.portProxy = PortProxy(proxiesDir: config.proxiesPath)
    }

    static func resolveContainerCLI(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        CLIResolver.resolve(fileManager: fileManager, environment: environment)
    }

    // MARK: - Create (without starting)

    public func create(_ containerConfig: ContainerConfig) async throws -> ContainerInfo {
        try await make(containerConfig, start: false)
    }

    // MARK: - Run

    /// Docker accepts an image ID where a name goes; `container run` only knows names and
    /// would try to pull `d9e853e87e55:latest`. Anything that is not a local ID passes through.
    private func resolvedImage(_ image: String) async throws -> String {
        guard ImageManager.looksLikeDigest(image) else { return image }
        return try await ImageManager(config: config).name(forID: image) ?? image
    }

    public func run(_ containerConfig: ContainerConfig) async throws -> ContainerInfo {
        try await make(containerConfig, start: true)
    }

    private func make(_ containerConfig: ContainerConfig, start: Bool) async throws -> ContainerInfo {
        var containerConfig = containerConfig
        containerConfig.image = try await resolvedImage(containerConfig.image)
        let name = try await claimName(containerConfig)

        // `container create` takes the options of `run`, except `-d`.
        var args = Self.buildRunArguments(name: name, config: containerConfig, attached: !start)
        if !start { args[0] = "create" }

        let (output, exitCode) = try await runCLI(args)

        guard exitCode == 0 else {
            let msg = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MockerError.operationFailed(msg.isEmpty ? "container \(args[0]) failed" : msg)
        }

        // output is the container ID/name
        let assignedID = output.trimmingCharacters(in: .whitespacesAndNewlines)

        // Fetch real state from the container CLI
        var info = try await fetchContainerInfo(id: assignedID, name: name, config: containerConfig)
        info.rm = containerConfig.rm ? true : nil
        if !start {
            info.state = .created
            info.status = ContainerState.created.displayString
        }
        try await store.save(info)

        // Ports are now published natively by the container runtime (see
        // buildRunArguments). The legacy user-space PortProxy is no longer started;
        // portProxy.stop() is still invoked on stop/remove to clean up any proxies
        // left behind by an older mocker version.

        return info
    }

    /// The name a new container gets, or an error when our store already has one by that name.
    private func claimName(_ containerConfig: ContainerConfig) async throws -> String {
        try Self.checkMemory(containerConfig.memory)
        // One the runtime has but we do not (made outside mocker): recording it would let
        // `mocker rm` delete someone else's container.
        func runtimeHas(_ name: String) async -> Bool {
            (try? await runCLI(["inspect", name]))?.1 == 0
        }
        guard let name = containerConfig.name else {
            var taken = Set(try await store.listAll().map(\.name))
            for _ in 0..<20 {
                let name = Self.generateName(taken: taken)
                guard await runtimeHas(name) else { return name }
                taken.insert(name)
            }
            throw MockerError.operationFailed("no free container name found, give one with --name")
        }
        if let old = try await store.find(name) {
            guard old.rm == true, let live = await liveIDs(), try await reconcile(old, liveIDs: live) == nil
            else { throw MockerError.containerAlreadyExists(name) }
        }
        if await runtimeHas(name) { throw MockerError.containerAlreadyExists(name) }
        return name
    }

    static func buildRunArguments(name: String, config containerConfig: ContainerConfig, attached: Bool = false) -> [String] {
        var args = ["run"]

        args += ["--name", name]

        for env in containerConfig.environment {
            args += ["-e", "\(env.key)=\(env.value)"]
        }

        for vol in containerConfig.volumes {
            if !vol.source.isEmpty {
                args += ["-v", "\(vol.source):\(vol.destination)\(vol.readOnly ? ":ro" : "")"]
            }
        }

        // Publish ports natively via the container runtime. Apple's `container run`
        // supports `-p [host-ip:]host-port:container-port[/protocol]` and wires
        // host-reachable forwarding through vmnet — this is what actually makes
        // published ports reachable, for both `mocker run -p` and `compose up`.
        for port in containerConfig.ports {
            let hostPrefix = port.hostIp.map { "\($0):" } ?? ""
            args += ["-p", "\(hostPrefix)\(port.hostPort):\(port.containerPort)/\(port.portProtocol.rawValue)"]
        }

        if let workingDir = containerConfig.workingDir, !workingDir.isEmpty {
            args += ["-w", workingDir]
        }

        if let user = containerConfig.user, !user.isEmpty {
            args += ["--user", user]
        }

        if let entrypoint = containerConfig.entrypoint, !entrypoint.isEmpty {
            args += ["--entrypoint", entrypoint]
        }

        for d in containerConfig.dns {
            args += ["--dns", d]
        }

        // Apple CLI supported flags
        if let hostname = containerConfig.hostname, !hostname.isEmpty {
            // Note: Apple CLI uses --name for hostname — we pass a separate --name above
            // hostname is stored in metadata only; Apple CLI doesn't have a --hostname flag
        }

        for label in containerConfig.labels {
            args += ["-l", "\(label.key)=\(label.value)"]
        }

        if let cidfile = containerConfig.cidfile, !cidfile.isEmpty {
            args += ["--cidfile", cidfile]
        }

        if containerConfig.interactive { args.append("-i") }
        if containerConfig.tty { args.append("-t") }

        if let cpus = containerConfig.cpus, let cpuCount = Self.sanitizeCpuCount(cpus) {
            args += ["-c", cpuCount]
        }

        if let memory = containerConfig.memory, let normalized = Self.sanitizeMemory(memory) {
            args += ["-m", normalized]
        }

        for t in containerConfig.tmpfs {
            args += ["--tmpfs", t]
        }

        if containerConfig.readOnly { args.append("--read-only") }
        if containerConfig.useInit { args.append("--init") }
        for capability in containerConfig.capAdd {
            args += ["--cap-add", capability]
        }
        for capability in containerConfig.capDrop {
            args += ["--cap-drop", capability]
        }
        for limit in containerConfig.ulimits {
            args += ["--ulimit", limit]
        }
        if let size = containerConfig.shmSize {
            // An unreadable size goes through as it is, so that the runtime refuses it.
            args += ["--shm-size", Self.sanitizeMemory(size) ?? size]
        }

        if containerConfig.rm { args.append("--rm") }

        for dnsSearch in containerConfig.dnsSearch {
            args += ["--dns-search", dnsSearch]
        }

        for dnsOpt in containerConfig.dnsOption {
            args += ["--dns-option", dnsOpt]
        }

        if let platform = containerConfig.platform, !platform.isEmpty {
            let parts = platform.split(separator: "/")
            if parts.count >= 1 { args += ["--os", String(parts[0])] }
            if parts.count >= 2 { args += ["--arch", String(parts[1])] }
        }

        if containerConfig.virtualization {
            args.append("--virtualization")
        }

        // One flag per network, in order: the runtime makes the first one eth0 and the
        // default route.
        for network in containerConfig.networks where !network.isEmpty {
            args += ["--network", network]
        }

        if let kernel = containerConfig.kernel, !kernel.isEmpty {
            args += ["--kernel", kernel]
        }

        // Detach by default unless interactive; an attached run keeps the runtime in the
        // foreground, which is what streams output and returns the container's exit status.
        if !containerConfig.interactive && !attached {
            args += ["-d"]
        }

        args.append(containerConfig.image)
        args += containerConfig.command
        return args
    }

    /// Convert a Docker Compose `cpus` value (fractional or integer string) to an
    /// integer CPU count suitable for Apple's `container` CLI `-c` flag.
    /// Returns `nil` when the value rounds to < 1 (container CLI requires ≥ 1).
    static func sanitizeCpuCount(_ cpus: String) -> String? {
        guard let value = Double(cpus) else { return nil }
        let count = Int(ceil(value))
        return count >= 1 ? String(count) : nil
    }

    /// A memory size as Docker takes it (`512m`, `512MB`, `1GiB`, `512b`, plain bytes) in the
    /// form Apple's `-m/--memory` documents: a number with an optional `K`/`M`/`G`/`T`/`P`.
    /// `nil` for anything Docker refuses too, and for an empty value.
    static func sanitizeMemory(_ value: String) -> String? {
        let pattern = #/(\d+(?:\.\d+)?|\.\d+) ?(?:([kKmMgGtTpP])(?:[iI]?[bB])?|[bB])?/#
        guard let match = value.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern) else { return nil }
        return String(match.1) + (match.2?.uppercased() ?? "")
    }

    /// An empty value is no limit; one that cannot be read must not become the default in silence.
    static func checkMemory(_ value: String?) throws {
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty, sanitizeMemory(value) == nil
        else { return }
        throw MockerError.operationFailed("invalid memory size: \(value)")
    }

    // MARK: - List

    public func list(all: Bool = false) async throws -> [ContainerInfo] {
        var containers = try await store.listAll()
        if let liveIDs = await liveIDs() {
            var known: [ContainerInfo] = []
            for container in containers {
                if let current = try await reconcile(container, liveIDs: liveIDs) { known.append(current) }
            }
            containers = known
        }

        if all {
            return containers
        }
        return containers.filter { $0.state.isActive }
    }

    /// Image references every existing container holds, running or stopped, including
    /// containers made outside mocker (`container run`): the runtime deletes an image a
    /// stopped container still needs, so a prune has to know about them all.
    public func imagesInUse() async throws -> [String] {
        let (output, status) = try await runCLI(["ls", "--all", "--format", "json"])
        // `[]` when there are none; empty output is read the same way.
        let json = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0,
              let entries = json.isEmpty ? [] : try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            throw MockerError.operationFailed("failed to list the runtime's containers")
        }
        return try await list(all: true).map(\.image) + Self.imageReferences(in: entries)
    }

    /// Reference and digest of each entry of `container ls --format json`. Pure, for tests.
    static func imageReferences(in entries: [[String: Any]]) -> [String] {
        entries.flatMap { entry -> [String] in
            let image = (entry["configuration"] as? [String: Any])?["image"] as? [String: Any]
            let digest = (image?["descriptor"] as? [String: Any])?["digest"] as? String
            return [image?["reference"] as? String, digest].compactMap { $0 }
        }
    }

    // MARK: - Stop

    /// - Parameter timeout: seconds to wait for the container to exit before it is
    ///   killed. `compose stop`/`down` pass their `--timeout` here; it used to be parsed
    ///   and dropped, leaving every teardown on the runtime's own default.
    public func stop(_ identifier: String, timeout: Int? = nil, signal: String? = nil) async throws -> ContainerInfo {
        guard let result = await stop([identifier], timeout: timeout, signal: signal)[identifier] else {
            throw MockerError.containerNotFound(identifier)
        }
        return try result.get()
    }

    /// Stop several containers at once, as Docker does. One that ignores the stop signal holds the
    /// command for the whole timeout, so one after another the waits add up. The runtime's own `stop`
    /// takes all the names and waits for them together.
    /// - Returns: the outcome of each identifier; one that fails does not keep the others from stopping.
    public func stop(
        _ identifiers: [String], timeout: Int? = nil, signal: String? = nil
    ) async -> [String: Result<ContainerInfo, any Error>] {
        var results: [String: Result<ContainerInfo, any Error>] = [:]
        var running: [(identifier: String, container: ContainerInfo)] = []
        let liveIDs = await liveIDs()
        for identifier in identifiers {
            do {
                let container = try await resolve(identifier, liveIDs: liveIDs)
                guard container.state == .running else { throw MockerError.containerNotRunning(identifier) }
                running.append((identifier, container))
            } catch {
                results[identifier] = .failure(error)
            }
        }
        guard !running.isEmpty else { return results }

        var names: [String] = []
        for (_, container) in running where !names.contains(container.name) { names.append(container.name) }
        var arguments = ["stop"]
        if let timeout { arguments += ["-t", String(timeout)] }
        if let signal { arguments += ["-s", signal] }
        arguments += names
        let (output, status) = (try? await runCLI(arguments)) ?? ("", 1)
        let stoppedAll = status == 0
        // One failure fails the whole command: the running set tells which ones did stop.
        let stillLive = stoppedAll ? [] : await self.liveIDs()

        for (identifier, container) in running {
            guard let stillLive, !stillLive.contains(container.name), !stillLive.contains(container.id) else {
                results[identifier] = .failure(
                    Self.runtimeError(output, fallback: "failed to stop container \(container.name)"))
                continue
            }
            await portProxy.stop(containerID: container.id)
            var updated = container
            updated.state = .exited
            updated.status = ContainerState.exited.displayString
            do {
                try await store.save(updated)
                results[identifier] = .success(updated)
            } catch {
                results[identifier] = .failure(error)
            }
        }
        return results
    }

    // MARK: - Kill

    /// Send `signal` with the runtime's own `kill`. The container may well survive it, so it
    /// is only recorded as stopped once the runtime no longer lists it as running.
    public func kill(_ identifier: String, signal: String = "KILL") async throws {
        let container = try await resolve(identifier)
        guard container.state == .running else { throw MockerError.containerNotRunning(identifier) }
        let (output, status) = try await runCLI(["kill", "-s", signal, container.name])
        guard status == 0 else {
            throw Self.runtimeError(output, fallback: "failed to kill container \(container.name)")
        }
        guard let live = await liveIDs(), !live.contains(container.name), !live.contains(container.id) else { return }
        await portProxy.stop(containerID: container.id)
        _ = try await reconcile(container, liveIDs: live)
    }

    // MARK: - Remove

    public func remove(_ identifier: String, force: Bool = false) async throws -> ContainerInfo {
        let container = try await resolve(identifier)

        let isLiveRunning = container.state == .running

        if isLiveRunning && !force {
            throw MockerError.operationFailed(
                "You cannot remove a running container \(container.id). Stop the container before attempting removal or use -f"
            )
        }

        if isLiveRunning {
            _ = try? await runCLI(["stop", container.name])
        }

        await portProxy.stop(containerID: container.id)

        let (output, status) = try await runCLI(["delete", container.name])
        // A refused delete keeps our record, or the container would stay behind unseen. One the
        // runtime no longer has is removed all the same.
        if status != 0, await exists(container.name) != false {
            throw Self.runtimeError(output, fallback: "failed to remove container \(container.name)")
        }
        try await store.delete(container.id)
        return container
    }

    // MARK: - Logs

    public func logs(_ identifier: String, tail: Int? = nil) async throws -> [String] {
        let container = try await resolve(identifier)
        let (output, status) = try await runCLI(["logs", container.name])
        guard status == 0 else {
            throw Self.runtimeError(output, fallback: "failed to read the logs of \(container.name)")
        }
        let lines = Self.logLines(output)
        return tail.map { Array(lines.suffix($0)) } ?? lines
    }

    /// The lines of a log, blank ones included; only the end of the last line is no line of its own.
    static func logLines(_ output: String) -> [String] {
        var lines = output.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Print the log, then new lines as they appear, until the container has exited.
    /// The runtime's `logs -f` is no help: it returns at once, without error, while the
    /// container has written nothing yet, and never returns once the container is gone.
    /// So the log is re-read, and only the runtime's running set says when to stop.
    /// ponytail: polls every 0.5s and re-reads the whole log; add a streaming reader if that costs.
    public func followLogs(_ identifier: String, tail: Int? = nil) async throws {
        let container = try await resolve(identifier)
        // Start from the tail, then print only what is new.
        var printed = try await max(0, logs(container.name).count - (tail ?? Int.max))
        while true {
            // Read the state before the log, so what was written just before an exit is not missed.
            let running = await isRunning(container)
            let lines: [String]
            do {
                lines = try await logs(container.name)
            } catch {
                // A `--rm` container is gone from the runtime once it has exited, log and all.
                if await exists(container.name) == false { return }
                throw error
            }
            for line in lines.dropFirst(printed) { print(line) }
            fflush(stdout)
            printed = lines.count
            if !running { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// A failed listing counts as running: it must not end a follow early.
    private func isRunning(_ container: ContainerInfo) async -> Bool {
        guard let live = await liveIDs() else { return true }
        return live.contains(container.name) || live.contains(container.id)
    }

    /// Run a container in the foreground: the runtime's own `run` owns stdio (so `-i`/`-t`
    /// work), blocks until the container exits and hands back its exit status.
    /// A `-d` run followed by polling the log cannot do that, since the runtime does not
    /// expose the exit code of a detached container.
    public func runAttached(_ containerConfig: ContainerConfig) async throws -> Int32 {
        var containerConfig = containerConfig
        containerConfig.image = try await resolvedImage(containerConfig.image)
        let name = try await claimName(containerConfig)

        // Recorded up front so ps/stop/kill see the container while the run is blocking.
        let record = ContainerInfo(
            id: name, name: name, image: containerConfig.image, state: .running,
            status: "Up", created: Date(), ports: containerConfig.ports,
            labels: containerConfig.labels, command: containerConfig.command.joined(separator: " "),
            networkAddress: ""
        )
        try await store.save(record)

        // Ctrl-C reaches the whole foreground group, child included, but this process must
        // outlive the child to clean up after it. So SIGINT/SIGTERM are caught here and passed
        // to the container itself, which is what Docker's --sig-proxy does: the runtime's own
        // `run` does not forward them when there is no tty. The child gets the default action
        // back (see `spawnForeground`), so with a tty it still sees the keystroke directly.
        let forwarded = [(SIGINT, "INT"), (SIGTERM, "TERM")].map { (sig, label) -> DispatchSourceSignal in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { [cli = Self.containerCLI] in
                let kill = Process()
                kill.executableURL = URL(fileURLWithPath: cli)
                kill.arguments = ["kill", "-s", label, name]
                // It echoes the name; that must not land in the attached output.
                kill.standardOutput = FileHandle.nullDevice
                kill.standardError = FileHandle.nullDevice
                try? kill.run()
            }
            source.resume()
            return source
        }
        defer {
            forwarded.forEach { $0.cancel() }
            signal(SIGINT, SIG_DFL)
            signal(SIGTERM, SIG_DFL)
        }

        let status: Int32
        do {
            status = try await Self.spawnForeground(
                Self.buildRunArguments(name: name, config: containerConfig, attached: true))
        } catch {
            try await store.delete(record.id)
            throw error
        }

        // A run that failed before the runtime created the container (unknown image, bad
        // flag) leaves nothing to track; keeping the record would also block reusing the name.
        let created = (try? await runCLI(["inspect", name]))?.1 == 0
        if containerConfig.rm || !created {
            try await store.delete(record.id)
        } else {
            var done = record
            done.state = .exited
            done.status = ContainerState.exited.displayString
            try await store.save(done)
        }
        return status
    }

    // MARK: - Exec

    /// Argument vector for `container exec`. Pure, so the flag forwarding is unit-testable.
    static func makeExecArguments(
        name: String, command: [String], interactive: Bool = false, tty: Bool = false,
        detach: Bool = false, env: [String] = [], envFiles: [String] = [],
        user: String? = nil, workdir: String? = nil
    ) -> [String] {
        var args = ["exec"]
        if interactive { args.append("-i") }
        if tty { args.append("-t") }
        if detach { args.append("-d") }
        for e in env { args += ["-e", e] }
        for f in envFiles { args += ["--env-file", f] }
        if let user { args += ["-u", user] }
        if let workdir { args += ["-w", workdir] }
        args.append(name)
        args += command
        return args
    }

    /// Run `command` in a running container on the caller's stdio and return its exit status.
    ///
    /// The process inherits the terminal instead of going through `runCLI`, which held
    /// stdout until exit, dropped stderr whenever stdout was non-empty, and made
    /// `exec -it sh` unusable. The status is returned rather than flattened into an
    /// error so the CLI can exit with the command's own code, as `docker exec` does.
    @discardableResult
    public func exec(
        _ identifier: String, command: [String], interactive: Bool = false, tty: Bool = false,
        detach: Bool = false, env: [String] = [], envFiles: [String] = [],
        user: String? = nil, workdir: String? = nil
    ) async throws -> Int32 {
        let container = try await resolve(identifier)
        guard container.state == .running else {
            throw MockerError.containerNotRunning(identifier)
        }

        // Ctrl-C reaches the child directly (same foreground group); this process only waits.
        // SIGTERM is left alone: sent to mocker alone (`timeout`, a CI cancel) it must still stop it.
        signal(SIGINT, SIG_IGN)
        defer { signal(SIGINT, SIG_DFL) }
        return try await Self.spawnForeground(Self.makeExecArguments(
            name: container.name, command: command, interactive: interactive, tty: tty,
            detach: detach, env: env, envFiles: envFiles, user: user, workdir: workdir
        ))
    }

    /// Run the container CLI with `arguments` on this process's stdio and return its exit
    /// status as the shell reports it (128 + signal when it was killed).
    ///
    /// posix_spawn, not Process: Process puts the child in its own process group, which
    /// makes it a background job for the terminal and its reads from a tty (-it) are ignored.
    /// The child gets SIGINT/SIGTERM's default action back, since a signal the caller
    /// ignores would otherwise stay ignored across the exec.
    private static func spawnForeground(_ arguments: [String]) async throws -> Int32 {
        let cArgs: [UnsafeMutablePointer<CChar>?] = ([containerCLI] + arguments).map { strdup($0) } + [nil]
        defer { cArgs.forEach { free($0) } }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGINT)
        sigaddset(&defaults, SIGTERM)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF))

        var pid: pid_t = 0
        guard posix_spawn(&pid, containerCLI, nil, &attr, cArgs, environ) == 0 else {
            throw MockerError.operationFailed("failed to launch \(containerCLI)")
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var raw: Int32 = 0
                while waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
                // WIFEXITED / WEXITSTATUS / signal, as the shell reports them
                continuation.resume(returning: (raw & 0x7f) == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f))
            }
        }
    }

    // MARK: - Inspect

    public func inspect(_ identifier: String) async throws -> ContainerInfo {
        try await resolve(identifier)
    }

    // MARK: - Stats

    public func stats(containerIDs: [String]) async throws -> [(ContainerInfo, ContainerStats)] {
        let containers: [ContainerInfo]
        if containerIDs.isEmpty {
            containers = try await list(all: false)
        } else {
            var resolved: [ContainerInfo] = []
            for id in containerIDs { try await resolved.append(resolve(id)) }
            containers = resolved
        }
        var results: [(ContainerInfo, ContainerStats)] = []
        for c in containers {
            let s = await fetchContainerStats(c)
            results.append((c, s))
        }
        return results
    }

    private func fetchContainerStats(_ container: ContainerInfo) async -> ContainerStats {
        // Single ps call with full command line
        guard let (psOut, _) = try? await runProcess("/bin/ps", ["ax", "-o", "pid,pcpu,rss,command"]) else {
            return ContainerStats()
        }

        struct VMProc { var pid: Int32; var cpu: Double; var rss: UInt64 }
        var thisRuntimePID: Int32? = nil
        var allRuntimePIDs: [Int32] = []
        var allVMProcs: [VMProc] = []

        for line in psOut.components(separatedBy: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 4, let pid = Int32(parts[0]) else { continue }
            let cpu = Double(parts[1]) ?? 0
            let rss = (UInt64(parts[2]) ?? 0) * 1024
            let cmd = parts[3...].joined(separator: " ")

            if cmd.contains("container-runtime-linux") {
                allRuntimePIDs.append(pid)
                if cmd.contains("--uuid \(container.name)") { thisRuntimePID = pid }
            } else if cmd.contains("Virtualization.VirtualMachine") {
                allVMProcs.append(VMProc(pid: pid, cpu: cpu, rss: rss))
            }
        }

        guard let runtimePID = thisRuntimePID else { return ContainerStats() }

        // Match runtimes → VMs by sorted PID position.
        // VMs are XPC services (PPID=1) so we can't use parent PID.
        // Instead: sort both by PID, filter VMs with PID > min(runtime PID),
        // then pair by index (1st runtime ↔ 1st VM, etc.)
        let sortedRuntimes = allRuntimePIDs.sorted()
        let minRuntime = sortedRuntimes.min() ?? 0
        let sortedVMs = allVMProcs.filter { $0.pid > minRuntime }.sorted { $0.pid < $1.pid }

        guard let runtimeIndex = sortedRuntimes.firstIndex(of: runtimePID),
              runtimeIndex < sortedVMs.count else { return ContainerStats() }

        let vm = sortedVMs[runtimeIndex]

        // Memory limit from container inspect
        var memLimit: UInt64 = 1_073_741_824 // 1 GB default
        if let (inspectOut, _) = try? await runCLI(["inspect", container.name]),
           let data = inspectOut.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
           let first = arr.first,
           let cfg = first["configuration"] as? [String: Any],
           let resources = cfg["resources"] as? [String: Any],
           let mem = resources["memoryInBytes"] as? Int {
            memLimit = UInt64(mem)
        }

        return ContainerStats(cpuPercent: vm.cpu, memUsage: vm.rss, memLimit: memLimit)
    }

    @discardableResult
    private func runProcess(_ path: String, _ arguments: [String]) async throws -> (String, Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        // Read on a background thread to drain the pipe continuously,
        // preventing pipe-buffer deadlock with large output.
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let out = String(data: data, encoding: .utf8) ?? ""
                continuation.resume(returning: (out, process.terminationStatus))
            }
        }
    }

    // MARK: - Rename

    public func rename(_ identifier: String, to newName: String) async throws {
        // Apple Containerization does not support container rename
        throw MockerError.operationFailed(
            "container rename is not supported by Apple Containerization runtime"
        )
    }

    // MARK: - Copy

    /// Copy between the host and a container through `container cp`, which handles
    /// directories, binary content and `dir/` destinations natively. The container side
    /// of `source`/`destination` is `<runtime name>:<path>`; the other side is a host path.
    public func copy(from source: String, to destination: String) async throws {
        let (output, exitCode) = try await runCLI(["cp", source, destination])
        guard exitCode == 0 else {
            // The CLI's own "Error: " lead-in would otherwise be printed twice.
            throw Self.runtimeError(output, fallback: "container cp failed with exit code \(exitCode)")
        }
    }

    // MARK: - Top

    public func top(_ identifier: String, psArgs: [String] = ["-ef"]) async throws -> String {
        let container = try await resolve(identifier)
        guard container.state == .running else {
            throw MockerError.containerNotRunning(identifier)
        }
        var args = ["exec", container.name, "ps"]
        args += psArgs
        let (output, _) = try await runCLI(args)
        return output
    }

    // MARK: - Diff

    public func diff(_ identifier: String) async throws -> [String] {
        let container = try await resolve(identifier)
        // Use exec to find modified files - simplified implementation
        let (output, _) = try await runCLI(["exec", container.name, "find", "/", "-newer", "/proc", "-not", "-path", "/proc/*", "-not", "-path", "/sys/*"])
        return output.components(separatedBy: "\n")
            .filter { !$0.isEmpty }
            .map { "C \($0)" }
    }

    // MARK: - Pause / Unpause

    public func pause(_ identifier: String) async throws {
        _ = try await resolve(identifier)
        // Apple Containerization does not support pause/unpause
        throw MockerError.operationFailed(
            "container pause is not supported by Apple Containerization runtime"
        )
    }

    public func unpause(_ identifier: String) async throws {
        _ = try await resolve(identifier)
        // Apple Containerization does not support pause/unpause
        throw MockerError.operationFailed(
            "container unpause is not supported by Apple Containerization runtime"
        )
    }

    // MARK: - Start (stopped container)

    public func start(_ identifier: String) async throws -> ContainerInfo {
        let container = try await resolve(identifier)

        // No shortcut on an already running container: the runtime's start is idempotent,
        // and asking it is what surfaces an unreachable runtime instead of a silent success.
        let (output, exitCode) = try await runCLI(["start", container.name])
        guard exitCode == 0 else {
            let reason = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MockerError.operationFailed(
                "failed to start container \(container.name)" + (reason.isEmpty ? "" : ": \(reason)"))
        }

        var updated = container
        updated.state = .running
        updated.status = "Up"
        // A started container can come back on new addresses; the ones recorded at `run`
        // would send compose peers to an IP nobody holds.
        let fresh = try await fetchContainerInfo(
            id: container.id, name: container.name, config: ContainerConfig(image: container.image)
        )
        // Only a decoded inspect with addresses replaces them; an empty one keeps the old.
        if !(fresh.networkAddresses ?? [:]).isEmpty {
            updated.networkAddress = fresh.networkAddress
            updated.networkAddresses = fresh.networkAddresses
        }
        try await store.save(updated)
        return updated
    }

    // MARK: - Private Helpers

    private static func runtimeError(_ output: String, fallback: String) -> MockerError {
        // The CLI's own "Error: " lead-in would otherwise be printed twice.
        var message = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.hasPrefix("Error: ") { message.removeFirst("Error: ".count) }
        return .operationFailed(message.isEmpty ? fallback : message)
    }

    /// Whether the runtime has this container, running or not; `nil` when it could not be asked.
    private func exists(_ name: String) async -> Bool? {
        guard let (output, status) = try? await runCLI(["ls", "--all", "--format", "json"]), status == 0,
              let entries = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [[String: Any]]
        else { return nil }
        return entries.contains { $0["id"] as? String == name }
    }

    /// The stored state only records what mocker last did, so it goes stale when the
    /// runtime restarts or a container exits on its own. Every command resolves through
    /// here, so each one acts on the runtime's view instead of that record.
    private func resolve(_ identifier: String) async throws -> ContainerInfo {
        try await resolve(identifier, liveIDs: liveIDs())
    }

    private func resolve(_ identifier: String, liveIDs: Set<String>?) async throws -> ContainerInfo {
        guard let container = try await store.find(identifier) else { throw MockerError.containerNotFound(identifier) }
        guard let liveIDs else { return container }
        guard let current = try await reconcile(container, liveIDs: liveIDs) else {
            throw MockerError.containerNotFound(identifier)
        }
        return current
    }

    /// Names and IDs of running containers, or `nil` when the runtime could not be
    /// asked: a failed listing must not read as "nothing is running".
    private func liveIDs() async -> Set<String>? {
        guard let (output, status) = try? await runCLI(["ls"]), status == 0 else { return nil }
        return Self.parseLSOutput(output)
    }

    /// Apply the runtime's running set to a stored container and persist any change.
    /// - Returns: `nil` for a `--rm` container that has exited: the runtime has deleted it, so its record goes too.
    private func reconcile(_ container: ContainerInfo, liveIDs: Set<String>) async throws -> ContainerInfo? {
        let updated = Self.reconciled(container, liveIDs: liveIDs)
        if updated.rm == true, !updated.state.isActive {
            try await store.delete(container.id)
            return nil
        }
        if updated.state != container.state { try await store.save(updated) }
        return updated
    }

    static func reconciled(_ container: ContainerInfo, liveIDs: Set<String>) -> ContainerInfo {
        var updated = container
        if liveIDs.contains(container.name) || liveIDs.contains(container.id) {
            updated.state = .running
            updated.status = "Up"
        } else if container.state == .running {
            updated.state = .exited
            updated.status = ContainerState.exited.displayString
        }
        return updated
    }

    private func fetchContainerInfo(id: String, name: String, config: ContainerConfig) async throws -> ContainerInfo {
        let (output, _) = try await runCLI(["inspect", name])

        // Parse JSON from container inspect
        if let data = output.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
           let first = arr.first,
           let info = ContainerEngine.decodeInspect(first, id: id, name: name, config: config) {
            return info
        }

        // Fallback if inspect fails
        return ContainerInfo(
            id: id,
            name: name,
            image: config.image,
            state: .running,
            status: "Up Less than a second",
            created: Date(),
            ports: config.ports,
            labels: config.labels,
            command: config.command.joined(separator: " "),
            networkAddress: ""
        )
    }

    static func parseLSOutput(_ output: String) -> Set<String> {
        var ids = Set<String>()
        let lines = output.components(separatedBy: "\n").dropFirst() // skip header
        for line in lines {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            if let id = cols.first.map(String.init) {
                ids.insert(id)
            }
        }
        return ids
    }

    @discardableResult
    private func runCLI(_ arguments: [String]) async throws -> (String, Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = arguments

        let pipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = pipe
        process.standardError = errPipe

        try process.run()

        // Drain stdout/stderr concurrently while the process runs. Reading only inside
        // terminationHandler deadlocks when output exceeds the ~64KB pipe buffer: the child
        // blocks on write before it can exit, so the handler never fires (e.g. a large
        // `container ls`/`inspect` from the API server). readDataToEndOfFile returns at EOF,
        // which the OS delivers when the process exits and closes the pipe.
        let outHandle = pipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        let outTask = Task.detached { outHandle.readDataToEndOfFile() }
        let errTask = Task.detached { errHandle.readDataToEndOfFile() }

        let status: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { p in continuation.resume(returning: p.terminationStatus) }
        }
        let out = String(data: await outTask.value, encoding: .utf8) ?? ""
        let err = String(data: await errTask.value, encoding: .utf8) ?? ""
        // stderr stands in only for a failure: after a success it holds warnings, not output.
        return (out.isEmpty && status != 0 ? err : out, status)
    }

    /// A name nobody has yet: of the 100 pairs one is soon taken, and the run would fail.
    static func generateName(taken: Set<String>) -> String {
        let adjectives = ["brave", "calm", "eager", "fancy", "happy", "jolly", "kind", "lively", "nice", "proud"]
        let nouns = ["alpine", "bay", "cedar", "dawn", "elm", "frost", "grove", "hill", "iris", "jade"]
        let pairs = adjectives.flatMap { adjective in nouns.map { "\(adjective)_\($0)" } }
        if let free = pairs.filter({ !taken.contains($0) }).randomElement() { return free }
        return "\(pairs[0])_\(UUID().uuidString.prefix(8).lowercased())"
    }
}

// MARK: - Supporting types

public struct ContainerStats: Sendable {
    public var cpuPercent: Double
    public var memUsage: UInt64
    public var memLimit: UInt64
    public var netIn: UInt64
    public var netOut: UInt64
    public var blockIn: UInt64
    public var blockOut: UInt64
    public var pids: Int

    public init(
        cpuPercent: Double = 0,
        memUsage: UInt64 = 0,
        memLimit: UInt64 = 0,
        netIn: UInt64 = 0,
        netOut: UInt64 = 0,
        blockIn: UInt64 = 0,
        blockOut: UInt64 = 0,
        pids: Int = 0
    ) {
        self.cpuPercent = cpuPercent
        self.memUsage = memUsage
        self.memLimit = memLimit
        self.netIn = netIn
        self.netOut = netOut
        self.blockIn = blockIn
        self.blockOut = blockOut
        self.pids = pids
    }
}

// MARK: - Inspect Decode

extension ContainerEngine {
    static func decodeInspect(
        _ first: [String: Any],
        id: String,
        name: String,
        config: ContainerConfig
    ) -> ContainerInfo? {
        guard let cfg = first["configuration"] as? [String: Any] else { return nil }
        let statusObj = first["status"] as? [String: Any]
        let stateStr = (statusObj?["state"] as? String) ?? "running"
        let state: ContainerState = stateStr == "stopped" ? .stopped : .running
        let statusDisplay = state == .running
            ? "Up Less than a second"
            : ContainerState.exited.displayString
        let networks = (statusObj?["networks"] as? [[String: Any]]) ?? []
        // `ipv4Address` is CIDR (`192.168.64.3/24`); keep the address only.
        func address(_ entry: [String: Any]?) -> String {
            let raw = (entry?["ipv4Address"] as? String) ?? ""
            return raw.split(separator: "/").first.map(String.init) ?? raw
        }
        let addr = address(networks.first)
        var addresses: [String: String] = [:]
        for entry in networks {
            if let network = entry["network"] as? String, !address(entry).isEmpty {
                addresses[network] = address(entry)
            }
        }
        // Memory limit: Apple's inspect reports it under `configuration.resources.memoryInBytes`
        // (only when the container was created with an explicit limit).
        let memoryBytes = ((cfg["resources"] as? [String: Any])?["memoryInBytes"] as? NSNumber)?.uint64Value
        return ContainerInfo(
            id: (cfg["id"] as? String) ?? id,
            name: name,
            image: config.image,
            state: state,
            status: statusDisplay,
            created: Date(),
            ports: config.ports,
            labels: config.labels,
            command: config.command.joined(separator: " "),
            networkAddress: addr,
            networkAddresses: addresses,
            memoryBytes: memoryBytes
        )
    }
}

// MARK: - Async helpers

extension Array {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var results: [T] = []
        for element in self {
            try await results.append(transform(element))
        }
        return results
    }
}
