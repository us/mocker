import Foundation
import Testing
@testable import MockerKit

@Suite("Compose profiles")
struct ComposeProfilesTests {
    private func file() throws -> ComposeFile {
        try ComposeFile.parse("""
            services:
              web: {image: web, depends_on: {debug: {condition: service_started, required: false}}}
              debug: {image: debug, profiles: [dev, ops]}
              job: {image: job, profiles: [tools], depends_on: [seed]}
              seed: {image: seed, profiles: [tools]}
              lint: {image: lint, profiles: [ci], depends_on: [debug]}
            """)
    }

    private func enabled(_ profiles: Set<String>, _ targets: [String] = []) throws -> [String] {
        try file().selecting(profiles: profiles, targets: targets).services.keys.sorted()
    }

    @Test("a service is enabled without profiles, by an active one, by * or by its name")
    func selection() throws {
        #expect(try enabled([]) == ["web"])
        #expect(try enabled(["ops"]) == ["debug", "web"])
        #expect(try enabled(["*"]) == ["debug", "job", "lint", "seed", "web"])
        #expect(try enabled([], ["job"]) == ["job", "seed", "web"])
        #expect(try file().selecting(profiles: []).services["web"]?.dependsOn == [])
    }

    @Test("a required dependency of an inactive profile is an error")
    func dependencies() throws {
        // Of an enabled service, and of one that is only named.
        #expect(throws: MockerError.self) { try enabled(["ci"]) }
        #expect(throws: MockerError.self) { try enabled([], ["lint"]) }
    }

    @Test("what only a disabled service uses is left out, so down -v keeps it")
    func resources() throws {
        let file = try ComposeFile.parse("""
            services:
              web: {image: web, volumes: ["both:/b"]}
              debug: {image: debug, profiles: [dev], volumes: ["own:/o", "both:/b"], networks: [back]}
            volumes: {own: {}, both: {}, unused: {}}
            networks: {back: {external: true}}
            """).selecting(profiles: [])
        #expect(ComposeOrchestrator.volumesToRemove(composeFile: file, projectName: "p") == ["p-both", "p-unused"])
        #expect(file.networks.isEmpty)
    }

    @Test("an enabled target activates no further profile")
    func enabledTarget() throws {
        let file = try ComposeFile.parse("services: {web: {image: w, profiles: [a, b]}, other: {image: o, profiles: [b]}}")
        #expect(try file.selecting(profiles: ["a"], targets: ["web"]).services.keys.sorted() == ["web"])
    }

    @Test("merged files join their profiles")
    func merged() throws {
        let merged = ComposeFile.merge([
            try ComposeFile.parse("services: {web: {image: web, profiles: [a]}}"),
            try ComposeFile.parse("services: {web: {profiles: [b, a]}}"),
        ])
        #expect(merged.services["web"]?.profiles == ["a", "b"])
    }

    @Test("--profile replaces COMPOSE_PROFILES, which the shell sets over .env")
    func active() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "COMPOSE_PROFILES=file\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)

        func active(_ explicit: [String], _ environment: [String: String]) -> Set<String> {
            ComposeFile.activeProfiles(explicit: explicit, projectDir: dir, environment: environment)
        }
        #expect(active([], [:]) == ["file"])
        #expect(active([], ["COMPOSE_PROFILES": "a, b"]) == ["a", "b"])
        #expect(active(["c"], ["COMPOSE_PROFILES": "a"]) == ["c"])
    }
}
