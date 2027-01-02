import Foundation

/// A service's `healthcheck`, as the file has it: a later file overrides it key by key.
/// The runtime runs no checks, so mocker does, and only while `up` waits for a dependency.
public struct ComposeHealthcheck: Sendable, Equatable {
    /// What runs in the container. Empty: `NONE`.
    var test: [String]?
    /// Apart from `test`, so that a later file can switch the check off and on again.
    var disable: Bool?
    var interval: Duration?
    var timeout: Duration?
    var startPeriod: Duration?
    var startInterval: Duration?
    var retries: Int?

    var command: [String] { disable == true ? [] : test ?? [] }

    init(_ dict: [String: Any], service: String) throws {
        func invalid(_ what: String) -> MockerError {
            .composeParseError("service \"\(service)\": invalid healthcheck \(what)")
        }
        /// An empty variable leaves the key unset.
        func value(_ key: String) -> String? {
            dict[key].flatMap { $0 is NSNull || "\($0)".isEmpty ? nil : "\($0)" }
        }
        func time(_ key: String) throws -> Duration? {
            guard let text = value(key) else { return nil }
            guard let duration = Self.duration(text) else { throw invalid("\(key) \"\(text)\"") }
            // As Docker, 0 stands for the default.
            return duration > .zero ? duration : nil
        }
        interval = try time("interval")
        timeout = try time("timeout")
        startPeriod = try time("start_period")
        startInterval = try time("start_interval")
        if let text = value("retries") {
            guard let count = Int(text), count >= 0 else { throw invalid("retries \"\(text)\"") }
            retries = count > 0 ? count : nil
        }

        if let list = dict["test"] as? [Any], let kind = list.first {
            let arguments = list.dropFirst().map { "\($0)" }
            switch "\(kind)" {
            case "NONE": test = []
            case "CMD" where !arguments.isEmpty: test = arguments
            case "CMD-SHELL" where arguments.count == 1: test = ["/bin/sh", "-c", arguments[0]]
            default: throw invalid("test, it starts with NONE, CMD or CMD-SHELL and its command")
            }
        } else if let line = dict["test"] as? String, !line.isEmpty {
            test = ["/bin/sh", "-c", line]
        }
        disable = ComposeFile.bool(dict["disable"])
    }

    func merged(with other: ComposeHealthcheck) -> ComposeHealthcheck {
        var result = self
        result.test = other.test ?? test
        result.disable = other.disable ?? disable
        result.interval = other.interval ?? interval
        result.timeout = other.timeout ?? timeout
        result.startPeriod = other.startPeriod ?? startPeriod
        result.startInterval = other.startInterval ?? startInterval
        result.retries = other.retries ?? retries
        return result
    }

    /// A duration as Compose writes it: `500ms`, `1m30s`, `1.5h`.
    static func duration(_ text: String) -> Duration? {
        if text == "0" { return .zero }
        let units = ["ns": 1e-9, "us": 1e-6, "µs": 1e-6, "ms": 1e-3, "s": 1, "m": 60, "h": 3600]
        var rest = text[...]
        var seconds = 0.0
        while !rest.isEmpty {
            let number = rest.prefix { $0.isNumber || $0 == "." }
            rest = rest.dropFirst(number.count)
            let unit = rest.prefix { !($0.isNumber || $0 == ".") }
            rest = rest.dropFirst(unit.count)
            guard let value = Double(number), let factor = units[String(unit)] else { return nil }
            seconds += value * factor
        }
        return text.isEmpty ? nil : .seconds(seconds)
    }
}

extension ComposeOrchestrator {
    /// Returns once every `service_healthy` dependency of `service` is healthy, with their names.
    /// Throws for one that cannot get there, unless it is `required: false`. One without a
    /// healthcheck is not waited for.
    /// - Parameter healthy: dependencies that an earlier call has already seen healthy.
    @discardableResult
    public func waitForDependencies(
        of service: ComposeService, in composeFile: ComposeFile, healthy: Set<String> = []
    ) async throws -> Set<String> {
        let pending = service.dependsOn.sorted().filter {
            service.healthyDependsOn.contains($0) && !healthy.contains($0) && composeFile.services[$0] != nil
        }
        guard !pending.isEmpty else { return [] }
        // A check may reach another service by its name.
        await injectServiceHostnames()
        var passed: Set<String> = []
        for name in pending {
            guard let dependency = composeFile.services[name] else { continue }
            guard dependency.healthcheck?.command.isEmpty == false else {
                FileHandle.standardError.write(Data((
                    "WARNING: \(service.name) starts without waiting for \(name), which has no healthcheck "
                        + "in the Compose file (the image's HEALTHCHECK is not read)\n").utf8))
                continue
            }
            do {
                try await waitUntilHealthy(dependency)
                passed.insert(name)
            } catch let error where service.optionalDependsOn.contains(name) {
                FileHandle.standardError.write(Data(
                    "WARNING: optional dependency \(name): \(error.localizedDescription)\n".utf8))
            }
        }
        return passed
    }

    private func waitUntilHealthy(_ service: ComposeService) async throws {
        let container = "\(projectName)-\(service.name)-1"
        func failed(_ why: String) -> MockerError {
            .operationFailed("dependency failed to start: container \(container) \(why)")
        }
        guard let check = service.healthcheck else { return }
        let interval = check.interval ?? .seconds(30)
        let startPeriod = check.startPeriod ?? .zero
        let began = ContinuousClock.now
        var failures = 0
        var first = true
        while true {
            guard try await engine.inspect(container).state == .running else { throw failed("exited") }
            if await Self.passes(check.command, in: container, timeout: check.timeout ?? .seconds(30)) { return }
            let starting = ContinuousClock.now - began < startPeriod
            // The first try is made at once, ahead of Docker's first one, so it does not count.
            if !first && !starting {
                failures += 1
                if failures >= check.retries ?? 3 { throw failed("is unhealthy") }
            }
            first = false
            try await Task.sleep(for: starting ? check.startInterval ?? .seconds(5) : interval)
        }
    }

    /// Whether `command` ends with 0 in the container within `timeout`.
    private static func passes(_ command: [String], in containerID: String, timeout: Duration) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CLIResolver.resolve())
        process.arguments = ["exec", containerID] + command
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let (statuses, ended) = AsyncStream.makeStream(of: Int32.self)
        process.terminationHandler = {
            ended.yield($0.terminationStatus)
            ended.finish()
        }
        let began = ContinuousClock.now
        do {
            try process.run()
        } catch {
            return false
        }
        let pid = process.processIdentifier
        // `container exec` passes SIGTERM on to the command; SIGKILL ends a client that stays.
        let killer = Task {
            try await Task.sleep(for: timeout)
            kill(pid, SIGTERM)
            try await Task.sleep(for: .seconds(1))
            kill(pid, SIGKILL)
        }
        defer { killer.cancel() }
        for await status in statuses {
            return status == 0 && ContinuousClock.now - began < timeout
        }
        return false
    }
}
