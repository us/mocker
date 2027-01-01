import Foundation
import Testing
@testable import MockerKit

@Suite("ComposeOrchestrator Tests")
struct ComposeOrchestratorTests {
    /// Default project directory used by tests that don't care where sources anchor.
    private static let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

    @Test("Service order respects depends_on chain")
    func testServiceOrderChain() throws {
        let yaml = """
        version: "3.8"
        services:
          web:
            image: nginx
            depends_on:
              - api
          api:
            image: node
            depends_on:
              - db
          db:
            image: postgres
        """
        let compose = try ComposeFile.parse(yaml)
        let order = compose.serviceOrder()

        // db must come before api, api before web
        let dbIdx = order.firstIndex(of: "db")!
        let apiIdx = order.firstIndex(of: "api")!
        let webIdx = order.firstIndex(of: "web")!

        #expect(dbIdx < apiIdx)
        #expect(apiIdx < webIdx)
    }

    @Test("Service order handles independent services")
    func testServiceOrderIndependent() throws {
        let yaml = """
        version: "3.8"
        services:
          redis:
            image: redis
          postgres:
            image: postgres
          nginx:
            image: nginx
        """
        let compose = try ComposeFile.parse(yaml)
        let order = compose.serviceOrder()
        #expect(order.count == 3)
        #expect(Set(order) == Set(["redis", "postgres", "nginx"]))
    }

    @Test("Compose file filtering preserves requested services")
    func testFilteringServices() throws {
        let yaml = """
        version: "3.8"
        services:
          web:
            image: nginx
          api:
            image: node
          db:
            image: postgres
        """
        let compose = try ComposeFile.parse(yaml)
        let filtered = compose.filtering(services: ["web", "db"])
        #expect(filtered.services.count == 2)
        #expect(filtered.services["web"] != nil)
        #expect(filtered.services["db"] != nil)
        #expect(filtered.services["api"] == nil)
    }

    // MARK: - Image source resolution (issue #14)

    @Test("image only resolves to pull")
    func resolveImageOnly() throws {
        let svc = try ComposeFile.parse("""
        services:
          app:
            image: nginx:latest
        """).services["app"]!
        #expect(svc.resolveImageSource(projectName: "proj") == .pull(image: "nginx:latest"))
    }

    @Test("build only resolves to build with synthesized tag")
    func resolveBuildOnly() throws {
        let svc = try ComposeFile.parse("""
        services:
          app:
            build:
              context: .
              target: base
        """).services["app"]!
        let source = svc.resolveImageSource(projectName: "proj")
        guard case .build(let tag, let build) = source else {
            Issue.record("expected .build, got \(source)")
            return
        }
        #expect(tag == "proj-app:latest")
        #expect(build.target == "base")
    }

    @Test("image + build resolves to build, tagged with image name (issue #14)")
    func resolveImageAndBuild() throws {
        let svc = try ComposeFile.parse("""
        services:
          app:
            image: repro-app
            build:
              context: .
              target: base
        """).services["app"]!
        let source = svc.resolveImageSource(projectName: "proj")
        guard case .build(let tag, _) = source else {
            Issue.record("expected .build (not pull) when image + build are both set; got \(source)")
            return
        }
        // image: is used as the tag, NOT pulled from a registry.
        #expect(tag == "repro-app")
    }

    @Test("image + build with --no-build falls back to pull")
    func resolveImageAndBuildNoBuild() throws {
        let svc = try ComposeFile.parse("""
        services:
          app:
            image: repro-app
            build:
              context: .
        """).services["app"]!
        #expect(svc.resolveImageSource(projectName: "proj", noBuild: true) == .pull(image: "repro-app"))
    }

    @Test("empty service resolves to none")
    func resolveNone() throws {
        let svc = ComposeService(
            name: "app", image: nil, build: nil, command: [], environment: [:],
            ports: [], volumes: [], networks: [], dependsOn: [], restart: nil,
            labels: [:], hostname: nil, workingDir: nil,
            memLimit: nil, cpus: nil, memReservation: nil, cpusReservation: nil,
            memSwapLimit: nil,
            shmSize: nil, pidsLimit: nil,
            restartPolicyDelay: nil, restartPolicyMaxAttempts: nil, restartPolicyWindow: nil
        )
        #expect(svc.resolveImageSource(projectName: "proj") == .none)
    }

