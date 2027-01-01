#!/usr/bin/env bash
# Runs mocker against Apple's container runtime on a Mac, which CI cannot do: its machines
# start no containers. Run it before a release. One command, from a checkout:
#
#   scripts/mac-check.sh                  builds this checkout and checks it
#   MOCKER=mocker scripts/mac-check.sh    checks an installed mocker instead
#
# One line per check. PASS and FAIL decide the last line, "RESULT: PASS" or "RESULT: FAIL",
# and the exit status. OPEN is a known gap and does not count; once fixed it reads PASS, and
# its check should then move from `open_gap` to `check`.
#
# Needs macOS 26 on Apple silicon, Apple's container, Xcode 26 and a network. Takes some
# minutes. Creates only containers, networks and volumes named mocker-check-<number>-* and
# removes them at the end. The images it pulls stay, and so does the runtime if it had to be
# started: stopping it would stop everybody's containers.
# shellcheck disable=SC2329 # functions are handed to check, open_gap and retry
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PROJECT="mocker-check-$$"
GAPS="$PROJECT-gaps"
PORT="${PORT:-18080}"
WORK=$(mktemp -d "${WORKDIR:-${TMPDIR:-/tmp}}/mocker-check.XXXXXX")
LOG="$WORK/log"
failed=0

# macOS has no `timeout`; the alarm survives the exec.
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }
mocker() { limit 600 "$MOCKER" "$@"; }
main() { mocker compose -p "$PROJECT" -f "$WORK/$1" "${@:2}"; }
gaps() { mocker compose -p "$GAPS" -f "$WORK/gaps.yaml" "$@"; }

check() { # check <name> <command...>
  printf '\n### %s\n' "$1" >>"$LOG"
  if "${@:2}" >>"$LOG" 2>&1; then echo "PASS  $1"; else echo "FAIL  $1"; failed=1; fi
}
open_gap() {
  printf '\n### %s\n' "$1" >>"$LOG"
  if "${@:2}" >>"$LOG" 2>&1; then echo "PASS  $1"; else echo "OPEN  $1"; fi
}
stop_here() { echo "FAIL  $1"; exit 1; }

cleanup() {
  status=$?
  exec >&3 2>&3 # a signal during a check finds the output going to the log
  [ -e "$WORK/gaps.yaml" ] && { main main.yaml down --volumes; gaps down --volumes; } >>"$LOG" 2>&1
  if [ -z "${ANY_RUNTIME:-}" ]; then
    left=$({ container ls -a; container volume ls; container network ls; } 2>/dev/null | grep "$PROJECT")
    [ -z "$left" ] || printf 'Not removed, please look:\n%s\n' "$left"
  fi
  # The result is always the last line, also after Ctrl-C.
  if [ "$status" = 0 ]; then
    rm -rf "$WORK"
    echo "RESULT: PASS"
  else
    echo "Log: $LOG"
    echo "RESULT: FAIL"
  fi
}

retry() { # retry <seconds> <command...>
  local end=$((SECONDS + $1))
  until "${@:2}"; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 1
  done
}

# Over TCP: while the image sets up a new database, its temporary server listens only on the
# socket.
sql() { main main.yaml exec -T db psql -h 127.0.0.1 -U postgres -tAc "$1"; }
db_answers() { [ "$(sql 'select 1')" = 1 ]; }
row_is_there() { [ "$(sql 'select note from kept')" = hello ]; }
# A file outside every mount: it is gone as soon as the container is a new one.
mark() { main main.yaml exec -T db touch /marker; }
new_container() { main main.yaml exec -T db sh -c 'test ! -e /marker'; }
same_container() { main main.yaml exec -T db test -e /marker; }

exec 3>&1
trap cleanup EXIT
trap 'exit 130' INT TERM

# --- what it runs on --------------------------------------------------------------------

if [ -z "${ANY_RUNTIME:-}" ]; then
  [ "$(uname -sm)" = "Darwin arm64" ] || stop_here "needs a Mac with Apple silicon"
  command -v container >/dev/null || stop_here "Apple's container is not installed (brew install container)"
fi
if [ -z "${MOCKER:-}" ]; then
  echo "Building mocker ..."
  # As the release job builds it.
  build=(swift build --force-resolved-versions -c release)
  "${build[@]}" --product mocker >"$LOG" 2>&1 || { tail -20 "$LOG"; stop_here "mocker builds"; }
  MOCKER="$("${build[@]}" --show-bin-path)/mocker"
fi
if [ -z "${ANY_RUNTIME:-}" ] && ! container system status >/dev/null 2>&1; then
  limit 600 container system start --enable-kernel-install >>"$LOG" 2>&1 || stop_here "container system start"
  echo "Started Apple's runtime. It stays on; stop it with: container system stop"
fi
echo "$("$MOCKER" --version 2>&1 | head -1) | $(container --version 2>/dev/null) | $(sw_vers -productVersion 2>/dev/null)"

