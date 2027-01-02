import Testing
@testable import Mocker

@Suite("Options without effect are named in a warning")
struct IgnoredOptionsTests {
    @Test("run names what would otherwise be believed")
    func run() throws {
        let given = [
            "--sysctl", "a=1", "--privileged",
            "--no-healthcheck", "--log-opt", "max-size=1m", "--pids-limit", "5", "--restart", "always",
            "--hostname", "db", "--pull", "always",
        ]
        #expect(Set(try Run.parse(given + ["alpine"]).ignoredOptions)
            == Set(given.filter { $0.hasPrefix("--") }))
    }

    @Test("run is silent for options that work")
    func runWorking() throws {
        #expect(try Run.parse([
            "-d", "--rm", "--name", "db", "--hostname", "db", "-e", "A=1", "-v", "/a:/b", "-p", "80:80",
            "-m", "1g", "--cpus", "2", "--pull", "missing", "--restart", "no", "--read-only", "--init",
            "--cap-add", "NET_ADMIN", "--cap-drop", "ALL", "--ulimit", "nofile=1", "--shm-size", "64m",
            "alpine",
        ]).ignoredOptions.isEmpty)
    }

    @Test("run does not read the container's own command as options")
    func runCommand() throws {
        #expect(try Run.parse(["alpine", "sh", "--sysctl", "x"]).ignoredOptions.isEmpty)
    }

    @Test("compose up, create, run")
    func compose() throws {
        #expect(try ComposeUp.parse(["-d", "--build", "--force-recreate", "--pull", "missing"]).ignoredOptions.isEmpty)
        #expect(try ComposeUp.parse(["--no-start", "--scale", "web=3", "--remove-orphans", "--wait"]).ignoredOptions
            == ["--no-start", "--remove-orphans", "--scale", "--wait"])
        #expect(try ComposeCreate.parse(["--scale", "web=3"]).ignoredOptions == ["--scale"])
        #expect(try ComposeRun.parse(["--rm", "-e", "A=1", "--no-deps", "web"]).ignoredOptions.isEmpty)
        #expect(try ComposeRun.parse(["-u", "1000", "--cap-drop", "ALL", "--env-from-file", ".env", "web"]).ignoredOptions
            == ["--cap-drop", "--env-from-file"])
    }

    @Test("compose config names the lists it does not print")
    func composeConfig() throws {
        #expect(try ComposeConfig.parse(["--services", "--format", "yaml"]).ignoredOptions.isEmpty)
        #expect(try ComposeConfig.parse(["--images", "--format", "json"]).ignoredOptions == ["--format", "--images"])
    }

    @Test("network create and build")
    func networkAndBuild() throws {
        #expect(try NetworkCreate.parse(["--subnet", "10.0.0.0/24", "net"]).ignoredOptions.isEmpty)
        #expect(try NetworkCreate.parse(["--internal", "net"]).ignoredOptions == ["--internal"])
        #expect(try Build.parse(["-t", "a", "--load", "--provenance=false", "."]).ignoredOptions.isEmpty)
        #expect(try Build.parse(["--secret", "id=a", "--push", "."]).ignoredOptions == ["--push", "--secret"])
        #expect(try Build.parse(["--builder", "remote", "."]).ignoredOptions == ["--builder"])
        #expect(try Run.parse(["--add-host", "db:10.0.0.2", "alpine"]).ignoredOptions == ["--add-host"])
    }

    @Test("logs, exec, update, network connect, compose logs and build")
    func others() throws {
        #expect(try Logs.parse(["-f", "--tail", "5", "web"]).ignoredOptions.isEmpty)
        #expect(try Logs.parse(["--since", "1h", "-t", "web"]).ignoredOptions == ["--since", "--timestamps"])
        #expect(try Exec.parse(["--privileged", "web", "ls"]).ignoredOptions == ["--privileged"])
        #expect(try Update.parse(["--restart", "always", "web"]).ignoredOptions == ["--restart"])
        #expect(try NetworkConnect.parse(["--alias", "db", "net", "web"]).ignoredOptions == ["--alias"])
        #expect(try ComposeLogs.parse(["--tail", "5", "--since", "1h"]).ignoredOptions == ["--since"])
        #expect(try ComposeBuildCommand.parse(["--no-cache", "--build-arg", "A=1"]).ignoredOptions.isEmpty)
        #expect(try ComposeBuildCommand.parse(["--push", "--ssh", "default"]).ignoredOptions == ["--push", "--ssh"])
    }

    @Test("--tail takes all and a number below zero as every line")
    func tail() throws {
        #expect(try Logs.parse(["--tail", "5", "web"]).tail?.lines == 5)
        #expect(try Logs.parse(["--tail=-1", "web"]).tail == TailCount(argument: "all"))
        #expect(try ComposeLogs.parse(["--tail", "all"]).tail?.lines == nil)
        #expect(throws: (any Error).self) { try Logs.parse(["--tail", "x", "web"]) }
    }
}
