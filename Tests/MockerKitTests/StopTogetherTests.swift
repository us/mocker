import Foundation
import Testing
@testable import MockerKit

/// A container that ignores the stop signal holds the command for the whole timeout: several
/// are stopped in one call, which waits for all of them together.
@Suite("Stopping several containers")
struct StopTogetherTests {
    /// A runtime with a file for each running container. `stuck` never stops.
    private func engine(running names: [String]) async throws -> (ContainerEngine, calls: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let live = root.appendingPathComponent("live")
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        let config = MockerConfig(dataRoot: root.path)
        let store = try ContainerStore(path: config.containersPath)
        for name in names {
            try Data().write(to: live.appendingPathComponent(name))
            try await store.save(container(name))
        }
        let calls = root.appendingPathComponent("calls")
        let cli = root.appendingPathComponent("container")
        try """
            #!/bin/sh
            cd '\(live.path)'
            if [ "$1" = ls ]; then echo ID; ls; exit 0; fi
            echo "$*" >> '\(calls.path)'
            code=0
            for name; do
              if [ "$name" = stuck ]; then code=1; elif [ -e "$name" ]; then rm "$name"; fi
            done
            exit $code
            """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        return (try ContainerEngine(config: config, cli: cli.path), calls)
    }

    private func down(_ engine: ContainerEngine) async throws -> [ComposeEvent] {
        let config = MockerConfig(
            dataRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
        let compose = try ComposeFile.parse("""
            services:
              db: { image: postgres }
              web: { image: web, depends_on: [db] }
              stuck: { image: web, depends_on: [db] }
            """)
        return try await ComposeOrchestrator(
            projectName: "app", projectDir: URL(fileURLWithPath: "/tmp"), engine: engine,
            imageManager: ImageManager(config: config),
            networkManager: NetworkManager(config: config, runner: MockProcessRunner()),
            volumeManager: VolumeManager(config: config, runner: MockProcessRunner())
        ).down(composeFile: compose)
    }

    @Test("down stops and removes in turns")
    func downAll() async throws {
        let (engine, calls) = try await engine(running: ["db", "web"])
        _ = try await down(engine)
        #expect(try String(contentsOf: calls, encoding: .utf8)
            == "stop web\ndelete web\nstop db\ndelete db\n")
        #expect(try await engine.list(all: true).isEmpty)
    }

    @Test("down removes nothing of a group that did not stop, and leaves what it depends on running")
    func downStuck() async throws {
        let (engine, _) = try await engine(running: ["db", "web", "stuck"])
        await #expect(throws: MockerError.self) { try await down(engine) }
        #expect(Set(try await engine.list(all: true).map(\.name)) == ["db", "web", "stuck"])
        #expect(Set(try await engine.list().map(\.name)) == ["db", "stuck"])
    }

    private func container(_ name: String) -> ContainerInfo {
        ContainerInfo(
            id: name, name: name, image: "alpine", state: .running, status: "Up", created: Date(),
            labels: ["com.mocker.compose.project": "app", "com.mocker.compose.service": name])
    }

    @Test("All names go to the runtime in one call, each of them once")
    func oneCall() async throws {
        let (engine, calls) = try await engine(running: ["web", "db"])
        let results = await engine.stop(["web", "db", "web"], timeout: 3)
        #expect(try results["web"]?.get().state == .exited)
        #expect(try results["db"]?.get().state == .exited)
        #expect(try String(contentsOf: calls, encoding: .utf8) == "stop -t 3 web db\n")
        #expect(try await engine.list().isEmpty)
    }

    @Test("One that does not stop, or is not there, fails alone")
    func oneFails() async throws {
        let (engine, _) = try await engine(running: ["web", "stuck"])
        let results = await engine.stop(["web", "stuck", "nobody"])
        #expect(try results["web"]?.get().state == .exited)
        #expect(throws: MockerError.self) { try results["stuck"]?.get() }
        #expect(throws: MockerError.self) { try results["nobody"]?.get() }
        #expect(try await engine.list().map(\.name) == ["stuck"])
    }

    @Test("A single container still throws when it does not stop")
    func single() async throws {
        let (engine, _) = try await engine(running: ["stuck"])
        await #expect(throws: MockerError.self) { try await engine.stop("stuck") }
    }

    @Test("A service stops after those that depend on it, the others together")
    func order() throws {
        let compose = try ComposeFile.parse("""
            services:
              db: { image: postgres }
              cache: { image: redis }
              api: { image: api, depends_on: [db, cache] }
              worker: { image: worker, depends_on: [db] }
              web: { image: web, depends_on: [api] }
            """)
        // `old` is no longer in the file.
        let groups = ComposeOrchestrator.stopOrder(
            ["db", "cache", "api", "worker", "web", "old"].map(container), composeFile: compose)
        #expect(groups.map { $0.map(\.name) } == [["worker", "web", "old"], ["api"], ["db", "cache"]])
    }
}
