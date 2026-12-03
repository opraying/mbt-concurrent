#!/usr/bin/env bash
# Process-level smoke test of the reference todo service (examples/todo/main):
# migrate/seed/serve as a real native binary, CRUD over HTTP with curl, then a
# real SIGTERM while a slow upload is in flight. Checks the in-flight request
# still completes, new connections are refused while draining, the process
# exits 130 (Effect's interrupt exit code) and the shutdown is logged.
# The in-process equivalent lives in examples/todo/todo_e2e_test.mbt.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export PATH="${HOME}/.moon/bin:${PATH}"

command -v curl >/dev/null || { echo "e2e-todo: curl not found, skipped"; exit 0; }

moon build --target native examples/todo/main >/dev/null
BIN="_build/native/debug/build/examples/todo/main/main.exe"
[[ -x "${BIN}" ]] || { echo "e2e-todo: ${BIN} missing" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/todo-e2e.XXXXXX")"
PID=""
cleanup() {
  if [[ -n "${PID}" ]] && kill -0 "${PID}" 2>/dev/null; then kill -KILL "${PID}" 2>/dev/null || true; fi
  rm -rf "${WORK}"
}
trap cleanup EXIT
fail() { echo "e2e-todo: FAIL: $*" >&2; echo "--- server log:" >&2; cat "${WORK}/log" >&2 2>/dev/null || true; exit 1; }

export TODO_DATA_DIR="${WORK}/data" TODO_PORT=0 TODO_SHUTDOWN_TIMEOUT="20 seconds"

out="$("${BIN}" migrate)"; [[ "${out}" == "applied migrations: v1, v2" ]] || fail "migrate: ${out}"
out="$("${BIN}" migrate)"; [[ "${out}" == "store already at schema v2" ]] || fail "migrate twice: ${out}"
out="$("${BIN}" seed --count 2)"; [[ "${out}" == "seeded 2 todos (ids 1,2)" ]] || fail "seed: ${out}"
set +e; "${BIN}" seed --count 0 >/dev/null 2>&1; code=$?; set -e
[[ ${code} -ne 0 ]] || fail "seed --count 0 should be rejected"

"${BIN}" serve >"${WORK}/log" 2>&1 &
PID=$!
URL=""
for _ in $(seq 1 200); do
  URL="$(sed -n 's/.*"message":"listening".*"url":"\([^"]*\)".*/\1/p' "${WORK}/log" | head -1)"
  [[ -n "${URL}" ]] && break
  kill -0 "${PID}" 2>/dev/null || fail "server exited during startup"
  sleep 0.05
done
[[ -n "${URL}" ]] || fail "no listening line in the log"

status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
[[ "$(status "${URL}/healthz")" == 200 ]] || fail "healthz"
[[ "$(status "${URL}/readyz")" == 200 ]] || fail "readyz"
[[ "$(curl -s "${URL}/todos")" == *'"title":"Write a Layer for the database"'* ]] || fail "seeded list"
created="$(curl -s -X POST -H 'content-type: application/json' -d '{"title":"from curl"}' "${URL}/todos")"
[[ "${created}" == *'"id":3'* ]] || fail "create: ${created}"
[[ "$(status -X PATCH -H 'content-type: application/json' -d '{"done":true}' "${URL}/todos/3")" == 200 ]] || fail "patch"
[[ "$(status -X POST -H 'content-type: application/json' -d '{"title":""}' "${URL}/todos")" == 400 ]] || fail "validation"
[[ "$(status "${URL}/todos/99")" == 404 ]] || fail "not found"
[[ "$(curl -s "${URL}/metrics")" == *'http_requests_total{method="POST",route="/todos",status="201"} 1'* ]] || fail "metrics"

# A ~24 KiB JSON body uploaded at 8 KiB/s: the request is in flight for ~3 s.
pad="$(head -c 24000 /dev/zero | tr '\0' ' ')"
printf '{"title":"in flight"%s}' "${pad}" >"${WORK}/body.json"
curl -s -D "${WORK}/slow.headers" -o "${WORK}/slow.body" --limit-rate 8k \
  -X POST -H 'content-type: application/json' --data-binary "@${WORK}/body.json" \
  "${URL}/todos" &
SLOW=$!
sleep 1
kill -TERM "${PID}"
for _ in $(seq 1 100); do grep -q '"shutdown: draining' "${WORK}/log" && break; sleep 0.05; done
grep -q '"shutdown: draining' "${WORK}/log" || fail "no draining log line after SIGTERM"
[[ "$(status --max-time 2 "${URL}/healthz")" == 000 ]] || fail "listener still accepting while draining"
wait "${SLOW}" || fail "in-flight upload failed"
head -1 "${WORK}/slow.headers" | grep -q ' 201' || fail "in-flight request: $(head -1 "${WORK}/slow.headers")"
grep -qi '^connection: close' "${WORK}/slow.headers" || fail "in-flight response without Connection: close"
set +e; wait "${PID}"; code=$?; set -e
PID=""
[[ ${code} -eq 130 ]] || fail "exit code ${code}, expected 130"
grep -q '"shutdown complete"' "${WORK}/log" || fail "no shutdown complete line"
# The upload really was in flight: its todo was created after the drain began.
drain_at="$(grep -n '"shutdown: draining' "${WORK}/log" | head -1 | cut -d: -f1)"
created_at="$(grep -n '"todo created".*"todo_id":"4"' "${WORK}/log" | head -1 | cut -d: -f1 || true)"
[[ -n "${created_at}" && "${created_at}" -gt "${drain_at}" ]] || fail "in-flight todo not created during the drain"

# The in-flight todo was committed: it is there after a restart.
[[ "$("${BIN}" seed --count 1)" == "seeded 1 todos (ids 5)" ]] || fail "restart: in-flight todo missing"
echo "e2e-todo: ok (graceful SIGTERM drain, exit ${code})"
