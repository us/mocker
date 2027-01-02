import MockerKit
import Testing
@testable import Mocker

@Suite("--format and --filter of the lists")
struct ListFormatTests {
    private let containers = [
        ContainerInfo(
            id: "web", name: "web", image: "nginx", state: .running, status: "Up", created: .now,
            labels: ["b": "2", "a": "1"]),
        ContainerInfo(id: "web-db", name: "web-db", image: "postgres", state: .exited, status: "Exited", created: .now),
        ContainerInfo(id: "cache", name: "cache", image: "redis", state: .running, status: "Up", created: .now),
    ]

    private func lines(_ format: String) throws -> [String] {
        try ContainerLs.parse([]).options.formatted(containers, format)
    }

    private func names(_ filters: String...) throws -> [String] {
        try ContainerLs.parse(filters.flatMap { ["--filter", $0] }).options.filtered(containers).map(\.name)
    }

    @Test("json gives one object a line")
    func json() throws {
        let first = try #require(try lines("json").first)
        #expect(first.hasPrefix("{\"Command\":\"\"") && first.contains("\"Names\":\"web\""))
        #expect(try lines("json").count == 3)
        #expect(try lines("{{json .Labels}}").first == "\"a=1,b=2\"")
    }

    @Test("a tab may be written as in a shell, and spaces inside the braces")
    func escapes() throws {
        #expect(try lines(#"{{ .Names }}\t{{.Image}}"#).first == "web\tnginx")
    }

    @Test("table puts headings over the columns")
    func table() throws {
        #expect(try lines(#"table {{.ID}}\t{{.Names}}"#) == [
            "CONTAINER ID   NAMES    ",
            "web            web      ",
            "web-db         web-db   ",
            "cache          cache    ",
        ])
    }

    @Test("an unknown field or action is refused, in an empty list too")
    func unknown() throws {
        #expect(throws: GoTemplateError.self) { try lines("{{.Nmaes}}") }
        #expect(throws: GoTemplateError.self) { try lines("{{.Label \"a\"}}") }
        #expect(throws: GoTemplateError.self) { try ContainerLs.parse([]).options.formatted([], "{{.Nmaes}}") }
    }

    @Test("a name filter is a regular expression")
    func name() throws {
        #expect(try names("name=web") == ["web", "web-db"])
        #expect(try names("name=^web$") == ["web"])
        #expect(try names("name=^/web$") == ["web"])
        #expect(try names("name=^[^w]") == ["cache"])
        #expect(try names("name=[") == [])
    }

    @Test("filters of one kind widen, of two kinds narrow, labels must all match")
    func several() throws {
        #expect(try names("name=^web$", "name=cache") == ["web", "cache"])
        #expect(try names("status=running", "status=exited").count == 3)
        #expect(try names("name=web", "status=exited") == ["web-db"])
        #expect(try names("label=a=1", "label=b") == ["web"])
        #expect(try names("label=a=1", "label=c") == [])
    }
}
