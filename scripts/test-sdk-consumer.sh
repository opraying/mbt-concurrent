#!/usr/bin/env bash
# Unpack a packed SDK tarball into a temporary workspace and verify a standalone
# consumer app via moon.work on both --target native and --target js.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="${HOME}/.moon/bin:${PATH}"
ROOT="$(pwd)"
if [[ -z "${MOON_HOME:-}" && -d "${ROOT}/../../mbt-platforms/local-registry/moon-home" ]]; then
  export MOON_HOME="$(cd "${ROOT}/../../mbt-platforms/local-registry/moon-home" && pwd)"
fi
unset MOON_REGISTRY_API MOONCAKES_REGISTRY

VERSION="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' moon.mod | head -1)"
if [[ -z "${VERSION}" ]]; then
  echo "error: could not parse version from moon.mod" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mbt-concurrent-sdk-consumer.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

mkdir -p _release
TARBALL="${ROOT}/_release/concurrent-${VERSION}.tar.gz"
if [[ "${CONCURRENT_SDK_REUSE:-0}" != 1 || ! -f "${TARBALL}" ]]; then
  echo "==> packing SDK (${VERSION})"
  ./scripts/pack-sdk.sh
fi

SDK="concurrent-${VERSION}"
tar -xzf "${TARBALL}" -C "${WORK}"

for excluded in examples tests scripts node_modules flake.nix flake.lock .zed .envrc .mooncakes; do
  if [[ -e "${WORK}/${SDK}/${excluded}" ]]; then
    echo "error: packed SDK contains excluded path '${excluded}'" >&2
    exit 1
  fi
done

DEMO="${WORK}/hello-consumer"
mkdir -p "${DEMO}"

cat > "${WORK}/moon.work" <<EOF
members = [
  "${SDK}",
  "hello-consumer",
]
EOF

cat > "${DEMO}/moon.mod" <<EOF
name = "demo/hello_consumer"
version = "0.1.0"
import {
  "opraying/concurrent@${VERSION}",
}
preferred_target = "native"
supported_targets = "native+js"
EOF

cat > "${DEMO}/moon.pkg" <<'EOF'
import {
  "moonbitlang/core/async",
  "opraying/concurrent/Concurrent",
  "opraying/concurrent/Stm",
  "opraying/concurrent/Async",
}

pkgtype(kind: "executable")

supported_targets = "native+js"

options(
  "allow-experimental-packages": [ "moonbitlang/core/async" ],
)
EOF

cat > "${DEMO}/main.mbt" <<'EOF'
///|
async fn main {
  let q : @Stm.TxQueue[Int] = @Stm.TxQueue::new(2)
  let ans : Ref[Int] = { val: -1 }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      if @Async.atomically(tx => q.take(tx).unwrap_or(-1)) is Success(v) {
        ans.val = v
      }
    })
    group.spawn_bg(() => {
      @async.sleep(5)
      ignore(@Async.atomically(tx => q.offer(tx, 42)))
    })
  })
  println(
    "mbt-concurrent sdk consumer: ok (" +
    @Concurrent.version() +
    ", stm=" +
    ans.val.to_string() +
    ")",
  )
}
EOF

EXPECTED="mbt-concurrent sdk consumer: ok (${VERSION}, stm=42)"

echo "==> native consumer check + run"
NATIVE_OUT="$(cd "${DEMO}" && moon check . --target native --deny-warn >/dev/null && moon run . --target native)"
if [[ "${NATIVE_OUT}" != "${EXPECTED}" ]]; then
  echo "error: native output mismatch: ${NATIVE_OUT}" >&2
  exit 1
fi

echo "==> js consumer check + run"
JS_OUT="$(cd "${DEMO}" && moon check . --target js --deny-warn >/dev/null && moon run . --target js)"
if [[ "${JS_OUT}" != "${EXPECTED}" ]]; then
  echo "error: js output mismatch: ${JS_OUT}" >&2
  exit 1
fi

echo "mbt-concurrent sdk consumer: ok (native + js)"
