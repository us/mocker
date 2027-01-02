import Foundation
import Testing
@testable import MockerKit

/// The built `mocker` run as a person runs it, against a stand-in runtime and an empty home
/// folder. What a command removes, prints and ends with is decided in the command itself.
@Suite("Commands against a stand-in runtime")
struct FakeRuntimeCLITests {
    private struct Result {
        let code: Int32
        let out: String
        let err: String
    }

    /// A home folder of its own, and a runtime with one file in `live` for each running container.
    private struct Machine {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var folder: URL { root.appendingPathComponent("shop") }
        private var live: URL { root.appendingPathComponent("live") }
        private var store: ContainerStore {
            get throws { try ContainerStore(path: MockerConfig(dataRoot: root.path + "/.mocker").containersPath) }
        }

        init() throws {
            for dir in [live, all, folder] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let network = #"{"id":"shop-with-a-long-name_default","config":{"mode":"nat"}}"#
            let volumes = #"{"id":"data"},{"id":"data-old"},{"id":"cache"}"#
            try """
                #!/bin/sh
                cd '\(live.path)'
                echo "$*" >> ../calls
                case "$1" in
                  logs|kill|delete) [ -e ../refuse ] && { echo "Error: runtime says no to $1" >&2; exit 1; } ;;
                esac
                case "$1" in
                  ls) if [ "$2" = --all ]; then
                        sep=; printf '['
                        for name in $(ls ../all); do printf '%s{"id":"%s",%s}' "$sep" "$name" "$(cat "../all/$name")"; sep=,; done
                        printf ']'
                      else echo ID; ls; fi ;;
                  inspect) [ -e ../foreign ] ;;
                  logs) if [ -e ../together ]; then
                          touch "../seen-$2"
                          [ -e ../seen-shop-db-1 ] && [ -e ../seen-shop-web-1 ] && rm -f ./shop-*
                          [ "$(grep -c '^logs' ../calls)" -lt 20 ] || { rm -f ./shop-*; touch ../gave-up; }
                        fi
                        printf 'one\\n\\nthree\\n' ;;
                  network)
                    if [ "$2" = create ]; then
                      for name; do :; done
                      printf ',{"id":"%s","config":{"mode":"nat"}}' "$name" >> ../networks
                    else
                      echo '[\(network)'"$(cat ../networks 2>/dev/null)]"
                    fi ;;
                  volume)
                    if [ "$2" = create ]; then
                      for name; do :; done
                      printf ',{"id":"%s"}' "$name" >> ../volumes
                    else
                      echo '[\(volumes)'"$(cat ../volumes 2>/dev/null)]"
                    fi ;;
                  start) [ -e ../broken-start ] && { echo 'Error: no such kernel' >&2; exit 1; }; touch "./$2" ;;
                  stop) [ -e ../stuck ] && exit 1; [ "$3" != BOGUS ] || { echo "Error: invalid signal BOGUS" >&2; exit 1; }; shift; for name; do rm -f "./$name"; done ;;
                  delete) [ -e ../stuck ] && exit 1; [ ! -e ../vanishes ] || rm -f ../.mocker/containers/"$(cat ../vanishes)".json; shift; for name; do rm -f "./$name" "../all/$name"; done ;;
                  kill) [ "$3" != KILL ] || rm -f "./$4" ;;
                  build) echo built; [ ! -e ../broken-build ] ;;
                  run)
                    [ -e ../interrupt ] && { kill -INT $PPID; sleep 1; }
                    printf '%s\\n' "$@" > ../run-args
                    [ "$3" = "$(cat ../broken-run 2>/dev/null)" ] && { echo 'Error: no such kernel' >&2; exit 1; }
                    [ -e "../exits-$3" ] || touch "./$3"; echo '"configuration":{}' > "../all/$3"; echo "$3" ;;
                  create) echo '"configuration":{}' > "../all/$3"; echo "$3" ;;
                  exec) [ "$6" != tee ] || cat >/dev/null; [ -e ../lenient ] && exit 0
                    [ "$2" = -i ] && exit 1
                    [ -e ../slow-exec ] && exec sleep 5
                    [ -e ../forgets ] && { rm -f ../.mocker/containers/*.json; exit 1; }
                    n=$(cat ../tries 2>/dev/null || echo 0); echo $((n+1)) > ../tries
                    [ "$n" -ge "$(cat ../failing 2>/dev/null || echo 0)" ] ;;
                  *) [ -e ../lenient ] ;;
                esac
                """.write(to: root.appendingPathComponent("container"), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("container").path)
        }

        /// The runtime refuses every `logs`, `kill` and `delete` from now on.
        func refuse() throws { try Data().write(to: root.appendingPathComponent("refuse")) }

        /// A container the runtime has: running, or stopped but not yet deleted.
        private var all: URL { root.appendingPathComponent("all") }

