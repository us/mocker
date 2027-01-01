import Foundation
import Testing
@testable import MockerKit

/// The expected values are what `docker compose config` (5.1.1) prints for the same input.
@Suite("Variables in a Compose file")
struct ComposeFileVariablesTests {
    private static let shell = [
        "HOSTV": "host", "EMPTYV": "", "NUMV": "1.10", "COLONV": "a: b #c", "DOLLARV": "x$HOSTV",
    ]

    @Test("Every form gives what Docker gives", arguments: [
        ("$HOSTV", "host"), ("${HOSTV}", "host"), ("$HOSTV-x", "host-x"), ("$NOV", ""), ("${NOV}", ""),
        ("$$HOSTV", "$HOSTV"), ("$${HOSTV}", "${HOSTV}"), ("$$$HOSTV", "$host"), ("$$$$", "$$"),
        ("${EMPTYV:-d}", "d"), ("${EMPTYV-d}", ""), ("${NOV-d}", "d"), ("${NOV:-d}", "d"), ("${NOV:-}", ""),
        ("${NOV:-${HOSTV}}", "host"), ("${NOV:-a${HOSTV}b}", "ahostb"), ("${NOV:-${NOV2:-deep}}", "deep"),
        ("${NOV:-$HOSTV}", "host"), ("${NOV:-$$x}", "$x"), ("${NOV:-a:-b}", "a:-b"), ("${NOV:-a}b}", "ab}"),
        ("${HOSTV:+r}", "r"), ("${HOSTV+r}", "r"), ("${NOV:+r}", ""), ("${NOV+r}", ""),
        ("${EMPTYV:+r}", ""), ("${EMPTYV+r}", "r"), ("${HOSTV:+${NUMV}}", "1.10"),
        ("${EMPTYV?msg}", ""), ("${HOSTV:?msg}", "host"), ("${HOSTV:-${NOV:?msg}}", "host"),
        ("${DOLLARV}", "x$HOSTV"), ("${COLONV}", "a: b #c"), ("${HOST-V}", "V"),
        ("cost $5", "cost $5"), ("end$", "end$"), ("a $ b", "a $ b"), ("$(date)", "$(date)"),
        ("${NOV:-http://h:80/?a=b}", "http://h:80/?a=b"), ("${NOV-a:?b}", "a:?b"),
        ("${NOV:-{\"a\":1}}", "{\"a\":1}"), ("${HOSTV:-{x}}", "host"), ("${NOV:-a{b}", "a{b"),
        ("${NOV:-a{b} tail", "a{b tail"), ("${HOSTV:-a{b} and ${HOSTV}", "host"), ("é$HOSTV\r\n", "éhost\r\n"),
    ])
    func forms(input: String, expected: String) throws {
        var variables = ComposeVariables(fixed: Self.shell)
        #expect(try variables.expand(input) == expected)
    }

