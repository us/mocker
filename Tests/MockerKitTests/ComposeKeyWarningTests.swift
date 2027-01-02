import Foundation
import Testing
@testable import MockerKit

@Suite("Compose keys without effect")
struct ComposeKeyWarningTests {
    @Test("a file of honoured keys and of values that change nothing gets no line")
    func honoured() throws {
        let file = try ComposeFile.parse("""
            version: "3.8"
            name: shop
            x-common: {user: root}
            services:
              db: {image: db}
              web:
                image: web
                build: {context: ., dockerfile: Dockerfile, target: app, args: {A: b}}
                command: [serve]
                entrypoint: [/bin/app]
                environment: {A: b}
                ports: ["8080:80"]
                expose: ["80"]
                labels: {a: b}
                working_dir: /app
                platform: linux/arm64
                networks: {front: null}
                depends_on: {db: {condition: service_started, required: true, restart: false}}
                volumes:
                  - data:/data
                  - {type: volume, source: data, target: /more, read_only: true, volume: {nocopy: true}}
                  - {type: bind, source: ./src, target: /src, consistency: cached, bind: {create_host_path: true}}
                mem_limit: 1g
                shm_size: 64m
                cpus: 2
                deploy: {replicas: 1, mode: replicated, resources: {limits: {memory: 1g, cpus: "2"}}}
                restart: "no"
                privileged: false
                init: false
                tty: false
                scale: 1
                pull_policy: missing
                healthcheck: {disable: true}
                profiles: []
                x-note: hello
            networks:
              front: {driver: bridge, name: net, external: false, internal: false}
            volumes:
              data: {driver: local}
            """)
        #expect(file.unreadKeyWarnings == [])
    }

    @Test("every other key gets one line, with all its services")
    func ignored() throws {
        let file = try ComposeFile.parse("""
            models: {llm: {model: x}}
            secrets: {token: {file: ./token}}
            services:
              web:
                image: web
                healthcheck: {test: [CMD, "true"]}
                restart: always
                depends_on: {db: {condition: service_healthy, restart: true}}
                deploy: {replicas: 3, resources: {limits: {pids: 10}, reservations: {memory: 1g}}}
                networks: {front: {aliases: [www]}}
                volumes:
                  - {type: bind, source: ./src, target: /src, bind: {create_host_path: false}}
                  - {type: tmpfs, target: /tmp, tmpfs: {size: 10}}
              db:
                image: db
                healthcheck: {test: [CMD, "true"]}
                profiles: [debug]
                env_file: .env.db
                secrets: [token]
                a_key_of_tomorrow: 1
                build: {context: ., no_cache: true}
            networks:
              front: {internal: true}
            volumes:
              data: {driver: nfs, driver_opts: {type: nfs}}
            """)
        #expect(file.unreadKeyWarnings == [
            "models is ignored",
            "networks.front.internal is ignored",
            "volumes.data.driver is ignored",
            "volumes.data.driver_opts is ignored",
            "a_key_of_tomorrow is ignored (db)",
            "build.no_cache is ignored (db)",
            "depends_on.condition: service_healthy is ignored, the service starts without waiting for it (web)",
            "depends_on.restart is ignored (web)",
            "deploy.replicas is ignored, one container is started (web)",
            "deploy.resources.limits.pids is ignored (web)",
            "deploy.resources.reservations is ignored (web)",
            "env_file is ignored, its variables are missing in the container (db)",
            "healthcheck is ignored, nothing waits for it (db, web)",
            "networks.front.aliases is ignored (web)",
            "restart is ignored, a container that stops is not started again (web)",
            "secrets is ignored, the files are missing in the container (db)",
            "volumes.bind.create_host_path is ignored (web)",
        ])
    }

    @Test("merged files warn once, and only for the services that are started")
    func mergedAndFiltered() throws {
        let merged = ComposeFile.merge([
            try ComposeFile.parse("services: {web: {image: web, user: a}, job: {image: job, init: true}}"),
            try ComposeFile.parse("services: {web: {user: b}}"),
        ])
        #expect(merged.filtering(services: ["web"]).unreadKeyWarnings
            == ["user is ignored, the container runs as the image's user (web)"])
    }

    @Test("compose run names what it leaves out, in the service and its dependencies")
    func run() throws {
        let file = try ComposeFile.parse("""
            services:
              web: {image: web, environment: {A: b}, command: serve, depends_on: [db], user: a}
              db: {image: db, user: b}
            """)
        #expect(file.unreadKeyWarnings(run: "web", replaced: ["command", "depends_on"]) == [
            "user is ignored, the container runs as the image's user (web)",
        ])
        // The dependencies are started too.
        #expect(file.unreadKeyWarnings(run: "web", replaced: []) == [
            "user is ignored, the container runs as the image's user (db, web)",
        ])
    }
}
