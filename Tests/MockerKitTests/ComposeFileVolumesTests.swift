import Foundation
import Testing
@testable import MockerKit

/// A volume entry is mounted, refused or named on stderr. It never just disappears: a
/// database would then write into the container and lose its data at the next recreate.
@Suite("Compose volume entries")
struct ComposeFileVolumesTests {
    private func file(_ entries: String, top: String = "volumes: {data: }") throws -> ComposeFile {
        try ComposeFile.parse("services:\n  db:\n    image: postgres:15\n    volumes:\n\(entries)\n\(top)\n")
    }

    private func db(_ entries: String) throws -> ComposeService {
        try #require(try file(entries).services["db"])
    }

    @Test("The long form is the same mount and the same hash as the short form", arguments: [
        ("{type: volume, source: data, target: /d}", "data:/d"),
        ("{type: volume, source: data, target: /d, read_only: true, volume: {nocopy: true}}", "data:/d:ro"),
        ("{type: bind, source: ./conf, target: /c, bind: {create_host_path: true}}", "./conf:/c"),
        ("{type: bind, source: conf, target: /c}", "./conf:/c"),
        ("{type: bind, source: /etc/hosts, target: /h, read_only: true}", "/etc/hosts:/h:ro"),
        ("{type: bind, source: ~/conf, target: /c}", "~/conf:/c"),
        ("{type: volume, target: /cache, read_only: true}", "/cache"),
    ])
    func longForm(long: String, short: String) throws {
        let fromLong = try db("      - \(long)")
        let fromShort = try db("      - \"\(short)\"")
        #expect(fromLong.volumes == [short])
        #expect(ComposeService.hash(of: fromLong) == ComposeService.hash(of: fromShort))
    }

    @Test("The hash of a plain service never changes: every user's containers would be recreated")
    func literalHash() throws {
        #expect(ComposeService.hash(of: try db("      - data:/d")) == "sha256:1d3b497ca84d1222db079a18a5ba443e242644212b188ae7d717431d174f281b")
    }

    @Test("An entry that would mix up or lose data stops up, but not parsing", arguments: [
        "{type: volume, source: data}",
        "{source: data, target: /d}",
        "{type: bind, target: /d}",
        "{type: bind, source: , target: /d}",
        "{type: bind, source: \"\", target: /d}",
        "{type: volume, source: data, target: /d, volume: {subpath: a}}",
        "{type: bind, source: \"/a:b\", target: /d}",
        "${NOT_SET_ANYWHERE}:/d",
        "${NOT_SET_ANYWHERE}:/d:ro",
    ])
    func refused(entry: String) throws {
        let dir = try ComposeTestHelpers.makeProjectDir()
        let compose = try ComposeFile.load(
            content: "services:\n  db:\n    image: postgres:15\n    volumes:\n      - \(entry)\nvolumes: {data: }\n",
            projectDir: dir)
        #expect(compose.services["db"]?.volumes == [])
        #expect { try compose.validateVolumes() } throws: { $0.localizedDescription.contains("service \"db\"") }
    }

    @Test("What is left out is named", arguments: [
        ("{type: tmpfs, target: /t}", "tmpfs"),
        ("{type: image, source: alpine, target: /i}", "image"),
        ("/cache", "/cache"),
        ("{type: volume, target: /cache}", "/cache"),
    ])
    func warned(entry: String, word: String) throws {
        let compose = try file("      - \(entry)")
        try compose.validateVolumes()
        #expect(compose.volumeWarnings.count == 1)
        #expect(compose.volumeWarnings.first?.contains(word) == true)
        #expect(compose.volumeWarnings.first?.contains("db") == true)
    }

    @Test("A volume the file does not declare is an error that names both")
    func undeclared() throws {
        let compose = try file("      - data:/d", top: "")
        #expect { try compose.validateVolumes() } throws: {
            $0.localizedDescription.contains("service \"db\" refers to undefined volume data")
        }
    }

    @Test("Everything else passes without a warning", arguments: ["data:/d", "/etc:/e", "./x:/x", "x/y:/x", "~/x:/x"])
    func passes(entry: String) throws {
        let compose = try file("      - \(entry)")
        try compose.validateVolumes()
        #expect(compose.volumeWarnings.isEmpty)
    }

    @Test("An external volume, or one that another file declares, passes")
    func declaredElsewhere() throws {
        try file("      - data:/d", top: "volumes: {data: {external: true}}").validateVolumes()
        let overlay = try ComposeFile.parse("volumes: {data: }")
        try ComposeFile.merge([file("      - data:/d", top: ""), overlay]).validateVolumes()
    }

    @Test("Errors and warnings survive a second file")
    func merged() throws {
        let base = try file("      - {type: tmpfs, target: /t}\n      - {type: bind, target: /d}")
        let overlay = try ComposeFile.parse("services: {db: {image: \"postgres:16\"}}")
        let compose = ComposeFile.merge([base, overlay])
        #expect(compose.volumeWarnings.count == 1)
        #expect(throws: MockerError.self) { try compose.validateVolumes() }
    }

    @Test("A second file that replaces the volumes replaces their errors too")
    func overlayReplacesErrors() throws {
        let base = try file("      - {type: bind, source: \"\", target: /d}")
        try ComposeFile.merge([base, file("      - /etc:/d")]).validateVolumes()
    }

    @Test("Only the requested services are checked")
    func filtered() throws {
        let compose = try ComposeFile.parse("""
            services:
              web: {image: nginx}
              db: {image: postgres, volumes: ["data:/d"]}
            """)
        try compose.filtering(services: ["web"]).validateVolumes()
        #expect(throws: MockerError.self) { try compose.validateVolumes() }
    }
}
