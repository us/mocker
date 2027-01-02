import Foundation

/// Configuration for creating a new container.
public struct ContainerConfig: Codable, Sendable {
    public var name: String?
    public var image: String
    public var command: [String]
    public var environment: [String: String]
    public var ports: [PortMapping]
    public var volumes: [VolumeMount]
    /// Joined in order: the first carries the default route.
    public var networks: [String]
    public var detach: Bool
    public var interactive: Bool
    public var tty: Bool
    public var labels: [String: String]
    public var workingDir: String?
    public var hostname: String?
    public var restartPolicy: RestartPolicy
    public var user: String?
    public var entrypoint: String?
    public var platform: String?
    public var virtualization: Bool
    public var kernel: String?
    public var dns: [String]
    public var addHost: [String]
    public var privileged: Bool
    public var capAdd: [String]
    public var capDrop: [String]
    public var readOnly: Bool
    public var tmpfs: [String]
    public var shmSize: String?
    public var stopSignal: String
    public var stopTimeout: Int?
    public var memory: String?
    public var cpus: String?
    public var cidfile: String?
    public var rm: Bool
    public var dnsSearch: [String]
    public var dnsOption: [String]
    public var useInit: Bool
    public var ulimits: [String]

    public init(
        name: String? = nil,
        image: String,
        command: [String] = [],
        environment: [String: String] = [:],
        ports: [PortMapping] = [],
        volumes: [VolumeMount] = [],
        networks: [String] = [],
        detach: Bool = false,
        interactive: Bool = false,
        tty: Bool = false,
        labels: [String: String] = [:],
        workingDir: String? = nil,
        hostname: String? = nil,
        restartPolicy: RestartPolicy = .no,
        user: String? = nil,
        entrypoint: String? = nil,
        platform: String? = nil,
        virtualization: Bool = false,
        kernel: String? = nil,
        dns: [String] = [],
        addHost: [String] = [],
        privileged: Bool = false,
        capAdd: [String] = [],
        capDrop: [String] = [],
        readOnly: Bool = false,
        tmpfs: [String] = [],
        shmSize: String? = nil,
        stopSignal: String = "SIGTERM",
        stopTimeout: Int? = nil,
        memory: String? = nil,
        cpus: String? = nil,
        cidfile: String? = nil,
        rm: Bool = false,
        dnsSearch: [String] = [],
        dnsOption: [String] = [],
        useInit: Bool = false,
        ulimits: [String] = []
    ) {
        self.name = name
        self.image = image
        self.command = command
        self.environment = environment
        self.ports = ports
        self.volumes = volumes
        self.networks = networks
        self.detach = detach
        self.interactive = interactive
        self.tty = tty
        self.labels = labels
        self.workingDir = workingDir
        self.hostname = hostname
        self.restartPolicy = restartPolicy
        self.user = user
        self.entrypoint = entrypoint
        self.platform = platform
        self.virtualization = virtualization
        self.kernel = kernel
        self.dns = dns
        self.addHost = addHost
        self.privileged = privileged
        self.capAdd = capAdd
        self.capDrop = capDrop
        self.readOnly = readOnly
        self.tmpfs = tmpfs
        self.shmSize = shmSize
        self.stopSignal = stopSignal
        self.stopTimeout = stopTimeout
        self.memory = memory
        self.cpus = cpus
        self.cidfile = cidfile
        self.rm = rm
        self.dnsSearch = dnsSearch
        self.dnsOption = dnsOption
        self.useInit = useInit
        self.ulimits = ulimits
    }
}

/// Port mapping between host and container.
public struct PortMapping: Codable, Sendable, CustomStringConvertible {
    public var hostPort: UInt16
    public var containerPort: UInt16
    public var portProtocol: PortProtocol
    /// Optional host IP to bind to (e.g. "127.0.0.1"). `nil` means the wildcard `0.0.0.0`.
    public var hostIp: String?

    public init(
        hostPort: UInt16, containerPort: UInt16, portProtocol: PortProtocol = .tcp, hostIp: String? = nil
    ) {
        self.hostPort = hostPort
        self.containerPort = containerPort
        self.portProtocol = portProtocol
        self.hostIp = hostIp
    }

    public var description: String {
        let hostPart = hostIp.map { "\($0):" } ?? ""
        return "\(hostPart)\(hostPort):\(containerPort)/\(portProtocol.rawValue)"
    }

    /// Where the port listens on this machine, as `docker port` prints it.
    public var hostAddress: String {
        "\(hostIp ?? "0.0.0.0"):\(hostPort)"
    }

