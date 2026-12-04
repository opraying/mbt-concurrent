#!/usr/bin/env bash
# Unpack a packed SDK tarball into a temporary workspace and verify a standalone
# consumer app exercising all 33 packages via moon.work on native, wasm, and js.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="${HOME}/.moon/bin:${PATH}"
ROOT="$(pwd)"
if [[ -z "${MOON_HOME:-}" && -d "${ROOT}/../../mbt-platforms/local-registry/moon-home" && -d "${ROOT}/../../mbt-platforms/local-registry/moon-home/registry/cache/moonbitlang/x" ]]; then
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

for excluded in examples docs tests scripts node_modules flake.nix flake.lock .zed .envrc .mooncakes; do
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
supported_targets = "native+wasm+js"
EOF

cat > "${DEMO}/moon.pkg" <<'EOF'
import {
  "moonbitlang/core/async",
  "opraying/concurrent/Concurrent",
  "opraying/concurrent/Data",
  "opraying/concurrent/Config",
  "opraying/concurrent/Stm",
  "opraying/concurrent/Schema",
  "opraying/concurrent/Observe",
  "opraying/concurrent/Async",
  "opraying/concurrent/Schedule",
  "opraying/concurrent/Testing",
  "opraying/concurrent/Layer",
  "opraying/concurrent/State",
  "opraying/concurrent/Persistence",
  "opraying/concurrent/Resilience",
  "opraying/concurrent/Stream",
  "opraying/concurrent/Encoding",
  "opraying/concurrent/Platform",
  "opraying/concurrent/Net",
  "opraying/concurrent/Http",
  "opraying/concurrent/Cli",
  "opraying/concurrent/Otlp",
  "opraying/concurrent/HttpApi",
  "opraying/concurrent/Rpc",
  "opraying/concurrent/Protobuf",
  "opraying/concurrent/Crypto",
  "opraying/concurrent/Mcp",
  "opraying/concurrent/Jose",
  "opraying/concurrent/DevTools",
  "opraying/concurrent/Sql",
  "opraying/concurrent/SqlPg",
  "opraying/concurrent/SqlSqlite",
  "opraying/concurrent/Redis",
  "opraying/concurrent/GraphQL",
  "opraying/concurrent/Ai",
}

pkgtype(kind: "executable")