    @Test("imageMatches takes the stored name of an image, never one that only ends the same")
    func imageMatching() {
        let img = ImageInfo(id: "abc", repository: "proj-app", tag: "latest")
        #expect(ComposeService.imageMatches(img, tag: "proj-app:latest"))
        #expect(ComposeService.imageMatches(img, tag: "proj-app"))  // implicit :latest
        #expect(!ComposeService.imageMatches(img, tag: "proj-app:v2"))
        #expect(!ComposeService.imageMatches(img, tag: "other-app:latest"))
        #expect(!ComposeService.imageMatches(img, tag: "app:latest"))

        let stored = ImageInfo(id: "abc", repository: "docker.io/library/my-app-web", tag: "latest")
        #expect(ComposeService.imageMatches(stored, tag: "my-app-web"))
        #expect(!ComposeService.imageMatches(stored, tag: "app-web"))
        for name in ["me/app", "docker.io/me/app"] {
            let listed = ImageInfo(id: "abc", repository: name, tag: "latest")
            #expect(ComposeService.imageMatches(listed, tag: "me/app"))
            #expect(ComposeService.imageMatches(listed, tag: "docker.io/me/app:latest"))
            #expect(!ComposeService.imageMatches(listed, tag: "app"))
        }
        let other = ImageInfo(id: "abc", repository: "ghcr.io/me/app", tag: "v1")
        #expect(ComposeService.imageMatches(other, tag: "ghcr.io/me/app:v1"))
        #expect(!ComposeService.imageMatches(other, tag: "me/app:v1"))
    }

    // MARK: - Entrypoint resolution (compose `entrypoint:` support)

    @Test("Empty entrypoint leaves command untouched")
    func resolveExecNoEntrypoint() {
        let exec = ComposeOrchestrator.resolveExec(entrypoint: [], command: ["echo", "hi"])
        #expect(exec.entrypoint == nil)
        #expect(exec.command == ["echo", "hi"])
    }

    @Test("Entrypoint with args: first element is the executable, rest lead the argv")
    func resolveExecSplicesEntrypointArgs() {
        let exec = ComposeOrchestrator.resolveExec(
            entrypoint: ["/bin/sh", "-c"],
            command: ["echo", "hello"]
        )
        #expect(exec.entrypoint == "/bin/sh")
        #expect(exec.command == ["-c", "echo", "hello"])
    }

    @Test("Single-element entrypoint overrides executable, keeps command argv")
    func resolveExecSingleElement() {
        let exec = ComposeOrchestrator.resolveExec(
            entrypoint: ["/bin/echo"],
            command: ["hello"]
        )
        #expect(exec.entrypoint == "/bin/echo")
        #expect(exec.command == ["hello"])
    }

    @Test("Entrypoint with empty first element is treated as absent")
    func resolveExecEmptyFirstElement() {
        let exec = ComposeOrchestrator.resolveExec(
            entrypoint: [""],
            command: ["echo", "hi"]
        )
        #expect(exec.entrypoint == nil)
        #expect(exec.command == ["echo", "hi"])
    }

    // MARK: - Volume mount resolution (issue #49)

    @Test("Absolute bind mount included as-is")
    func resolveAbsoluteBindMount() throws {
        let mounts = try Self.resolve(["/host/data:/container/data"])
        #expect(mounts.count == 1)
        #expect(mounts[0].source == "/host/data")
        #expect(mounts[0].destination == "/container/data")
    }

    @Test(
        "Relative-style sources resolved to absolute path",
        arguments: [
            ("./foo:/bar", "/foo", "/bar"),
            ("../data:/container/data", "/data", "/container/data"),
            ("mydir/data:/container/data", "mydir/data", "/container/data"),
        ]
    )
    func resolveRelativeStyleMounts(spec: String, suffix: String, destination: String) throws {
        let mounts = try Self.resolve([spec])
        #expect(mounts.count == 1)
        #expect(mounts[0].source.hasPrefix("/"))
        #expect(mounts[0].source.hasSuffix(suffix))
        #expect(mounts[0].destination == destination)
    }

    @Test("Declared named volume resolved to its backing directory")
    func resolveDeclaredNamedVolume() throws {
        let mounts = try Self.resolve(["mydata:/container/data"], named: ["mydata": "/volumes/proj-mydata/_data"])
        #expect(mounts.count == 1)
        #expect(mounts[0].source == "/volumes/proj-mydata/_data")
        #expect(mounts[0].destination == "/container/data")
    }

    @Test("Undeclared bare name is dropped")
    func dropUndeclaredName() throws {
        let mounts = try Self.resolve(["mydata:/container/data"])
        #expect(mounts.isEmpty)
    }

    @Test("Anonymous volume included")
    func includeAnonymousVolume() throws {
        let mounts = try Self.resolve(["/container/data"])
        #expect(mounts.count == 1)
        #expect(mounts[0].source == "")
        #expect(mounts[0].destination == "/container/data")
    }

