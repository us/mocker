import Foundation

/// Runtime information about a container.
public struct ContainerInfo: Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var image: String
    public var state: ContainerState
    public var status: String
    public var created: Date
    public var ports: [PortMapping]
    public var labels: [String: String]
    public var command: String
    public var pid: Int?
    /// Container IP address assigned by vmnet (Apple Containerization).
    public var networkAddress: String
    /// IPv4 address on each network the container joined, keyed by network name.
    /// `nil` on records written before multi-network support.
    public var networkAddresses: [String: String]?
    /// Memory limit in bytes reported by the runtime (`configuration.resources.memoryInBytes`).
    /// `nil` when the container has no explicit limit (runtime default).
    public var memoryBytes: UInt64?
    /// Started detached with `--rm`: the runtime deletes it when it exits, and so does mocker.
    public var rm: Bool?

    public init(
        id: String,
        name: String,
        image: String,
        state: ContainerState,
        status: String,
        created: Date,
        ports: [PortMapping] = [],
        labels: [String: String] = [:],
        command: String = "",
        pid: Int? = nil,
        networkAddress: String = "",
        networkAddresses: [String: String]? = nil,
        memoryBytes: UInt64? = nil
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.status = status
        self.created = created
        self.ports = ports
        self.labels = labels
        self.command = command
        self.pid = pid
        self.networkAddress = networkAddress
        self.networkAddresses = networkAddresses
        self.memoryBytes = memoryBytes
    }

    /// Formatted creation time relative to now.
    public var createdAgo: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: created, relativeTo: Date())
    }
}
