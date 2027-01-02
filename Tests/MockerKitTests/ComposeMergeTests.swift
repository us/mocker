import Foundation
import Testing
@testable import MockerKit

@Suite("Compose merge and common keys")
struct ComposeMergeTests {
    private func merged(_ files: String...) throws -> ComposeService {
        try ComposeFile.merge(files.map { try ComposeFile.parse($0) }).services["web"]!
    }

    /// Writes `files` into a folder of its own, loads `compose.yaml` and reads the env files.
    private func load(_ files: [String: String]) throws -> ComposeFile {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, content) in files {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        var file = try ComposeFile.load(from: folder.appendingPathComponent("compose.yaml").path, projectDir: folder)
        try file.resolveEnvFiles(projectDir: folder)
        return file
    }

    /// Taken from the release before these keys were read: a changed hash recreates containers.
    @Test("a plain service keeps its config hash")
    func plainHash() throws {
        let service = try merged("""
            services:
              web:
                image: nginx:1.27
                command: nginx -g daemon
                ports: ["8080:80"]
                environment: [A=1]
                volumes: ["data:/data"]
            volumes: {data: {}}
            """)
        #expect(ComposeService.hash(of: service) == "sha256:3773ac6b7477c7d8d1b98329d85e32ab5712a1b9fdfe1e276a4a2019da294fbb")
    }

    @Test("a second file adds to volumes, ports, networks and depends_on")
    func joined() throws {
        let web = try merged("""
            services:
              web:
                image: app
                volumes: ["data:/var/lib/data", "./a:/etc/app"]
                ports: ["8080:80", "53:53/udp"]
                networks: [front]
                depends_on: [db]
                environment: {A: "1", B: "2"}
                labels: [one=1]
                command: [serve, --slow]
            """, """
            services:
              web:
                volumes: ["./b:/etc/app", "cache:/cache"]
                ports: [{target: 80, published: 8080}, "9090:90"]
                networks: [back, front]
                depends_on: {cache: {condition: service_started}}
                environment: [B=3]
                labels: {two: "2"}
                command: [serve]
            """)
        #expect(web.volumes == ["data:/var/lib/data", "./b:/etc/app", "cache:/cache"])
        #expect(web.ports == ["8080:80", "53:53/udp", "9090:90"])
        #expect(web.networks == ["front", "back"])
        #expect(web.dependsOn == ["db", "cache"])
        #expect(web.environment == ["A": "1", "B": "3"])
        #expect(web.labels == ["one": "1", "two": "2"])
        #expect(web.command == ["serve"])
        #expect(web.image == "app")
    }

    @Test("an override with only build.args keeps the build folder")
    func buildArgs() throws {
        let web = try merged(
            "services: {web: {build: {context: ./app, target: dev, args: {A: 1, B: 2}}}}",
            "services: {web: {build: {args: [B=3]}}}")
        #expect(web.build == ComposeBuild(context: "./app", target: "dev", args: ["A": "1", "B": "3"]))
    }

