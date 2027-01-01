import Foundation
import Testing
@testable import Mocker

@Suite("Project name of a folder that gives none")
struct ComposeProjectNameCLITests {
    private func load(_ compose: String) throws -> (project: String, image: String?) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("Проекты")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let file = folder.appendingPathComponent("compose.yaml")
        try compose.write(to: file, atomically: true, encoding: .utf8)
        let loaded = try ComposeOptions.parse(["-f", file.path]).loadCompose()
        return (loaded.projectName, loaded.0.services["web"]?.image)
    }

    @Test("The file's own name is used, also inside the file")
    func nameInFile() throws {
        let loaded = try load("name: shop\nservices:\n  web:\n    image: ${COMPOSE_PROJECT_NAME}-web\n")
        #expect(loaded.project == "shop")
        #expect(loaded.image == "shop-web")
    }

    @Test("No name, or one built from the missing name, stops the command", arguments: ["", "name: ${COMPOSE_PROJECT_NAME}\n"])
    func noName(top: String) {
        #expect(throws: (any Error).self) { try load(top + "services:\n  web:\n    image: web\n") }
    }
}
