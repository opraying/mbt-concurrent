#!/usr/bin/env bash
# Cross-runtime interop tests against Effect 4.2 running in Node:
#   - Rpc: our RpcClient <-> Effect RpcServer and Effect RpcClient <-> our
#     RpcServer, over HTTP and WebSocket (make_protocol_websocket and
#     to_http_effect_websocket), with json, ndjson, jsonRpc, ndJsonRpc
#     and schemaBinary (RpcSerialization.layerSchemaBinary, byte-compatible
#     frames and holes) (Rpc/rpc_interop_live_test.mbt).
#   - Otlp: our OTLP/JSON trace, metric and log export bodies against Effect's
#     OtlpTracer/OtlpMetrics/OtlpLogger for the same fixed inputs
#     (Otlp/otlp_interop_live_test.mbt).
#   - DevTools: our DevToolsClient <-> Effect DevToolsServer and Effect
#     DevTools.layer <-> our DevToolsServer over WebSocket NDJSON
#     (DevTools/devtools_live_test.mbt).
#   - HttpApi: our HttpApiClient against an Effect HttpApi server, and Effect's
#     OpenAPI document against ours (scripts/interop/http_api.sh).
# Runs only when node and an Effect checkout are available (EFFECT_DIR pointing
# at its node_modules/effect, or a sibling mbt-effect checkout); otherwise it
# prints why and exits 0. The tests use ephemeral ports and bounded waits.
# Usage: ./scripts/interop/run.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
export PATH="${HOME}/.moon/bin:${PATH}"

if ! command -v node >/dev/null 2>&1; then
  echo "interop: skipped (node not found)"
  exit 0
fi

effect_root=""
for d in "${EFFECT_DIR:+${EFFECT_DIR}/../..}" "${PWD}/../../mbt-effect" "${PWD}/../mbt-effect"; do
  if [[ -n "${d}" && -f "${d}/node_modules/effect/dist/rpc/index.js" && -f "${d}/node_modules/effect/dist/observability/index.js" && -f "${d}/node_modules/@effect/platform-node/dist/NodeHttpServer.js" ]]; then
    effect_root="$(cd "${d}" && pwd)"
    break
  fi
done
if [[ -z "${effect_root}" ]]; then
  echo "interop: skipped (effect not found: set EFFECT_DIR to <checkout>/node_modules/effect)"
  exit 0
fi
export EFFECT_DIR="${effect_root}/node_modules/effect"
echo "interop: effect $(node -p "require('${EFFECT_DIR}/package.json').version") at ${effect_root}, node $(node --version)"

status=0
for pkg in Rpc Otlp DevTools; do
  echo "==> interop: ${pkg}"
  if ! out="$(moon test --target native -p "${pkg}" -f '*interop*' 2>&1)"; then
    status=1
  fi
  printf '%s\n' "${out}" | grep -v '^Warning\|^ *[│╭╰─]' || true
  # The tests pass trivially when they cannot reach Effect; here they must run.
  if grep -q 'skipped .* interop with Effect' <<<"${out}"; then
    echo "interop: ${pkg} tests skipped although Effect was found" >&2
    status=1
  fi
  if ! grep -q 'Total tests: [1-9][0-9]*, passed: [0-9]*, failed: 0\.' <<<"${out}"; then
    status=1
  fi
done
echo "==> interop: HttpApi"
if ! ./scripts/interop/http_api.sh >/tmp/interop-http-api.$ 2>&1; then
  status=1
fi
grep -v '^Warning\|^ *[│╭╰─]' /tmp/interop-http-api.$ || true
rm -f /tmp/interop-http-api.$
if [[ "${status}" -ne 0 ]]; then
  echo "interop: FAILED" >&2
  exit 1
fi
echo "interop: ok"