import Foundation
import Testing
@testable import MockerKit

/// A command acts only on the container that was named: a container's ID is its name in
/// Apple's runtime, so matching the start of an ID would match the start of a name.
@Suite("Container lookup")
struct ContainerStoreTests {
    private func store(_ containers: (id: String, name: String)...) async throws -> ContainerStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ContainerStore(path: dir.path)
        for c in containers {
            try await store.save(ContainerInfo(
                id: c.id, name: c.name, image: "alpine", state: .running, status: "Up", created: Date()))
        }
        return store
    }

    @Test("The start of a name, or an empty text, finds nothing")
    func startOfName() async throws {
        let store = try await store(("db-prod", "db-prod"))
        #expect(try await store.find("db") == nil)
        #expect(try await store.find("") == nil)
    }

    @Test("The exact name wins beside a longer one")
    func exactName() async throws {
        let store = try await store(("db-prod", "db-prod"), ("db", "db"))
        #expect(try await store.find("db")?.name == "db")
        #expect(try await store.find("db-prod")?.name == "db-prod")
    }

    @Test("A container renamed by v0.1.9 is found by its new name and by its exact ID")
    func renamed() async throws {
        let store = try await store(("web", "site"))
        #expect(try await store.find("site")?.id == "web")
        #expect(try await store.find("web")?.name == "site")
    }

    @Test("A name beats another container's ID")
    func nameBeforeID() async throws {
        let store = try await store(("web", "old"), ("web2", "web"))
        #expect(try await store.find("web")?.id == "web2")
    }
}
