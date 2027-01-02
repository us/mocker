import ArgumentParser
import MockerKit

struct ContainerPrune: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prune",
        abstract: "Remove all stopped containers"
    )

    @Option(name: .long, parsing: .singleValue, help: "Provide filter values (e.g. \"until=<timestamp>\")")
    var filter: [String] = []

    @Flag(name: .shortAndLong, help: "Do not prompt for confirmation")
    var force = false

    func run() async throws {
        // Pruning more than the filter asks for would delete containers the user meant to keep.
        guard filter.isEmpty else {
            throw MockerError.operationFailed("container prune --filter is not supported")
        }
        if !force {
            print("WARNING! This will remove all stopped containers.")
            print("Are you sure you want to continue? [y/N] ", terminator: "")
            guard let answer = readLine(), answer.lowercased() == "y" else {
                print("Cancelled.")
                return
            }
        }
        try await Self.prune(ContainerEngine(config: MockerConfig()))
        // The runtime does not say how much disk a container held.
        print("Total reclaimed space: 0B")
    }

    /// Remove the stopped containers and list them, for `system prune` too.
    static func prune(_ engine: ContainerEngine) async throws {
        var deleted: [String] = []
        let stopped = try await engine.list(all: true).filter { !$0.state.isActive }
        // Listed also when one of them fails.
        defer { SystemPrune.report("Deleted Containers:", deleted) }
        try await forEachName(stopped.map(\.id)) { id in
            deleted.append(try await engine.remove(id).name)
        }
    }
}