    @Test("!reset empties a key and !override replaces it")
    func tags() throws {
        let web = try merged("""
            services:
              web: {image: app, ports: ["80:80"], volumes: ["a:/a"], environment: {A: "1"}, command: [x]}
            """, """
            services:
              web:
                ports: !override ["81:81"]
                volumes: !reset []
                environment: !reset {}
                command: !reset null
            """)
        #expect(web.ports == ["81:81"])
        #expect(web.volumes == [])
        #expect(web.environment == [:])
        #expect(web.command == [])
        #expect(throws: MockerError.self) {
            try ComposeFile.parse("services: {web: {environment: {A: !reset null}}}")
        }
    }

    @Test("env_file: later files win, environment wins over them, and they may use .env")
    func envFiles() throws {
        let file = try load([
            ".env": "HOST=db\nSHARED=dotenv\nEMPTY_ME=x\n",
            "one.env": "A=1\nB=1\nURL=pg://${HOST}/$A\nSHARED\n",
            "conf/two.env": "B=2\nC=2\n",
            "compose.yaml": """
                services:
                  web:
                    image: app
                    env_file:
                      - one.env
                      - path: conf/two.env
                      - path: none.env
                        required: false
                    environment: [C=3, HOST, UNSET_ANYWHERE_x, EMPTY_ME=]
                """,
        ])
        #expect(file.services["web"]!.environment == [
            "A": "1", "B": "2", "C": "3", "URL": "pg://db/1", "SHARED": "dotenv", "HOST": "db", "EMPTY_ME": "",
        ])
    }

    @Test("a missing env_file is an error that names it")
    func missingEnvFile() throws {
        let file = try load(["compose.yaml": "services: {web: {image: app, env_file: gone.env}}"])
        #expect {
            try file.checkEnvFiles()
        } throws: { "\($0)".contains("gone.env") }
    }

    @Test("an included file's env_file is read from its own folder with its own .env")
    func includedEnvFile() throws {
        let file = try load([
            "compose.yaml": "include: [sub/compose.yaml]",
            "sub/.env": "WHO=sub\n",
            "sub/web.env": "NAME=${WHO}\n",
            "sub/compose.yaml": "services: {web: {image: app, env_file: web.env}}",
        ])
        #expect(file.services["web"]!.environment == ["NAME": "sub"])
    }

    @Test("a string command is split as a shell does")
    func words() throws {
        #expect(ComposeService.shellWords(#"sh -c "a  b""#) == ["sh", "-c", "a  b"])
        #expect(ComposeService.shellWords(#"echo 'a "b" \n' c\ d "e\"f" """#)
            == ["echo", #"a "b" \n"#, "c d", #"e"f"#, ""])
        #expect(ComposeService.shellWords("  a\n b  ") == ["a", "b"])
        #expect(ComposeService.shellWords(#"sh -c "a b"#) == nil)
        #expect(throws: MockerError.self) { try ComposeFile.parse(#"services: {web: {entrypoint: "a 'b"}}"#) }
    }

    @Test("long form ports become the short form, and user enters the hash")
    func portsAndUser() throws {
        let web = try merged("""
            services:
              web:
                ports:
                  - {target: 80, published: "8080"}
                  - {target: 53, published: 5353, protocol: udp, host_ip: 127.0.0.1}
                  - {target: 90}
                  - {target: 91, host_ip: 127.0.0.1}
                user: 1000
            """)
        #expect(web.ports == ["8080:80", "127.0.0.1:5353:53/udp", "90", "127.0.0.1:91:91"])
        #expect(web.user == "1000")
        var other = web
        other.user = nil
        #expect(ComposeService.hash(of: web) != ComposeService.hash(of: other))
    }

    @Test("an empty or null command or entrypoint empties the earlier one", arguments: ["[]", ""])
    func emptied(value: String) throws {
        let web = try merged(
            "services: {web: {image: app, command: [a], entrypoint: [b]}}",
            "services:\n  web:\n    command: \(value)\n    entrypoint: \(value)\n")
        #expect(web.command.isEmpty && web.entrypoint.isEmpty)
    }

    @Test("env_file format raw keeps a value as written, another format is refused")
    func rawEnvFile() throws {
        let file = try load([
            "a.env": "# no\nPASS=a$b\nQ='x' # y\n",
            "compose.yaml": "services: {web: {image: app, env_file: [{path: a.env, format: raw}]}}",
        ])
        #expect(file.services["web"]?.environment == ["PASS": "a$b", "Q": "'x' # y"])
        #expect(throws: MockerError.self) {
            try ComposeFile.parse("services: {web: {image: app, env_file: [{path: a.env, format: yaml}]}}")
        }
    }

    @Test("an env_file may use the values of environment")
    func envFileSeesEnvironment() throws {
        let file = try load([
            "a.env": "URL=pg://$HOST\n",
            "compose.yaml": "services: {web: {image: app, env_file: a.env, environment: {HOST: db}}}",
        ])
        #expect(file.services["web"]?.environment == ["HOST": "db", "URL": "pg://db"])
    }

    @Test("a dependency keeps required: false unless a later file says otherwise", arguments: [
        ("{db: {condition: service_healthy}}", true),
        ("{db: {required: true}}", false),
        ("[db]", false),
    ])
    func requiredByField(override: String, optional: Bool) throws {
        let web = try merged(
            "services: {web: {image: app, depends_on: {db: {required: false}}}}",
            "services: {web: {depends_on: \(override)}}")
        #expect(web.optionalDependsOn.contains("db") == optional)
    }

    @Test("capabilities add up, init and a limit of the same name are replaced")
    func securityKeys() throws {
        let web = try merged(
            "services: {web: {image: app, cap_add: [A, B], cap_drop: [ALL], init: true, ulimits: {nofile: 1, nproc: 2}}}",
            "services: {web: {cap_add: [B, C], cap_drop: !reset [], init: false, ulimits: {nofile: {soft: 3, hard: 4}}}}")
        #expect(web.capAdd == ["A", "B", "C"])
        #expect(web.capDrop == [])
        #expect(web.useInit == false)
        #expect(web.ulimits == ["nofile": "3:4", "nproc": "2"])
        #expect(throws: MockerError.self) {
            try ComposeFile.parse("services: {web: {image: app, ulimits: {nofile: {soft: 3}}}}")
        }
    }
}
