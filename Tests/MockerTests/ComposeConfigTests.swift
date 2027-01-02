import Testing
import Foundation
import MockerKit
@testable import Mocker

/// `mocker compose config` is meant to show the resolved configuration that `up`
/// will actually apply. Before this fix it silently dropped `mem_limit` and
/// `deploy.resources.limits/reservations` — the exact "compose mem_limit stripped"
/// complaint in #62 — even though `ComposeOrchestrator.startService` already wires
/// `service.memLimit` into the container's `-m` flag. These tests lock in that the
/// printed config now reflects the resource limits that get applied.
@Suite("Compose Config Tests")
struct ComposeConfigTests {

    @Test("compose config prints mem_limit as deploy.resources.limits.memory")
    func composeConfigPrintsMemLimit() throws {
        let composeFile = try ComposeFile.parse("""
        services:
          app:
            image: nginx:latest
            mem_limit: 2g
        """)

        let output = ComposeConfig.renderConfig(composeFile: composeFile, projectName: "proj")

        #expect(output.contains("deploy:"))
        #expect(output.contains("limits:"))
        #expect(output.contains("memory: 2g"))
    }

    @Test("compose config prints deploy.resources.limits.cpus and reservations")
    func composeConfigPrintsDeployResources() throws {
        let composeFile = try ComposeFile.parse("""
        services:
          app:
            image: nginx:latest
            deploy:
              resources:
                limits:
                  cpus: "0.50"
                  memory: 512M
                reservations:
                  cpus: "0.25"
                  memory: 256M
        """)

        let output = ComposeConfig.renderConfig(composeFile: composeFile, projectName: "proj")

        #expect(output.contains("cpus: \"0.50\""))
        #expect(output.contains("memory: 512M"))
        #expect(output.contains("reservations:"))
        #expect(output.contains("cpus: \"0.25\""))
        #expect(output.contains("memory: 256M"))
    }

    @Test("compose config omits deploy block when no resource limits are set")
    func composeConfigOmitsDeployWhenUnset() throws {
        let composeFile = try ComposeFile.parse("""
        services:
          app:
            image: nginx:latest
        """)

        let output = ComposeConfig.renderConfig(composeFile: composeFile, projectName: "proj")

        #expect(!output.contains("deploy:"))
    }

    @Test("compose config prints the resolved project name, not the literal 'default'")
    func composeConfigPrintsResolvedName() throws {
        let composeFile = try ComposeFile.parse("""
        services:
          app:
            image: nginx:latest
        """)

        let output = ComposeConfig.renderConfig(composeFile: composeFile, projectName: "myproj")

        #expect(output.hasPrefix("name: myproj"))
        #expect(!output.contains("name: default"))
    }

    @Test("compose config prints a plain $ so that the output can be loaded again")
    func composeConfigEscapesDollar() throws {
        let yaml = "services:\n  app:\n    image: nginx\n    environment:\n      - CHECK=pg_isready -U $${DB_USER}\n      - \"KEY=one\\ntwo\"\n"
        let dir = FileManager.default.temporaryDirectory
        let composeFile = try ComposeFile.load(content: yaml, projectDir: dir)
        #expect(composeFile.services["app"]?.environment["CHECK"] == "pg_isready -U ${DB_USER}")

        let output = ComposeConfig.renderConfig(composeFile: composeFile, projectName: "proj")
        #expect(output.contains("CHECK=pg_isready -U $${DB_USER}"))
        let again = try ComposeFile.load(content: output, projectDir: dir)
        #expect(again.services["app"]?.environment == composeFile.services["app"]?.environment)
    }

    @Test("Service selection matches the exact service, not a name substring")
    func serviceSelectionIsExact() {
        let web = ContainerInfo(
            id: "1", name: "proj-web-1", image: "nginx", state: .running, status: "running",
            created: Date(), labels: ["com.mocker.compose.project": "proj",
                                      "com.mocker.compose.service": "web"]
        )
        let webhook = ContainerInfo(
            id: "2", name: "proj-webhook-1", image: "nginx", state: .running, status: "running",
            created: Date(), labels: ["com.mocker.compose.project": "proj",
                                      "com.mocker.compose.service": "webhook"]
        )

        #expect(ComposeOrchestrator.belongs(web, to: "web", projectName: "proj"))
        #expect(!ComposeOrchestrator.belongs(webhook, to: "web", projectName: "proj"))
    }