        /// A directory volume, and a stopped container of the runtime that mounts it.
        func mountVolume(_ volume: String, into name: String) throws {
            let data = root.appendingPathComponent(".mocker/volumes/\(volume)/_data")
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            try "\"configuration\":{\"mounts\":[{\"source\":\"\(data.path)\"}]}"
                .write(to: all.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        /// Every name a new container could get is taken in the runtime, by one mocker did not make.
        func takeAllNames() throws { try Data().write(to: root.appendingPathComponent("foreign")) }

        /// A container mocker has on record; `service` makes it one of the Compose project `shop`.
        func add(_ name: String, service: String? = nil, running: Bool = true, port: String? = nil,
                 address: String = "", labels extra: [String: String] = [:]) async throws {
            let labels = service.map { ["com.mocker.compose.project": "shop", "com.mocker.compose.service": $0] }
            try await store.save(ContainerInfo(
                id: name, name: name, image: "alpine", state: running ? .running : .exited, status: "", created: .now,
                ports: port.map { [try PortMapping.parse($0)] } ?? [],
                labels: (labels ?? [:]).merging(extra) { _, new in new }, networkAddress: address))
            try #""configuration":{}"#.write(to: all.appendingPathComponent(name), atomically: true, encoding: .utf8)
            if running { try Data().write(to: live.appendingPathComponent(name)) }
        }

        func compose(_ yaml: String) throws {
            try yaml.write(to: folder.appendingPathComponent("compose.yaml"), atomically: true, encoding: .utf8)
        }

        /// What the last `container run` was given.
        var runArguments: [String] {
            get throws {
                try String(contentsOf: root.appendingPathComponent("run-args"), encoding: .utf8)
                    .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
            }
        }

        func dockerfile() throws {
            try "FROM alpine\n".write(to: folder.appendingPathComponent("Dockerfile"), atomically: true, encoding: .utf8)
        }

        /// The runtime loses a container behind mocker's back.
        func forget(_ name: String) throws {
            try FileManager.default.removeItem(at: all.appendingPathComponent(name))
        }

        var running: Set<String> {
            get throws { Set(try FileManager.default.contentsOfDirectory(atPath: live.path)) }
        }

        /// The ID the image of this name has from now on; else that of the service `web`.
        func image(_ id: String, name: String = "shop-web:latest") throws {
            let store = root.path + "/.mocker/oci-store"
            try FileManager.default.createDirectory(atPath: store, withIntermediateDirectories: true)
            let digest = "sha256:" + String(repeating: id, count: 64 / id.count + 1).prefix(64)
            try """
                {"\(name)":{"mediaType":"application/vnd.oci.image.index.v1+json","digest":"\(digest)","size":1}}
                """.write(toFile: store + "/state.json", atomically: true, encoding: .utf8)
        }

        /// The first `count` commands run in a container fail.
        func failExec(_ count: Int) throws {
            try "\(count)".write(to: root.appendingPathComponent("failing"), atomically: true, encoding: .utf8)
        }

        /// A command run in a container takes 5 seconds, and then succeeds.
        func slowExec() throws { try Data().write(to: root.appendingPathComponent("slow-exec")) }

        /// The first command run in a container loses mocker's records, so the next inspect fails.
        func forgetOnExec() throws { try Data().write(to: root.appendingPathComponent("forgets")) }

        /// A container of this name exits as soon as it is run.
        func exits(_ name: String) throws { try Data().write(to: root.appendingPathComponent("exits-\(name)")) }

        func breakBuild() throws { try Data().write(to: root.appendingPathComponent("broken-build")) }

        func breakStart() throws { try Data().write(to: root.appendingPathComponent("broken-start")) }

        func breakRun(_ name: String) throws {
            try name.write(to: root.appendingPathComponent("broken-run"), atomically: true, encoding: .utf8)
        }

        /// A switch the stand-in runtime reads.
        func flag(_ name: String, _ content: String = "") throws {
            try content.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        func has(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path)
        }

        /// The runtime refuses to stop or delete.
        func jam() throws { try Data().write(to: root.appendingPathComponent("stuck")) }

        /// What the runtime would else refuse succeeds, so that a command goes on to its next call.
        func allow() throws { try Data().write(to: root.appendingPathComponent("lenient")) }

        /// `run` is interrupted, as by Ctrl-C.
        func interrupt() throws { try Data().write(to: root.appendingPathComponent("interrupt")) }

        /// The runtime was called with these, in order.
        var calls: [String] {
            get throws {
                try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
                    .split(separator: "\n").map(String.init)
            }
        }

        func recorded() async throws -> Set<String> { Set(try await store.listAll().map(\.name)) }

        /// Its bundle is the test bundle, which is built beside the program.
        private final class Anchor {}

        @discardableResult
        func mocker(_ arguments: String...) throws -> Result {
            try mocker(arguments)
        }

        @discardableResult
        func mocker(_ arguments: [String]) throws -> Result {
            let process = Process()
            process.executableURL = Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("mocker")
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.currentDirectoryURL = folder
            process.environment = [
                "PATH": "/usr/bin:/bin", "HOME": root.path, "CFFIXED_USER_HOME": root.path,
                "MOCKER_CONTAINER_CLI": root.appendingPathComponent("container").path,
            ]
            // Files, not pipes: nothing has to be read while it runs.
            let (out, err) = (root.appendingPathComponent("out"), root.appendingPathComponent("err"))
            for file in [out, err] { try Data().write(to: file) }
            process.standardOutput = try FileHandle(forWritingTo: out)
            process.standardError = try FileHandle(forWritingTo: err)
            try process.run()
            process.waitUntilExit()
            return Result(
                code: process.terminationStatus, out: try String(contentsOf: out, encoding: .utf8),
                err: try String(contentsOf: err, encoding: .utf8))
        }
    }

    private func machine(_ test: (Machine) async throws -> Void) async throws {
        let machine = try Machine()
        defer { try? FileManager.default.removeItem(at: machine.root) }
        try await test(machine)
    }

    @Test("run --mount reaches the runtime, and a mount that cannot be made starts nothing")
    func runMount() async throws {
        try await machine { m in
            let run = try m.mocker("run", "-d", "--name", "web", "--mount", "type=volume,src=data,dst=/data,ro", "alpine")
            #expect(run.code == 0, "\(run.err)")
            #expect(try m.calls.contains { $0.hasPrefix("run ") && $0.contains("-v data:/data:ro") })
            let missing = try m.mocker("run", "-d", "--name", "db", "--mount", "type=bind,src=/no/such,dst=/data", "alpine")
            #expect(missing.code != 0)
            #expect(missing.err.contains("/no/such"), "\(missing.err)")
            #expect(try m.calls.contains { $0.contains("--name db") } == false)
        }
    }

    @Test("stop goes on after a name that fails, and one that has already stopped is no failure")
    func stop() async throws {
        try await machine { m in
            try await m.add("old", running: false)
            try await m.add("web")
            let stopped = try m.mocker("stop", "old", "web")
            #expect(stopped.code == 0, "\(stopped.err)")
            #expect(stopped.out == "old\nweb\n")
            #expect(try m.running == [])

            try await m.add("web")
            let partly = try m.mocker("stop", "nobody", "web")
            #expect(partly.code == 1)
            #expect(partly.out == "web\n")
            #expect(partly.err.contains("nobody"))
            #expect(try m.running == [])
        }
    }

    @Test("rm goes on after a name that fails; only with -f is a missing one no failure")
    func remove() async throws {
        try await machine { m in
            try await m.add("a", running: false)
            let plain = try m.mocker("rm", "nobody", "a")
            #expect(plain.code == 1)
            #expect(plain.out == "a\n")

            try await m.add("b")
            let forced = try m.mocker("rm", "-f", "nobody", "b")
            #expect(forced.code == 0)
            #expect(forced.out == "b\n")
            #expect(forced.err.contains("nobody"))
            #expect(try await m.recorded() == [])
        }
    }

    @Test("compose restart removes nothing of a service that is in another file")
    func composeRestart() async throws {
        try await machine { m in
            // An `image` would be asked for at the real registry, so it is built.
            try m.compose("services:\n  web: {build: .}\n")
            try m.dockerfile()
            try await m.add("shop-web-1", service: "web")
            try await m.add("shop-db-1", service: "db")
            let restarted = try m.mocker("compose", "restart")
            #expect(restarted.code == 0, "\(restarted.err)")
            #expect(try m.running == ["shop-web-1", "shop-db-1"])
            #expect(try await m.recorded() == ["shop-web-1", "shop-db-1"])
            #expect(try m.calls.filter { $0.hasPrefix("stop") || $0.hasPrefix("delete") }
                == ["stop shop-web-1", "delete shop-web-1"])
        }
    }

    @Test("compose restart brings the other services back when one does not start")
    func composeRestartFailure() async throws {
        try await machine { m in
            try m.compose("services:\n  api: {build: .}\n  web: {build: .}\n")
            try m.dockerfile()
            try await m.add("shop-api-1", service: "api")
            try await m.add("shop-web-1", service: "web")
            try m.breakRun("shop-api-1")
            let failed = try m.mocker("compose", "restart", "-t", "3")
            #expect(failed.code != 0)
            #expect(failed.err.contains("api") && failed.err.contains("no such kernel"), "\(failed.err)")
            #expect(try m.running == ["shop-web-1"])
            #expect(try m.calls.contains { $0.hasPrefix("stop -t 3 ") })
        }
    }

    @Test("a port, build or pull that fails takes no container away", arguments: [
        ("up", "{build: ., ports: [\"nope\"]}"), ("up", "{build: .}"), ("up", "{image: \"127.0.0.1:1/none\"}"),
        ("restart", "{build: ., ports: [\"nope\"]}"), ("restart", "{build: .}"),
        ("restart", "{image: \"127.0.0.1:1/none\"}"),
    ])
    func composeKeepsWhatRuns(command: String, web: String) async throws {
        try await machine { m in
            try m.compose("services:\n  web: \(web)\n")
            try m.dockerfile()
            try m.breakBuild()
            try await m.add("shop-web-1", service: "web")
            let failed = try m.mocker("compose", command)
            #expect(failed.code != 0)
            #expect(try m.running == ["shop-web-1"])
            #expect(try await m.recorded() == ["shop-web-1"])
            #expect((try? m.calls)?.contains { $0.hasPrefix("stop") || $0.hasPrefix("delete") } != true)
        }
    }

