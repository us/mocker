import ArgumentParser
import MockerKit

struct NetworkCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "network",
        abstract: "Manage networks",
        subcommands: [
            NetworkCreate.self,
            NetworkList.self,
            NetworkRemove.self,
            NetworkInspect.self,
            NetworkConnect.self,
            NetworkDisconnect.self,
            NetworkPrune.self,
        ]
    )
}

struct NetworkCreate: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create a network"
    )

    @Argument(help: "Network name")
    var name: String

    @Option(name: .shortAndLong, help: "Driver to manage the network")
    var driver: String = "bridge"

    @Option(name: .long, help: "Subnet in CIDR format")
    var subnet: String?

    @Option(name: .long, help: "Gateway for the subnet")
    var gateway: String?

    @Flag(name: .long, help: "Enable manual container attachment")
    var attachable = false

    @Option(name: .customLong("aux-address"), parsing: .singleValue, help: "Auxiliary IPv4 or IPv6 addresses used by Network driver")
    var auxAddress: [String] = []

    @Option(name: .customLong("config-from"), help: "The network from which to copy the configuration")
    var configFrom: String?

    @Flag(name: .customLong("config-only"), help: "Create a configuration only network")
    var configOnly = false

    @Flag(name: .long, help: "Create swarm routing-mesh network")
    var ingress = false

    @Flag(name: .long, help: "Restrict external access to the network")
    var `internal` = false

    @Option(name: .customLong("ip-range"), parsing: .singleValue, help: "Allocate container ip from a sub-range")
    var ipRange: [String] = []

    @Option(name: .customLong("ipam-driver"), help: "IP Address Management Driver")
    var ipamDriver: String?

    @Option(name: .customLong("ipam-opt"), parsing: .singleValue, help: "Set IPAM driver specific options")
    var ipamOpt: [String] = []

    @Flag(name: .long, help: "Enable or disable IPv4")
    var ipv4 = false

    @Flag(name: .long, help: "Enable or disable IPv6")
    var ipv6 = false

    @Option(name: .long, parsing: .singleValue, help: "Set metadata on a network")
    var label: [String] = []

    @Option(name: [.customShort("o"), .long], parsing: .singleValue, help: "Set driver specific options")
    var opt: [String] = []

    @Option(name: .long, help: "Control the network's scope")
    var scope: String?

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if !auxAddress.isEmpty { ignored.append("--aux-address") }
        if configFrom != nil { ignored.append("--config-from") }
        if configOnly { ignored.append("--config-only") }
        if ingress { ignored.append("--ingress") }
        if `internal` { ignored.append("--internal") }
        if !ipRange.isEmpty { ignored.append("--ip-range") }
        if ipamDriver != nil { ignored.append("--ipam-driver") }
        if !ipamOpt.isEmpty { ignored.append("--ipam-opt") }
        if ipv6 { ignored.append("--ipv6") }
        if !label.isEmpty { ignored.append("--label") }
        if !opt.isEmpty { ignored.append("--opt") }
        if scope != nil { ignored.append("--scope") }
        return ignored
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        let config = MockerConfig()
        try config.ensureDirectories()
        let manager = try NetworkManager(config: config)
        let network = try await manager.create(name: name, driver: driver, subnet: subnet, gateway: gateway)
        print(network.id)
    }
}

struct NetworkList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ls",
        abstract: "List networks"
    )

    @Option(name: .shortAndLong, parsing: .singleValue, help: "Filter output based on conditions provided")
    var filter: [String] = []

    @Option(name: .long, help: "Format output using a custom template")
    var format: String?

    @Flag(name: .shortAndLong, help: "Only display network IDs")
    var quiet = false

    @Flag(name: .customLong("no-trunc"), help: "Don't truncate output")
    var noTrunc = false

    func run() async throws {
        let config = MockerConfig()
        let manager = try NetworkManager(config: config)
        var networks = try await manager.list()

        for (key, values) in try ListFilter.grouped(filter, supported: ["name", "driver", "id"]) {
            switch key {
            case "name": networks = networks.filter { n in values.contains { ListFilter.name(n.name, matches: $0) } }
            case "driver": networks = networks.filter { values.contains($0.driver) }
            case "id": networks = networks.filter { n in values.contains { n.id.hasPrefix($0) } }
            default: break  // unreachable: `parse` rejected every other key
            }
        }

        if quiet {
            for n in networks { print(n.id) }
            return
        }

        if let format, format != "table" {
            let records = networks.map { ["ID": $0.id, "Name": $0.name, "Driver": $0.driver, "Scope": "local"] }
            let headings = ["ID": "Network ID", "Name": "Name", "Driver": "Driver", "Scope": "Scope"]
            for line in try ListFormat.lines(format, records: records, headings: headings) { print(line) }
            return
        }

        let headers = ["Network ID", "Name", "Driver", "Scope"]
        TableFormatter.print(headers: headers, rows: networks.map(Self.row))
    }

    /// The ID is whole with and without `--no-trunc`: it is the network's name, and no command
    /// finds a network by the first 12 letters of it.
    static func row(_ network: NetworkInfo) -> [String] {
        [network.id, network.name, network.driver, "local"]
    }
}