    @Test("An unlabeled container is never claimed by a project")
    func unlabeledContainersAreOutOfScope() {
        // Naming alone cannot tell project `app` + service `prod-web` apart from project
        // `app-prod` + service `web`, and down/restart remove what they select.
        let unlabeled = ContainerInfo(id: "3", name: "proj-web-1", image: "nginx", state: .running, status: "running", created: Date())

        #expect(!ComposeOrchestrator.belongs(unlabeled, toProject: "proj"))
        #expect(!ComposeOrchestrator.belongs(unlabeled, to: "web", projectName: "proj"))
    }

    @Test("compose build tags images <project>-<service>, never the bare service name")
    func buildPlanUsesProjectPrefixedTag() throws {
        let compose = try ComposeFile.parse("""
        services:
          caddy:
            build:
              context: ./caddy
          api:
            image: registry.example.com/api:v1
            build:
              context: ./api
          nobuild:
            image: nginx:latest
        """)

        let plan = ComposeBuildCommand.buildPlan(composeFile: compose, project: "laradock", services: [])

        #expect(plan.map(\.name) == ["api", "caddy"])
        // An explicit image: is the tag; otherwise the project-prefixed default.
        #expect(plan.map(\.tag) == ["registry.example.com/api:v1", "laradock-caddy:latest"])
    }

    @Test("compose build honors the requested service subset")
    func buildPlanFiltersServices() throws {
        let compose = try ComposeFile.parse("""
        services:
          web:
            build:
              context: ./web
          worker:
            build:
              context: ./worker
        """)

        let plan = ComposeBuildCommand.buildPlan(composeFile: compose, project: "proj", services: ["worker"])

        #expect(plan.map(\.tag) == ["proj-worker:latest"])
    }

    @Test("A sibling project's containers are never in scope")
    func projectScopingIsExact() {
        let sibling = ContainerInfo(
            id: "5", name: "app-prod-web-1", image: "nginx", state: .running, status: "running",
            created: Date(), labels: ["com.mocker.compose.project": "app-prod",
                                      "com.mocker.compose.service": "web"]
        )
        let own = ContainerInfo(
            id: "6", name: "app-web-1", image: "nginx", state: .running, status: "running",
            created: Date(), labels: ["com.mocker.compose.project": "app",
                                      "com.mocker.compose.service": "web"]
        )

        #expect(!ComposeOrchestrator.belongs(sibling, toProject: "app"))
        #expect(ComposeOrchestrator.belongs(own, toProject: "app"))
        #expect(!ComposeOrchestrator.belongs(sibling, to: "web", projectName: "app"))
        #expect(ComposeOrchestrator.belongs(own, to: "web", projectName: "app"))
    }

    @Test("compose config renders build: as Compose long form, not a Swift description")
    func composeConfigRendersBuildSection() throws {
        let compose = try ComposeFile.parse("""
        services:
          api:
            build:
              context: ./api
              dockerfile: Dockerfile.dev
              args:
                VERSION: "1.2"
        """)

        let output = ComposeConfig.renderConfig(composeFile: compose, projectName: "proj")

        #expect(output.contains("    build:"))
        #expect(output.contains("      context: ./api"))
        #expect(output.contains("      dockerfile: Dockerfile.dev"))
        // In quotes, as in the file: bare, `3.10` would be read back as 3.1.
        #expect(output.contains("        VERSION: \"1.2\""))
        #expect(!output.contains("ComposeBuild("))
    }

    @Test("compose config renders environment as KEY=value, not a Swift tuple")
    func composeConfigRendersEnvironment() throws {
        let compose = try ComposeFile.parse("""
        services:
          app:
            image: nginx:latest
            environment:
              - FOO=bar
              - "NOTE=has # hash"
        """)

        let output = ComposeConfig.renderConfig(composeFile: compose, projectName: "proj")

        #expect(output.contains("      - FOO=bar"))
        #expect(!output.contains("(key:"))
        // A `#` would start a YAML comment if left bare.
        #expect(output.contains("      - \"NOTE=has # hash\""))
    }

    @Test("config output stays valid YAML for values that would break it")
    func composeConfigOutputRoundTrips() throws {
        let compose = try ComposeFile.parse("""
        services:
          app:
            image: nginx:latest
            environment:
              - "NOTE=has # hash"
              - "URL=http://example.com:8080"
        """)

        let output = ComposeConfig.renderConfig(composeFile: compose, projectName: "proj")
        let reparsed = try ComposeFile.parse(output)

        #expect(reparsed.services["app"]?.environment["NOTE"] == "has # hash")
        #expect(reparsed.services["app"]?.environment["URL"] == "http://example.com:8080")
    }