    @Test("compose up replaces a changed container only once the new image is there")
    func composeRecreate() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {build: .}\n")
            try m.dockerfile()
            try await m.add("shop-web-1", service: "web")
            let up = try m.mocker("compose", "up", "-d", "--build")
            #expect(up.code == 0, "\(up.err)")
            let order = try m.calls.compactMap { call in
                call.split(separator: " ").first.map(String.init).flatMap {
                    ["build", "stop", "delete", "run"].contains($0) ? $0 : nil
                }
            }
            #expect(order == ["build", "stop", "delete", "run"])
        }
    }

    @Test("compose up fails when the container to replace does not stop")
    func composeStuck() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {build: .}\n")
            try m.dockerfile()
            try m.jam()
            try await m.add("shop-web-1", service: "web")
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code != 0)
            #expect(up.err.contains("failed to stop container shop-web-1"), "\(up.err)")
            #expect(try m.calls.contains { $0.hasPrefix("run") } == false)
        }
    }

    @Test("a stopped service that does not start fails the command", arguments: ["up", "start"])
    func composeStartFails(command: String) async throws {
        try await machine { m in
            let file = "services:\n  web: {image: web}\n"
            try m.compose(file)
            // Stopped and made from this file, so `up` only starts it.
            let service = try #require(try ComposeFile.parse(file).services["web"])
            try await m.add(
                "shop-web-1", service: "web", running: false,
                labels: ["com.mocker.compose.config-hash": ComposeService.hash(of: service),
                         "com.mocker.compose.network": "shop-default"])
            try m.breakStart()
            let failed = try m.mocker("compose", command)
            #expect(failed.code != 0)
            #expect(failed.err.contains("shop-web-1"), "\(failed.err)")
            #expect(failed.err.contains("no such kernel"), "\(failed.err)")
            #expect(!failed.out.contains("Started"))
            #expect(try m.calls.contains("start shop-web-1"))
        }
    }

    @Test("the running services learn each other's address also when a start fails")
    func composeStartFailsAndNamesAreWritten() async throws {
        try await machine { m in
            try m.compose("services:\n  db: {image: db}\n  web: {image: web}\n  job: {image: job}\n")
            try await m.add("shop-db-1", service: "db", address: "10.0.0.2")
            try await m.add("shop-web-1", service: "web", address: "10.0.0.3")
            try await m.add("shop-job-1", service: "job", running: false)
            try m.breakStart()
            #expect(try m.mocker("compose", "start").code != 0)
            #expect(try m.calls.contains { $0.hasPrefix("exec") && $0.contains("shop-web-1 cat") })
        }
    }

    @Test("compose start starts a service after those it depends on")
    func composeStartOrder() async throws {
        try await machine { m in
            try m.compose("services:\n  db: {image: db}\n  web: {image: web, depends_on: [db]}\n")
            try await m.add("shop-web-1", service: "web", running: false)
            try await m.add("shop-db-1", service: "db", running: false)
            #expect(try m.mocker("compose", "start").out
                == "Container shop-db-1  Started\nContainer shop-web-1  Started\n")
        }
    }

    @Test("compose create and up --no-start make the containers and start none", arguments: [
        ["create"], ["up", "--no-start"],
    ])
    func composeCreate(command: [String]) async throws {
        try await machine { m in
            // Nothing runs, so there is no health to wait for.
            try m.compose("""
                services:
                  db: {build: ., healthcheck: {test: ["CMD", "false"], interval: 1s, retries: 1}}
                  web: {build: ., depends_on: {db: {condition: service_healthy}}}
                """)
            try m.dockerfile()
            func verbs() throws -> [String] {
                try m.calls.compactMap { $0.split(separator: " ").first.map(String.init) }
                    .filter { ["create", "run", "start", "exec", "delete"].contains($0) }
            }

            let created = try m.mocker(["compose"] + command)
            #expect(created.code == 0, "\(created.err)")
            #expect(created.out.contains("Created") && !created.out.contains("Started"), "\(created.out)")
            #expect(try verbs() == ["create", "create"])
            #expect(try m.calls.contains { $0.hasPrefix("create") && $0.contains(" -d ") } == false)
            #expect(try m.running == [])
            #expect(try m.mocker("ps", "-a").out.contains("Created"))

            // A second time there is nothing to do, and `start` takes the same containers.
            #expect(try m.mocker(["compose"] + command).code == 0)
            #expect(try verbs() == ["create", "create"])
            #expect(try m.mocker("compose", "start").code == 0)
            #expect(try m.running == ["shop-db-1", "shop-web-1"])
        }
    }

    @Test("pull asks the registry for a name this machine has, up does not")
    func pullAsksTheRegistry() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: \"127.0.0.1:1/none\"}\n")
            try m.image("aaaaaaaaaaaa", name: "127.0.0.1:1/none:latest")
            let pull = try m.mocker("pull", "127.0.0.1:1/none")
            #expect(pull.code != 0)
            #expect(!pull.out.contains("up to date"), "\(pull.out)")
            #expect(try m.mocker("compose", "pull").code != 0)
            #expect(try m.mocker("compose", "pull", "--policy", "missing").code == 0)
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code == 0, "\(up.err)")
            #expect(try m.running == ["shop-web-1"])
        }
    }

    @Test("compose pull goes on after an image that is built here, and then fails")
    func composePullBuilt() async throws {
        try await machine { m in
            try m.compose("""
                services:
                  app: {build: ., image: "127.0.0.1:1/app"}
                  web: {build: ., image: "127.0.0.1:1/web"}
                """)
            let pull = try m.mocker("compose", "pull")
            #expect(pull.code != 0)
            #expect(pull.err.contains("compose build app") && pull.err.contains("compose build web"), "\(pull.err)")
            #expect(try m.mocker("compose", "pull", "--ignore-buildable").code == 0)
        }
    }

    @Test("compose up replaces a container whose image changed, and only that one")
    func composeNewImage() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {build: .}\n")
            try m.dockerfile()
            try m.image("aaaaaaaaaaaa")
            #expect(try m.mocker("compose", "up", "-d").code == 0)
            func runs() throws -> Int { try m.calls.filter { $0.hasPrefix("run ") }.count }

            #expect(try m.mocker("compose", "up", "-d", "--build").code == 0)
            #expect(try runs() == 1)
            try m.image("bbbbbbbbbbbb")
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code == 0, "\(up.err)")
            #expect(try runs() == 2)
            #expect(try m.calls.contains("delete shop-web-1"))
        }
    }

    @Test("compose rm takes the stopped containers of this file, running ones only with --stop")
    func composeRemove() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web}\n  job: {image: job}\n")
            try await m.add("shop-web-1", service: "web")
            try await m.add("shop-job-1", service: "job", running: false)
            try await m.add("shop-db-1", service: "db", running: false)

            let forced = try m.mocker("compose", "rm", "--force")
            #expect(forced.code == 0, "\(forced.err)")
            #expect(forced.out == "Container shop-job-1  Removed\n")
            #expect(try await m.recorded() == ["shop-web-1", "shop-db-1"])
            #expect(try m.running == ["shop-web-1"])

            let again = try m.mocker("compose", "rm", "--force")
            #expect(again.code == 0)
            #expect(again.out.isEmpty)
            #expect(again.err.contains("No stopped containers"))

            #expect(try m.mocker("compose", "rm", "--stop", "--force").out == "Container shop-web-1  Removed\n")
            #expect(try m.running == [])
            #expect(try await m.recorded() == ["shop-db-1"])
        }
    }

    @Test("compose up, create and run name the keys without effect, ps does not")
    func composeUnreadKeys() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web, tmpfs: /t}\n")
            let line = "WARNING: tmpfs is ignored, nothing is mounted there (web)\n"
            for command in [["up"], ["create"], ["run", "web"]] {
                let result = try m.mocker(["compose"] + command)
                #expect(result.err.contains(line), "\(command): \(result.err)")
                #expect(!result.out.contains("ignored"))
            }
            #expect(try m.mocker("compose", "ps").err == "")
        }
    }

    @Test("compose profiles select the services, and down leaves the containers of the others")
    func composeProfiles() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web}\n  debug: {image: debug, profiles: [dev]}\n")
            let services = ["compose", "config", "--services"]
            #expect(try m.mocker(services).out == "web\n")
            #expect(try m.mocker("compose", "--profile", "dev", "config", "--services").out == "debug\nweb\n")
            try "COMPOSE_PROFILES=dev\n".write(
                to: m.folder.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
            #expect(try m.mocker(services).out == "debug\nweb\n")
            // The flag replaces the variable.
            #expect(try m.mocker("compose", "--profile=other", "config", "--services").out == "web\n")
            #expect(try m.mocker("compose", "config", "--profiles").out == "dev\n")
            try FileManager.default.removeItem(at: m.folder.appendingPathComponent(".env"))

            try await m.add("shop-web-1", service: "web")
            try await m.add("shop-debug-1", service: "debug")
            #expect(try m.mocker("compose", "ps", "debug").code == 0)
            try m.mocker("compose", "down")
            #expect(try m.running == ["shop-debug-1"])
            #expect(try await m.recorded() == ["shop-debug-1"])
        }
    }

    private static func waitingFile(
        _ healthcheck: String = "{test: [CMD, pg_isready, -q], interval: 10ms, retries: 3}", required: Bool = true
    ) -> String {
        """
        services:
          db: {build: ., healthcheck: \(healthcheck)}
          web: {build: ., depends_on: {db: {condition: service_healthy, required: \(required)}}}
        """
    }

    /// The services `up` started and the health checks it ran, in order.
    private func startsAndChecks(_ machine: Machine) throws -> [String] {
        try machine.calls.compactMap { call in
            let words = call.split(separator: " ").map(String.init)
            if words.first == "run" { return "run \(words[2])" }
            return words.first == "exec" && words[1] != "-i" ? call : nil
        }
    }

    @Test("compose up starts a service once the healthcheck of its dependency passes")
    func composeWaitsForHealthy() async throws {
        try await machine { m in
            try m.compose(Self.waitingFile())
            try m.dockerfile()
            try m.failExec(2)
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code == 0, "\(up.err)")
            #expect(!up.err.contains("ignored"), "\(up.err)")
            let check = "exec shop-db-1 pg_isready -q"
            #expect(try startsAndChecks(m) == ["run shop-db-1", check, check, check, "run shop-web-1"])
        }
    }

    @Test("compose up fails and leaves the dependent out when the dependency cannot get healthy", arguments: [
        ("{test: exit 1, interval: 10ms, retries: 2}", false, "is unhealthy", 3),
        ("{test: exit 1, interval: 10ms}", true, "exited", 0),
    ])
    func composeUnhealthy(healthcheck: String, exits: Bool, why: String, checks: Int) async throws {
        try await machine { m in
            try m.compose(Self.waitingFile(healthcheck))
            try m.dockerfile()
            try m.failExec(100)
            if exits { try m.exits("shop-db-1") }
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code != 0)
            #expect(up.err.contains("shop-db-1 \(why)"), "\(up.err)")
            #expect(try startsAndChecks(m)
                == ["run shop-db-1"] + Array(repeating: "exec shop-db-1 /bin/sh -c exit 1", count: checks))
        }
    }

    @Test("compose up warns and goes on when a dependency that is not required is unhealthy")
    func composeOptionalUnhealthy() async throws {
        try await machine { m in
            try m.compose(Self.waitingFile("{test: exit 1, interval: 10ms, retries: 1}", required: false))
            try m.dockerfile()
            try m.failExec(100)
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code == 0, "\(up.err)")
            #expect(up.err.contains("WARNING: optional dependency db"), "\(up.err)")
            #expect(try m.running == ["shop-db-1", "shop-web-1"])
        }
    }

    @Test("compose up warns and goes on when the dependency has no healthcheck in the file", arguments: [
        "{disable: true}", "{interval: 1s}",
    ])
    func composeNoHealthcheck(healthcheck: String) async throws {
        try await machine { m in
            try m.compose(Self.waitingFile(healthcheck))
            try m.dockerfile()
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code == 0, "\(up.err)")
            #expect(up.err.contains("web starts without waiting for db"), "\(up.err)")
            #expect(try startsAndChecks(m) == ["run shop-db-1", "run shop-web-1"])
        }
    }

    @Test("a check that runs into its timeout is a failure")
    func composeCheckTimeout() async throws {
        try await machine { m in
            try m.compose(Self.waitingFile("{test: ready, interval: 10ms, timeout: 200ms, retries: 1}"))
            try m.dockerfile()
            try m.slowExec()
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code != 0)
            #expect(up.err.contains("shop-db-1 is unhealthy"), "\(up.err)")
        }
    }

    @Test("failures inside start_period do not count")
    func composeStartPeriod() async throws {
        try await machine { m in
            try m.compose(Self.waitingFile(
                "{test: ready, interval: 10ms, retries: 1, start_period: 1m, start_interval: 10ms}"))
            try m.dockerfile()
            try m.failExec(3)
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code == 0, "\(up.err)")
            #expect(try startsAndChecks(m).count == 6)
        }
    }

    @Test("compose up removes nothing while a dependency that stays is unhealthy")
    func composeKeptUnhealthy() async throws {
        try await machine { m in
            func file(_ tag: String) -> String {
                Self.waitingFile("{test: ready, interval: 10ms, retries: 1}")
                    .replacingOccurrences(of: "web: {build: .,", with: "web: {build: ., labels: {v: \"\(tag)\"},")
            }
            try m.compose(file("1"))
            try m.dockerfile()
            #expect(try m.mocker("compose", "up", "-d").code == 0)
            try m.compose(file("2"))
            try m.failExec(100)
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code != 0, "\(up.out)")
            #expect(try m.running == ["shop-db-1", "shop-web-1"])
            #expect(try m.calls.contains { $0.hasPrefix("delete") } == false)
        }
    }

    @Test("an inspect that fails while waiting is reported as it is, not as an exit")
    func composeInspectFails() async throws {
        try await machine { m in
            try m.compose(Self.waitingFile("{test: ready, interval: 10ms}"))
            try m.dockerfile()
            try m.forgetOnExec()
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code != 0)
            #expect(up.err.contains("shop-db-1"), "\(up.err)")
            #expect(!up.err.contains("exited"), "\(up.err)")
        }
    }

    @Test("compose run waits for the healthy dependencies of the service")
    func composeRunWaits() async throws {
        try await machine { m in
            try m.compose(Self.waitingFile())
            try m.dockerfile()
            try m.failExec(1)
            let run = try m.mocker("compose", "run", "-d", "web")
            #expect(run.code == 0, "\(run.err)")
            let calls = try startsAndChecks(m)
            #expect(calls.count == 4 && calls.last?.hasPrefix("run shop-web-run-") == true, "\(calls)")
        }
    }

    private static let oneOffFile = """
        services:
          web:
            image: alpine
            command: serve
            entrypoint: /entry
            working_dir: /app
            environment: {A: file, B: file}
            labels: {team: shop}
            ports: ["8080:80"]
            volumes: ["./data:/data", "cache:/cache"]
            networks: [back]
            platform: linux/arm64
            mem_limit: 512m
            cpus: 2
            depends_on: [db]
          db: {image: postgres}
        networks: {back: {}}
        volumes: {cache: {}}
        """

    /// The runtime call that started the one-off.
    private func oneOffCall(_ machine: Machine) throws -> [String] {
        let call = try machine.calls.last { $0.hasPrefix("run --name shop-web-run-") || $0.hasPrefix("run --name mine ") }
        let calls = try machine.calls
        return try #require(call, "\(calls)").split(separator: " ").map(String.init)
    }

    /// The values the call gives `flag`.
    private func values(_ flag: String, in call: [String]) -> [String] {
        call.indices.dropLast().filter { call[$0] == flag }.map { call[$0 + 1] }
    }

    @Test("compose run uses the service as the file has it, without its ports")
    func composeRunService() async throws {
        try await machine { m in
            try m.compose(Self.oneOffFile)
            try FileManager.default.createDirectory(
                at: m.folder.appendingPathComponent("data"), withIntermediateDirectories: true)
            let run = try m.mocker("compose", "run", "--rm", "web")
            #expect(run.code == 0, "\(run.err)")
            let call = try oneOffCall(m)
            #expect(Set(values("-e", in: call)) == ["A=file", "B=file"])
            let mounts = values("-v", in: call)
            #expect(mounts.contains { $0.hasSuffix("/shop/data:/data") }, "\(mounts)")
            #expect(mounts.contains { $0.hasSuffix(":/cache") }, "\(mounts)")
            #expect(values("--network", in: call) == ["shop-back"])
            #expect(values("--entrypoint", in: call) == ["/entry"])
            #expect(values("-w", in: call) == ["/app"])
            #expect(values("-l", in: call).contains("team=shop"))
            #expect(values("--arch", in: call) == ["arm64"])
            #expect(values("-m", in: call).count == 1 && values("-c", in: call) == ["2"])
            #expect(values("-p", in: call).isEmpty)
            #expect(call.suffix(2) == ["alpine", "serve"])
            // The dependency is started first.
            let runs = try m.calls.filter { $0.hasPrefix("run ") }
            #expect(runs.first?.hasPrefix("run --name shop-db-1 ") == true, "\(runs)")
        }
    }

    @Test("compose run takes the command line over the file")
    func composeRunFlags() async throws {
        try await machine { m in
            try m.compose(Self.oneOffFile)
            try FileManager.default.createDirectory(
                at: m.folder.appendingPathComponent("data"), withIntermediateDirectories: true)
            let run = try m.mocker(
                "compose", "run", "--no-deps", "--name", "mine", "-e", "A=cli", "--entrypoint", "/bin/sh", "-w", "/tmp",
                "-u", "1000", "-v", "other:/data", "--publish", "9000:80", "-l", "job=1", "web", "-c", "true")
            #expect(run.code == 0, "\(run.err)")
            let call = try oneOffCall(m)
            #expect(Set(values("-e", in: call)) == ["A=cli", "B=file"])
            #expect(values("--entrypoint", in: call) == ["/bin/sh"])
            #expect(values("-w", in: call) == ["/tmp"])
            #expect(values("--user", in: call) == ["1000"])
            #expect(values("-v", in: call).filter { $0.hasSuffix(":/data") } == ["other:/data"])
            #expect(values("-p", in: call) == ["9000:80/tcp"])
            #expect(values("-l", in: call).contains("job=1"))
            #expect(call.suffix(3) == ["alpine", "-c", "true"])
            #expect(try m.calls.contains { $0.contains("shop-db-1") } == false)

            let ports = try m.mocker("compose", "run", "--no-deps", "--service-ports", "web")
            #expect(ports.code == 0, "\(ports.err)")
            #expect(values("-p", in: try oneOffCall(m)) == ["8080:80/tcp"])
        }
    }

    @Test("a one-off is left alone by up, stop and down, and down --remove-orphans removes it")
    func composeOneOff() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: alpine}\n")
            let run = try m.mocker("compose", "run", "-d", "web", "sleep", "60")
            #expect(run.code == 0, "\(run.err)")
            let oneOff = try #require(try m.running.first)
            #expect(oneOff.hasPrefix("shop-web-run-"), "\(oneOff)")

            #expect(try m.mocker("compose", "up", "-d").code == 0)
            #expect(try m.mocker("compose", "stop").code == 0)
            #expect(try m.running == [oneOff])

            #expect(oneOff.count == "shop-web-run-".count + 8, "\(oneOff)")

            let down = try m.mocker("compose", "down")
            #expect(down.code == 0, "\(down.err)")
            #expect(try m.running == [oneOff])

            #expect(try m.mocker("compose", "down", "--remove-orphans").code == 0)
            #expect(try m.running.isEmpty)
            #expect(try await m.recorded().isEmpty)
        }
    }

    @Test("compose run starts a service whose profile is not active, and its volume stays with it")
    func composeRunProfile() async throws {
        try await machine { m in
            try m.compose(
                "services:\n  web: {image: web}\n  debug: {image: debug, profiles: [dev], volumes: [\"c:/c\"]}\n"
                    + "volumes: {c: {name: cache}}\n")
            let run = try m.mocker("compose", "run", "-d", "debug")
            #expect(run.code == 0, "\(run.err)")
            let oneOff = try m.running
            #expect(oneOff.count == 1)
            #expect(try m.mocker("compose", "down", "-v").code == 0)
            #expect(try m.running == oneOff)
            #expect(try m.calls.contains { $0.hasPrefix("volume delete") } == false)
            #expect(try m.mocker("compose", "down", "--remove-orphans").code == 0)
            #expect(try m.running.isEmpty)
        }
    }

    private static let volumeFile = """
        services:
          web: {image: alpine, volumes: ["c:/c"]}
        volumes: {c: {name: cache}}
        """

    @Test("down -v keeps the volume of a one-off that stays")
    func composeOneOffVolume() async throws {
        try await machine { m in
            try m.compose(Self.volumeFile)
            #expect(try m.mocker("compose", "run", "-d", "web").code == 0)
            let down = try m.mocker("compose", "down", "-v")
            #expect(down.code == 0, "\(down.err)")
            #expect(down.err.contains("could not remove volume cache"), "\(down.err)")
            #expect(try m.calls.contains { $0.hasPrefix("volume delete") } == false)
        }
    }

    @Test("compose run stops before anything starts when a running service holds its volume")
    func composeRunVolumeInUse() async throws {
        try await machine { m in
            try m.compose(Self.volumeFile)
            try await m.add("shop-web-1", service: "web")
            let run = try m.mocker("compose", "run", "web")
            #expect(run.code != 0)
            #expect(run.err.contains("volume cache is in use by web"), "\(run.err)")
            #expect((try? m.calls)?.contains { $0.hasPrefix("run ") } != true)
        }
    }

    @Test("compose run builds the image of a service that only has build")
    func composeRunBuild() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {build: .}\n")
            try m.dockerfile()
            let run = try m.mocker("compose", "run", "web")
            #expect(run.code == 0, "\(run.err)")
            #expect(try m.calls.contains { $0.hasPrefix("build ") })
            #expect(try oneOffCall(m).last == "shop-web:latest")
            #expect(!run.out.contains("built") && run.err.contains("built"), "\(run.out)")
        }
    }

    @Test("kill sends the signal it is given; a container that survives it stays running")
    func kill() async throws {
        try await machine { m in
            try await m.add("web")
            try await m.add("db")
            let hup = try m.mocker("kill", "-s", "HUP", "nobody", "web")
            #expect(hup.code == 1)
            #expect(hup.out == "web\n")
            #expect(try m.running == ["web", "db"])
            #expect(try m.calls.contains("kill -s HUP web"))
            #expect(try m.mocker("ps", "-q").out.split(separator: "\n").count == 2)

            #expect(try m.mocker("kill", "web").code == 0)
            #expect(try m.running == ["db"])
            #expect(try m.calls.contains("kill -s KILL web"))
        }
    }

    @Test("compose kill passes the signal on")
    func composeKill() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web}\n")
            try await m.add("shop-web-1", service: "web")
            #expect(try m.mocker("compose", "kill", "-s", "HUP").out == "shop-web-1\n")
            #expect(try m.running == ["shop-web-1"])
            #expect(try m.calls.contains("kill -s HUP shop-web-1"))
        }
    }

    @Test("stop and restart hand their time and signal to the runtime, and none when not given")
    func stopOptions() async throws {
        try await machine { m in
            try await m.add("web")
            try m.mocker("stop", "-t", "30", "-s", "INT", "web")
            #expect(try m.calls.contains("stop -t 30 -s INT web"))
            try await m.add("web")
            try m.mocker("restart", "-t", "7", "-s", "HUP", "web")
            #expect(try m.calls.contains("stop -t 7 -s HUP web"))
            try await m.add("db")
            try m.mocker("stop", "db")
            #expect(try m.calls.contains("stop db"))
        }
    }

    @Test("wait prints no exit code it does not have, and goes on with the other names")
    func wait() async throws {
        try await machine { m in
            try await m.add("job", running: false)
            let waited = try m.mocker("wait", "nobody", "job")
            #expect(waited.code == 1)
            #expect(waited.out.isEmpty)
            #expect(waited.err.contains("nobody"))
            #expect(waited.err.contains("job has stopped, but the runtime gives no exit code"))
        }
    }

    @Test("a refused logs call is an error, not log output")
    func refusedLogs() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web}\n")
            try await m.add("shop-web-1", service: "web")
            try m.refuse()
            for arguments in [["logs", "shop-web-1"], ["logs", "-f", "shop-web-1"], ["compose", "logs"]] {
                let logs = try arguments.count == 2
                    ? m.mocker(arguments[0], arguments[1])
                    : m.mocker(arguments[0], arguments[1], arguments[2])
                #expect(logs.code != 0, "\(arguments)")
                #expect(logs.out.isEmpty, "\(arguments)")
                #expect(logs.err.contains("runtime says no to logs"), "\(arguments)")
            }
        }
    }

    @Test("rm keeps the record when the runtime refuses; one the runtime no longer has is removed")
    func refusedRemove() async throws {
        try await machine { m in
            try await m.add("web", running: false)
            try m.refuse()
            let refused = try m.mocker("rm", "web")
            #expect(refused.code == 1)
            #expect(refused.out.isEmpty)
            #expect(refused.err.contains("runtime says no to delete"))
            #expect(try await m.recorded() == ["web"])

            try m.forget("web")
            #expect(try m.mocker("rm", "web").code == 0)
            #expect(try await m.recorded() == [])
        }
    }

    @Test("volume rm refuses a directory volume that a stopped container uses")
    func volumeInUse() async throws {
        try await machine { m in
            try m.mountVolume("shared", into: "job")
            let refused = try m.mocker("volume", "rm", "shared")
            #expect(refused.code == 1)
            #expect(refused.err.contains("volume is in use - [job]"))

            try m.forget("job")
            #expect(try m.mocker("volume", "rm", "shared").out == "shared\n")
        }
    }

    @Test("run refuses a memory size it cannot read")
    func invalidMemory() async throws {
        try await machine { m in
            let run = try m.mocker("run", "-d", "-m", "lots", "alpine")
            #expect(run.code != 0)
            #expect(run.err.contains("invalid memory size: lots"))
            #expect(try await m.recorded() == [])
        }
    }

    @Test("compose stop says which ones stopped")
    func composeStop() async throws {
        try await machine { m in
            try m.compose("services:\n  db: {image: db}\n  web: {image: web, depends_on: [db]}\n")
            try await m.add("shop-db-1", service: "db")
            try await m.add("shop-web-1", service: "web")
            #expect(try m.mocker("compose", "stop").out == "Container shop-web-1  Stopped\nContainer shop-db-1  Stopped\n")
            #expect(try m.running == [])
        }
    }

    @Test("a detached --rm container is forgotten once it has exited, and its name is free")
    func detachedRm() async throws {
        try await machine { m in
            func exits(_ name: String) throws {
                try FileManager.default.removeItem(at: m.root.appendingPathComponent("live/" + name))
            }
            #expect(try m.mocker("run", "-d", "--rm", "--name", "job", "alpine").code == 0)
            #expect(try m.mocker("run", "-d", "--rm", "--name", "job", "alpine").code != 0)
            try exits("job")
            let again = try m.mocker("run", "-d", "--rm", "--name", "job", "alpine")
            #expect(again.code == 0, "\(again.err)")

            #expect(try m.mocker("run", "-d", "--name", "kept", "alpine").code == 0)
            try exits("job")
            try exits("kept")
            #expect(try m.mocker("ps", "-a").code == 0)
            #expect(try await m.recorded() == ["kept"])
        }
    }

    @Test("run never takes the name of a container that mocker did not make")
    func generatedName() async throws {
        try await machine { m in
            try m.takeAllNames()
            let run = try m.mocker("run", "-d", "alpine")
            #expect(run.code != 0)
            #expect(run.err.contains("no free container name"))
            #expect(try await m.recorded() == [])
        }
    }

    @Test("compose config fails for a file that up refuses, and prints whole paths")
    func composeConfig() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web, networks: [missing]}\n")
            #expect(try m.mocker("compose", "config", "-q").code != 0)
            #expect(try m.mocker("compose", "config", "-q", "--no-consistency").code == 0)
            try m.compose("services:\n  web: {image: web, volumes: [\"missing:/data\"]}\n")
            #expect(try m.mocker("compose", "config", "-q").code != 0)

            // The output may be saved in another folder.
            try m.compose("services:\n  web: {image: web, volumes: [\"./data:/data\"]}\n")
            let whole = try m.mocker("compose", "config").out
            #expect(whole.contains("/shop/data:/data"))
            let asWritten = try m.mocker("compose", "config", "--no-path-resolution").out
            #expect(asWritten.contains("./data:/data"))
        }
    }

    @Test("without its env_file a project can be taken down, not started")
    func envFileGone() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web, env_file: gone.env}\n")
            let up = try m.mocker("compose", "up", "-d")
            #expect(up.code != 0)
            #expect(up.err.contains("gone.env"), "\(up.err)")
            #expect(try m.mocker("compose", "config").code != 0)

            try await m.add("shop-web-1", service: "web")
            let down = try m.mocker("compose", "down")
            #expect(down.code == 0, "\(down.err)")
            #expect(try m.running.isEmpty)
            #expect(try m.calls.allSatisfy { !$0.hasPrefix("run ") })
        }
    }

    @Test("up hands the runtime what the files say, key by key")
    func runArguments() async throws {
        try await machine { m in
            try m.image("0123456789ab")
            try "FILE=from-file\n".write(to: m.folder.appendingPathComponent("web.env"), atomically: true, encoding: .utf8)
            try m.compose("""
                services:
                  web:
                    image: shop-web:latest
                    build: .
                    entrypoint: /bin/sh -c
                    command: '"echo a  b"'
                    env_file: web.env
                    environment: [MODE=dev]
                    ports: [{target: 80, published: 8080, host_ip: 127.0.0.1}]
                    volumes: ["./a:/a", "./b:/b:ro"]
                    user: "1000:1000"
                    working_dir: /app
                    labels: [own=1]
                    cpus: 2
                    mem_limit: 512m
                    platform: linux/arm64
                    cap_add: [NET_ADMIN]
                    cap_drop: [ALL]
                    init: true
                    ulimits: {nofile: {soft: 1024, hard: 2048}, nproc: 512}
                """)
            for dir in ["a", "b"] {
                try FileManager.default.createDirectory(
                    at: m.folder.appendingPathComponent(dir), withIntermediateDirectories: true)
            }
            try """
                services:
                  web:
                    volumes: ["./b:/c"]
                """.write(to: m.folder.appendingPathComponent("over.yaml"), atomically: true, encoding: .utf8)

            let up = try m.mocker("compose", "-f", "compose.yaml", "-f", "over.yaml", "up", "-d")
            #expect(up.code == 0, "\(up.err)")

            // Variables and labels come in no fixed order: each flag is compared with its value.
            let all = try m.runArguments
            #expect(all.contains("--init"))
            let arguments = all.filter { $0 != "--init" }
            let image = try #require(arguments.firstIndex(of: "shop-web:latest"))
            #expect(Array(arguments[image...]) == ["shop-web:latest", "-c", "echo a  b"])
            #expect(arguments.first == "run")
            #expect(arguments[image - 1] == "-d")
            let pairs = stride(from: 1, to: image - 1, by: 2).map { "\(arguments[$0]) \(arguments[$0 + 1])" }
                .filter { !$0.hasPrefix("-l com.mocker.") }
            let folder = m.folder.resolvingSymlinksInPath().path
            #expect(pairs.map { $0.replacingOccurrences(of: m.folder.path, with: folder) }.sorted() == [
                "--arch arm64", "--cap-add NET_ADMIN", "--cap-drop ALL", "--entrypoint /bin/sh",
                "--name shop-web-1", "--network shop-default", "--os linux",
                "--ulimit nofile=1024:2048", "--ulimit nproc=512",
                "--user 1000:1000", "-c 2", "-e FILE=from-file", "-e MODE=dev", "-l own=1", "-m 512M",
                "-p 127.0.0.1:8080:80/tcp", "-v \(folder)/a:/a", "-v \(folder)/b:/b:ro", "-v \(folder)/b:/c", "-w /app",
            ])
        }
    }

    @Test("port and compose port print the address the port is bound to")
    func port() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web}\n")
            try await m.add("shop-web-1", service: "web", port: "127.0.0.1:8080:80")
            #expect(try m.mocker("port", "shop-web-1").out == "80/tcp -> 127.0.0.1:8080\n")
            #expect(try m.mocker("port", "shop-web-1", "80").out == "127.0.0.1:8080\n")
            #expect(try m.mocker("compose", "port", "web", "80").out == "127.0.0.1:8080\n")
        }
    }

    @Test("logs keep blank lines, --tail counts, and an option without effect is named")
    func logs() async throws {
        try await machine { m in
            try m.compose("services:\n  web: {image: web}\n")
            try await m.add("shop-web-1", service: "web")
            #expect(try m.mocker("logs", "shop-web-1").out == "one\n\nthree\n")
            #expect(try m.mocker("logs", "--tail", "2", "shop-web-1").out == "\nthree\n")
            #expect(try m.mocker("compose", "logs", "--tail", "1").out == "three\n")
            let since = try m.mocker("logs", "--since", "1h", "shop-web-1")
            #expect(since.out == "one\n\nthree\n")
            #expect(since.err.contains("--since"))
        }
    }

    @Test("ps --last below zero shows every container")
    func lastBelowZero() async throws {
        try await machine { m in
            try await m.add("web")
            try await m.add("db")
            let all = try m.mocker("ps", "-q", "--last=-1")
            #expect(all.code == 0)
            #expect(Set(all.out.split(separator: "\n")) == ["web", "db"])
        }
    }

    @Test("network ls and volume ls: whole names, patterns and formats")
    func lists() async throws {
        try await machine { m async throws in
            #expect(try m.mocker("network", "ls", "-q").out == "shop-with-a-long-name_default\n")
            #expect(try m.mocker("network", "ls", "--format", #"{{.Name}}\t{{.Driver}}"#).out
                == "shop-with-a-long-name_default\tnat\n")
            #expect(try m.mocker("network", "ls", "-q", "--filter", "name=^shop$").out == "")
            #expect(try m.mocker("volume", "ls", "-q", "--filter", "name=^data$", "--filter", "name=cache").out
                == "cache\ndata\n")
            #expect(try m.mocker("volume", "ls", "--filter", "name=cache", "--format", "json").out
                == "{\"Driver\":\"local\",\"Name\":\"cache\"}\n")
        }
    }

    @Test("container prune removes the stopped containers only, and none with a filter it cannot apply")
    func containerPrune() async throws {
        try await machine { m in
            try await m.add("old", running: false)
            try await m.add("web")
            #expect(try m.mocker("container", "prune", "-f", "--filter", "until=24h").code != 0)
            #expect(try await m.recorded() == ["old", "web"])
            let pruned = try m.mocker("container", "prune", "-f")
            #expect(pruned.code == 0, "\(pruned.err)")
            #expect(pruned.out == "Deleted Containers:\nold\n\nTotal reclaimed space: 0B\n")
            #expect(try await m.recorded() == ["web"])
            #expect(try m.running == ["web"])
        }
    }

    @Test("down goes on after a delete the runtime refuses, and ends with an error")
    func downRefused() async throws {
        try await machine { m in
            try m.compose("services:\n  db: {image: db}\n  web: {image: web, depends_on: [db]}\n")
            try await m.add("shop-db-1", service: "db")
            try await m.add("shop-web-1", service: "web")
            try m.refuse()
            let down = try m.mocker("compose", "down")
            #expect(down.code != 0)
            #expect(down.err.contains("runtime says no"), "\(down.err)")
            let calls = try m.calls
            #expect(calls.contains("delete shop-web-1"))
            #expect(calls.contains("delete shop-db-1"))
            #expect(try await m.recorded() == ["shop-db-1", "shop-web-1"])
        }
    }

    @Test("down takes a container that went away meanwhile as removed")
    func downVanished() async throws {
        try await machine { m in
            try m.compose("services:\n  db: {image: db}\n  web: {image: web, depends_on: [db]}\n")
            try await m.add("shop-db-1", service: "db")
            try await m.add("shop-web-1", service: "web")
            try m.flag("vanishes", "shop-db-1")
            let down = try m.mocker("compose", "down")
            #expect(down.code == 0, "\(down.err)")
        }
    }

    @Test("container prune and system prune go on after a refused delete, and end with an error")
    func pruneRefused() async throws {
        try await machine { m in
            try await m.add("one", running: false)
            try await m.add("two", running: false)
            try m.refuse()
            #expect(try m.mocker("container", "prune", "-f").code != 0)
            let calls = try m.calls
            #expect(calls.contains("delete one"))
            #expect(calls.contains("delete two"))
            #expect(try m.mocker("system", "prune", "-f").code != 0)
            #expect(try m.calls.contains { $0.hasPrefix("network ") })
        }
    }

    @Test("compose logs -f follows all services at the same time")
    func followTogether() async throws {
        try await machine { m in
            try m.compose("services:\n  db: {image: db}\n  web: {image: web}\n")
            try await m.add("shop-db-1", service: "db")
            try await m.add("shop-web-1", service: "web")
            try m.flag("together")
            #expect(try m.mocker("compose", "logs", "-f").code == 0)
            #expect(!m.has("gave-up"))
        }
    }

    @Test("stop shows why the runtime refused")
    func stopReason() async throws {
        try await machine { m in
            try await m.add("web")
            let stop = try m.mocker("stop", "-s", "BOGUS", "web")
            #expect(stop.code != 0)
            #expect(stop.err.contains("invalid signal BOGUS"), "\(stop.err)")
        }
    }

    /// The stand-in takes any argument, so only Apple's own CLI can tell that one does not exist.
    /// CI names a released one in MOCKER_CHECK_CLI. A new verb or option is checked once a
    /// command below passes it.
    @Test("Apple's CLI has every verb and flag mocker passes to it",
          .enabled(if: ProcessInfo.processInfo.environment["MOCKER_CHECK_CLI"] != nil))
    func appleCLI() async throws {
        let cli = try #require(ProcessInfo.processInfo.environment["MOCKER_CHECK_CLI"])
        var calls: [String] = []
        try await machine { m in
            try m.allow()
            try m.dockerfile()
            try m.compose("services:\n  db: {image: db}\n  web: {image: web}\n  job: {image: job}\n")
            try await m.add("shop-job-1", service: "job", running: false)
            try await m.add("shop-db-1", service: "db", address: "10.0.0.2")
            try await m.add("shop-web-1", service: "web", address: "10.0.0.3")
            try await m.add("old", running: false)
            try await m.add("gone")

            let run = [
                "-e", "A=1", "-v", "/tmp:/host:ro", "-p", "127.0.0.1:48080:80", "-w", "/w", "--user", "1",
                "--entrypoint", "sh", "--dns", "1.1.1.1", "--dns-search", "local", "--dns-option", "debug",
                "-l", "k=v", "--cidfile", m.folder.appendingPathComponent("cid").path, "-i", "-t",
                "--cpus", "1", "-m", "512m", "--tmpfs", "/t", "--rm", "--platform", "linux/arm64",
                "--virtualization", "--network", "net", "--kernel", "/kernel", "--add-host", "a:10.0.0.9",
                "--read-only", "--init", "--cap-add", "NET_ADMIN", "--cap-drop", "ALL",
                "--ulimit", "nofile=1024:2048", "--shm-size", "64m",
            ]
            try m.mocker(["run", "-d", "--name", "detached"] + run + ["alpine"])
            // The containers of `compose create` get what a service can set.
            let made = m.folder.appendingPathComponent("made.yaml")
            try """
                services:
                  made:
                    build: .
                    command: ["true"]
                    environment: {A: "1"}
                    volumes: ["/tmp:/host:ro"]
                    ports: ["127.0.0.1:48081:80"]
                    working_dir: /w
                    user: "1"
                    entrypoint: sh
                    cpus: 1
                    mem_limit: 512m
                    platform: linux/arm64
                    init: true
                    cap_add: [NET_ADMIN]
                    cap_drop: [ALL]
                    shm_size: 64m
                """.write(to: made, atomically: true, encoding: .utf8)
            try m.mocker("compose", "-f", made.path, "up", "--no-start")
            try m.interrupt()
            for arguments in [
                ["run", "--name", "attached", "alpine"],
                ["compose", "start"],
                ["exec", "-i", "-t", "-d", "-e", "A=1", "--env-file", "/env", "-u", "1", "-w", "/w", "shop-web-1", "true"],
                ["top", "shop-web-1"], ["diff", "shop-web-1"], ["stats", "--no-stream", "shop-web-1"],
                ["logs", "shop-web-1"], ["cp", "shop-web-1:/a", "/tmp/a"],
                ["start", "old"], ["stop", "-t", "1", "shop-web-1"], ["rm", "-f", "gone"],
                ["build", "-t", "x", "-f", "Dockerfile", "--no-cache", "--build-arg", "A=1", "--platform",
                 "linux/arm64", "--target", "t", "--label", "k=v", "-q", "--progress", "plain", "-o",
                 "type=docker", "--builder", "b", "."],
                ["network", "create", "--subnet", "10.1.0.0/24", "net"], ["network", "rm", "net"],
                ["volume", "create", "--label", "k=v", "new"], ["volume", "rm", "data"],
                ["image", "prune", "-f"], ["builder", "prune", "-f"],
            ] {
                try m.mocker(arguments)
            }
            calls = try m.calls
        }

        var help: [String: [String: Bool]] = [:]
        var problems: [String] = []
        var seen: Set<String> = []
        for call in calls {
            let words = call.split(separator: " ").map(String.init)
            var index = ["image", "network", "volume", "builder"].contains(words[0]) ? 2 : 1
            let verb = words.prefix(index).joined(separator: " ")
            seen.insert(verb)
            if help[verb] == nil { help[verb] = try Self.flags(of: Array(words.prefix(index)), cli: cli) }
            guard let flags = help[verb], !flags.isEmpty else {
                problems.append("no command `container \(verb)`")
                continue
            }
            while index < words.count {
                let word = words[index]
                index += 1
                if word.hasPrefix("-") {
                    guard let takesValue = flags[word] else {
                        problems.append("`container \(verb)` has no \(word)")
                        continue
                    }
                    if takesValue { index += 1 }
                } else if ["run", "create", "exec"].contains(verb) {
                    break  // The rest is the image's command.
                }
            }
        }
        #expect(problems.isEmpty, "\(Set(problems).sorted().joined(separator: "\n"))")
        // A command above that stops early would leave its calls unchecked.
        let expected: Set = [
            "run", "create", "exec", "kill", "start", "stop", "delete", "ls", "inspect", "logs", "cp", "build",
            "image prune", "builder delete", "network create", "network ls", "network delete",
            "volume create", "volume ls", "volume delete",
        ]
        #expect(expected.subtracting(seen) == [], "not called: the commands above no longer reach these")
        // The calls with the most flags.
        for start in ["run --name detached ", "create --name shop-made-1 ", "exec -i -t -d ", "build -t x "] {
            #expect(calls.contains { $0.hasPrefix(start) }, "\(start)")
        }
    }

    /// Each flag in the help of `container <verb>`, with whether it takes a value. Empty when the
    /// CLI has no such command.
    private static func flags(of verb: [String], cli: String) throws -> [String: Bool] {
        // `build` and `builder` are plugins in newer releases, and the root command asks its
        // service about them. Their own programs answer without it.
        let plugin = URL(fileURLWithPath: cli).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("libexec/container/plugins/\(verb[0])/bin/\(verb[0])").path
        let isPlugin = FileManager.default.isExecutableFile(atPath: plugin)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: isPlugin ? plugin : cli)
        process.arguments = (isPlugin ? Array(verb.dropFirst()) : verb) + ["--help"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        let lines = output.split(separator: "\n")
        // A command that only groups others answers for a subcommand it does not have.
        guard process.terminationStatus == 0,
              let usage = lines.first(where: { $0.hasPrefix("USAGE:") }), !usage.contains("<subcommand>")
        else { return [:] }
        var flags: [String: Bool] = [:]
        for line in lines where line.hasPrefix("  -") {
            // "  -e, --env <env>   Set environment variables"
            let synopsis = line.dropFirst(2).components(separatedBy: "  ")[0]
            for name in synopsis.prefix(while: { $0 != "<" }).split(whereSeparator: { ", /".contains($0) }) {
                flags[String(name)] = synopsis.contains("<")
            }
        }
        return flags
    }
}
