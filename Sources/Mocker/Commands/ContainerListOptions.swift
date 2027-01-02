import ArgumentParser
import MockerKit

struct ContainerListOptions: ParsableArguments {
    @Flag(name: .shortAndLong, help: "Show all containers (default shows just running)")
    var all = false

    @Flag(name: .shortAndLong, help: "Only display container IDs")
    var quiet = false

    @Option(name: .shortAndLong, parsing: .singleValue, help: "Filter output based on conditions provided")
    var filter: [String] = []

    @Option(name: .long, help: "Format output using a custom template")
    var format: String?

    @Flag(name: .customLong("no-trunc"), help: "Accepted for Docker compatibility; container IDs are always whole")
    var noTrunc = false

    @Option(name: [.customShort("n"), .long], help: "Show n last created containers (includes all states)")
    var last: Int?

    @Flag(name: .shortAndLong, help: "Show the latest created container (includes all states)")
    var latest = false

    @Flag(name: .shortAndLong, help: "Display total file sizes")
    var size = false

    func render() async throws {
        // --size is accepted for Docker compatibility but is a no-op; ContainerInfo
        // carries no size data. Add a SIZE column when the engine reports disk usage.
        let config = MockerConfig()
        let engine = try ContainerEngine(config: config)
        // --latest / --last include all states regardless of --all (matches Docker).
        let includeAll = all || latest || last != nil
        // `ancestor=` compares images, not the text they were started with, so only that
        // filter pays for a listing.
        let images = filter.contains { $0.hasPrefix("ancestor=") }
            ? try await ImageManager(config: config).list(enrich: false) : []
        var containers = try filtered(try await engine.list(all: includeAll), images: images)

        if latest {
            containers = Array(containers.prefix(1))
        } else if let last, last >= 0 {
            containers = Array(containers.prefix(last))
        }

        if quiet {
            for container in containers {
                print(container.id)
            }
            return
        }

        if let format, format != "table" {
            for line in try formatted(containers, format) { print(line) }
            return
        }

        let headers = ["Container ID", "Image", "Command", "Created", "Status", "Ports", "Names"]
        let rows = containers.map { c in
            [
                c.id,
                c.image,
                c.command.isEmpty ? "" : "\"\(c.command)\"",
                c.createdAgo,
                c.status,
                c.ports.map(\.description).joined(separator: ", "),
                c.name,
            ]
        }
        TableFormatter.print(headers: headers, rows: rows)
    }

    func formatted(_ containers: [ContainerInfo], _ format: String) throws -> [String] {
        try ListFormat.lines(format, records: containers.map { c in
            [
                "ID": c.id, "Image": c.image, "Command": c.command, "CreatedAt": c.createdAgo,
                "RunningFor": c.createdAgo, "Status": c.status, "State": c.state.displayString, "Names": c.name,
                "Ports": c.ports.map(\.description).joined(separator: ", "),
                "Labels": c.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","),
            ]
        }, headings: [
            "ID": "Container ID", "Image": "Image", "Command": "Command", "CreatedAt": "Created At",
            "RunningFor": "Created", "Status": "Status", "State": "State", "Names": "Names",
            "Ports": "Ports", "Labels": "Labels",
        ])
    }

    /// Apply Docker-style `--filter` predicates. Pure; safe to unit-test.
    /// - Parameter images: the local images, which `ancestor=` resolves both sides against.
    func filtered(_ containers: [ContainerInfo], images: [ImageInfo] = []) throws -> [ContainerInfo] {
        var containers = containers
        for (key, values) in try ListFilter.grouped(filter, supported: ["name", "status", "id", "label", "ancestor"]) {
            switch key {
            case "name":
                containers = containers.filter { c in values.contains { ListFilter.name(c.name, matches: $0) } }
            case "status":
                containers = containers.filter { values.contains($0.state.rawValue) }
            case "id":
                containers = containers.filter { c in values.contains { c.id.hasPrefix($0) } }
            case "label":
                containers = containers.filter { c in values.allSatisfy { ListFilter.labels(c.labels, match: $0) } }
            case "ancestor":
                containers = containers.filter { c in
                    values.contains { ImageManager.isAncestor($0, of: c.image, in: images) }
                }
            default:
                break  // unreachable: `parse` rejected every other key
            }
        }
        return containers
    }
}