supported_targets = "native+wasm+js"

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
  let breaker = @Resilience.CircuitBreaker::make(
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(100L),
  )
  let cb_out : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breaker.protect_async(
    () => @Concurrent.Outcome::Success(7),
  )
  let cb_v = match cb_out {
    @Concurrent.Outcome::Success(v) => v
    _ => -1
  }

  // 7. Data (HashRing + ByteSize) + Config (Redacted) + Persistence (KeyValueStore)
  let ring : @Data.HashRing[String] = @Data.HashRing::make(replicas=8)
  ring.add("node-a", label="node-a")
  let ring_ok = ring.get("k1") == Some("node-a")
  let prov = @Config.ConfigProvider::from_entries([("TOKEN", "secret-42")][:])
  let secret_cfg = @Config.Config::redacted("TOKEN").load(prov)
  let cfg_ok = match secret_cfg {
    Ok(r) => r.to_string() == "<redacted>" && r.value() == "secret-42"
    Err(_) => false
  }
  let kv = @Persistence.KeyValueStore::memory()
  ignore(kv.set("k", "v"))
  let kv_ok = kv.get("k") == @Concurrent.Outcome::Success(Some("v")) &&
    kv.compare_and_set("k", expected=Some("v"), new_value=Some("w")) ==
    @Concurrent.Outcome::Success(true)

  // 8. Observe (MetricRegistry + Summary) + Layer (ManagedRuntime)
  let reg_tag : @Layer.ServiceTag[@Observe.MetricRegistry] = @Layer.ServiceTag::make(
    "Registry",
  )
  let reg_layer : @Layer.Layer[String] = @Layer.Layer::sync(reg_tag, () => {
    @Observe.MetricRegistry::make()
  })
  let layer_v = match @Layer.ManagedRuntime::make(reg_layer) {
    @Concurrent.Exit::ExitSuccess(rt) => {
      let reg = rt.service(reg_tag).unwrap()
      let c = reg.counter("sdk_smoke", labels=[("env", "test")][:])
      c.inc()
      let v = c.value().to_int()
      ignore(rt.dispose())
      v
    }
    _ => -1
  }

  // 9. Testing (Gen + check)
  let prop_ok = @Testing.check(
    @Testing.Gen::int_between(0, 50),
    x => x + 0 == x,
    runs=20,
    seed=7UL,
  ).is_passed()

  // 10. Schema + Platform + Http + Net + Cli + Encoding + Otlp + HttpApi + Rpc
  let schema_ok = @Schema.Schema::int_from_string().decode_json_string_result("\"99\"") ==
    Ok(99)
  let mem_fs = @Platform.FileSystem::memory()
  let mem_p = @Platform.Path::posix().join(["/sdk", "ok.txt"][:])
  let plat_ok = mem_fs.make_directory("/sdk", recursive=true).is_success() &&
    mem_fs.write_file_string(mem_p, "yes").is_success() &&
    mem_fs.read_file_string(mem_p) == @Concurrent.Outcome::Success("yes")
  let http_client = @Http.HttpRouter::empty()
    .get("/ping", _req => {
      @Concurrent.Outcome::Success(@Http.HttpServerResponse::text("pong"))
    })
    .to_client()
  let http_pool = @Http.HttpClientPool::new(
    options=@Http.HttpClientPoolOptions::new(max_connections_per_host=Some(4)),
  )
  let _pooled_client = @Http.HttpClient::live(pool=http_pool)
  http_pool.close()
  let pool_ok = http_pool.is_closed() && http_pool.stats().open == 0
  let http_ok = match http_client.get("http://localhost/ping") {
    @Concurrent.Outcome::Success(r) =>
      r.text() == @Concurrent.Outcome::Success("pong") && pool_ok
    _ => false
  }
  let (sock_a, sock_b) = @Net.Socket::pair()
  let ws_codec_ok = @Net.WebSocketHandshake::accept_key(
      "dGhlIHNhbXBsZSBub25jZQ==",
    ) ==
    "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=" &&
    @Net.WebSocketFrame::new(Text, b"hi").encode() == b"\x81\x02hi"
  let ws_client_ok = @Net.WebSocketDeflate::negotiate("permessage-deflate") is
    Some(_) &&
    (try {
      @Net.WebSocketUrl::parse("wss://sdk.example/chat").port == 443
    } catch {
      _ => false
    })
  let net_ok = ws_codec_ok &&
    ws_client_ok &&
    sock_a.write_string("ok").is_success() &&
    sock_a.end().is_success() &&
    sock_b.read_string() == @Concurrent.Outcome::Success(Some("ok"))
  sock_a.close()
  sock_b.close()
  let cli_ok = @Cli.Command::make(
    "sdk",
    @Cli.Flag::string("env").as_param(),
    handler=(_v, _ctx) => @Concurrent.Outcome::Success(()),
  )
    .run_with_args(["--env", "prod"][:], version="0.5.0")
    .is_success()
  let enc_ok = @Encoding.Base64::encode_string("hi") == "aGk="
  let otlp_ok = @Otlp.OtlpResource::make(service_name="sdk").service_name_unsafe() ==
    "sdk"
  let api_ok = @HttpApi.OpenApi::from_api_json(@HttpApi.HttpApi::make("sdk"))
    .stringify()
    .contains("3.1.0")
  // 11. Protobuf (wire format: field 1 = 150)
  let pb = @Protobuf.ProtobufWriter::make()
  pb.tag(1, Varint)
  pb.int32(150)
  let pb_bytes = pb.finish()
  let pb_ok = pb_bytes == b"\x08\x96\x01" &&
    (try {
      let r = @Protobuf.ProtobufReader::make(pb_bytes)
      ignore(r.tag())
      r.int32() == 150
    } catch {
      _ => false
    })
  let rpc_ok = @Rpc.RpcGroup::empty()
    .add(
      @Rpc.Rpc::make(
        "echo",
        payload=@Schema.Schema::string(),
        success=@Schema.Schema::string(),
        error=@Schema.Schema::string(),
      ),
    )
    .has("echo")
  let mcp_ok = @Mcp.ProtocolVersion::negotiate(
      "2025-06-18",
      @Mcp.ProtocolVersion::all(),
    ) ==
    @Mcp.ProtocolVersion::V2025_06_18 &&
    @Mcp.McpServer::make(name="sdk", version="1").server_info().name == "sdk"

  // 11. Crypto (HMAC-SHA256 + XChaCha20-Poly1305 round trip on a seeded DRBG)
  let rng = @Crypto.SecureRandom::deterministic(seed=1UL)
  let hmac = @Crypto.Mac::make(rng)
  let crypto_mac_ok = match @Crypto.Mac::key(HmacSha256, b"sdk-key"[:]) {
    @Concurrent.Outcome::Success(k) =>
      hmac.verify(k, hmac.sign(k, b"msg"[:]), b"msg"[:])
    _ => false
  }
  let aead = @Crypto.Aead::make(rng)
  let aead_key = aead.generate_key(XChaCha20Poly1305)
  let nonce = b"0123456789abcdef01234567"
  let signer = @Crypto.Signature::make(rng)
  let crypto_sig_ok = match
    signer.generate_key_pair(@Crypto.SignatureAlgorithm::ed25519()) {
    @Concurrent.Outcome::Success(pair) =>
      match signer.sign(pair.private_key, b"sdk"[:]) {
        @Concurrent.Outcome::Success(sig) =>
          signer.verify(pair.public_key, sig[:], b"sdk"[:]) ==
          @Concurrent.Outcome::Success(true)
        _ => false
      }
    _ => false
  }
  let crypto_ok = crypto_mac_ok &&
    crypto_sig_ok &&
    (match aead.encrypt(aead_key, b"sdk"[:], nonce=nonce[:]) {
      @Concurrent.Outcome::Success(boxed) =>
        aead.decrypt(aead_key, boxed[:], nonce=nonce[:]) ==
        @Concurrent.Outcome::Success(b"sdk")
      _ => false
    })

  // 12. Jose (HS256 compact JWS sign + verify)
  let jose_ok = match
    @Jose.Jwk::parse(
      "{\"kty\":\"oct\",\"k\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"}",
    ) {
    @Concurrent.Outcome::Success(jwk) =>
      match @Jose.Jwk::import_secret(@Config.Redacted::make(jwk), HS256) {
        @Concurrent.Outcome::Success(key) =>
          match @Jose.Jws::sign(b"sdk"[:], key) {
            @Concurrent.Outcome::Success(jws) =>
              @Jose.Jws::verify(jws, key) is @Concurrent.Outcome::Success(_)
            _ => false
          }
        _ => false
      }
    _ => false
  }

  // 13. DevTools (Effect-compatible devtools wire codec)
  let devtools_ok = (try
    @DevTools.Request::decode(@DevTools.Request::Ping.encode())
  catch {
    _ => @DevTools.Request::MetricsSnapshot([])
  }) is Ping &&
    @DevTools.Response::MetricsRequest.encode() == "{\"_tag\":\"MetricsRequest\"}"
  // 14. Sql (pg compiler binds values) + SqlPg (connection URL config)
  let (sql_text, sql_params) = @Sql.Compiler::pg().compile(
    @Sql.sql(["SELECT * FROM ", " WHERE id = ", ""], [@Sql.identifier("users"), 7]),
  )
  let pg_cfg = @SqlPg.PgConfig::from_url("postgres://u:p@h:5433/db") catch {
    _ => @SqlPg.PgConfig::make()
  }
  let sql_ok = sql_text == "SELECT * FROM \"users\" WHERE id = $1" &&
    sql_params == [@Sql.SqlValue::Int(7L)] &&
    pg_cfg.port == 5433
  // 15. GraphQL (SDL schema + graphql() request pipeline with safe limits)
  let graphql_ok = match
    (try {
      Some(@GraphQL.GraphQLSchema::from_sdl("type Query { hello: String! }"))
    } catch {
      _ => None
    }) {
    Some(schema) =>
      @GraphQL.graphql(schema, "{ hello }", root_value={ "hello": "sdk" })
      .to_json()
      .stringify() ==
      "{\"data\":{\"hello\":\"sdk\"}}"
    None => false
  }
  // 16. Redis (RESP encode + URL config, no live server)
  let redis_cfg = @Redis.RedisConfig::from_url("redis://:s3cret@127.0.0.1:6380/2") catch {
    _ => @Redis.RedisConfig::make()
  }
  let redis_ok = redis_cfg.port == 6380 &&
    redis_cfg.database == 2 &&
    redis_cfg.password == Some("s3cret") &&
    @Redis.escape_key_segment("a:b") == "a%3Ab" &&
    @Redis.lua_sha1(@Redis.lua_cas()).length() == 40 &&
    @Redis.encode_command(["PING"][:]).length() == 14

  // 17. SqlSqlite (engine identity, no live database)
  let sqlite_ok = @SqlSqlite.engine_name().length() > 0 &&
    @SqlSqlite.engine_version_string().length() > 0

  // 18. Ai (prompt + scripted language model)
  let ai_ok = @Ai.Prompt::make("sdk").plain_text() == "sdk" &&
    (try {
      @Ai.LanguageModel::scripted([[@Ai.text_response(text="ok")]])
        .generate_text_from("hi")
        .text() == "ok"
    } catch {
      _ => false
    })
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
    ", ext=" +
    (if ring_ok &&
      cfg_ok &&
      kv_ok &&
      prop_ok &&
      schema_ok &&
      plat_ok &&
      http_ok &&
      net_ok &&
      cli_ok &&
      enc_ok &&
      otlp_ok &&
      api_ok &&
      rpc_ok &&
      pb_ok &&
      crypto_ok &&
      jose_ok &&
      devtools_ok &&
      sql_ok &&
      mcp_ok &&
      graphql_ok &&
      redis_ok &&
      sqlite_ok &&
      ai_ok {
      "ok"
    } else {
      "fail"
    }) +
    ")",
  )
}
EOF

