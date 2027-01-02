import ArgumentParser
import MockerKit

struct Restart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Restart one or more containers"
    )

    @Argument(help: "Container name or ID")
    var containers: [String]

    @Option(name: .shortAndLong, help: "Seconds to wait before killing the container")
    var timeout: Int?

    @Option(name: .shortAndLong, help: "Signal to send to the container")
    var signal: String?

    func run() async throws {
        let config = MockerConfig()
        let engine = try ContainerEngine(config: config)

        for identifier in containers {
            // Like Docker, restarting a stopped container just starts it.
            do {
                _ = try await engine.stop(identifier, timeout: timeout, signal: signal)
            } catch MockerError.containerNotRunning {}
            _ = try await engine.start(identifier)
            print(identifier)
        }
    }
}
