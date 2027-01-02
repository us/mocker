import Testing
import Foundation
@testable import MockerKit

@Suite("ContainerEngine Tests")
struct ContainerEngineTests {

    @Test("rm -f on the start of a name removes nothing")
    func testRemoveNeedsTheWholeName() async throws {
        let config = MockerConfig(
            dataRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
        try config.ensureDirectories()
        let store = try ContainerStore(path: config.containersPath)
        try await store.save(ContainerInfo(
            id: "db-prod", name: "db-prod", image: "postgres", state: .exited, status: "", created: Date()))
        let engine = try ContainerEngine(config: config)

        for identifier in ["db", ""] {
            await #expect(throws: MockerError.self) { _ = try await engine.remove(identifier, force: true) }
        }
        #expect(try await store.find("db-prod") != nil)
    }

    @Test("Create throws unsupported error")
    func testCreateUnsupported() async throws {
        let config = MockerConfig()
        try config.ensureDirectories()
        let engine = try ContainerEngine(config: config)
        let containerConfig = ContainerConfig(image: "alpine:latest")

        do {
            _ = try await engine.create(containerConfig)
            #expect(Bool(false), "create should have thrown")
        } catch {
            let msg = "\(error)"
            #expect(msg.contains("not supported"))
        }
    }

    @Test("Pause throws unsupported error")
    func testPauseUnsupported() async throws {
        let config = MockerConfig()
        try config.ensureDirectories()
        let engine = try ContainerEngine(config: config)

        do {
            try await engine.pause("nonexistent")
            #expect(Bool(false), "pause should have thrown")
        } catch let error as MockerError {
            switch error {
            case .containerNotFound:
                break // Expected: container doesn't exist
            case .operationFailed(let msg):
                #expect(msg.contains("not supported"))
            default:
                #expect(Bool(false), "Unexpected error: \(error)")
            }
        }
    }

    @Test("Unpause throws unsupported error")
    func testUnpauseUnsupported() async throws {
        let config = MockerConfig()
        try config.ensureDirectories()
        let engine = try ContainerEngine(config: config)

        do {
            try await engine.unpause("nonexistent")
            #expect(Bool(false), "unpause should have thrown")
        } catch let error as MockerError {
            switch error {
            case .containerNotFound:
                break // Expected
            case .operationFailed(let msg):
                #expect(msg.contains("not supported"))
            default:
                #expect(Bool(false), "Unexpected error: \(error)")
            }
        }
    }

    @Test("Rename throws unsupported error")
    func testRenameUnsupported() async throws {
        let config = MockerConfig()
        try config.ensureDirectories()
        let engine = try ContainerEngine(config: config)

        do {
            try await engine.rename("nonexistent", to: "newname")
            #expect(Bool(false), "rename should have thrown")
        } catch let error as MockerError {
            switch error {
            case .containerNotFound:
                break // Expected
            case .operationFailed(let msg):
                #expect(msg.contains("not supported"))
            default:
                #expect(Bool(false), "Unexpected error: \(error)")
            }
        }
    }

    @Test("ContainerConfig default values")
    func testContainerConfigDefaults() {
        let config = ContainerConfig(image: "nginx:latest")
        #expect(config.image == "nginx:latest")
        #expect(config.command.isEmpty)
        #expect(config.environment.isEmpty)
        #expect(config.ports.isEmpty)
        #expect(config.rm == false)
        #expect(config.cidfile == nil)
        #expect(config.dnsSearch.isEmpty)
        #expect(config.dnsOption.isEmpty)
        #expect(config.interactive == false)
        #expect(config.tty == false)
        #expect(config.virtualization == false)
        #expect(config.kernel == nil)
    }

    @Test("ContainerConfig with all new fields")
    func testContainerConfigNewFields() {
        let config = ContainerConfig(
            image: "alpine",
            interactive: true,
            tty: true,
            virtualization: true,
            kernel: "/tmp/vmlinux",
            memory: "512m",
            cpus: "2",
            cidfile: "/tmp/cid",
            rm: true,
            dnsSearch: ["example.com"],
            dnsOption: ["ndots:5"]
        )
        #expect(config.rm == true)
        #expect(config.cidfile == "/tmp/cid")
        #expect(config.dnsSearch == ["example.com"])
        #expect(config.dnsOption == ["ndots:5"])
        #expect(config.interactive == true)
        #expect(config.tty == true)
        #expect(config.memory == "512m")
        #expect(config.cpus == "2")
        #expect(config.virtualization == true)
        #expect(config.kernel == "/tmp/vmlinux")
    }

    // MARK: - sanitizeCpuCount

    @Test("sanitizeCpuCount with integer string")
    func sanitizeCpuCountInteger() {
        #expect(ContainerEngine.sanitizeCpuCount("2") == "2")
        #expect(ContainerEngine.sanitizeCpuCount("1") == "1")
    }

    @Test("sanitizeCpuCount with fractional value rounds up")
    func sanitizeCpuCountFractional() {
        #expect(ContainerEngine.sanitizeCpuCount("0.50") == "1")
        #expect(ContainerEngine.sanitizeCpuCount("1.5") == "2")
        #expect(ContainerEngine.sanitizeCpuCount("0.25") == "1")
    }

    @Test("sanitizeCpuCount returns nil for zero or sub-1 rounding")
    func sanitizeCpuCountZero() {
        #expect(ContainerEngine.sanitizeCpuCount("0") == nil)
        #expect(ContainerEngine.sanitizeCpuCount("0.0") == nil)
    }

    @Test("sanitizeCpuCount returns nil for invalid input")
    func sanitizeCpuCountInvalid() {
        #expect(ContainerEngine.sanitizeCpuCount("abc") == nil)
        #expect(ContainerEngine.sanitizeCpuCount("") == nil)
    }

    @Test("sanitizeCpuCount with Docker Compose string format")
    func sanitizeCpuCountComposeFormat() {
        #expect(ContainerEngine.sanitizeCpuCount("0.50") == "1")
        #expect(ContainerEngine.sanitizeCpuCount("0.5") == "1")
        #expect(ContainerEngine.sanitizeCpuCount("3") == "3")
    }

    // MARK: - sanitizeMemory

    @Test("sanitizeMemory uppercases Docker-style lowercase suffixes")
    func sanitizeMemoryLowercaseSuffix() {
        // Apple's container CLI only documents uppercase K/M/G/T/P suffixes; mocker's
        // own --help text advertises Docker-style lowercase ("512m, 1g"), so these must
        // be normalized or the flag risks being silently rejected/ignored (#62).
        #expect(ContainerEngine.sanitizeMemory("3g") == "3G")
        #expect(ContainerEngine.sanitizeMemory("512m") == "512M")
        #expect(ContainerEngine.sanitizeMemory("2k") == "2K")
    }

    @Test("sanitizeMemory preserves already-uppercase suffixes")
    func sanitizeMemoryUppercaseSuffix() {
        #expect(ContainerEngine.sanitizeMemory("3G") == "3G")
        #expect(ContainerEngine.sanitizeMemory("512M") == "512M")
    }

    @Test("sanitizeMemory strips a trailing bytes suffix")
    func sanitizeMemoryBytesSuffix() {
        #expect(ContainerEngine.sanitizeMemory("1024b") == "1024")
        #expect(ContainerEngine.sanitizeMemory("1024B") == "1024")
    }

    @Test("sanitizeMemory passes through plain byte counts")
    func sanitizeMemoryPlainBytes() {
        #expect(ContainerEngine.sanitizeMemory("1073741824") == "1073741824")
    }

    @Test("sanitizeMemory takes the two and three letter units Docker takes")
    func sanitizeMemoryLongUnits() {
        #expect(ContainerEngine.sanitizeMemory("512mb") == "512M")
        #expect(ContainerEngine.sanitizeMemory("512MB") == "512M")
        #expect(ContainerEngine.sanitizeMemory("1gb") == "1G")
        #expect(ContainerEngine.sanitizeMemory("1.5 GiB") == "1.5G")
        #expect(ContainerEngine.sanitizeMemory("512b") == "512")
        for refused in ["512mbb", "1e3", "-1", "512i", "5x", "nan"] {
            #expect(ContainerEngine.sanitizeMemory(refused) == nil, "\(refused)")
        }
    }

    @Test("sanitizeMemory returns nil for invalid input")
    func sanitizeMemoryInvalid() {
        #expect(ContainerEngine.sanitizeMemory("abc") == nil)
        #expect(ContainerEngine.sanitizeMemory("") == nil)
        #expect(ContainerEngine.sanitizeMemory("g") == nil)
    }

    @Test("Run arguments emit a normalized -m flag when memory is set")
    func testRunArgumentsIncludeNormalizedMemory() {
        let config = ContainerConfig(image: "alpine", memory: "3g")

        let args = ContainerEngine.buildRunArguments(name: "capped", config: config)

        let idx = args.firstIndex(of: "-m")
        #expect(idx != nil)
        if let idx { #expect(args[idx + 1] == "3G") }
    }

    @Test("An attached run keeps the runtime in the foreground; a normal run detaches")
    func testRunArgumentsAttached() {
        let config = ContainerConfig(image: "alpine", rm: true)

        #expect(ContainerEngine.buildRunArguments(name: "a", config: config).contains("-d"))
        let attached = ContainerEngine.buildRunArguments(name: "a", config: config, attached: true)
        #expect(!attached.contains("-d"))
        #expect(attached.contains("--rm"))
    }

    @Test("A generated name is never one that is taken, also when all pairs are")
    func generatedNames() {
        var taken: Set<String> = []
        for _ in 0..<150 {
            let name = ContainerEngine.generateName(taken: taken)
            #expect(taken.insert(name).inserted)
        }
    }

    @Test("Security and resource options reach the runtime")
    func securityArguments() {
        let config = ContainerConfig(
            image: "alpine", capAdd: ["NET_ADMIN"], capDrop: ["ALL", "MKNOD"], readOnly: true,
            shmSize: "64m", useInit: true, ulimits: ["nofile=1024:2048"])

        let args = ContainerEngine.buildRunArguments(name: "a", config: config).joined(separator: " ")
        #expect(args.contains(
            "--read-only --init --cap-add NET_ADMIN --cap-drop ALL --cap-drop MKNOD "
                + "--ulimit nofile=1024:2048 --shm-size 64M"))

        let unreadable = ContainerConfig(image: "alpine", shmSize: "much")
        #expect(ContainerEngine.buildRunArguments(name: "a", config: unreadable).contains("much"))
    }

