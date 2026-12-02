#!/usr/bin/env bash
# Manual HTTP / RPC load benchmark (NOT part of CI). Builds the native release
# binaries, starts the servers under test on 127.0.0.1 and drives them with
# examples/loadgen. Prints one Markdown table (see docs/PERFORMANCE.md).
#
#   ./scripts/bench-http.sh            # 10 s per scenario
#   DURATION=3 ./scripts/bench-http.sh # quicker run
#   AB=1 ./scripts/bench-http.sh       # also cross-check scenario (a) with ab -k
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export PATH="${HOME}/.moon/bin:${PATH}"

DURATION="${DURATION:-10}"
moon build --target native --release examples/loadgen/main examples/todo/main >/dev/null 2>&1
LOADGEN="_build/native/release/build/examples/loadgen/main/main.exe"
TODO="_build/native/release/build/examples/todo/main/main.exe"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/bench-http.XXXXXX")"
PIDS=()
cleanup() {
  for p in "${PIDS[@]+"${PIDS[@]}"}"; do kill -TERM "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "${WORK}"
}
trap cleanup EXIT

# start NAME CMD...: run CMD in the background, wait for its "listening" line,
# print the address (second field, or the "url" of a JSON log line).
start() {
  local name="$1"; shift
  "$@" >"${WORK}/${name}.log" 2>&1 &
  PIDS+=("$!")
  for _ in $(seq 1 200); do
    local addr
    addr="$(sed -n -e 's/^listening \(.*\)$/\1/p' -e 's/.*"message":"listening".*"url":"\([^"]*\)".*/\1/p' "${WORK}/${name}.log" | head -1)"
    if [[ -n "${addr}" ]]; then echo "${addr}"; return 0; fi
    sleep 0.05
  done
  echo "bench-http: ${name} did not start" >&2; cat "${WORK}/${name}.log" >&2; exit 1
}

# The todo service runs as in production: JSON access log per request (to a
# file here), metrics and tracing middleware, file-system KeyValueStore.
PLAIN="$(start plain "${LOADGEN}" serve-plain)"
RPC="$(start rpc "${LOADGEN}" serve-rpc)"
TODO_URL="$(TODO_DATA_DIR="${WORK}/todo-data" TODO_PORT=0 TODO_LOG_LEVEL=info TODO_MAX_CONNECTIONS=4096 start todo "${TODO}" serve)"
curl -fsS -X POST -H 'content-type: application/json' -d '{"title":"bench"}' "${TODO_URL}/todos" >/dev/null

row() { "${LOADGEN}" "$@" | grep '^| [^s-]' | grep -v '^| scenario' ; }

echo "| scenario | conns | requests | errors | req/s | mean ms | p50 ms | p90 ms | p99 ms | max ms |"
echo "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
for c in 1 16 64; do
  row http --url "${PLAIN}/" -c "$c" --duration "${DURATION}" --name "(a) plain GET / pooled HttpClient::live"
done
row http --url "${PLAIN}/" -c 16 --duration "${DURATION}" --mode keepalive --name "(a) plain GET / hand-written keep-alive"
# HttpClient::live without a pool opens one TCP connection per request: macOS
# runs out of ephemeral ports (TIME_WAIT) after ~16k connections, so use a
# request budget.
row http --url "${PLAIN}/" -c 16 --requests 5000 --mode fresh --name "(a) plain GET / new conn per request"
for c in 1 16 64; do
  row http --url "${TODO_URL}/todos/1" -c "$c" --duration "${DURATION}" --name "(b) todo GET /todos/1"
done
for c in 1 16; do
  row http --url "${TODO_URL}/todos" --method POST --body '{"title":"load"}' -c "$c" --duration "${DURATION}" --name "(b) todo POST /todos (file KV)"
done
for c in 1 16 64; do
  row rpc --addr "${RPC}" -c "$c" --duration "${DURATION}" --name "(c) rpc Increment (socket, ndjson)"
done

if [[ "${AB:-0}" == 1 ]] && command -v ab >/dev/null; then
  echo
  echo "ab -k -c 16 -t ${DURATION} ${PLAIN}/ :"
  ab -k -q -c 16 -t "${DURATION}" -n 10000000 "${PLAIN}/" 2>&1 \
    | grep -E 'Requests per second|Failed requests|Time per request.*mean\)|^  (50|90|99|100)%'
fi