struct NetworkRemove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rm",
        abstract: "Remove one or more networks"
    )

    @Flag(name: .shortAndLong, help: "Do not error if the network does not exist")
    var force = false

    @Argument(help: "Network names")
    var networks: [String]

    func run() async throws {
        let config = MockerConfig()
        let manager = try NetworkManager(config: config)
        for name in networks {
            let network = try await manager.remove(name)
            print(network.name)
        }
    }
}

struct NetworkInspect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "inspect",
        abstract: "Display detailed information on one or more networks"
    )

    @Option(name: .shortAndLong, help: "Format output using the given Go template")
    var format: String?

    @Argument(help: "Network name or ID")
    var names: [String]

    func run() async throws {
        let config = MockerConfig()
        try config.ensureDirectories()
        let manager = try NetworkManager(config: config)
        let results = try await inspectNetworks(targets: names, manager: manager)
        try InspectFormat.emitArray(results, format: format)
    }
}

struct NetworkConnect: AsyncParsableCommand, IgnoresOptions {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: "Connect a container to a network"
    )

    @Argument(help: "Network name")
    var network: String

    @Argument(help: "Container name or ID")
    var container: String

    @Option(name: .long, parsing: .singleValue, help: "Add network-scoped alias for the container")
    var alias: [String] = []

    @Option(name: .customLong("driver-opt"), parsing: .singleValue, help: "Driver options for the network")
    var driverOpt: [String] = []

    @Option(name: .customLong("gw-priority"), help: "Gateway priority for the container")
    var gwPriority: Int?

    @Option(name: .long, help: "IPv4 address")
    var ip: String?

    @Option(name: .long, help: "IPv6 address")
    var ip6: String?

    @Option(name: .long, parsing: .singleValue, help: "Add link to another container")
    var link: [String] = []

    @Option(name: .customLong("link-local-ip"), parsing: .singleValue, help: "Add a link-local address for the container")
    var linkLocalIp: [String] = []

    var ignoredOptions: [String] {
        var ignored: [String] = []
        if !alias.isEmpty { ignored.append("--alias") }
        if !driverOpt.isEmpty { ignored.append("--driver-opt") }
        if gwPriority != nil { ignored.append("--gw-priority") }
        if ip != nil { ignored.append("--ip") }
        if ip6 != nil { ignored.append("--ip6") }
        if !link.isEmpty { ignored.append("--link") }
        if !linkLocalIp.isEmpty { ignored.append("--link-local-ip") }
        return ignored
    }

    func run() async throws {
        warnAboutIgnoredOptions()
        let config = MockerConfig()
        let manager = try NetworkManager(config: config)
        try await manager.connect(container: container, network: network)
    }
}

struct NetworkPrune: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prune",
        abstract: "Remove all unused networks"
    )

    @Flag(name: .shortAndLong, help: "Do not prompt for confirmation")
    var force = false

    @Option(name: .long, parsing: .singleValue, help: "Provide filter values")
    var filter: [String] = []

    func run() async throws {
        // Pruning more than the filter asks for would delete networks the user meant to keep.
        guard filter.isEmpty else {
            throw MockerError.operationFailed("network prune --filter is not supported")
        }
        if !force {
            print("WARNING! This will remove all custom networks not used by at least one container.")
            print("Are you sure you want to continue? [y/N] ", terminator: "")
            guard let answer = readLine(), answer.lowercased() == "y" else {
                print("Cancelled.")
                return
            }
        }

        let config = MockerConfig()
        let manager = try NetworkManager(config: config)
        let removed = try await manager.prune()
        print("Deleted \(removed.count) networks")
    }
}

struct NetworkDisconnect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "disconnect",
        abstract: "Disconnect a container from a network"
    )

    @Flag(name: .shortAndLong, help: "Force the container to disconnect from a network")
    var force = false

    @Argument(help: "Network name")
    var network: String

    @Argument(help: "Container name or ID")
    var container: String

    func run() async throws {
        let config = MockerConfig()
        let manager = try NetworkManager(config: config)
        try await manager.disconnect(container: container, network: network)
    }
}