# --- files ------------------------------------------------------------------------------

mkdir "$WORK/html"
echo "hello from $PROJECT" >"$WORK/html/index.html"
echo "FROM_FILE=yes" >"$WORK/app.env"

cat >"$WORK/main.yaml" <<YAML
services:
  db:
    image: postgres:15-alpine
    environment:
      POSTGRES_PASSWORD: secret
      PGDATA: /var/lib/postgresql/data/pgdata
    volumes:
      - type: volume
        source: data
        target: /var/lib/postgresql/data
  cache:
    image: redis:7-alpine
  web:
    image: nginx:alpine
    depends_on: [db, cache]
    ports: ["127.0.0.1:$PORT:80"]
    volumes:
      - type: bind
        source: ./html
        target: /usr/share/nginx/html
        read_only: true
  # Its image does not run as root.
  app:
    image: nginxinc/nginx-unprivileged:alpine
    depends_on: [db]
volumes:
  data:
YAML
sed 's/POSTGRES_PASSWORD: secret/&\
      EXTRA: changed/' "$WORK/main.yaml" >"$WORK/changed.yaml"
# The same project, but the volume is no longer declared.
sed -e '/^volumes:$/,$d' "$WORK/changed.yaml" >"$WORK/undeclared.yaml"

cat >"$WORK/gaps.yaml" <<YAML
services:
  db:
    image: postgres:15-alpine
    environment:
      POSTGRES_PASSWORD: secret
    env_file: [app.env]
    healthcheck:
      test: ["CMD", "pg_isready", "-h", "127.0.0.1", "-U", "postgres"]
      interval: 1s
      retries: 60
    volumes: ["data:/var/lib/postgresql/data"]
  probe:
    image: redis:7-alpine
    depends_on:
      db: {condition: service_healthy}
    command: ["sh", "-c", "nc -z -w 2 db 5432 && echo first-try-ok; sleep 600"]
volumes:
  data:
YAML

# --- checks that decide -------------------------------------------------------------------

check "web, Postgres and Redis start" main main.yaml up -d
[ "$failed" = 0 ] || { tail -20 "$LOG"; stop_here "nothing else can be checked"; }
check "Postgres answers a query" retry 90 db_answers
redis_answers() { [ "$(main main.yaml exec -T cache redis-cli ping)" = PONG ]; }
check "Redis answers" retry 30 redis_answers
check "the published port serves the mounted folder" \
  retry 30 sh -c "curl -fsS --max-time 5 http://127.0.0.1:$PORT/ | grep -q '$PROJECT'"
check "web finds db by name" retry 15 main main.yaml exec -T web getent hosts db
check "a service that does not run as root finds db by name" \
  retry 15 main main.yaml exec -T app getent hosts db

write_row() { sql "create table kept(note text)" && sql "insert into kept values ('hello')" && mark; }
check "a row is written" write_row

prints_whole_id() { mocker ps -q | grep -x "$PROJECT-db-1"; }
[ -z "${ANY_RUNTIME:-}" ] && check "ps -q prints an ID that can be passed back" prints_whole_id
# Only the start of our own container's name, so a wrong match can hit nobody else's.
mocker rm -f "$PROJECT-d" >>"$LOG" 2>&1
check "rm -f on half a name removes nothing" same_container

check "a second up succeeds" main main.yaml up -d
check "a second up keeps the container" same_container

refuses_undeclared() {
  local out
  out=$(main undeclared.yaml up -d 2>&1) && return 1
  echo "$out"
  echo "$out" | grep -q "undefined volume"
}
check "up refuses an undeclared volume" refuses_undeclared
check "and has not touched the running container" same_container

check "up with a changed key succeeds" main changed.yaml up -d
check "a changed key makes a new container" new_container
check "the data survives it" retry 90 row_is_there
check "a mark is set before down" mark
check "down succeeds" main main.yaml down
check "up after down succeeds" main main.yaml up -d
check "down has removed the container" new_container
check "the data survives down and up" retry 90 row_is_there

# --- known gaps ---------------------------------------------------------------------------

gaps up -d >"$WORK/gaps.out" 2>&1
cat "$WORK/gaps.out" >>"$LOG"
gaps_db_answers() { [ "$(gaps exec -T db psql -h 127.0.0.1 -U postgres -tAc 'select 1')" = 1 ]; }
probe_was_ready() { gaps logs probe 2>&1 | grep first-try-ok; }
open_gap "Postgres starts on a fresh volume without PGDATA" retry 30 gaps_db_answers
open_gap "env_file is read" gaps exec -T db printenv FROM_FILE
open_gap "a service waits for a healthy database and finds it at once" \
  retry 5 probe_was_ready
open_gap "a key without effect is named" grep -qi healthcheck "$WORK/gaps.out"

exit "$failed"
