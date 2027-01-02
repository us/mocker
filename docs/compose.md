---
title: Compose Guide
---

# Compose Guide

Mocker supports Docker Compose v2 syntax for defining and running multi-container applications.

---

## File Format

Mocker reads standard `docker-compose.yml` / `docker-compose.yaml` files.

```yaml
version: "3.8"   # optional
name: <project>  # optional, sets the project name

include:         # optional, pulls in other compose files
  - <path>

services:
  <name>:
    image: <image>      # use an existing image
    build: <path>       # or build from a Dockerfile

networks:
  <name>:
    driver: bridge
    external: true      # declared elsewhere: joined, never created or removed
    name: <real-name>   # explicit name, used verbatim without the project prefix

volumes:
  <name>:
    driver: local
    external: true      # declared elsewhere: never created or removed by mocker
    name: <real-name>   # explicit name, used verbatim without the project prefix
```

### include

Split a project across files with the Compose `include` element, in short or long form:

```yaml
include:
  - services/database.yml
  - path: services/api.yml
    project_directory: .
    env_file: .env.api
```

Relative paths inside an included file resolve against that entry's
`project_directory`, which defaults to the directory of the included file. Each
included file interpolates variables from its own `env_file` (default: `.env`
beside it) and from the env of the file that includes it, which wins. The including file's own definitions win over anything it includes.

---

## Services

`up`, `create` and `run` name every key that has no effect in a warning, once per key with the
services that set it. The file still runs. These keys are honoured:

| Where | Keys |
|---|---|
| top level | `services`, `networks`, `volumes`, `include`, `name` |
| service | `image`, `build`, `command`, `entrypoint`, `environment`, `ports`, `volumes`, `networks`, `depends_on`, `labels`, `working_dir`, `platform`, `mem_limit`, `shm_size`, `cpus`, `cap_add`, `cap_drop`, `init`, `ulimits`, `profiles`, `env_file`, `user` |
| `build` | `context`, `dockerfile`, `target`, `args` |
| `depends_on` | `condition: service_started` (start order only) and `service_healthy`, `required` |
| `healthcheck` | `test`, `interval`, `timeout`, `retries`, `start_period`, `start_interval`, `disable`; only where a service waits for it |
| `deploy` | `resources.limits.memory`, `resources.limits.cpus` |
| long `volumes` entry | `type` (`volume`, `bind`), `source`, `target`, `read_only` |
| `networks.<name>` | `driver` (`bridge`), `name`, `external` |
| `volumes.<name>` | `name`, `external` |

With `depends_on: {db: {condition: service_healthy}}`, `up`, `create` and `run` start the service only when the
`healthcheck` of `db` has passed. mocker runs the check itself, in the container, and only while it waits: no health
status is kept or shown, and the `HEALTHCHECK` of an image is not read. The first try is made at once and does not count
towards `retries`. When `db` exits or is unhealthy, the service is not started and the command fails; with
`required: false` it warns and goes on. Only a `healthcheck` in the Compose file is read: when `db` has none there, the
service is started without waiting, with a warning. `restart` and `start` do not wait.
`condition: service_completed_successfully` is not honoured, as the runtime gives no exit code.

`compose run` uses the service in the same way as `up`, with these differences, as in Docker:

- Its `ports` are published only with `--service-ports`; `--publish` publishes others.
- The container is named `<project>-<service>-run-<id>` (or `--name`). `up`, `stop`, `restart`, `logs` and the other
  commands leave it alone, `ps` shows it with `-a`, and `down` removes it
  only with `--remove-orphans`; `down -v` keeps the volumes it uses.
- A command, `-e`, `-v`, `-w`, `-u`, `-l` and `--entrypoint` on the command line win over the file.
- The services in `depends_on` are started first, unless `--no-deps`.
- A named volume that only one service mounts attaches to one running container: `run` stops with an error while
  that service is up. Use `compose exec`, or stop the service.

A foreground `compose run` cannot find the other services by name: mocker writes the names into the `/etc/hosts` of a
running container, which is too late for a command that has already started. With `-d` they are written.

Supported fields per service:

```yaml
services:
  myservice:
    image: nginx:latest
    build: ./app              # or build config (see below)
    command: ["sh", "-c", "..."]
    ports:
      - "8080:80"
      - "443:443/tcp"
    environment:
      - KEY=value             # list form
      KEY2: value2            # map form
      SECRET: ${MY_SECRET}    # interpolation from .env or shell
    volumes:
      - ./host/path:/container/path
      - ./config.yml:/app/config.yml:ro
    networks:
      - frontend
      - backend
    depends_on:
      - db
    labels:
      app: myservice
```

### Build configuration

```yaml
services:
  app:
    build:
      context: ./app
      dockerfile: Dockerfile.prod
```

Shorthand (uses `./app/Dockerfile`):

```yaml
services:
  app:
    build: ./app
```

---

## Profiles

A service with `profiles` starts only when one of them is active. Name them with `--profile NAME`
(repeatable), or else in `COMPOSE_PROFILES` (comma separated), from the shell or `.env`; `*` is every
profile. A service named on the command line is enabled without that. `down`, `stop`, `kill` and
`logs` leave the containers of inactive profiles alone.

## Environment Variables

### Interpolation

Reference variables from shell or `.env` file:

```yaml
environment:
  - DB_PASSWORD=${DB_PASSWORD:-secret}
  - API_KEY=${MY_API_KEY}
```

Mocker loads `.env` from the project directory (`--project-directory`, otherwise the
directory of the first `-f` file). Shell environment takes priority over `.env`.

