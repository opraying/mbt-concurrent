///|
fn wb_rows(data : String) -> Array[Array[StringView]] {
  let out = []
  for line in data.split("\n") {
    if line.length() > 0 {
      out.push(line.split("|").to_array())
    }
  }
  out
}

///|
fn wb_report(
  name : String,
  total : Int32,
  failed : Array[String],
) -> Unit raise {
  if failed.length() > 0 {
    fail(
      "\{name}: \{failed.length()}/\{total} vectors failed: \{failed.join(", ")}",
    )
  }
  assert_true(total >= 10)
}

///|
/// ECDH with a Wycheproof private scalar (hex, possibly with a leading zero byte).
fn wb_ecdh(curve : EcCurve, peer : PubMaterial?, private : Bytes) -> Bytes? {
  guard peer is Some(Ec(_, point)) else { return None }
  let d = strip_zeros(private)
  guard ec_private_material(curve, d, None) is Ok(Ec(_, scalar, _)) else {
    return None
  }
  let c = curve.params()
  guard c.decode_point(point) is Some(q) else { return None }
  c.ecdh(limbs_from_be(scalar, c.n.k), q)
}

///|
fn wb_ecdh_suite(
  name : String,
  curve : EcCurve,
  data : String,
  spki : Bool,
) -> Unit raise {
  let failed = []
  let rows = wb_rows(data)
  for t in rows {
    let encoded = wb_hex(t[1])
    let peer = if spki {
      spki_decode(encoded, Ec(curve)).to_option()
    } else {
      ec_public_material(curve, encoded, allow_compressed=true).to_option()
    }
    let shared = wb_ecdh(curve, peer, wb_hex(t[2]))
    let ok = shared == Some(wb_hex(t[3]))
    let expected = match t[4] {
      "valid" => ok
      "invalid" => shared is None
      _ => ok || shared is None
    }
    if !expected {
      failed.push(t[0].to_owned())
    }
  }
  wb_report(name, rows.length(), failed)
}

///|
test "wycheproof ecdh p256 points" {
  wb_ecdh_suite("ecdh p256", P256, wycheproof_ecdh_p256_point, false)
}

///|
test "wycheproof ecdh p384 points" {
  wb_ecdh_suite("ecdh p384", P384, wycheproof_ecdh_p384_point, false)
}

///|
test "wycheproof ecdh p521 points" {
  wb_ecdh_suite("ecdh p521", P521, wycheproof_ecdh_p521_point, false)
}

///|
test "wycheproof ecdh p256 spki" {
  wb_ecdh_suite("ecdh p256 spki", P256, wycheproof_ecdh_p256_spki, true)
}

///|
fn wb_oaep(name : String, hash : DigestAlgorithm, data : String) -> Unit raise {
  let failed = []
  let mut total = 0
  let mut key : RsaPrivate? = None
  for t in wb_rows(data) {
    if t[0] == "G" {
      key = match pkcs8_decode(wb_hex(t[1]), Rsa) {
        Ok(Rsa(k)) => Some(k)
        _ => fail("\{name}: the PKCS#8 key did not decode")
      }
      continue
    }
    total += 1
    let got = rsa_oaep_decrypt(
      key.unwrap(),
      hash,
      wb_hex(t[3]),
      SecureRandom::deterministic(seed=total.to_uint64()),
    )
    let ok = match t[4] {
      "valid" => got == Some(wb_hex(t[2]))
      _ => got is None
    }
    if !ok {
      failed.push(t[1].to_owned())
    }
  }
  wb_report(name, total, failed)
}

///|
test "wycheproof rsa oaep 2048 sha1" {
  wb_oaep("rsa oaep sha1", Sha1, wycheproof_rsa_oaep_2048_sha1)
}

///|
test "wycheproof rsa oaep 2048 sha256" {
  wb_oaep("rsa oaep sha256", Sha256, wycheproof_rsa_oaep_2048_sha256)
}
