import ArgumentParser
import MockerKit

struct Stop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Stop one or more running containers"
    )

    @Argument(help: "Container name or ID")
    var containers: [String]

    @Option(name: .shortAndLong, help: "Seconds to wait before killing the container")
    var timeout: Int = 10

    @Option(name: .shortAndLong, help: "Signal to send to the container")
    var signal: String?

    func run() async throws {
        let config = MockerConfig()
        let engine = try ContainerEngine(config: config)

        try await forEachName(containers) { identifier in
            // A container that has already stopped is what was asked for.
            do { _ = try await engine.stop(identifier) } catch MockerError.containerNotRunning {}
            // Docker echoes back exactly what the user provided
            print(identifier)
        }
    }
}