    /// Parse a port mapping string. Accepts the common Docker/Compose forms:
    ///   "80"                      -> same host and container port
    ///   "8080:80"                 -> explicit host:container
    ///   "8080:80/udp"             -> with protocol
    ///   "127.0.0.1:8080:80"       -> host-ip:host:container (binds only that host IP)
    /// Port ranges (e.g. "8000-8010:9000-9010") are not yet supported and throw.
    /// ponytail: bracketed IPv6 host IPs (`[::1]:8080:80`) aren't parsed; split-on-`:`
    /// only handles IPv4/hostname prefixes. Add a bracket-aware scan if IPv6 is needed.
    public static func parse(_ value: String) throws -> PortMapping {
        let parts = value.split(separator: "/")
        let proto: PortProtocol = parts.count > 1 ? (parts[1] == "udp" ? .udp : .tcp) : .tcp

        let portParts = parts[0].split(separator: ":")
        switch portParts.count {
        case 1:
            // Bare container port. Docker would assign a random host port; mocker maps
            // host == container for predictable, scriptable behaviour.
            guard let port = UInt16(portParts[0]) else {
                throw MockerError.invalidPortMapping(value)
            }
            return PortMapping(hostPort: port, containerPort: port, portProtocol: proto)
        case 2:
            guard let host = UInt16(portParts[0]), let container = UInt16(portParts[1]) else {
                throw MockerError.invalidPortMapping(value)
            }
            return PortMapping(hostPort: host, containerPort: container, portProtocol: proto)
        case 3:
            // portParts[0] is the host IP (e.g. 127.0.0.1); bound explicitly so callers can
            // restrict a published port to loopback rather than the 0.0.0.0 wildcard.
            let hostIp = String(portParts[0])
            guard !hostIp.isEmpty,
                let host = UInt16(portParts[1]), let container = UInt16(portParts[2]) else {
                throw MockerError.invalidPortMapping(value)
            }
            return PortMapping(hostPort: host, containerPort: container, portProtocol: proto, hostIp: hostIp)
        default:
            throw MockerError.invalidPortMapping(value)
        }
    }
}

public enum PortProtocol: String, Codable, Sendable {
    case tcp
    case udp
}

/// Volume mount specification.
public struct VolumeMount: Codable, Equatable, Sendable, CustomStringConvertible {
    public var source: String
    public var destination: String
    public var readOnly: Bool

    public init(source: String, destination: String, readOnly: Bool = false) {
        self.source = source
        self.destination = destination
        self.readOnly = readOnly
    }

    public var description: String {
        var result = "\(source):\(destination)"
        if readOnly { result += ":ro" }
        return result
    }

    /// Parse a volume mount string.
    /// Supported formats:
    /// - `/host/path:/container/path` (bind mount)
    /// - `/host/path:/container/path:ro` (read-only bind mount)
    /// - `name:/container/path` (named volume)
    /// - `/container/path` (anonymous volume)
    public static func parse(_ value: String) throws -> VolumeMount {
        let parts = value.split(separator: ":", maxSplits: 2).map(String.init)

        if parts.count == 1 {
            // Anonymous volume: just a container path
            return VolumeMount(source: "", destination: parts[0], readOnly: false)
        }

        guard parts.count >= 2 else {
            throw MockerError.invalidVolumeMount(value)
        }
        // Docker allows several options here, such as `ro,z`.
        let readOnly = parts.count > 2 && parts[2].split(separator: ",").contains("ro")
        return VolumeMount(source: parts[0], destination: parts[1], readOnly: readOnly)
    }
}

/// A value of `run --mount`, such as `type=bind,source=/src,target=/dst,readonly`.
public enum MountOption: Sendable, Equatable {
    case volume(VolumeMount)
    case tmpfs(String)

    public static func parse(_ value: String) throws -> MountOption {
        func invalid(_ reason: String) -> MockerError {
            .operationFailed("invalid argument \"\(value)\" for --mount: \(reason)")
        }
        var type = "volume"
        var source = ""
        var target = ""
        var readOnly = false
        for field in value.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let key = parts[0].lowercased()
            let text = parts.count == 2 ? parts[1] : nil
            switch (key, text) {
            case ("type", let text?): type = text.lowercased()
            case ("source", let text?), ("src", let text?): source = text
            case ("target", let text?), ("dst", let text?), ("destination", let text?): target = text
            case ("readonly", nil), ("ro", nil), ("readonly", "true"?), ("ro", "true"?), ("readonly", "1"?), ("ro", "1"?):
                readOnly = true
            case ("readonly", "false"?), ("ro", "false"?), ("readonly", "0"?), ("ro", "0"?):
                readOnly = false
            // Docker itself does nothing with it on Linux.
            case ("consistency", _?): break
            default: throw invalid("\"\(field)\" is not supported")
            }
        }
        guard target.hasPrefix("/") else { throw invalid("target must be an absolute path") }
        // It goes on as `source:target`.
        guard !source.contains(":"), !target.contains(":") else { throw invalid("a path cannot contain \":\"") }

        switch type {
        case "bind":
            guard !source.isEmpty else { throw invalid("source is required") }
            let path = URL(fileURLWithPath: source).standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path) else {
                throw invalid("bind source path does not exist: \(path)")
            }
            return .volume(VolumeMount(source: path, destination: target, readOnly: readOnly))
        case "volume":
            guard !source.isEmpty else { throw invalid("a volume without a name is not supported, give it a source") }
            guard !source.contains("/") else { throw invalid("a path as source needs type=bind") }
            return .volume(VolumeMount(source: source, destination: target, readOnly: readOnly))
        case "tmpfs":
            guard source.isEmpty, !readOnly else { throw invalid("a tmpfs has no source and cannot be read only") }
            return .tmpfs(target)
        default:
            throw invalid("type \"\(type)\" is not supported")
        }
    }
}

/// Container restart policy.
public enum RestartPolicy: String, Codable, Sendable {
    case no
    case always
    case onFailure = "on-failure"
    case unlessStopped = "unless-stopped"
}
