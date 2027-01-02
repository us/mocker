import Testing
@testable import MockerKit

@Suite("Compose healthcheck")
struct ComposeHealthcheckTests {
    private func check(_ yaml: String) throws -> ComposeHealthcheck? {
        try ComposeFile.parse("services: {db: {image: db, healthcheck: \(yaml)}}").services["db"]?.healthcheck
    }

    @Test("test forms", arguments: [
        ("{test: pg_isready -q}", ["/bin/sh", "-c", "pg_isready -q"]),
        ("{test: [CMD, pg_isready, -p, 5432]}", ["pg_isready", "-p", "5432"]),
        ("{test: [CMD-SHELL, 'a || b']}", ["/bin/sh", "-c", "a || b"]),
        ("{test: [NONE]}", []),
        ("{test: [CMD, x], disable: true}", []),
        ("{interval: 1s}", []),
    ])
    func forms(yaml: String, command: [String]) throws {
        #expect(try check(yaml)?.command == command)
    }

    @Test("durations", arguments: [
        ("500ms", Duration.milliseconds(500)), ("90s", .seconds(90)), ("1m30s", .seconds(90)),
        ("1.5h", .seconds(5400)), ("0", .zero),
    ])
    func durations(text: String, duration: Duration) {
        #expect(ComposeHealthcheck.duration(text) == duration)
    }

    @Test("a healthcheck or condition that cannot be read names the service", arguments: [
        "db: {image: db, healthcheck: {interval: 10}}",
        "db: {image: db, healthcheck: {timeout: soon}}",
        "db: {image: db, healthcheck: {retries: many}}",
        "db: {image: db, healthcheck: {test: [pg_isready]}}",
        "db: {image: db, depends_on: {a: {condition: healthy}}}",
    ])
    func invalid(service: String) {
        let error = #expect(throws: MockerError.self) { try ComposeFile.parse("services: {\(service)}") }
        #expect(error?.localizedDescription.contains("\"db\"") == true)
    }

    @Test("a later file changes the condition of the dependencies it names, and no others")
    func conditions() throws {
        let base = try ComposeFile.parse("""
            services: {web: {image: w, depends_on: {a: {condition: service_healthy},
              b: {condition: service_healthy}}}}
            """)
        func merged(_ web: String) throws -> Set<String>? {
            let over = try ComposeFile.parse("services: {web: \(web)}")
            return ComposeFile.merge([base, over]).services["web"]?.healthyDependsOn
        }
        #expect(try merged("{depends_on: {c: {condition: service_healthy}}}") == ["a", "b", "c"])
        #expect(try merged("{depends_on: [a]}") == ["b"])
        #expect(try merged("{depends_on: {b: {condition: service_started}}}") == ["a"])
        #expect(try merged("{depends_on: !reset []}") == [])
        #expect(try merged("{depends_on: !override {a: {condition: service_healthy}}}") == ["a"])
    }

    @Test("a dependency left out by its profile is not waited for")
    func profiles() throws {
        let file = try ComposeFile.parse("""
            services:
              web: {image: w, depends_on: {db: {condition: service_healthy, required: false}}}
              db: {image: db, profiles: [x]}
            """).selecting(profiles: [])
        #expect(file.services["web"]?.dependsOn == [])
        #expect(file.services["db"] == nil)
    }

    @Test("a later file can drop a healthcheck")
    func reset() throws {
        let base = try ComposeFile.parse("services: {db: {image: db, healthcheck: {test: a}}}")
        let over = try ComposeFile.parse("services: {db: {healthcheck: !reset null}}")
        #expect(ComposeFile.merge([base, over]).services["db"]?.healthcheck == nil)
    }

    @Test("a later file overrides a healthcheck key by key")
    func merge() throws {
        let base = try ComposeFile.parse("services: {db: {image: db, healthcheck: {test: a, retries: 5}}}")
        let over = try ComposeFile.parse("services: {db: {healthcheck: {interval: 2s}}}")
        let check = ComposeFile.merge([base, over]).services["db"]?.healthcheck
        #expect(check?.command == ["/bin/sh", "-c", "a"])
        #expect(check?.retries == 5)
        #expect(check?.interval == .seconds(2))
    }

    @Test("disable and test override each other's file only when they say so")
    func disable() throws {
        func merged(_ first: String, _ second: String) throws -> [String]? {
            let files = try [first, second].map { try ComposeFile.parse("services: {db: {healthcheck: \($0)}}") }
            return ComposeFile.merge(files).services["db"]?.healthcheck?.command
        }
        #expect(try merged("{test: [CMD, a]}", "{disable: false}") == ["a"])
        #expect(try merged("{disable: true}", "{test: [CMD, a]}") == [])
        #expect(try merged("{test: [CMD, a], disable: true}", "{disable: false}") == ["a"])
    }
}
