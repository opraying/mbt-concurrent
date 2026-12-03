#!/usr/bin/env bash
# Cross-runtime interop: our HttpApiClient (MoonBit, native) against an Effect
# 4.2.0 HttpApi server running in node (HttpApi/http_api_interop_live_test.mbt),
# including equality of Effect's OpenAPI document with OpenApi::from_api_json.
#
# Effect is located through EFFECT_DIR (its node_modules/effect directory) or a
# sibling mbt-effect checkout. Unlike the plain test run, which passes with a
# note when node or Effect is missing, this script fails in that case.
set -euo pipefail
cd "$(dirname "$0")/../.."
export PATH="${MOON_HOME:-$HOME/.moon}/bin:$PATH"
out="$(moon test --target native \
  HttpApi/http_api_interop_live_test.mbt \
  HttpApi/http_api_interop_harness_test.mbt 2>&1)" || {
  printf '%s\n' "$out"
  exit 1
}
printf '%s\n' "$out"
if printf '%s\n' "$out" | grep -q "skipped live HttpApi interop"; then
  echo "http_api interop: node or Effect not available (set EFFECT_DIR)" >&2
  exit 1
fi
