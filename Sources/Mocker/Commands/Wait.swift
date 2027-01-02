import ArgumentParser
import MockerKit
import Foundation

struct Wait: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Block until one or more containers stop (the runtime gives no exit code)"
    )

    @Argument(help: "Container name or ID")
    var containers: [String]

    func run() async throws {
        let config = MockerConfig()
        let engine = try ContainerEngine(config: config)

        try await forEachName(containers) { identifier in
            // Poll until the container is no longer running
            while try await engine.inspect(identifier).state == .running {
                try await Task.sleep(nanoseconds: 500_000_000) // 0.5s
            }
            // Docker prints the exit code here. `container inspect` has none, and a made up 0
            // would tell a script that a failed job passed.
            throw MockerError.operationFailed("\(identifier) has stopped, but the runtime gives no exit code")
        }
    }
}