    @Test("Run arguments omit -m when memory is unset")
    func testRunArgumentsOmitMemoryWhenUnset() {
        let config = ContainerConfig(image: "alpine")

        let args = ContainerEngine.buildRunArguments(name: "no-limit", config: config)

        #expect(!args.contains("-m"))
    }

    @Test("Run arguments include nested virtualization flags")
    func testRunArgumentsIncludeVirtualizationFlags() {
        let config = ContainerConfig(
            image: "ubuntu:latest",
            command: ["sh", "-c", "dmesg | grep kvm"],
            virtualization: true,
            kernel: "/path/to/kernel"
        )

        let args = ContainerEngine.buildRunArguments(name: "nested-virtualization", config: config)

        #expect(args.contains("--virtualization"))
        #expect(args.contains("--kernel"))
        #expect(args.contains("/path/to/kernel"))
    }

    @Test("A configured network is passed to the runtime")
    func testRunArgumentsNetwork() {
        let config = ContainerConfig(image: "alpine:3.20", networks: ["shared"])

        let args = ContainerEngine.buildRunArguments(name: "joined", config: config)

        // The field was carried on the config but never emitted, so a compose service's
        // `networks:` had no effect on the container at all.
        #expect(args.firstIndex(of: "--network").map { args[$0 + 1] } == "shared")
    }