    @Test("Mix of bind mounts, named volumes, and anonymous volumes")
    func resolveMixedVolumes() throws {
        let mounts = try Self.resolve([
            "/abs/path:/app/data",
            "./relative:/app/rel",
            "namedvol:/app/named",
            "/app/anon",
            "sub/dir:/app/sub",
        ], named: ["namedvol": "/volumes/proj-namedvol/_data"])
        #expect(mounts.count == 5)
        let sources = mounts.map(\.source)
        #expect(sources.contains("/abs/path"))
        #expect(sources.contains("/volumes/proj-namedvol/_data"))
        #expect(sources.contains(""))  // anonymous
        #expect(sources.contains(where: { $0.hasSuffix("/relative") }))
        #expect(sources.contains(where: { $0.hasSuffix("sub/dir") }))
    }

    @Test("Read-only relative bind mount preserves ro flag")
    func resolveRelativeReadOnly() throws {
        let mounts = try Self.resolve(["./data:/container/data:ro"])
        #expect(mounts.count == 1)
        #expect(mounts[0].readOnly == true)
        #expect(mounts[0].destination == "/container/data")
        #expect(mounts[0].source.hasSuffix("/data"))
    }

    @Test("Home-relative path resolved")
    func resolveHomeRelativePath() throws {
        let mounts = try Self.resolve(["~/data:/container/data"])
        #expect(mounts.count == 1)
        #expect(mounts[0].source.hasPrefix("/"))
        #expect(mounts[0].source.contains("data"))
        #expect(mounts[0].destination == "/container/data")
    }

    /// Resolve specs against the test project directory, with named volumes already
    /// mapped to their backing directories.
    private static func resolve(
        _ specs: [String],
        named: [String: String] = [:]
    ) throws -> [VolumeMount] {
        try ComposeOrchestrator.resolveVolumeMounts(
            specs,
            projectDir: Self.cwd,
            namedVolumeSources: named
        )
    }

    // MARK: - reconcileDecision (issue #59)

    private func singleServiceFile() throws -> ComposeFile {
        try ComposeFile.parse("""
        services:
          app:
            image: nginx:alpine
        """)
    }

    /// Defaults to the project's implicit network, which is where a container created by
    /// the current code actually lands — pass an explicit value to model an upgrade from a
    /// version that recorded no network at all.
    private func observed(
        name: String,
        serviceName: String,
        configHash: String?,
        network: String? = "proj-default",
        state: ContainerState = .running
    ) -> ObservedContainer {
        ObservedContainer(
            name: name, serviceName: serviceName, configHash: configHash,
            network: network, state: state
        )
    }

