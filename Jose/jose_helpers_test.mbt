///|
fn[A] ok(out : @Concurrent.Outcome[A, @Jose.JoseError]) -> A {
  match out {
    Success(a) => a
    Failure(e) => abort("unexpected failure: \{e}")
    _ => abort("unexpected outcome")
  }
}

///|
fn[A] jwt_ok(out : @Concurrent.Outcome[A, @Jose.JwtError]) -> A {
  match out {
    Success(a) => a
    Failure(e) => abort("unexpected failure: \{e}")
    _ => abort("unexpected outcome")
  }
}

///|
/// "fail:<Tag>" (with ":<claim>:<reason>" for claim failures), or "ok".
fn reason_label(reason : @Jose.JoseErrorReason) -> String {
  match reason {
    ClaimValidationFailed(claim~, reason~) =>
      "fail:ClaimValidationFailed:\{claim.name()}:\{reason.name()}"
    other => "fail:" + other.tag()
  }
}

///|
fn[A] label(out : @Concurrent.Outcome[A, @Jose.JoseError]) -> String {
  match out {
    Success(_) => "ok"
    Failure(e) => reason_label(e.reason())
    _ => "other"
  }
}

///|
fn[A] jwt_label(out : @Concurrent.Outcome[A, @Jose.JwtError]) -> String {
  match out {
    Success(_) => "ok"
    Failure(Jose(e)) => reason_label(e.reason())
    Failure(Schema(_)) => "fail:Schema"
    _ => "other"
  }
}

///|
fn b64d(text : String) -> Bytes {
  @Encoding.Base64Url::decode(text) catch {
    _ => abort("bad base64url: \{text}")
  }
}

///|
fn utf8(text : String) -> Bytes {
  @utf8.encode(text)
}

///|
fn text_of(bytes : Bytes) -> String {
  @utf8.decode(bytes) catch {
    _ => abort("not UTF-8")
  }
}

///|
/// A SecureRandom that returns exactly `draws` (base64url), in order.
fn queued_random(draws : Array[String]) -> @Crypto.SecureRandom {
  let queue = draws.map(b64d)
  let next = Ref(0)
  @Crypto.SecureRandom::make(
    out => {
      guard next.val < queue.length() else { abort("unexpected random draw") }
      let bytes = queue[next.val]
      next.val += 1
      guard bytes.length() == out.length() else {
        abort(
          "draw \{next.val} wants \{out.length()} bytes, not \{bytes.length()}",
        )
      }
      for i in 0..<out.length() {
        out[i] = bytes[i]
      }
    },
    clock=@Concurrent.Clock::fake(),
  )
}

///|
fn jwk(text : String) -> @Jose.Jwk {
  ok(@Jose.Jwk::parse(text))
}

///|
fn secret(text : String) -> @Config.Redacted[@Jose.Jwk] {
  @Config.Redacted::make(jwk(text))
}

///|
fn oct(k : String, kid? : String) -> @Config.Redacted[@Jose.Jwk] {
  match kid {
    Some(kid) => secret("{\"kty\":\"oct\",\"k\":\"\{k}\",\"kid\":\"\{kid}\"}")
    None => secret("{\"kty\":\"oct\",\"k\":\"\{k}\"}")
  }
}

///|
fn hmac_key(
  algorithm : @Jose.JwsAlgorithm,
  k : String,
  kid? : String,
) -> @Jose.JwsKey {
  ok(@Jose.Jwk::import_secret(oct(k, kid?), algorithm))
}

///|
fn token(
  out : @Concurrent.Outcome[@Config.Redacted[String], @Jose.JoseError],
) -> String {
  ok(out).value()
}

///|
fn jwt_token(
  out : @Concurrent.Outcome[@Config.Redacted[String], @Jose.JwtError],
) -> String {
  jwt_ok(out).value()
}

///|
fn fixed_clock(seconds : Int64) -> @Concurrent.Clock {
  @Concurrent.Clock::fake(start_ms=seconds * 1000L)
}

///|
fn object(pairs : Array[(String, Json)]) -> Json {
  Json::object(Map::from_array(pairs))
}
