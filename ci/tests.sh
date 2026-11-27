#!/usr/bin/env bash
# The full Go suite, for a nightly Pushleft `tests` schedule in .pl.yaml: server/
# against SQLite and against PostgreSQL (GLIPH_TEST_PG, server/testdb_test.go),
# plus control/. JUnit XML lands in reports/junit/.
# Not scheduled yet: org gliph has no github.com read credential, so `pl plan`
# refuses the schedule. Until then CI's test:server lane runs the SQLite half.
#
#   ci/tests.sh               every lane
#   ci/tests.sh rerun <name>  one failed test again, on both databases (Pushleft's rerun)
#
# The runner VM has Docker but no Go, so the tests run in the golang image; the module
# and build caches live in .ci-cache, the schedule's cache path.
# Not on a dev machine as is: it binds 5432. Locally, `cd server && go test ./...`.
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
mkdir -p reports/junit .ci-cache

if ! docker inspect -f '{{.State.Running}}' ci-postgres 2>/dev/null | grep -q true; then
  docker rm -f ci-postgres >/dev/null 2>&1
  docker run -d --name ci-postgres -p 127.0.0.1:5432:5432 -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17 >/dev/null \
    || { echo "postgres did not start" >&2; exit 1; }
fi
for _ in $(seq 60); do docker exec ci-postgres pg_isready -q && break; sleep 1; done

PG=postgres://postgres@127.0.0.1:5432/postgres?sslmode=disable
# control/ skips (and so "passes") without its database: create it every run.
docker exec ci-postgres psql -qU postgres -c 'DROP DATABASE IF EXISTS gliph_control_test' -c 'CREATE DATABASE gliph_control_test' \
  || { echo "could not create gliph_control_test" >&2; exit 1; }
CONTROL=postgres://postgres@127.0.0.1:5432/gliph_control_test?sslmode=disable
go_() {
  docker run --rm --network host -v "$ROOT:/src" -w /src \
    -e GOMODCACHE=/src/.ci-cache/gomod -e GOCACHE=/src/.ci-cache/gobuild -e GOPATH=/src/.ci-cache/go \
    golang:1.26-bookworm bash -c "$1"
}
SUM='go run gotest.tools/gotestsum@v1.13.0'

if [ "${1:-}" = rerun ]; then
  # ponytail: a rerun runs the name in both modules and on both databases; a name only one has passes trivially in the other.
  n=$(printf %q "^$2\$")
  go_ "(cd server && go test -count=1 -run $n ./... && GLIPH_TEST_PG='$PG' go test -count=1 -run $n ./...) && (cd control && GLIPH_CONTROL_TEST_DSN='$CONTROL' go test -count=1 -run $n ./...)"
  exit
fi

rm -f reports/junit/*.xml
go_ "
  rc=0
  (cd server && $SUM --junitfile ../reports/junit/server-sqlite.xml -- -count=1 ./...) || rc=1
  (cd server && GLIPH_TEST_PG='$PG' $SUM --junitfile ../reports/junit/server-postgres.xml -- -count=1 ./...) || rc=1
  (cd control && GLIPH_CONTROL_TEST_DSN='$CONTROL' $SUM --junitfile ../reports/junit/control.xml -- -count=1 ./...) || rc=1
  chown -R $(id -u):$(id -g) reports .ci-cache
  exit \$rc"
