import Foundation

/// Progress events emitted during compose operations.
public enum ComposeEvent: Sendable {
    case networkCreated(String)
    case volumeCreated(String)
    case containerCreated(String)
    case containerStarted(String)
    case containerRunning(String)
    case containerStopped(String)
    case containerRemoved(String)
    /// The runtime refused; `down` goes on and reports it at the end.
    case containerNotRemoved(reason: String)
    case networkRemoved(String)
    case volumeRemoved(String)
    case imageRemoved(String)
}

/// Which images `compose down --rmi` removes.
public enum ComposeImageRemoval: String, Sendable, CaseIterable {
    /// Every image the project's services reference, pulled ones included.
    case all
    /// Only images compose built itself, i.e. services with no explicit `image:`.
    case local
}

/// Orchestrates multi-container deployments from a compose file.
public actor ComposeOrchestrator {
    let engine: ContainerEngine
    private let imageManager: ImageManager
    private let networkManager: NetworkManager
    private let volumeManager: VolumeManager
    let projectName: String
    private let projectDir: URL
    /// Where a build writes its progress: `compose run` keeps stdout for the command.
    private let buildOutput: FileHandle

    public init(
        projectName: String,
        projectDir: URL,
        engine: ContainerEngine,
        imageManager: ImageManager,
        networkManager: NetworkManager,
        volumeManager: VolumeManager,
        buildOutput: FileHandle = .standardOutput
    ) {
        self.buildOutput = buildOutput
        self.projectName = projectName
        self.projectDir = projectDir
        self.engine = engine
        self.imageManager = imageManager
        self.networkManager = networkManager
        self.volumeManager = volumeManager
    }

    /// Start all services defined in a compose file.
    /// - Parameters:
    ///   - build: force-build images even if they already exist (compose `--build`).
    ///   - noBuild: never build, pull `image:` instead (compose `--no-build`).
    ///   - forceRecreate: recreate every project container regardless of hash
    ///     (compose `--force-recreate`).
    ///   - noRecreate: never recreate existing project containers (compose `--no-recreate`).
    ///   - start: false only creates the containers (compose `create`, `up --no-start`).
    public func up(
        composeFile: ComposeFile,
        detach: Bool = false,
        build: Bool = false,
        noBuild: Bool = false,
        forceRecreate: Bool = false,
        noRecreate: Bool = false,
        start: Bool = true
    ) async throws -> [ComposeEvent] {
        try composeFile.checkEnvFiles()
        var events: [ComposeEvent] = []

        try composeFile.validateNetworkReferences()
        try Self.checkMounts(composeFile, projectDir: projectDir)

        try await checkExternalNetworks(composeFile)

        let shared = Self.sharedVolumes(composeFile: composeFile, projectName: projectName)
        try await checkVolumes(composeFile, shared: shared)

        let observed = (try? await engine.list(all: true))?
            .filter { Self.belongs($0, toProject: projectName) && !Self.isOneOff($0) }
            .map { container -> ObservedContainer in
                ObservedContainer(
                    name: container.name,
                    serviceName: container.labels["com.mocker.compose.service"] ?? "",
                    configHash: container.labels["com.mocker.compose.config-hash"],
                    network: container.labels["com.mocker.compose.network"],
                    imageDigest: container.labels["com.mocker.compose.image"],
                    state: container.state
                )
            } ?? []
        let order = composeFile.serviceOrder()
        // `--build` builds before the decision: only the new image tells what has to be replaced.
        var built: Set<String> = []
        if build && !noBuild {
            for serviceName in order {
                guard let service = composeFile.services[serviceName], service.build != nil else { continue }
                try await prepareImage(service, forceBuild: true)
                built.insert(serviceName)
            }
        }
        let current = await localImageIDs(composeFile)
        let actions = Self.reconcileDecision(
            observedContainers: observed,
            composeFile: composeFile,
            projectName: projectName,
            forceRecreate: forceRecreate,
            noRecreate: noRecreate,
            imageIDs: current
        )
        // Everything that can fail for a typo, a Dockerfile or the network happens here, while
        // the containers that ran a minute ago are still there.
        let creating = Set(actions.filter { $0.kind == .noOp || $0.kind == .removeAndRecreate }.map(\.serviceName))
        for serviceName in order where creating.contains(serviceName) && !built.contains(serviceName) {
            guard let service = composeFile.services[serviceName] else { continue }
            try await prepareImage(service, noBuild: noBuild)
        }

        events += try await createResources(composeFile, shared: shared)

        // After the volumes: a shared one is mounted by its directory, known once it exists.
        var configs: [String: ContainerConfig] = [:]
        let imageIDs = await localImageIDs(composeFile)
        for serviceName in order where creating.contains(serviceName) {
            guard let service = composeFile.services[serviceName] else { continue }
            configs[serviceName] = try makeConfig(
                service, composeFile: composeFile, detach: detach, imageID: imageIDs[serviceName])
        }

        let replaced = Set(actions.filter { $0.kind == .removeAndRecreate }.compactMap { action in
            observed.first { $0.serviceName == action.serviceName }?.name
        })
        // A dependency that stays as it is has to be healthy before anything is removed for a
        // service that waits for it.
        let kept = Set(actions.filter { $0.kind == .keep }.map(\.serviceName))
            .filter { composeFile.services[$0]?.healthcheck?.command.isEmpty == false }
        var healthy: Set<String> = []
        for action in actions where start && action.kind != .keep {
            guard var service = composeFile.services[action.serviceName] else { continue }
            service.dependsOn = service.dependsOn.filter(kept.contains)
            healthy.formUnion(try await waitForDependencies(of: service, in: composeFile, healthy: healthy))
        }

        if !replaced.isEmpty {
            events += try await stopAndRemove(
                try await ps().filter { replaced.contains($0.name) }, composeFile: composeFile)
        }

        // Start services in dependency order
        for action in actions {
            let serviceName = action.serviceName
            if start, action.kind != .keep, let service = composeFile.services[serviceName] {
                healthy.formUnion(try await waitForDependencies(of: service, in: composeFile, healthy: healthy))
            }
            switch action.kind {
            case .keep:
                // Already running and config-hash matches: true no-op, no engine calls.
                events.append(.containerRunning("\(projectName)-\(serviceName)-1"))
            case .start:
                // Config-hash matches but the container isn't running (stopped, exited,
                // or crashed) — start the existing container instead of recreating it.
                // This mirrors Docker Compose: a no-op reconcile still starts stopped
                // containers, it just doesn't recreate them.
                if !start {
                    events.append(.containerCreated("\(projectName)-\(serviceName)-1"))
                } else if let existing = observed.first(where: { $0.serviceName == serviceName }) {
                    events.append(.containerRunning(try await engine.start(existing.name).name))
                }
            case .noOp, .removeAndRecreate:
                guard let config = configs[serviceName] else { continue }
                if start {
                    _ = try await engine.run(config)
                    events.append(.containerStarted("\(projectName)-\(serviceName)-1"))
                } else {
                    _ = try await engine.create(config)
                    events.append(.containerCreated("\(projectName)-\(serviceName)-1"))
                }
            }
        }

        // Also when nothing was started: an earlier `up` may have failed before it wrote the names.
        await injectServiceHostnames()

        return events
    }

    /// The container of `compose run`: the service as `up` would create it, once its image,
    /// networks and volumes are there. `volumes` are those of the command line.
    public func oneOffConfig(
        _ service: ComposeService, composeFile: ComposeFile, volumes: [String] = [],
        build: Bool = false, pull: Bool = false
    ) async throws -> ContainerConfig {
        var only = composeFile
        only.services = [service.name: service]
        try only.validateNetworkReferences()
        try Self.checkMounts(only, projectDir: projectDir)
        try await checkExternalNetworks(only)
        let shared = Self.sharedVolumes(composeFile: composeFile, projectName: projectName)
        try await checkVolumes(only, shared: shared)
        // The runtime pulls a missing image itself.
        if service.build != nil || pull { try await prepareImage(service, forceBuild: build, pull: pull) }
        _ = try await createResources(only, shared: shared)

        var config = try makeConfig(service, composeFile: only, detach: false, imageID: nil)
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8)
        config.name = "\(projectName)-\(service.name)-run-\(id)"
        config.labels[Self.oneOffLabel] = "True"
        config.restartPolicy = .no

        // A path on the command line is relative to where it was typed, a name the file does
        // not declare is the runtime's volume of that name.
        var sources = try only.volumes.mapValues {
            try volumeManager.composeSource($0.runtimeName(projectName: projectName))
        }
        for volume in volumes {
            let source = try VolumeMount.parse(volume).source
            if sources[source] == nil { sources[source] = source }
        }
        let added = try Self.resolveVolumeMounts(
            volumes,
            projectDir: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            namedVolumeSources: sources
        )
        config.volumes.removeAll { mount in added.contains { $0.destination == mount.destination } }
        config.volumes += added
        // What `down -v` must keep, and what another `run` cannot attach, while this one is there.
        config.labels[Self.mountsLabel] = config.volumes.map(\.source).joined(separator: ",")
        return config
    }

    /// A native volume attaches to one running container only, as each container is its own VM.
    /// `volumes` are those of the command line.
    public func checkVolumesFree(
        _ service: ComposeService, composeFile: ComposeFile, volumes: [String]
    ) async throws {
        func names(_ specs: [String]) throws -> [String] {
            try specs.map { try VolumeMount.parse($0).source }.compactMap { source in
                if let declared = composeFile.volumes[source] { return declared.runtimeName(projectName: projectName) }
                return source.isEmpty || source.hasPrefix(".") || source.hasPrefix("~") || source.contains("/") ? nil : source
            }
        }
        let shared = Self.sharedVolumes(composeFile: composeFile, projectName: projectName)
        let wanted = try names(service.volumes + volumes).filter {
            try !shared.contains($0) && volumeManager.directoryPath($0) == nil
        }
        guard !wanted.isEmpty else { return }
        for container in try await ps(includeOneOffs: true) where container.state.isActive {
            let serviceName = container.labels["com.mocker.compose.service"] ?? ""
            let oneOff = Self.isOneOff(container)
            let held = try oneOff
                ? (container.labels[Self.mountsLabel] ?? "").split(separator: ",").map(String.init)
                : names(composeFile.services[serviceName]?.volumes ?? [])
            guard let volume = wanted.first(where: held.contains) else { continue }
            let holder = oneOff ? container.name : serviceName
            throw MockerError.operationFailed(
                "volume \(volume) is in use by \(holder), use `compose exec` or stop \(holder)")
        }
    }

    /// Stop and remove all services.
    /// - Parameter removeVolumes: also remove the project's named volumes (compose `down -v`).
    /// - Parameter removeImages: also remove the services' images (compose `down --rmi`).
    /// - Parameter timeout: seconds to wait for each container to exit (compose `--timeout`).
    public func down(
        composeFile: ComposeFile,
        removeVolumes: Bool = false,
        removeImages: ComposeImageRemoval? = nil,
        timeout: Int? = nil,
        removeOrphans: Bool = false
    ) async throws -> [ComposeEvent] {
        var events: [ComposeEvent] = []
        // As in Docker, the one-offs of `compose run` stay unless orphans are to go.
        let all = try await ps(includeOneOffs: true)
        let containers = Self.leavingDisabled(all.filter { !Self.isOneOff($0) }, composeFile: composeFile)
            + (removeOrphans ? all.filter(Self.isOneOff) : [])
        let staying = all.filter { one in !containers.contains { $0.id == one.id } }
        let kept = Self.volumesOfDisabled(staying, composeFile: composeFile, projectName: projectName)
        let keptImages = Set(Self.disabledServices(of: staying, composeFile: composeFile)
            .map { $0.buildTag(projectName: projectName) })

        events += try await stopAndRemove(containers, composeFile: composeFile, timeout: timeout, goOn: true)

        // Remove networks. The backend can still consider a just-removed container
        // attached for a moment, so retry briefly instead of silently leaving the
        // network behind — and say so if it still cannot be removed.
        let existingNetworks = Set(((try? await networkManager.list()) ?? []).map(\.name))
        for fullName in Self.networksToRemove(composeFile: composeFile, projectName: projectName) {
            // Nothing to do for a project that is already down — retrying that would burn
            // a second and end in a warning telling the user to remove what is not there.
            guard existingNetworks.contains(fullName) else { continue }

            var removed = false
            for attempt in 0..<3 {
                if (try? await networkManager.remove(fullName)) != nil {
                    events.append(.networkRemoved(fullName))
                    removed = true
                    break
                }
                if attempt < 2 { try? await Task.sleep(for: .milliseconds(300)) }
            }
            if !removed {
                FileHandle.standardError.write(Data(
                    "WARNING: could not remove network \(fullName); remove it manually once its containers are gone\n".utf8))
            }
        }

        if removeVolumes {
            // A directory volume is deleted as files, so nothing else would refuse.
            let held = Set(try await ps(includeOneOffs: true).filter(Self.isOneOff)
                .flatMap { ($0.labels[Self.mountsLabel] ?? "").split(separator: ",").map(String.init) })
            for fullName in Self.volumesToRemove(composeFile: composeFile, projectName: projectName) {
                // A directory volume would be deleted under a container that still mounts it.
                if kept.contains(fullName) {
                    FileHandle.standardError.write(Data(
                        "WARNING: volume \(fullName) is kept: a service of an inactive profile uses it\n".utf8))
                    continue
                }
                if let source = try? volumeManager.composeSource(fullName), held.contains(source) {
                    FileHandle.standardError.write(Data(
                        "WARNING: could not remove volume \(fullName): a one-off container uses it\n".utf8))
                    continue
                }
                do {
                    _ = try await volumeManager.remove(fullName)
                    events.append(.volumeRemoved(fullName))
                } catch MockerError.volumeNotFound {
                    // Never created, or already gone: nothing to remove.
                } catch {
                    // The runtime refuses a native volume something still uses; say so rather
                    // than leave the data for the next `up` to find.
                    FileHandle.standardError.write(Data(
                        "WARNING: could not remove volume \(fullName): \(error.localizedDescription)\n".utf8))
                }
            }
        }

        if let removeImages {
            // Best-effort, like the network and volume loops: an image that is missing or
            // still used by something outside the project must not abort the teardown.
            for tag in Self.imagesToRemove(composeFile: composeFile, projectName: projectName, mode: removeImages)
            where !keptImages.contains(tag) {
                if (try? await imageManager.remove(tag)) != nil {
                    events.append(.imageRemoved(tag))
                } else {
                    FileHandle.standardError.write(Data(
                        "WARNING: could not remove image \(tag)\n".utf8))
                }
            }
        }

        return events
    }

    /// Set on the containers of `compose run`.
    public static let oneOffLabel = "com.mocker.compose.oneoff"

    private static let mountsLabel = "com.mocker.compose.mounts"

    nonisolated static func isOneOff(_ container: ContainerInfo) -> Bool {
        container.labels[oneOffLabel] == "True"
    }

    /// Whether a container belongs to `service` in this project. A one-off of `compose run` is
    /// not the service's container. The label written at
    /// creation time is authoritative; containers predating it fall back to the
    /// `<project>-<service>-<index>` naming, which is still an exact match.
    public nonisolated static func belongs(
        _ container: ContainerInfo,
        to service: String,
        projectName: String
    ) -> Bool {
        guard belongs(container, toProject: projectName), !isOneOff(container) else { return false }
        return container.labels["com.mocker.compose.service"] == service
    }

    /// Images `down --rmi` removes, under the tag each service actually runs from.
    /// `local` is limited to images compose built (no explicit `image:`), matching
    /// upstream; `all` covers pulled images too. Pure, so the selection is testable
    /// without a backend.
    public nonisolated static func imagesToRemove(
        composeFile: ComposeFile,
        projectName: String,
        mode: ComposeImageRemoval
    ) -> [String] {
        let services = composeFile.services
            .sorted { $0.key < $1.key }
            .map(\.value)
            .filter { mode == .all || $0.image == nil }
        // A tag can be shared by two services; remove it once.
        var seen = Set<String>()
        return services
            .map { $0.buildTag(projectName: projectName) }
            .filter { seen.insert($0).inserted }
    }

    /// Networks `up` creates: the project-owned ones, under their runtime names.
    /// External networks are joined, never created.
    public nonisolated static func networksToCreate(
        composeFile: ComposeFile,
        projectName: String
    ) -> [(name: String, driver: String)] {
        var networks = composeFile.networks
            .sorted { $0.key < $1.key }
            .filter { !$0.value.external }
            .map { ($0.value.runtimeName(projectName: projectName), $0.value.driver) }
        if implicitDefaultNetworkNeeded(composeFile: composeFile) {
            networks.append((implicitDefaultNetwork(projectName: projectName), "bridge"))
        }
        return networks
    }

    /// The project-scoped network Compose gives services that name none. Without it they
    /// land on the runtime's global network, where unrelated projects can reach each other.
    public nonisolated static func implicitDefaultNetwork(projectName: String) -> String {
        "\(projectName)-default"
    }

    /// The runtime networks a service joins, in its own order (the first carries the
    /// default route): every one it names, else the file's own `default:` entry if it
    /// has one, else the project's implicit default.
    public nonisolated static func networksForService(
        _ service: ComposeService,
        composeFile: ComposeFile,
        projectName: String
    ) -> [String] {
        if !service.networks.isEmpty {
            var seen = Set<String>()
            // Two keys can name one runtime network (`name:`); the runtime takes each once.
            return service.networks.map { named in
                composeFile.networks[named]?.runtimeName(projectName: projectName)
                    ?? "\(projectName)-\(named)"
            }.filter { seen.insert($0).inserted }
        }
        return [composeFile.networks["default"]?.runtimeName(projectName: projectName)
            ?? implicitDefaultNetwork(projectName: projectName)]
    }

    /// The address `target` reaches `peer` on: the peer's address on the first of the
    /// target's networks the peer also joined, `nil` when they share none (the networks
    /// are isolated, so any address would be unreachable). Records from before
    /// per-network addresses fall back to the primary address, still only when the
    /// recorded networks overlap.
    nonisolated static func hostsAddress(of peer: ContainerInfo, for target: ContainerInfo) -> String? {
        func joined(_ container: ContainerInfo) -> [String] {
            (container.labels["com.mocker.compose.network"] ?? "").split(separator: ",").map(String.init)
        }
        let peerAddresses = peer.networkAddresses ?? [:]
        let targetAddresses = target.networkAddresses ?? [:]
        guard !peerAddresses.isEmpty, !targetAddresses.isEmpty else {
            let disjoint = !joined(peer).isEmpty && !joined(target).isEmpty
                && Set(joined(peer)).isDisjoint(with: joined(target))
            return peer.networkAddress.isEmpty || disjoint ? nil : peer.networkAddress
        }
        return (joined(target) + targetAddresses.keys.sorted())
            .first { targetAddresses[$0] != nil && peerAddresses[$0] != nil }
            .flatMap { peerAddresses[$0] }
    }

    /// Only needed when some service does not name a network of its own.
    nonisolated static func implicitDefaultNetworkNeeded(composeFile: ComposeFile) -> Bool {
        composeFile.services.values.contains { $0.networks.isEmpty }
            && composeFile.networks["default"] == nil
    }

    /// Networks `down` may remove — the mirror of `networksToCreate`, so the two can
    /// never disagree about which networks the project owns.
    public nonisolated static func networksToRemove(
        composeFile: ComposeFile,
        projectName: String
    ) -> [String] {
        networksToCreate(composeFile: composeFile, projectName: projectName).map(\.name)
    }

    /// Volumes `up` creates: the project-owned ones, under their runtime names.
    /// The mirror image of `volumesToRemove`, so the two can never disagree.
    public nonisolated static func volumesToCreate(
        composeFile: ComposeFile,
        projectName: String
    ) -> [(name: String, driver: String)] {
        composeFile.volumes
            .sorted { $0.key < $1.key }
            .filter { !$0.value.external }
            .map { ($0.value.runtimeName(projectName: projectName), $0.value.driver) }
    }

    /// Runtime names of the top-level volumes that more than one service mounts.
    public nonisolated static func sharedVolumes(
        composeFile: ComposeFile,
        projectName: String
    ) -> Set<String> {
        Set(composeFile.sharedVolumeKeys.compactMap { composeFile.volumes[$0]?.runtimeName(projectName: projectName) })
    }

    /// Project-owned volumes that `down --volumes` may remove: every non-`external:`
    /// volume in the file's top-level `volumes:` section, under the name it actually
    /// has at runtime. That is the project-prefixed name unless the file gives an
    /// explicit `name:`, which Compose uses verbatim — an unprefixed volume shared
    /// with another project is therefore in range, exactly as with `docker compose`.
    /// Pure so the removal set can be unit-tested without a container backend.
    public nonisolated static func volumesToRemove(
        composeFile: ComposeFile,
        projectName: String
    ) -> [String] {
        composeFile.volumes
            .sorted { $0.key < $1.key }
            .filter { !$0.value.external }
            .map { $0.value.runtimeName(projectName: projectName) }
    }

    /// The containers of the project. With a file, those of its inactive profiles are left out:
    /// `down`, `stop` and the like do not touch them, as in Docker.
    public func ps(
        includeOneOffs: Bool = false, actingOn composeFile: ComposeFile? = nil
    ) async throws -> [ContainerInfo] {
        let containers = try await engine.list(all: true).filter {
            Self.belongs($0, toProject: projectName) && (includeOneOffs || !Self.isOneOff($0))
        }
        guard let composeFile else { return containers }
        return Self.leavingDisabled(containers, composeFile: composeFile)
    }

    public nonisolated static func leavingDisabled(
        _ containers: [ContainerInfo], composeFile: ComposeFile
    ) -> [ContainerInfo] {
        containers.filter { composeFile.disabledServices[$0.labels["com.mocker.compose.service"] ?? ""] == nil }
    }

    /// The disabled services that have a container, once for each.
    private nonisolated static func disabledServices(
        of containers: [ContainerInfo], composeFile: ComposeFile
    ) -> [ComposeService] {
        containers.compactMap { composeFile.disabledServices[$0.labels["com.mocker.compose.service"] ?? ""] }
    }

    /// Runtime names of the volumes that the containers of disabled services mount.
    public nonisolated static func volumesOfDisabled(
        _ containers: [ContainerInfo], composeFile: ComposeFile, projectName: String
    ) -> Set<String> {
        let specs = disabledServices(of: containers, composeFile: composeFile).flatMap(\.volumes)
        return Set(specs.compactMap { spec in
            (try? VolumeMount.parse(spec)).flatMap { composeFile.volumes[$0.source]?.runtimeName(projectName: projectName) }
        })
    }

    /// Whether a container belongs to this project, by the label written when compose
    /// created it (since the first release, so every project container carries it).
    ///
    /// Deliberately no name-prefix fallback: `app-prod-web-1` is indistinguishable from
    /// project `app`'s service `prod-web` by name alone, and `down`/`restart` remove what
    /// they select — a guess there deletes another project's containers.
    public nonisolated static func belongs(_ container: ContainerInfo, toProject projectName: String) -> Bool {
        container.labels["com.mocker.compose.project"] == projectName
    }

    /// Restart a specific service or all services. One that does not start is an error at the end:
    /// the others were stopped for this too, and have to come back.
    public func restart(
        composeFile: ComposeFile, service: String? = nil, timeout: Int? = nil
    ) async throws -> [ComposeEvent] {
        // What is restarted is removed and created again, so the same checks as in `up` hold.
        var recreated = composeFile
        if let service { recreated.services = recreated.services.filter { $0.key == service } }
        try Self.checkMounts(recreated, projectDir: projectDir)
        try await checkVolumes(
            composeFile, shared: Self.sharedVolumes(composeFile: composeFile, projectName: projectName))

        var events: [ComposeEvent] = []
        let targets = Self.containers(
            try await ps(), of: service.map { [$0] } ?? Array(composeFile.services.keys), projectName: projectName)

        // Pulled, built and parsed first: a failure leaves the containers as they are.
        let names = (service.map { [$0] } ?? composeFile.serviceOrder()).filter { composeFile.services[$0] != nil }
        var configs: [(serviceName: String, config: ContainerConfig)] = []
        try composeFile.checkEnvFiles(names)
        for serviceName in names {
            guard let svc = composeFile.services[serviceName] else { continue }
            try await prepareImage(svc)
        }
        let imageIDs = await localImageIDs(composeFile)
        for serviceName in names {
            guard let svc = composeFile.services[serviceName] else { continue }
            configs.append((serviceName, try makeConfig(
                svc, composeFile: composeFile, detach: true, imageID: imageIDs[serviceName])))
        }

        // Stop and remove targets
        events += try await stopAndRemove(targets, composeFile: composeFile, timeout: timeout)

        // Recreate services
        var failures: [String] = []
        for (serviceName, config) in configs {
            do {
                _ = try await engine.run(config)
                events.append(.containerStarted("\(projectName)-\(serviceName)-1"))
            } catch {
                failures.append("service \"\(serviceName)\": \(error.localizedDescription)")
            }
        }
        await injectServiceHostnames()
        guard failures.isEmpty else { throw MockerError.operationFailed(failures.joined(separator: "\n")) }

        return events
    }

    /// The containers `restart` and `rm` may REMOVE: only those of services in the given file. A
    /// container of the project whose service is in another file would be lost.
    /// Exact service match: a `hasPrefix` here also restarted `web2` when asked for `web`.
    public static func containers(
        _ containers: [ContainerInfo], of services: [String], projectName: String
    ) -> [ContainerInfo] {
        containers.filter { container in
            services.contains { belongs(container, to: $0, projectName: projectName) }
        }
    }

    /// The containers `compose rm` removes. Only `--stop` covers running ones; as in Docker,
    /// `--force` skips a question and never takes a running container down.
    public static func removable(_ containers: [ContainerInfo], stopFirst: Bool) -> [ContainerInfo] {
        stopFirst ? containers : containers.filter { !$0.state.isActive }
    }

    /// The groups `containers` stop in, one group after the other: as in Docker, a service stops only
    /// once all that depend on it have, and services that do not depend on each other stop together.
    public nonisolated static func stopOrder(
        _ containers: [ContainerInfo], composeFile: ComposeFile
    ) -> [[ContainerInfo]] {
        var turn: [String: Int] = [:]
        // Reversed, each service comes after those that depend on it.
        for name in composeFile.serviceOrder().reversed() {
            for dependency in composeFile.services[name]?.dependsOn ?? [] {
                turn[dependency] = max(turn[dependency] ?? 0, (turn[name] ?? 0) + 1)
            }
        }
        return Dictionary(grouping: containers) { turn[$0.labels["com.mocker.compose.service"] ?? ""] ?? 0 }
            .sorted { $0.key < $1.key }
            .map(\.value)
    }

    // MARK: - Private

    /// An external network is declared, not owned: the project joins it and must not
    /// start at all if it is missing, rather than silently running unconnected.
    private func checkExternalNetworks(_ composeFile: ComposeFile) async throws {
        guard composeFile.networks.values.contains(where: \.external) else { return }
        // Listed once: a failure here is a backend problem and must surface as itself,
        // not as a misleading "your external network is missing".
        let existing = Set(try await networkManager.list().map(\.name))
        for network in composeFile.networks.values where network.external {
            let name = network.runtimeName(projectName: projectName)
            guard existing.contains(name) else {
                throw MockerError.operationFailed(
                    "network \(name) declared as external, but could not be found")
            }
        }
    }

    /// Create the project's networks and volumes that are not there yet.
    private func createResources(_ composeFile: ComposeFile, shared: Set<String>) async throws -> [ComposeEvent] {
        var events: [ComposeEvent] = []

        // Create networks
        for (fullName, driver) in Self.networksToCreate(composeFile: composeFile, projectName: projectName) {
            do {
                _ = try await networkManager.create(name: fullName, driver: driver)
                events.append(.networkCreated(fullName))
            } catch {
                // Creation fails both when the network already exists and when the runtime
                // rejects it (it has its own naming rules). Only the first is benign, and a
                // service cannot join a network that does not exist — so keep the runtime's
                // own diagnostic rather than replacing it with a generic one.
                guard (try? await networkManager.inspect(fullName)) != nil else {
                    throw error
                }
            }
        }

        // Create volumes. External volumes are declared, not owned — the project
        // must use them as they are and never create (or later remove) them.
        // A volume several services mount is a directory volume: a native one attaches to
        // only one running container, since each container is its own VM.
        for (fullName, driver) in Self.volumesToCreate(composeFile: composeFile, projectName: projectName) {
            do {
                if shared.contains(fullName) {
                    _ = try await volumeManager.createDirectory(name: fullName)
                } else {
                    _ = try await volumeManager.create(name: fullName, driver: driver)
                }
                events.append(.volumeCreated(fullName))
            } catch {
                // Same rule as networks: only "it already exists" is benign.
                guard (try? await volumeManager.inspect(fullName)) != nil else {
                    throw error
                }
            }
        }

        return events
    }

    /// Nothing of a group is removed when one of it does not stop: `restart` would not get to
    /// create the others again. They are only stopped then, and `up` starts them.
    private func stopAndRemove(
        _ containers: [ContainerInfo], composeFile: ComposeFile, timeout: Int? = nil, goOn: Bool = false
    ) async throws -> [ComposeEvent] {
        var events: [ComposeEvent] = []
        for group in Self.stopOrder(containers, composeFile: composeFile) {
            let active = group.filter(\.state.isActive)
            let results = await engine.stop(active.map(\.id), timeout: timeout)
            for container in active {
                // One that ended by itself meanwhile is fine.
                do { _ = try results[container.id]?.get() } catch MockerError.containerNotRunning {} catch MockerError.containerNotFound {}
                events.append(.containerStopped(container.name))
            }
            for container in group {
                do {
                    _ = try await engine.remove(container.id)
                } catch MockerError.containerNotFound {
                    // A `compose run --rm` that ended at this moment: gone is what was asked.
                } catch where goOn {
                    events.append(.containerNotRemoved(reason: error.localizedDescription))
                    continue
                }
                events.append(.containerRemoved(container.name))
            }
        }
        return events
    }

    /// Write the other services' names and addresses into /etc/hosts of every running project
    /// container, so that service names resolve (e.g. "db:5432"). The running ones too: a service
    /// that was started or created again may have a new address.
    public func injectServiceHostnames() async {
        // A one-off reaches the services by name, and is not reached by one itself.
        let running = ((try? await ps(includeOneOffs: true)) ?? []).filter(\.state.isActive).map {
            (serviceName: $0.labels["com.mocker.compose.service"] ?? "", info: $0)
        }
        // One per service: its own container before any other that carries the label.
        var seen = Set<String>()
        let own = running.filter { !Self.isOneOff($0.info) }
        let peers = (own.filter { $0.info.name == "\(projectName)-\($0.serviceName)-1" } + own)
            .filter { seen.insert($0.serviceName).inserted }
            .sorted { $0.serviceName < $1.serviceName }
        let services = Set(own.map(\.serviceName))

        for target in running where !target.info.networkAddress.isEmpty {
            let entries = peers.compactMap { peer -> (address: String, name: String)? in
                guard peer.serviceName != target.serviceName,
                      let address = Self.hostsAddress(of: peer.info, for: target.info) else { return nil }
                return (address, peer.serviceName)
            }

            let others = services.subtracting([target.serviceName])
            if await Self.writeHosts(entries, services: others, containerID: target.info.id) { continue }
            // Nothing to find, nothing to warn about.
            guard !entries.isEmpty else { continue }
            // A container that has already done its work needs no names.
            let current = (try? await ps(includeOneOffs: true))?.first { $0.id == target.info.id }
            guard current?.state.isActive == true else { continue }
            FileHandle.standardError.write(Data(
                "WARNING: \(target.serviceName) cannot find the other services by name: its /etc/hosts could not be written\n".utf8))
        }
    }

    /// Ends each line mocker writes, so that the next write replaces it.
    private static let hostsMarker = " # mocker"

    /// `/etc/hosts` with mocker's lines replaced by `entries`. Releases before the marker wrote
    /// a bare "address service", which would win over the new line, so those go too.
    nonisolated static func hostsFile(
        _ current: String, entries: [(address: String, name: String)], services: Set<String>
    ) -> String {
        let names = services.union(entries.map(\.name))
        var lines = current.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        lines.removeAll { line in
            let words = line.split(separator: " ")
            return line.hasSuffix(hostsMarker) || (words.count == 2 && names.contains(String(words[1])))
        }
        lines += entries.map { "\($0.address) \($0.name)\(hostsMarker)" }
        return lines.map { $0 + "\n" }.joined()
    }

    /// Replace mocker's lines in a running container's `/etc/hosts`. `cat` and `tee`, so that no
    /// shell reads the names. A file that could not be read is never written.
    static func writeHosts(
        _ entries: [(address: String, name: String)], services: Set<String>, containerID: String,
        cli: String = CLIResolver.resolve()
    ) async -> Bool {
        guard let current = await asRoot(["cat", "--", "/etc/hosts"], in: containerID, cli: cli) else { return false }
        let wanted = hostsFile(current, entries: entries, services: services)
        if wanted == current { return true }
        return await asRoot(["tee", "--", "/etc/hosts"], in: containerID, input: wanted, cli: cli) != nil
    }

    /// Run a command in a container and return its output, `nil` when it fails.
    /// As user 0: /etc/hosts is root's, and `exec` would otherwise run as the image's user.
    private static func asRoot(
        _ command: [String], in containerID: String, input: String = "", cli: String
    ) async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["exec", "-i", "--user", "0", containerID] + command
        let (stdin, stdout) = (Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        // ponytail: the input is written before the output is read; a hosts file fits the pipe.
        try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: output, as: UTF8.self) : nil
    }

    /// Pull or build what the service runs from.
    private func prepareImage(
        _ service: ComposeService, forceBuild: Bool = false, noBuild: Bool = false, pull: Bool = false
    ) async throws {
        // Decide whether to build or pull. Per the Compose spec, a service with
        // both `image:` and `build:` is built and tagged with `image:` — not pulled.
        switch service.resolveImageSource(projectName: projectName, noBuild: noBuild) {
        case .pull(let image):
            // Without the platform the pull fetches the host's variant and the run
            // (`--os/--arch` from `platform:`) then finds no matching image.
            if pull {
                _ = try await imageManager.pull(image, platform: service.platform)
            } else {
                try await imageManager.pullIfMissing(image, platform: service.platform)
            }
        case .build(let tag, let build):
            // Skip the rebuild only when `--build` wasn't requested and the image exists.
            var shouldBuild = forceBuild
            if !shouldBuild {
                // Only repository and tag are compared here, so skip the per-image metadata reads.
                let existingImages = try await imageManager.list(enrich: false)
                shouldBuild = !existingImages.contains { ComposeService.imageMatches($0, tag: tag) }
            }
            if shouldBuild {
                let absContext = ImageManager.resolveContextPath(context: build.context, cwd: projectDir.path)
                let dockerfilePath = ImageManager.composeDockerfilePath(
                    context: absContext,
                    dockerfile: build.dockerfile ?? "Dockerfile",
                    cwd: projectDir.path
                )
                _ = try await imageManager.build(
                    tags: [tag],
                    context: absContext,
                    dockerfile: dockerfilePath,
                    buildArgs: build.argList,
                    // Built for `platform:`, or the run (`--os/--arch`) finds no matching image.
                    platforms: service.platform.map { [$0] } ?? [],
                    target: build.target,
                    stdout: buildOutput
                )
            }
        case .none:
            break
        }
    }

    /// The ID of each service's image as it is stored now; none for one that is not there.
    private func localImageIDs(_ composeFile: ComposeFile) async -> [String: String] {
        let images = (try? await imageManager.list(enrich: false)) ?? []
        return composeFile.services.compactMapValues { service in
            let tag = service.buildTag(projectName: projectName)
            // Pinned by digest, the reference is in the config hash already.
            guard !tag.contains("@") else { return nil }
            return images.first { ComposeService.imageMatches($0, tag: tag) }?.id
        }
    }

    private func makeConfig(
        _ service: ComposeService, composeFile: ComposeFile, detach: Bool, imageID: String?
    ) throws -> ContainerConfig {
        let containerName = "\(projectName)-\(service.name)-1"

        // Resolved once: it is both what the container joins and what is recorded on it,
        // so a later change to the networks is visible to the reconcile.
        let resolvedNetworks = Self.networksForService(
            service, composeFile: composeFile, projectName: projectName
        )

        // Same helper the build path tags with, so run and build never disagree.
        let imageName = service.buildTag(projectName: projectName)

        // Parse port mappings
        let ports = try service.ports.map { try PortMapping.parse($0) }

        // Named volumes outlive the container, native or directory-backed, so the data
        // survives container recreation.
        let volumes = try Self.resolveVolumeMounts(
            service.volumes,
            projectDir: projectDir,
            namedVolumeSources: composeFile.volumes.mapValues {
                try volumeManager.composeSource($0.runtimeName(projectName: projectName))
            }
        )

        // Docker's exec model concatenates entrypoint + command into one argv.
        // Apple's `container` CLI can only override the executable
        // (`--entrypoint <cmd>`, a single token, no args), so the first
        // entrypoint element is used as the executable and any remaining
        // elements are spliced ahead of the command args.
        let exec = Self.resolveExec(entrypoint: service.entrypoint, command: service.command)

        // Not part of the config hash: a container without it is kept, not recreated.
        let imageLabel = imageID.map { ["com.mocker.compose.image": $0] } ?? [:]

        return ContainerConfig(
            name: containerName,
            image: imageName,
            command: exec.command,
            environment: service.environment,
            ports: ports,
            volumes: volumes,
            // Resolved through each network's own declaration so an external network is
            // joined under its real name instead of a project-prefixed one that
            // does not exist.
            networks: resolvedNetworks,
            detach: detach,
            labels: service.labels.merging(
                [
                    "com.mocker.compose.project": projectName,
                    "com.mocker.compose.service": service.name,
                    "com.mocker.compose.config-hash": ComposeService.hash(of: service),
                    // Comma-joined in join order; a single network reads as before, so
                    // containers from earlier releases are not recreated.
                    "com.mocker.compose.network": resolvedNetworks.joined(separator: ","),
                ]
            ) { _, new in new }.merging(imageLabel) { _, new in new },
            workingDir: service.workingDir,
            hostname: service.hostname,
            restartPolicy: service.restart.flatMap { RestartPolicy(rawValue: $0) } ?? .no,
            user: service.user,
            entrypoint: exec.entrypoint,
            platform: service.platform,
            capAdd: service.capAdd,
            capDrop: service.capDrop,
            // The runtime has no restart policy and no soft limits; those are not enforced.
            shmSize: service.shmSize,
            memory: service.memLimit,
            cpus: service.cpus,
            useInit: service.useInit ?? false,
            ulimits: service.ulimits.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        )
    }

    /// An unusable name, a missing external volume and a native volume that several services
    /// would attach at once have to fail before any network, volume or container is touched,
    /// rather than as a runtime error half-way through.
    private func checkVolumes(_ composeFile: ComposeFile, shared: Set<String>) async throws {
        if !composeFile.volumes.isEmpty {
            let existing = Set(try await volumeManager.list().map(\.name))
            for volume in composeFile.volumes.values {
                let name = volume.runtimeName(projectName: projectName)
                let isDirectory = try volumeManager.directoryPath(name) != nil
                if shared.contains(name) {
                    guard isDirectory || !existing.contains(name) else {
                        let fix = volume.external
                            ? "mount it in one service only"
                            : "copy its data out, then remove it (mocker volume rm \(name)) so it is recreated as a shared directory volume"
                        throw MockerError.operationFailed(
                            "volume \(name) is mounted by several services, but it is a native volume, which only one running container can attach; \(fix)")
                    }
                } else if !isDirectory && !volume.external {
                    try VolumeManager.validateNewName(name)
                }
                guard !volume.external || existing.contains(name) else {
                    throw MockerError.operationFailed(
                        "volume \(name) declared as external, but could not be found")
                }
            }
        }
    }

    /// Everything about ports and mounts that is known to fail, checked before `up` or `restart`
    /// removes a container. The runtime refuses a bind whose host path does not exist.
    static func checkMounts(_ composeFile: ComposeFile, projectDir: URL) throws {
        try composeFile.validateVolumes()
        for service in composeFile.services.values.sorted(by: { $0.name < $1.name }) {
            _ = try service.ports.map { try PortMapping.parse($0) }
            // Here too: `up` and `restart` must not remove a container they cannot create again.
            try ContainerEngine.checkMemory(service.memLimit)
            let binds = try resolveVolumeMounts(
                service.volumes, projectDir: projectDir, namedVolumeSources: [:]
            ).map(\.source).filter { !$0.isEmpty }
            for path in binds where !FileManager.default.fileExists(atPath: path) {
                throw MockerError.operationFailed(
                    "service \"\(service.name)\": bind source path does not exist: \(path)")
            }
        }
    }

    /// Resolve volume spec strings from a compose service into `VolumeMount` values.
    ///
    /// Bind-mount host paths and anonymous volumes (container paths only) are
    /// included as-is. A name declared in the file's top-level `volumes:` section is
    /// mounted from `namedVolumeSources` (the native volume's name, or a directory
    /// volume's backing directory), which is what keeps the data alive across
    /// `compose up --force-recreate`; an undeclared bare name is dropped.
    ///
    /// Relative paths (`./foo`, `../bar`, `data/dir`) are resolved to absolute paths
    /// against `projectDir` (the Compose `--project-directory`, i.e. the directory
    /// containing the compose file unless overridden). This matches Docker Compose
    /// behaviour, where bind-mount sources are anchored to the project directory
    /// rather than the process's current working directory.
    static func resolveVolumeMounts(
        _ volSpecs: [String],
        projectDir: URL,
        namedVolumeSources: [String: String]
    ) throws -> [VolumeMount] {
        var volumes: [VolumeMount] = []
        for volSpec in volSpecs {
            var mount = try VolumeMount.parse(volSpec)
            if mount.source.isEmpty || mount.source.hasPrefix("/") {
                volumes.append(mount)
            } else if mount.source.hasPrefix("~") {
                mount.source = (mount.source as NSString).expandingTildeInPath
                volumes.append(mount)
            } else if mount.source.hasPrefix(".")
                      || mount.source.contains("/") {
                // Relative bind mount, anchored to the project directory.
                mount.source = projectDir.appendingPathComponent(mount.source).standardized.path
                volumes.append(mount)
            } else if let source = namedVolumeSources[mount.source] {
                mount.source = source
                volumes.append(mount)
            }
        }
        return volumes
    }

    /// Mirror Docker's exec model for a compose service: the effective argv is the
    /// entrypoint array concatenated with the command array.
    ///
    /// Apple's `container` CLI can only override the entrypoint executable via
    /// `--entrypoint <cmd>` — a single token with no args (a value like
    /// `/bin/sh -c` is treated as one executable path and fails to launch).
    /// So the first entrypoint element becomes the executable and any remaining
    /// elements are spliced ahead of the command args, preserving Docker's
    /// `ENTRYPOINT [...] + CMD [...]` semantics.
    public nonisolated static func resolveExec(
        entrypoint: [String],
        command: [String]
    ) -> (entrypoint: String?, command: [String]) {
        guard let first = entrypoint.first, !first.isEmpty else {
            return (nil, command)
        }
        return (first, Array(entrypoint.dropFirst()) + command)
    }
}
extension ComposeOrchestrator {
    /// Pure helper that returns one `ReconcileAction` per service in the project.
    /// Mirrors Docker's `mustRecreate` at `pkg/compose/reconcile.go:517-543`.
    public nonisolated static func reconcileDecision(
        observedContainers: [ObservedContainer],
        composeFile: ComposeFile,
        projectName: String,
        forceRecreate: Bool,
        noRecreate: Bool,
        imageIDs: [String: String] = [:]
    ) -> [ReconcileAction] {
        composeFile.serviceOrder().compactMap { serviceName -> ReconcileAction? in
            guard let service = composeFile.services[serviceName] else { return nil }
            let observed = observedContainers.first { $0.serviceName == serviceName }
            let kind: ReconcileAction.Kind
            switch (observed, forceRecreate, noRecreate) {
            case (.none, _, _):
                kind = .noOp
            case (_, true, _):
                kind = .removeAndRecreate
            case (let .some(obs), _, true):
                // --no-recreate never replaces an existing container, but a stopped one
                // still needs to be started — Docker's reconcile is not a pure skip.
                kind = obs.state == .running ? .keep : .start
            case (let .some(obs), false, false):
                let expectedHash = ComposeService.hash(of: service)
                let expectedNetwork = networksForService(
                    service, composeFile: composeFile, projectName: projectName
                ).joined(separator: ",")
                if obs.configHash != expectedHash {
                    kind = .removeAndRecreate
                } else if obs.network != expectedNetwork {
                    // Also covers containers from a version that never recorded a network
                    // and never joined one: they need recreating to land on the project's.
                    kind = .removeAndRecreate
                } else if let old = obs.imageDigest, let new = imageIDs[serviceName],
                          // A listing may shorten the ID.
                          !old.hasPrefix(new), !new.hasPrefix(old) {
                    kind = .removeAndRecreate
                } else {
                    kind = obs.state == .running ? .keep : .start
                }
            }
            return ReconcileAction(serviceName: serviceName, kind: kind)
        }
    }
}

/// Snapshot of a project container as observed by `engine.list(all: true)`, scoped to
/// the per-service decision inputs (`configHash`, `imageDigest`, `serviceName`).
public struct ObservedContainer: Sendable, Equatable {
    public let name: String
    public let serviceName: String
    public let configHash: String?
    /// The network the container was created on, from its label — a change here is not
    /// visible in the service hash but still requires a new container.
    public let network: String?
    public let imageDigest: String?
    public let state: ContainerState

    public init(
        name: String,
        serviceName: String,
        configHash: String? = nil,
        network: String? = nil,
        imageDigest: String? = nil,
        state: ContainerState = .running
    ) {
        self.name = name
        self.serviceName = serviceName
        self.configHash = configHash
        self.network = network
        self.imageDigest = imageDigest
        self.state = state
    }
}

/// Per-service action emitted by `ComposeOrchestrator.reconcileDecision`.
public struct ReconcileAction: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Container is already running and its config hash matches: true no-op.
        case keep
        /// Config hash matches but the container isn't running: start it in place.
        case start
        case removeAndRecreate
        case noOp
    }

    public let serviceName: String
    public let kind: Kind

    public init(serviceName: String, kind: Kind) {
        self.serviceName = serviceName
        self.kind = kind
    }
}
