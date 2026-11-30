#!/usr/bin/env bash
# Unpack a packed SDK tarball into a temporary workspace and verify a standalone
# consumer app exercising all 9 packages via moon.work on --target native and --target js.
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
  "opraying/concurrent/Schedule",
  "opraying/concurrent/State",
  "opraying/concurrent/Stream",
  "opraying/concurrent/Resilience",
  "opraying/concurrent/Observe",
  "opraying/concurrent/Layer",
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
  // 1. Concurrent (Duration + Cause/Exit)
  let dur_ms = @Concurrent.Duration::millis(25L).to_millis().unwrap_or(0L)

  // 2. Stm + Async (TxQueue + suspending atomically)
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let ans : Ref[Int32] = { val: -1 }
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

  // 3. Schedule (StepSchedule + retry)
  let tries : Ref[Int32] = { val: 0 }
  let retry_out = @Schedule.retry(
    @Schedule.StepSchedule::recurs(2),
    () => {
      tries.val = tries.val + 1
      if tries.val < 2 {
        @Concurrent.Outcome::Failure("retry")
      } else {
        @Concurrent.Outcome::Success(tries.val)
      }
    },
    sleep_ms=_ms => true,
  )
  let retry_v = match retry_out {
    @Concurrent.Outcome::Success(v) => v
    _ => -1
  }

  // 4. State (Queue + Cache)
  let cache : @State.Cache[String, Int32, String] = @State.Cache::new(
    capacity=4,
    lookup=k => @Concurrent.Outcome::Success(k.length()),
  )
  let cache_v = match cache.get("hello") {
    @Concurrent.Outcome::Success(v) => v
    _ => -1
  }

  // 5. Stream (range + map + run_fold)
  let stream_out : @Concurrent.Outcome[Int32, String] = @Stream.Stream::range(
      1,
      5,
    )
    .map(x => x * 2)
    .run_fold(0, (acc, x) => acc + x)
  let stream_v = match stream_out {
    @Concurrent.Outcome::Success(v) => v
    _ => -1
  }

  // 6. Resilience (CircuitBreaker + RateLimiter)
  let breaker = @Resilience.CircuitBreaker::new(
    max_failures=2,
    reset_timeout_ms=100L,
  )
  let cb_out : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breaker.protect_async(
    () => @Concurrent.Outcome::Success(7),
  )
  let cb_v = match cb_out {
    @Concurrent.Outcome::Success(v) => v
    _ => -1
  }

  // 7. Observe (MetricRegistry) + Layer (ServiceTag + with_layer)
  let reg_tag : @Layer.ServiceTag[@Observe.MetricRegistry] = @Layer.ServiceTag::new(
    "Registry",
  )
  let reg_layer : @Layer.Layer[String] = @Layer.Layer::sync(reg_tag, () => {
    @Observe.MetricRegistry::new()
  })
  let (layer_out, _) = @Layer.with_layer(reg_layer, ctx => {
    let reg = ctx.get(reg_tag).unwrap()
    let c = reg.counter("sdk_smoke")
    c.inc()
    @Concurrent.Outcome::Success(c.value().to_int())
  })
  let layer_v = match layer_out {
    @Concurrent.Outcome::Success(v) => v
    _ => -1
  }

  println(
    "mbt-concurrent sdk consumer: ok (" +
    @Concurrent.version() +
    ", dur=" +
    dur_ms.to_string() +
    ", stm=" +
    ans.val.to_string() +
    ", sched=" +
    retry_v.to_string() +
    ", state=" +
    cache_v.to_string() +
    ", stream=" +
    stream_v.to_string() +
    ", cb=" +
    cb_v.to_string() +
    ", layer=" +
    layer_v.to_string() +
    ")",
  )
}
EOF

EXPECTED="mbt-concurrent sdk consumer: ok (${VERSION}, dur=25, stm=42, sched=2, state=5, stream=20, cb=7, layer=1)"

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

echo "mbt-concurrent sdk consumer: ok (9 packages on native + js)"