    @Test("A missing required variable and a broken form are errors", arguments: [
        ("${NOV:?msg}", "required variable NOV is missing a value: msg"),
        ("${NOV?msg}", "required variable NOV is missing a value: msg"),
        ("${NOV?}", "required variable NOV is missing a value"),
        ("${NOV:?need ${HOSTV}}", "required variable NOV is missing a value: need host"),
        ("${EMPTYV:?msg}", "required variable EMPTYV is missing a value: msg"),
        ("${}", "a ${...} that"), ("${1A}", "a ${...} that"), ("${HOSTV", "a ${...} that"),
        ("${HOSTV!x}", "a ${...} that"), ("${ HOSTV }", "a ${...} that"), ("${HOSTV} ${NOV", "a ${...} that"),
        ("${NOV:-a{b} and ${HOSTV}", "a ${...} that"), ("${NOV:-${HOSTV}", "a ${...} that"),
    ])
    func errors(input: String, message: String) {
        var variables = ComposeVariables(fixed: Self.shell)
        #expect { try variables.expand(input) } throws: {
            ($0 as? ComposeVariables.Problem)?.text.hasPrefix(message) == true
        }
    }

    @Test("An env file is read as Docker reads it, with either line end", arguments: ["\n", "\r\n"])
    func envFile(lineEnd: String) throws {
        let lines = [
            "\u{FEFF}A=1", "export B=2", "C=", "D=v # comment", "E=\"q # in\" # c", "F='s $A'", #"G="x\ny""#,
            "H=$A-${B}", "I=\"d$A\"", "J=a#b", "K = sp", "L: yam", "N=${NOPE:-z}", "O=$HOSTV", "P", "Q=\"it's\"",
            "R='a\"b'", "S=a=b", "T=#x", #"U="a\"b""#, "V=it's", #"W=a\nb"#, #"X="a\$b""#, "Y=pa$$w", "Z=pa$nope",
            "AA=cost $5", "AB= 'sq' # c", #"AC='a\nb'"#, "HOSTV=file", "AE=$HOSTV", "AF=\"\"", #"AH="a\tb\\c""#,
            #"AI='it\'s'"#, #"AJ="a\qb""#, "AK=\"one", "two\" # c", "# note=1", "", "  AL=http://h:80/?a=b", "AL2=1", "AL2=2",
        ]
        let expected = [
            "A": "1", "B": "2", "C": "", "D": "v", "E": "q # in", "F": "s $A", "G": "x\ny", "H": "1-2", "I": "d1",
            "J": "a#b", "K": "sp", "L": "yam", "N": "z", "O": "host", "Q": "it's", "R": "a\"b", "S": "a=b", "T": "#x",
            "U": "a\"b", "V": "it's", "W": "a\\nb", "X": "a$b", "Y": "pa$w", "Z": "pa", "AA": "cost $5", "AB": "sq",
            "AC": "a\\nb", "HOSTV": "file", "AE": "host", "AF": "", "AH": "a\tb\\c", "AI": "it's", "AJ": "a\\qb",
            "AK": "one\ntwo", "AL": "http://h:80/?a=b", "AL2": "2",
        ]
        var variables = ComposeVariables(fixed: Self.shell)
        try variables.read(envFile: lines.joined(separator: lineEnd))
        for key in Set(expected.keys).union(variables.fromFiles.keys).sorted() {
            #expect(variables.fromFiles[key] == expected[key], "\(key)")
        }
        #expect(variables.unset == ["nope"])
    }

    @Test("An env value that cannot be read is an error that does not print it", arguments: [
        "PW=\"secret\nB=1", "PW=secret${x", "PW=secret${1}", "PW='secret's'\nB=1",
    ])
    func brokenEnvFile(content: String) {
        var variables = ComposeVariables(fixed: [:])
        #expect { try variables.read(envFile: content) } throws: {
            $0.localizedDescription.contains("PW") && !$0.localizedDescription.contains("secret")
        }
    }

    @Test("An env file keeps the message of a required variable, and ignores what follows a quote")
    func envFileRequired() throws {
        var variables = ComposeVariables(fixed: [:])
        #expect { try variables.read(envFile: "URL=${HOST:?set HOST}") } throws: {
            $0.localizedDescription.contains("URL in the env file: required variable HOST is missing a value: set HOST")
        }
        try variables.read(envFile: "A='a' b\nB=\"b\"c # it's\nC='c' # it's\nD=d")
        #expect(variables.fromFiles["A"] == "a")
        #expect(variables.fromFiles["C"] == "c")
        #expect(variables.fromFiles["D"] == "d")
    }

    @Test("An included file sees the env of the file above it, which wins over its own")
    func includes() throws {
        let environment = "environment: {A: \"${T_A-none}\", B: \"${T_B-none}\", D: \"${T_D-none}\", E: \"${T_E-none}\"}"
        let dir = try ComposeTestHelpers.makeProjectDir([
            .file("compose.yaml", "include: [{path: sub/c.yaml, env_file: custom.env}]\nservices: {top: {image: x, \(environment)}}\n"),
            .file(".env", "T_A=parent\n"),
            .file("sub/custom.env", "T_A=child\nT_B=child$T_A\nT_D=child\n"),
            .file("sub/c.yaml", "include: [deep/d.yaml]\nservices: {mid: {image: x, \(environment)}}\n"),
            .file("sub/deep/.env", "T_D=deep\nT_E=deep\n"),
            .file("sub/deep/d.yaml", "services: {low: {image: x, \(environment)}}\n"),
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let services = try ComposeFile.load(from: dir.appendingPathComponent("compose.yaml").path, projectDir: dir).services
        #expect(services["top"]?.environment == ["A": "parent", "B": "none", "D": "none", "E": "none"])
        #expect(services["mid"]?.environment == ["A": "parent", "B": "childparent", "D": "child", "E": "none"])
        #expect(services["low"]?.environment == ["A": "parent", "B": "childparent", "D": "child", "E": "deep"])
    }

    private func load(_ service: String, env: String = "", top: String = "") throws -> ComposeFile {
        let dir = try ComposeTestHelpers.makeProjectDir([.file(".env", env)])
        defer { try? FileManager.default.removeItem(at: dir) }
        return try ComposeFile.load(content: "services:\n  db:\n\(service)\n\(top)", projectDir: dir)
    }

    @Test("A value cannot change the file around it, and keys and comments are left alone")
    func afterYAML() throws {
        let compose = try load("""
                # ${T_NOT_SET:?in a comment}
                image: postgres:15
                environment:
                  COLON: ${T_COLON}
                  VERSION: ${T_VERSION}
                  YES: ${T_YES}
                  EMPTY: ${T_EMPTY}
                  ${T_YES}: key
            """, env: "T_COLON='a: b #c'\nT_VERSION=1.10\nT_YES=yes\nT_EMPTY=\n")
        #expect(compose.services["db"]?.environment == [
            "COLON": "a: b #c", "VERSION": "1.10", "YES": "yes", "EMPTY": "", "${T_YES}": "key",
        ])
        #expect(compose.unsetVariables.isEmpty)
    }

    @Test("A missing required variable names its place and stops the load")
    func required() {
        #expect { try load("    image: x\n    environment: {POSTGRES_PASSWORD: \"${T_NOT_SET:?set it}\"}") } throws: {
            $0.localizedDescription.contains(
                "services.db.environment.POSTGRES_PASSWORD: required variable T_NOT_SET is missing a value: set it")
        }
    }

    @Test("Numbers and booleans from variables keep working")
    func typed() throws {
        let compose = try load("""
                image: x
                cpus: ${T_CPUS}
                pids_limit: ${T_PIDS}
                ports: ["${T_PORT}:80"]
                volumes:
                  - {type: volume, source: data, target: /d, read_only: "${T_YES}"}
                deploy: {restart_policy: {condition: any, max_attempts: "${T_PIDS}"}}
            """, env: "T_CPUS=0.5\nT_PIDS=7\nT_PORT=8080\nT_YES=true\nT_NO=false\n",
            top: "volumes:\n  data: {external: \"${T_NO}\"}\n  other: {external: \"${T_YES}\"}\n")
        let service = try #require(compose.services["db"])
        #expect(service.cpus == "0.5")
        #expect(service.pidsLimit == 7)
        #expect(service.ports == ["8080:80"])
        #expect(service.volumes == ["data:/d:ro"])
        #expect(service.restartPolicyMaxAttempts == 7)
        #expect(compose.volumes["data"]?.external == false)
        #expect(compose.volumes["other"]?.external == true)
    }

    @Test("A field whose variable is empty is not set, and the variable is reported")
    func emptyFields() throws {
        let compose = try load("""
                image: ${T_NOT_SET}
                build: {context: "${T_NOT_SET}", dockerfile: "${T_NOT_SET}", target: "${T_NOT_SET}"}
                hostname: ${T_NOT_SET}
                platform: ${T_NOT_SET}
                mem_limit: ${T_NOT_SET}
            """)
        let service = try #require(compose.services["db"])
        #expect(service.image == nil)
        #expect(service.build == ComposeBuild(context: "."))
        #expect(service.hostname == nil)
        #expect(service.platform == nil)
        #expect(service.memLimit == nil)
        #expect(compose.unsetVariables == ["T_NOT_SET"])
        #expect(ComposeFile.merge([ComposeFile(), compose]).unsetVariables == ["T_NOT_SET"])
    }
}