The rules are those of `docker compose`:

| Form | Result |
|---|---|
| `$NAME`, `${NAME}` | the value; if it is not set, an empty text and a warning |
| `${NAME:-text}`, `${NAME-text}` | `text` if `NAME` is missing (with `:` also if it is empty) |
| `${NAME:?message}`, `${NAME?message}` | the command stops with `message` if `NAME` is missing |
| `${NAME:+text}`, `${NAME+text}` | `text` if `NAME` has a value, else nothing |
| `$$` | a plain `$` |

Defaults can hold other variables: `${A:-${B}}`. Variables work in values, not in keys, and a
value never changes the structure of the file. In `.env`, put single quotes around a value
that holds a plain `$`.

---

## Volumes

A named volume that one service mounts is a native `container` volume: an ext4 image the
container owns, so images that `chown` their data directory (redis, postgres) work. The
runtime attaches a native volume to one running container at a time, so a volume that
several services mount is created as a shared directory under
`~/.mocker/volumes/<project>-<volume>/_data` instead, where the container cannot `chown`.

```yaml
services:
  web:
    image: nginx
    volumes: ["static:/usr/share/nginx/html:ro"]   # shared: directory volume
  builder:
    image: node
    volumes: ["static:/out"]
  db:
    image: postgres:15
    environment:
      POSTGRES_PASSWORD: secret
      PGDATA: /var/lib/postgresql/data/pgdata      # see below
    volumes: ["pgdata:/var/lib/postgresql/data"]   # one service: native volume
volumes:
  static:
  pgdata:
```

A new native volume is not empty: it holds the `lost+found` folder of its filesystem.
Postgres refuses to create a database in a folder that is not empty ("directory exists but
is not empty"), so point `PGDATA` at a subfolder of the mount, as above. Set it for a new
database only: an existing one would stay in its old place and a second, empty one would
start beside it.

Volumes created by earlier releases are directories and keep working as they are.

## Networking

Networks declared in the file are created in the container runtime and services are
attached to them. A service joins every network it lists, and only services that share a
network can reach each other, so a project can keep `web` and `db` apart while `api` sits
on both. The first network listed carries the default route (with the mapping form of
`networks:`, the first by name). Tested with `container` 1.5.0; older runtimes can fail to
start a container on two networks.

Services on the same network can reach each other by service name:

```yaml
services:
  api:
    environment:
      - DB_HOST=db     # resolves to the db service

networks:
  backend:
    driver: bridge
```

---

## Dependency Ordering

`depends_on` controls startup order. Mocker performs a topological sort:

```yaml
services:
  web:
    depends_on: [api]
  api:
    depends_on: [db, cache]
  db:
    image: postgres:15
  cache:
    image: redis:alpine
```

Startup order: `db` + `cache` → `api` → `web`

---

## Project Naming

Container and resource names follow Docker Compose v2 convention:

```
<project>-<service>-<index>
```

The project name is resolved in this order, first match wins:

1. `-p` / `--project-name`
2. `COMPOSE_PROJECT_NAME` in the environment
3. `COMPOSE_PROJECT_NAME` in the project directory's `.env`
4. top-level `name:` in the compose file
5. the project directory's name

The resolved name is lowercased, and any character outside `[a-z0-9_-]` becomes a dash.
If the directory's name has no letter a to z and no digit, give a name in one of the other ways: mocker
stops and asks for it, as Docker does. Older versions used `default` there; `-p default` still reaches
what they started.
`mocker compose config` prints the name it resolved, and the file can read it back as
`${COMPOSE_PROJECT_NAME}`.

```bash
mocker compose -p staging up -d
```

| Resource | Name |
|----------|------|
| Container | `myapp-web-1` |
| Network | `myapp-frontend` |
| Volume | `myapp-pgdata` |

---

## Commands

### Start services

```bash
mocker compose up -d
mocker compose up -d postgres api     # specific services only
mocker compose -f staging.yml up -d
mocker compose -p myproject up -d
```

### Check status

```bash
mocker compose ps
```

### View logs

```bash
mocker compose logs
mocker compose logs api
mocker compose logs --follow api
```

### Restart

```bash
mocker compose restart
mocker compose restart api
```

### Force stop

```bash
mocker compose kill
mocker compose kill api
```

### Tear down

```bash
mocker compose down

# also remove the project's named volumes
mocker compose down -v
```

`-v` removes the volumes declared in the top-level `volumes:` section. Volumes marked
`external: true` are never removed.

```bash
# also remove the services' images
mocker compose down --rmi local   # only images compose built
mocker compose down --rmi all     # pulled images too
```

---

## Example: Web + API + Database

```yaml
version: "3.8"

services:
  web:
    image: nginx:1.25
    ports:
      - "80:80"
    volumes:
      - ./nginx.conf:/etc/nginx/nginx.conf:ro
    depends_on: [api]
    networks: [public]

  api:
    image: myapp:latest
    environment:
      - DATABASE_URL=postgres://user:pass@db:5432/myapp
      - REDIS_URL=redis://cache:6379
    depends_on: [db, cache]
    networks: [public, private]

  db:
    image: postgres:15
    environment:
      POSTGRES_USER: user
      POSTGRES_PASSWORD: pass
      POSTGRES_DB: myapp
    networks: [private]

  cache:
    image: redis:alpine
    networks: [private]

networks:
  public:
  private:
```

```bash
mocker compose up -d
mocker compose ps
mocker compose down
```