    @Test("A container with no recorded network is recreated onto the project's network")
    func reconcileRecreatesUnnetworkedContainer() throws {
        let file = try singleServiceFile()
        let svc = file.services["app"]!

        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app",
                         configHash: ComposeService.hash(of: svc), network: nil)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )

        // Containers from a version that never passed --network sit on the runtime's
        // global network; leaving them there would silently skip the isolation fix.
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .removeAndRecreate)])
    }

    @Test("reconcileDecision: observed container matches hash + defaults → .keep")
    func reconcileObservedMatchesDefaults() throws {
        let file = try singleServiceFile()
        let svc = file.services["app"]!
        let hash = ComposeService.hash(of: svc)
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: hash)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .keep)])
    }

    @Test("reconcileDecision: observed container matches hash + --force-recreate → .removeAndRecreate")
    func reconcileForceRecreateOverridesKeep() throws {
        let file = try singleServiceFile()
        let svc = file.services["app"]!
        let hash = ComposeService.hash(of: svc)
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: hash)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: true,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .removeAndRecreate)])
    }

    @Test("reconcileDecision: observed container matches hash + --no-recreate → .keep")
    func reconcileNoRecreateEvenWithDrift() throws {
        let file = try singleServiceFile()
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: "stale-different-value")
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: true
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .keep)])
    }

    @Test("reconcileDecision: observed container has diverged hash + defaults → .removeAndRecreate")
    func reconcileHashDriftDefaults() throws {
        let file = try singleServiceFile()
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: "sha256:different")
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .removeAndRecreate)])
    }

    @Test("reconcileDecision: stopped container + matching hash + defaults → .start (not .keep)")
    func reconcileStoppedContainerMatchingHashStarts() throws {
        let file = try singleServiceFile()
        let svc = file.services["app"]!
        let hash = ComposeService.hash(of: svc)
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: hash, state: .stopped)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .start)])
    }

    @Test(
        "reconcileDecision: non-running container + matching hash + defaults → .start",
        arguments: [ContainerState.stopped, .exited, .created, .dead]
    )
    func reconcileNonRunningStatesStart(state: ContainerState) throws {
        let file = try singleServiceFile()
        let svc = file.services["app"]!
        let hash = ComposeService.hash(of: svc)
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: hash, state: state)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .start)])
    }

    @Test("reconcileDecision: running container + matching hash + defaults → .keep")
    func reconcileRunningContainerMatchingHashKeeps() throws {
        let file = try singleServiceFile()
        let svc = file.services["app"]!
        let hash = ComposeService.hash(of: svc)
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: hash, state: .running)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .keep)])
    }

    @Test("reconcileDecision: stopped container + matching hash + --no-recreate → .start")
    func reconcileStoppedContainerNoRecreateStarts() throws {
        let file = try singleServiceFile()
        let svc = file.services["app"]!
        let hash = ComposeService.hash(of: svc)
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: hash, state: .stopped)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: true
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .start)])
    }

    @Test("reconcileDecision: stopped container + diverged hash + defaults → .removeAndRecreate (not .start)")
    func reconcileStoppedContainerDivergedHashRecreates() throws {
        let file = try singleServiceFile()
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: "sha256:different", state: .stopped)
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .removeAndRecreate)])
    }

    @Test("reconcileDecision: multiple services + --force-recreate → all .removeAndRecreate")
    func reconcileMultipleServicesForceRecreate() throws {
        let file = try ComposeFile.parse("""
        services:
          web:
            image: nginx:alpine
          db:
            image: redis:7
        """)
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-web-1", serviceName: "web", configHash: ComposeService.hash(of: file.services["web"]!)),
                observed(name: "proj-db-1", serviceName: "db", configHash: ComposeService.hash(of: file.services["db"]!)),
            ],
            composeFile: file,
            projectName: "proj",
            forceRecreate: true,
            noRecreate: false
        )
        #expect(actions == [
            ReconcileAction(serviceName: "db", kind: .removeAndRecreate),
            ReconcileAction(serviceName: "web", kind: .removeAndRecreate),
        ])
    }

    @Test("reconcileDecision: empty observedContainers (post-prefix-filter) → all .noOp")
    func reconcileIgnoresForeignProject() throws {
        let file = try singleServiceFile()
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [],
            composeFile: file,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions == [ReconcileAction(serviceName: "app", kind: .noOp)])
    }

    @Test("reconcileDecision: empty composeFile → empty actions list")
    func reconcileEmptyFile() {
        let empty = ComposeFile()
        let actions = ComposeOrchestrator.reconcileDecision(
            observedContainers: [
                observed(name: "proj-app-1", serviceName: "app", configHash: "sha256:x")
            ],
            composeFile: empty,
            projectName: "proj",
            forceRecreate: false,
            noRecreate: false
        )
        #expect(actions.isEmpty)
    }

    @Test("Relative bind-mount source anchors to project directory, not CWD (issue #60)")
    func resolveRelativeBindMountAnchorsToProjectDirectory() throws {
        // Use a project directory that is guaranteed to differ from the process CWD.
        let projectDir = URL(fileURLWithPath: "/tmp/mocker-issue-60-project")
        let mounts = try ComposeOrchestrator.resolveVolumeMounts(
            ["./data:/container/data"],
            projectDir: projectDir,
            namedVolumeSources: [:]
        )
        #expect(mounts.count == 1)
        #expect(mounts[0].source == "/tmp/mocker-issue-60-project/data")
        #expect(mounts[0].source != URL(fileURLWithPath: "./data").standardized.path)
    }

    @Test("Parent-relative bind-mount source anchors to project directory, not CWD (issue #60)")
    func resolveParentRelativeBindMountAnchorsToProjectDirectory() throws {
        let projectDir = URL(fileURLWithPath: "/tmp/mocker-issue-60-project/nested")
        let mounts = try ComposeOrchestrator.resolveVolumeMounts(
            ["../shared:/container/shared"],
            projectDir: projectDir,
            namedVolumeSources: [:]
        )
        #expect(mounts.count == 1)
        #expect(mounts[0].source == "/tmp/mocker-issue-60-project/shared")
    }

    @Test("A missing bind source stops before anything is removed; a present one passes")
    func checkMountsNeedsTheHostPath() throws {
        let projectDir = try ComposeTestHelpers.makeProjectDir([.file("conf/app.conf", "")])
        func compose(_ volume: String) throws -> ComposeFile {
            try ComposeFile.parse("services: {app: {image: alpine, volumes: [\"\(volume)\"]}}\nvolumes: {data: }")
        }
        for volume in ["./conf:/c", "data:/d", "/cache"] {
            try ComposeOrchestrator.checkMounts(compose(volume), projectDir: projectDir)
        }
        #expect(throws: MockerError.self) {
            try ComposeOrchestrator.checkMounts(compose("./missing:/c"), projectDir: projectDir)
        }
        #expect(throws: MockerError.self) {
            try ComposeOrchestrator.checkMounts(compose("undeclared:/c"), projectDir: projectDir)
        }
    }
}