    @Test("Every network is passed to the runtime, in order")
    func testRunArgumentsSeveralNetworks() {
        let config = ContainerConfig(image: "alpine:3.20", networks: ["front", "back"])

        let args = ContainerEngine.buildRunArguments(name: "joined", config: config)

        // The first becomes eth0 and the default route, so order matters.
        let values = args.indices.filter { args[$0] == "--network" }.map { args[$0 + 1] }
        #expect(values == ["front", "back"])
    }

    @Test("No network flag is emitted when none is configured")
    func testRunArgumentsNoNetwork() {
        let config = ContainerConfig(image: "alpine:3.20")

        #expect(!ContainerEngine.buildRunArguments(name: "solo", config: config).contains("--network"))
    }

    @Test("Run arguments publish TCP ports natively with -p")
    func testRunArgumentsPublishTCPPort() {
        let config = ContainerConfig(
            image: "nginx:alpine",
            ports: [PortMapping(hostPort: 18081, containerPort: 80)]
        )

        let args = ContainerEngine.buildRunArguments(name: "web", config: config)

        let idx = args.firstIndex(of: "-p")
        #expect(idx != nil)
        if let idx { #expect(args[idx + 1] == "18081:80/tcp") }
    }

    @Test("Run arguments publish UDP ports with protocol suffix")
    func testRunArgumentsPublishUDPPort() {
        let config = ContainerConfig(
            image: "coredns",
            ports: [PortMapping(hostPort: 5353, containerPort: 53, portProtocol: .udp)]
        )

        let args = ContainerEngine.buildRunArguments(name: "dns", config: config)

        let idx = args.firstIndex(of: "-p")
        #expect(idx != nil)
        if let idx { #expect(args[idx + 1] == "5353:53/udp") }
    }

    @Test("Run arguments carry the host-IP prefix end-to-end (parse -> config -> -p)")
    func testRunArgumentsPublishHostIP() throws {
        // Full chain: the spec a user types, through PortMapping.parse, into the exact
        // string handed to `container run -p`. Proves #55: the prefix is no longer dropped.
        let config = ContainerConfig(
            image: "nginx:alpine",
            ports: [try PortMapping.parse("127.0.0.1:8080:80")]
        )

        let args = ContainerEngine.buildRunArguments(name: "web", config: config)

        let idx = args.firstIndex(of: "-p")
        #expect(idx != nil)
        if let idx { #expect(args[idx + 1] == "127.0.0.1:8080:80/tcp") }
    }

    @Test("Run arguments omit host IP when unspecified (wildcard bind)")
    func testRunArgumentsNoHostIP() {
        let config = ContainerConfig(
            image: "nginx:alpine",
            ports: [PortMapping(hostPort: 8080, containerPort: 80)]
        )
        let args = ContainerEngine.buildRunArguments(name: "web", config: config)
        let idx = args.firstIndex(of: "-p")
        #expect(idx != nil)
        // No leading IP — a bare host:container preserves the pre-#55 wildcard behavior.
        if let idx { #expect(args[idx + 1] == "8080:80/tcp") }
    }

    @Test("Run arguments omit -p when no ports requested")
    func testRunArgumentsNoPorts() {
        let config = ContainerConfig(image: "alpine")
        let args = ContainerEngine.buildRunArguments(name: "bare", config: config)
        #expect(!args.contains("-p"))
    }

    @Test("Container CLI resolver prefers Homebrew installation")
    func testContainerCLIResolverPrefersHomebrew() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mocker-container-cli-\(UUID().uuidString)")
        let homebrewBin = root.appendingPathComponent("opt/homebrew/bin", isDirectory: true)
        let localBin = root.appendingPathComponent("usr/local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: homebrewBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)

        let homebrewContainer = homebrewBin.appendingPathComponent("container")
        let localContainer = localBin.appendingPathComponent("container")
        FileManager.default.createFile(atPath: homebrewContainer.path, contents: Data())
        FileManager.default.createFile(atPath: localContainer.path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: homebrewContainer.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: localContainer.path)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileManager = RootedFileManager(root: root.path)
        let resolved = ContainerEngine.resolveContainerCLI(fileManager: fileManager, environment: [:])

        #expect(resolved == "/opt/homebrew/bin/container")
    }

    @Test("CLIResolver honors MOCKER_CONTAINER_CLI override")
    func testCLIResolverHonorsEnvOverride() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mocker-cli-override-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let custom = tmp.appendingPathComponent("container")
        FileManager.default.createFile(atPath: custom.path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: custom.path)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let resolved = CLIResolver.resolve(
            fileManager: .default,
            environment: ["MOCKER_CONTAINER_CLI": custom.path]
        )

        #expect(resolved == custom.path)
    }

    @Test("CLIResolver falls back through PATH before well-known locations")
    func testCLIResolverUsesPATH() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mocker-cli-path-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let custom = tmp.appendingPathComponent("container")
        FileManager.default.createFile(atPath: custom.path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: custom.path)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let resolved = CLIResolver.resolve(
            fileManager: .default,
            environment: ["PATH": tmp.path]
        )

        #expect(resolved == custom.path)
    }

    @Test("CLIResolver falls through to final default when nothing matches")
    func testCLIResolverIgnoresMissingOverride() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mocker-cli-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileManager = RootedFileManager(root: root.path)

        let resolved = CLIResolver.resolve(
            fileManager: fileManager,
            environment: [
                "MOCKER_CONTAINER_CLI": "/nonexistent/path/container",
                "PATH": "",
            ]
        )

        #expect(resolved == "/usr/local/bin/container")
    }

    @Test("CLIResolver prefers PATH over fallback locations")
    func testCLIResolverPathBeatsFallback() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mocker-cli-precedence-\(UUID().uuidString)")
        let pathDir = root.appendingPathComponent("custom/bin", isDirectory: true)
        let homebrewBin = root.appendingPathComponent("opt/homebrew/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homebrewBin, withIntermediateDirectories: true)

        for url in [pathDir.appendingPathComponent("container"),
                    homebrewBin.appendingPathComponent("container")] {
            FileManager.default.createFile(atPath: url.path, contents: Data())
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        let fileManager = RootedFileManager(root: root.path)
        let resolved = CLIResolver.resolve(
            fileManager: fileManager,
            environment: ["PATH": "/custom/bin"]
        )

        #expect(resolved == "/custom/bin/container")
    }
}

private final class RootedFileManager: FileManager, @unchecked Sendable {
    private let root: String

    init(root: String) {
        self.root = root
        super.init()
    }

    override func isExecutableFile(atPath path: String) -> Bool {
        super.isExecutableFile(atPath: root + path)
    }

}

/// The store records what mocker last did; after a runtime restart it still said
/// "running", so `mocker start` returned success without starting anything.
@Suite("ContainerEngine live state")
struct ContainerEngineLiveStateTests {
    private func container(_ state: ContainerState) -> ContainerInfo {
        ContainerInfo(id: "abc123", name: "web", image: "redis:7", state: state, status: "", created: Date())
    }

    @Test("A stored running container the runtime no longer runs reads as exited")
    func staleRunningBecomesExited() {
        #expect(ContainerEngine.reconciled(container(.running), liveIDs: []).state == .exited)
    }

    @Test("A container the runtime runs reads as running whatever the store says")
    func liveContainerIsRunning() {
        #expect(ContainerEngine.reconciled(container(.exited), liveIDs: ["web"]).state == .running)
        #expect(ContainerEngine.reconciled(container(.created), liveIDs: ["abc123"]).state == .running)
    }

    @Test("The listing's header line is not taken for a container")
    func parsesListing() {
        let output = "ID   IMAGE  OS\nweb  redis  linux\n"
        #expect(ContainerEngine.parseLSOutput(output) == ["web"])
    }
}

@Suite("Lines of a log")
struct LogLinesTests {
    @Test("blank lines stay, the end of the last line is none")
    func blankLines() {
        #expect(ContainerEngine.logLines("a\n\nb\n") == ["a", "", "b"])
        #expect(ContainerEngine.logLines("a\nb") == ["a", "b"])
        #expect(ContainerEngine.logLines("").isEmpty)
    }
}