    @Test("config output holds no control character, and reading it gives the same values")
    func composeConfigEscapesControlCharacters() throws {
        let file = try ComposeFile.parse(#"""
        services:
          "a\eb":
            image: "img\e[2K\r:1"
            command: ["x\r\ny", "\u2028"]
            environment: {KEY: "v\e[1A\t"}
            build: {context: "/c\ed", args: {"k\e": "1"}}
            ports: ["80\e:80"]
        volumes: {"v\e": {}}
        """#)
        let output = ComposeConfig.renderConfig(composeFile: file, projectName: "proj")
        let raw = output.unicodeScalars.filter { $0 != "\n" && $0.properties.generalCategory == .control }
        #expect(raw.isEmpty, "\(output.debugDescription)")

        let service = try #require(ComposeFile.parse(output).services["a\u{1B}b"])
        #expect(service.image == "img\u{1B}[2K\r:1")
        #expect(service.command == ["x\r\ny", "\u{2028}"])
        #expect(service.environment["KEY"] == "v\u{1B}[1A\t")
        #expect(service.build?.args == ["k\u{1B}": "1"])
    }

    @Test("relative paths become absolute, other sources stay")
    func composeConfigAnchorsPaths() throws {
        var compose = try ComposeFile.parse("""
        services:
          a: {build: ./app, volumes: ["./data:/data", "named:/x"]}
          b: {build: "https://example.com/x.git"}
        """)
        compose.anchorRelativePaths(to: URL(fileURLWithPath: "/srv/p"))
        #expect(compose.services["a"]?.build?.context == "/srv/p/app")
        #expect(compose.services["a"]?.volumes == ["/srv/p/data:/data", "named:/x"])
        #expect(compose.services["b"]?.build?.context == "https://example.com/x.git")
    }

    @Test("config output gives the same services, networks and volumes again")
    func composeConfigKeepsEverything() throws {
        let dir = FileManager.default.temporaryDirectory
        let compose = try ComposeFile.load(content: """
        services:
          db:
            image: postgres:17
            build: {context: ., args: {PY: "3.10", DEBUG: "yes"}}
            environment: {EMPTY: "", VERSION: "3.10"}
            command: ["sleep", 3600, "a: b # c", "yes"]
            entrypoint: ["/bin/sh", "-c"]
            volumes: ["data:/var/lib/postgresql/data", "./conf:/etc/conf:ro"]
            networks: [back, shared]
            labels: {"com.example.on": true, "note": "cost: $$5"}
            restart: "no"
            hostname: "01"
            working_dir: /srv
            platform: linux/arm64
            shm_size: 64m
            cap_add: [NET_ADMIN]
            cap_drop: [ALL]
            init: true
            ulimits: {nofile: {soft: 1024, hard: 2048}, nproc: 512}
            memswap_limit: 2g
            deploy:
              resources: {limits: {pids: 100}}
              restart_policy: {delay: 5s, max_attempts: 3, window: 60s}
          web:
            image: nginx
            depends_on: {db: {condition: service_started}}
        networks:
          back:
          shared: {external: true, name: company}
        volumes:
          data:
          logs: {driver: nfs}
        """, projectDir: dir)
        try compose.validateVolumes()

        let output = ComposeConfig.renderConfig(composeFile: compose, projectName: "2024")
        let again = try ComposeFile.load(content: output, projectDir: dir)

        #expect(again.name == "2024")
        #expect(again.services["db"]?.environment["EMPTY"] == "")
        try again.validateVolumes()
        try again.validateNetworkReferences()
        for name in ["db", "web"] {
            let (before, after) = (try #require(compose.services[name]), try #require(again.services[name]))
            #expect(ComposeService.hash(of: after) == ComposeService.hash(of: before), "\(output)")
            #expect(after.dependsOn == before.dependsOn)
            #expect(after.build == before.build)
        }
        #expect(again.networks["shared"]?.external == true)
        #expect(again.networks["shared"]?.customName == "company")
        #expect(again.networks["back"]?.external == false)
        #expect(Set(again.volumes.keys) == ["data", "logs"])
        #expect(again.volumes["logs"]?.driver == "nfs")
    }

    @Test("--rmi accepts only all|local and rejects anything else")
    func rmiValidation() throws {
        #expect(try ComposeDown.parseRemoveImages(nil) == nil)
        #expect(try ComposeDown.parseRemoveImages("all") == .all)
        #expect(try ComposeDown.parseRemoveImages("local") == .local)
        // Previously any value was accepted and then ignored, which looked like success.
        #expect(throws: MockerError.self) {
            _ = try ComposeDown.parseRemoveImages("everything")
        }
    }
}