EXPECTED="mbt-concurrent sdk consumer: ok (${VERSION}, dur=25, stm=42, sched=2, state=5, stream=20, cb=7, layer=1, ext=ok)"

echo "==> native consumer check + run"
NATIVE_OUT="$(cd "${DEMO}" && moon check . --target native --deny-warn >/dev/null && moon run . --target native)"
if [[ "${NATIVE_OUT}" != "${EXPECTED}" ]]; then
  echo "error: native output mismatch: ${NATIVE_OUT}" >&2
  exit 1
fi

echo "==> wasm consumer check + run"
WASM_OUT="$(cd "${DEMO}" && moon check . --target wasm --deny-warn >/dev/null && moon run . --target wasm)"
if [[ "${WASM_OUT}" != "${EXPECTED}" ]]; then
  echo "error: wasm output mismatch: ${WASM_OUT}" >&2
  exit 1
fi

echo "==> js consumer check + run"
JS_OUT="$(cd "${DEMO}" && moon check . --target js --deny-warn >/dev/null && moon run . --target js)"
if [[ "${JS_OUT}" != "${EXPECTED}" ]]; then
  echo "error: js output mismatch: ${JS_OUT}" >&2
  exit 1
fi

echo "mbt-concurrent sdk consumer: ok (33 packages on native + wasm + js)"
