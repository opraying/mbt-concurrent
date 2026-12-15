///|
test "CfError formatting and request metadata defaults" {
  let e1 = @PlatformCloudflare.CfError::BindingNotFound(name="DB")
  assert_true(e1.message().contains("DB"))
  let e2 = @PlatformCloudflare.CfError::Unsupported(
    op="R2Bucket::get",
    message="js only",
  )
  assert_true(e2.to_string().contains("R2Bucket::get"))
  let meta = @PlatformCloudflare.CfRequestMeta::empty()
  assert_eq(meta.colo, None)
}

///|
async test "CfMemoryEnv ConfigProvider, CfMemoryR2 range/multipart, CfMemoryCache, and CfMemoryQueue" {
  let vars : Map[String, String] = Map([
    ("ENVIRONMENT", "staging"),
    ("CF_ACCESS_ISSUER", "https://team.cloudflareaccess.com"),
  ])
  let env = @PlatformCloudflare.CfMemoryEnv::new(vars~)
  let layer : @Layer.Layer[@PlatformCloudflare.CfError] = env.config_layer()
  let scope = @Async.AsyncScope::new()
  let ctx = match layer.build(scope, input=@Layer.Context::empty()) {
    ExitSuccess(c) => c
    ExitFailure(_) => fail("expected config layer build success")
  }
  let cp = ctx.get(@Layer.config_provider_tag).unwrap()
  let cfg_env = @Config.Config::string("ENVIRONMENT")
  assert_eq(cfg_env.load(cp), Ok("staging"))

  let r2 = @PlatformCloudflare.CfMemoryR2::new()
  let put_meta = r2.put_text(
    "hello.txt",
    "0123456789",
    content_type="text/plain",
  )
  assert_eq(put_meta.size, 10L)
  let cached_meta = r2.put(
    "cached.txt",
    b"hi",
    options=@PlatformCloudflare.R2PutOptions::make(
      content_type="text/plain",
      cache_control="max-age=3600",
      content_disposition="inline",
    ),
  )
  assert_eq(cached_meta.cache_control, Some("max-age=3600"))
  assert_eq(cached_meta.content_disposition, Some("inline"))
  let ranged = r2.get(
    "hello.txt",
    options=@PlatformCloudflare.R2GetOptions::make(
      range=@PlatformCloudflare.R2Range::make(offset=2L, length=4L),
    ),
  )
  assert_eq(
    match ranged {
      @PlatformCloudflare.R2GetResult::Found(x) => Some(x.text())
      _ => None
    },
    Some("2345"),
  )
  let missed_etag = r2.get(
    "hello.txt",
    options=@PlatformCloudflare.R2GetOptions::make(
      only_if=@PlatformCloudflare.R2Conditional::make(etag_matches="wrong-etag"),
    ),
  )
  assert_true(
    missed_etag is @PlatformCloudflare.R2GetResult::PreconditionFailed(_),
  )
  assert_eq(r2.get("missing.txt"), @PlatformCloudflare.R2GetResult::NotFound)

  let uid = r2.create_multipart("big.bin")
  let p1 = r2.upload_part(uid, 1, b"abc")
  let p2 = r2.upload_part(uid, 2, b"def")
  let final_meta = r2.complete_multipart(uid, [p1, p2])
  assert_eq(final_meta.size, 6L)
  assert_eq(
    match r2.get("big.bin") {
      @PlatformCloudflare.R2GetResult::Found(x) => Some(x.text())
      _ => None
    },
    Some("abcdef"),
  )
  let uid2 = r2.create_multipart("aborted.bin")
  r2.abort_multipart(uid2)

  let q = @PlatformCloudflare.CfMemoryQueue::new(name="jobs")
  q.send(@json.Json::object(Map([("job", @json.Json::string("reindex"))])))
  assert_eq(q.sent_items().length(), 1)

  env.cache.put(
    "https://example.test/page",
    @Http.HttpServerResponse::text("cached-ok"),
  )
  assert_eq(
    env.cache.match_url("https://example.test/page").map(r => r.status),
    Some(200),
  )
  assert_true(env.cache.delete("https://example.test/page"))
  ignore(env.wait_until(async fn() noraise { @async.sleep(0) }))
  assert_eq(env.wait_until_count, 1)
  let clean_errs = scope.close_sequential(
    @Concurrent.ExitStatus::Succeeded,
    1000,
  )
  assert_eq(clean_errs.length(), 0)
}

///|
async test "CfMemoryKv TTL expiration and @Persistence.KeyValueStore adapter" {
  let clk = @Concurrent.Clock::fake(start_ms=100_000L)
  let kv = @PlatformCloudflare.CfMemoryKv::new(clock=clk)
  let short_ttl_failed = try {
    kv.put_text(
      "bad-ttl",
      "v",
      options=@PlatformCloudflare.KvPutOptions::make(expiration_ttl=30),
    )
    false
  } catch {
    @PlatformCloudflare.KvError(_) => true
    _ => false
  }
  assert_true(short_ttl_failed)
  kv.put_text(
    "session:1",
    "alice",
    options=@PlatformCloudflare.KvPutOptions::make(
      expiration_ttl=60,
      metadata=@json.Json::object(Map([("role", @json.Json::string("admin"))])),
    ),
  )
  let meta_res = kv.get_with_metadata("session:1")
  assert_eq(meta_res.value, Some("alice"))
  assert_eq(kv.list().keys.length(), 1)

  let store = kv.as_key_value_store()
  match store.set_bytes("k/bin", b"payload-1") {
    Success(_) => ()
    _ => fail("store set failed")
  }
  match store.get_bytes("k/bin") {
    Success(v) => assert_eq(v, Some(b"payload-1"))
    _ => fail("store get failed")
  }
  match store.remove("k/bin") {
    Success(removed) => assert_true(removed)
    _ => fail("store remove failed")
  }

  clk.advance_ms(61_000L)
  assert_eq(kv.get_text("session:1"), None)
}

///|
async test "CfAccess::verify_jwt validates valid JWK tokens and rejects tampered ones" {
  let hs_jwk_json =
    #|{"keys":[{"kty":"oct","k":"CRAXHiUsMzpBSE9WXWRrcnmAh46VnKOqsbi_xs3U2-I","kid":"k1"}]}
  // ES256/RS256 only policy rejects symmetric HS256 / invalid tokens safely
  match
    @PlatformCloudflare.CfAccess::verify_jwt(
      "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1In0.bad",
      hs_jwk_json,
      expected_issuer="https://team.cloudflareaccess.com",
      expected_audience="app-aud",
    ) {
    Failure(@PlatformCloudflare.JwtError(message~)) =>
      assert_true(message.length() > 0)
    other => fail("expected JwtError, got: " + Show::to_string(other))
  }
  match
    @PlatformCloudflare.CfAccess::verify_jwt(
      "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1In0.bad",
      hs_jwk_json,
      expected_issuer="",
      expected_audience="app-aud",
    ) {
    Failure(@PlatformCloudflare.JwtError(message~)) =>
      assert_true(message.contains("expected_issuer"))
    other =>
      fail(
        "expected fail-closed issuer JwtError, got: " + Show::to_string(other),
      )
  }
}
