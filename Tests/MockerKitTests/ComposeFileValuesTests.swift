import Foundation
import Testing
@testable import MockerKit

/// Values that were read as something else without a word.
@Suite("Compose file values")
struct ComposeFileValuesTests {
    private func service(_ body: String) throws -> ComposeService {
        let yaml = "services:\n  web:\n    image: alpine\n" + body
        return try #require(try ComposeFile.parse(yaml).services["web"])
    }

    @Test("A port without quotes is not read as a number of base 60")
    func basePorts() throws {
        #expect(try service("    ports:\n      - 53:53\n      - 22:22\n      - 8080:80\n      - 9000\n").ports
            == ["53:53", "22:22", "8080:80", "9000"])
        #expect(try service("    environment: {AT: 12:30, LAP: 1:30.5, N: 10, F: 1.5, E: 1e3, D: .5}\n").environment
            == ["AT": "12:30", "LAP": "1:30.5", "N": "10", "F": "1.5", "E": "1000.0", "D": "0.5"])
    }

    @Test("A number in a command list does not drop the command")
    func numbersInCommand() throws {
        let web = try service("    command: [sleep, 3600]\n    entrypoint: [nice, -n, 5]\n")
        #expect(web.command == ["sleep", "3600"])
        #expect(web.entrypoint == ["nice", "-n", "5"])
    }

    @Test("Labels are read as a map with any value and as a list")
    func labels() throws {
        #expect(try service("    labels: {port: 8080, on: true, empty: }\n").labels
            == ["port": "8080", "on": "true", "empty": ""])
        #expect(try service("    labels: [\"a=b=c\", bare]\n").labels == ["a": "b=c", "bare": ""])
    }

    @Test("A key without a value is inherited, or not set at all")
    func inherited() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "T_KEY=from file\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let file = dir.appendingPathComponent("compose.yaml")
        try """
            services:
              web:
                build: {context: ., args: {T_KEY: , T_MISSING: , C: d}}
                environment:
                  T_KEY:
                  T_MISSING:
                  A: b
            """.write(to: file, atomically: true, encoding: .utf8)
        let web = try #require(try ComposeFile.load(from: file.path, projectDir: dir).services["web"])
        #expect(web.environment == ["T_KEY": "from file", "A": "b"])
        #expect(web.build?.args == ["T_KEY": "from file", "C": "d"])
    }

    @Test("A read-only mount stays read-only next to other options", arguments: ["ro", "ro,z", "Z,ro"])
    func readOnly(options: String) throws {
        #expect(try VolumeMount.parse("/a:/b:\(options)").readOnly)
        #expect(try !VolumeMount.parse("/a:/b:rw,z").readOnly)
    }
}
