import ArgumentParser
import Foundation
import MockerKit

struct Remove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rm",
        abstract: "Remove one or more containers"
    )

    @Argument(help: "Container name or ID")
    var containers: [String]

    @Flag(name: .shortAndLong, help: "Force remove running containers")
    var force = false

    @Flag(name: .shortAndLong, help: "Remove the specified link")
    var link = false

    @Flag(name: .shortAndLong, help: "Remove anonymous volumes associated with the container")
    var volumes = false

    func run() async throws {
        let config = MockerConfig()
        let engine = try ContainerEngine(config: config)

        try await forEachName(containers) { identifier in
            do {
                _ = try await engine.remove(identifier, force: force)
            } catch let error as MockerError where force {
                // As in Docker, no failure. Said all the same: the runtime may have one that mocker did not make.
                guard case .containerNotFound = error else { throw error }
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                return
            }
            // Docker echoes back exactly what the user provided
            print(identifier)
        }
    }
}
