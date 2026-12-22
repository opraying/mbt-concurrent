/// DER/OID/time/PEM/X.509 tests. Vectors adapted from AFK-surf
/// pion-packages asn1 suites (MIT): strict DER rejections, OID codec,
/// RFC 5280 time conversion, PEM armour, and certificate parsing of a
/// locally built self-signed ES256 certificate.

///|
fn b64url_decode_test(s : String) -> Bytes {
  let b = @utf8.encode(s)
  let val = fn(c : Int32) -> Int32 {
    if c >= 65 && c <= 90 {
      c - 65
    } else if c >= 97 && c <= 122 {
      c - 97 + 26
    } else if c >= 48 && c <= 57 {
      c - 48 + 52
    } else if c == 45 {
      62
    } else if c == 95 {
      63
    } else {
      abort("bad b64url char")
    }
  }
  let buf = Buffer()
  let mut i = 0
  while i + 1 < b.length() {
    let v0 = val(b[i].to_int())
    let v1 = val(b[i + 1].to_int())
    if i + 3 < b.length() {
      let v2 = val(b[i + 2].to_int())
      let v3 = val(b[i + 3].to_int())
      buf.write_byte(((v0 << 2) | (v1 >> 4)).to_byte())
      buf.write_byte((((v1 & 0x0F) << 4) | (v2 >> 2)).to_byte())
      buf.write_byte((((v2 & 0x03) << 6) | v3).to_byte())
      i += 4
    } else if i + 2 < b.length() {
      let v2 = val(b[i + 2].to_int())
      buf.write_byte(((v0 << 2) | (v1 >> 4)).to_byte())
      buf.write_byte((((v1 & 0x0F) << 4) | (v2 >> 2)).to_byte())
      i += 3
    } else {
      buf.write_byte(((v0 << 2) | (v1 >> 4)).to_byte())
      i += 2
    }
  }
  buf.to_bytes()
}

///|
fn hex_bytes(hex : String) -> Bytes {
  let b = @utf8.encode(hex)
  let buf = Buffer()
  let mut i = 0
  while i + 1 < b.length() {
    let hi = hex_val(b[i].to_int())
    let lo = hex_val(b[i + 1].to_int())
    buf.write_byte(((hi << 4) | lo).to_byte())
    i += 2
  }
  buf.to_bytes()
}

///|
fn hex_val(c : Int32) -> Int32 {
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 97 && c <= 102 {
    c - 97 + 10
  } else if c >= 65 && c <= 70 {
    c - 65 + 10
  } else {
    abort("bad hex char")
  }
}

///|
fn to_hex(b : Bytes) -> String {
  let buf = Buffer()
  let mut i = 0
  while i < b.length() {
    let v = b[i].to_int()
    buf.write_byte(hex_char((v >> 4) & 15))
    buf.write_byte(hex_char(v & 15))
    i += 1
  }
  @utf8.decode_lossy(buf.to_bytes()[:])
}

///|
fn hex_char(n : Int32) -> Byte {
  if n < 10 {
    (48 + n).to_byte()
  } else {
    (97 + n - 10).to_byte()
  }
}

///|
fn err_kind_of(f : () -> Unit raise @Asn1.Asn1Error) -> @Asn1.Asn1ErrorKind {
  try {
    f()
    abort("expected Asn1Error")
  } catch {
    @Asn1.Asn1Error(kind~, ..) => kind
  }
}

///|
test "oid encode decode known vectors" {
  let cases : Array[(String, String)] = [
    ("2.5.4.3", "550403"),
    ("1.2.840.113549.1.1.11", "2a864886f70d01010b"),
    ("1.2.840.10045.3.1.7", "2a8648ce3d030107"),
    ("1.3.101.112", "2b6570"),
    ("2.5.29.19", "551d13"),
    ("0.9", "09"),
    ("2.999", "8837"),
  ]
  for (dotted, hex) in cases {
    let oid = @Asn1.parse_oid_str(dotted) catch {
      _ => abort("parse_oid_str failed for \{dotted}")
    }
    assert_eq(
      to_hex(
        @Asn1.encode_oid_bytes(oid) catch {
          _ => abort("encode_oid_bytes failed")
        },
      ),
      hex,
    )
    let decoded = @Asn1.decode_oid_slice(
      hex_bytes(hex),
      0,
      hex_bytes(hex).length(),
    ) catch {
      _ => abort("decode_oid_slice failed for \{hex}")
    }
    assert_eq(decoded.text, dotted)
    assert_eq(
      @Asn1.decode_oid_str_slice(hex_bytes(hex), 0, hex_bytes(hex).length()) catch {
        _ => abort("decode_oid_str_slice failed")
      },
      dotted,
    )
  }
}

///|
test "oid parse and decode rejections" {
  for bad in ["", "1", "3.1", "1.40", "01.2", "1..2", "1.2.", "1.a"] {
    assert_eq(
      err_kind_of(() => ignore(@Asn1.parse_oid_str(bad))),
      @Asn1.Asn1ErrorKind::InvalidOid,
    )
  }
  // Leading 0x80 subidentifier.
  assert_eq(
    err_kind_of(() => ignore(@Asn1.decode_oid_slice(hex_bytes("8001"), 0, 2))),
    @Asn1.Asn1ErrorKind::InvalidOid,
  )
  // Truncated subidentifier.
  assert_eq(
    err_kind_of(() => ignore(@Asn1.decode_oid_slice(hex_bytes("2a81"), 0, 2))),
    @Asn1.Asn1ErrorKind::InvalidOid,
  )
}

///|
test "der writer reader roundtrips" {
  let w = @Asn1.DerWriter::new()
  w.write_int64(0L)
  w.write_int64(127L)
  w.write_int64(128L)
  w.write_int64(-1L)
  w.write_int64(-129L)
  w.write_int64(1099511627776L)
  w.write_uint64(18446744073709551615UL)
  w.write_bool(true)
  w.write_bool(false)
  w.write_oid_str("2.5.4.3")
  w.write_bit_string(0, hex_bytes("deadbeef")) catch {
    _ => fail("bit string write failed")
  }
  w.write_octet_string(hex_bytes("0102"))
  w.write_null()
  w.write_utf8_string("héllo")
  w.write_explicit_context(0, hex_bytes("020101"))
  let der = w.to_bytes()
  let r = @Asn1.DerReader::make(der)
  assert_eq(r.read_int64() catch { _ => abort("int0") }, 0L)
  assert_eq(r.read_int64() catch { _ => abort("int127") }, 127L)
  assert_eq(r.read_int64() catch { _ => abort("int128") }, 128L)
  assert_eq(r.read_int64() catch { _ => abort("int-1") }, -1L)
  assert_eq(r.read_int64() catch { _ => abort("int-129") }, -129L)
  assert_eq(r.read_int64() catch { _ => abort("intbig") }, 1099511627776L)
  assert_eq(
    r.read_uint64() catch {
      _ => abort("uintmax")
    },
    18446744073709551615UL,
  )
  assert_true(r.read_bool() catch { _ => abort("bool t") })
  assert_true(!(r.read_bool() catch { _ => abort("bool f") }))
  assert_eq(r.read_oid_str() catch { _ => abort("oid") }, "2.5.4.3")
  let bs = r.read_bit_string() catch { _ => abort("bitstring") }
  assert_eq(to_hex(bs.bytes), "deadbeef")
  assert_eq(to_hex(r.read_octet_string() catch { _ => abort("octet") }), "0102")
  ignore(r.read_null() catch { _ => abort("null") })
  assert_eq(r.read_utf8_string() catch { _ => abort("utf8") }, "héllo")
  let ctx = r.read_explicit_context(0) catch { _ => abort("explicit") }
  assert_eq(ctx.read_int64() catch { _ => abort("explicit int") }, 1L)
  assert_true(r.is_eof())
}

///|
test "der set of sorted canonical order" {
  let w = @Asn1.DerWriter::new()
  w.write_set_of_sorted([
    hex_bytes("020103"),
    hex_bytes("020101"),
    hex_bytes("020102"),
  ])
  assert_eq(to_hex(w.to_bytes()), "3109020101020102020103")
}

///|
test "der strict rejections" {
  // Indefinite length.
  assert_eq(
    err_kind_of(() => {
      let r = @Asn1.DerReader::make(hex_bytes("30800000"))
      ignore(r.read_sequence())
    }),
    @Asn1.Asn1ErrorKind::IndefiniteLength,
  )
  // Non-minimal length (short form encoded long).
  assert_eq(
    err_kind_of(() => {
      let r = @Asn1.DerReader::make(hex_bytes("308103020101"))
      ignore(r.read_sequence())
    }),
    @Asn1.Asn1ErrorKind::NonCanonical,
  )
  // BOOLEAN 0x01 payload.
  assert_eq(
    err_kind_of(() => {
      let r = @Asn1.DerReader::make(hex_bytes("010101"))
      ignore(r.read_bool())
    }),
    @Asn1.Asn1ErrorKind::NonCanonical,
  )
  // INTEGER redundant leading zero.
  assert_eq(
    err_kind_of(() => {
      let r = @Asn1.DerReader::make(hex_bytes("02020001"))
      ignore(r.read_int64())
    }),
    @Asn1.Asn1ErrorKind::NonCanonical,
  )
  // BIT STRING nonzero padding bits.
  assert_eq(
    err_kind_of(() => {
      let r = @Asn1.DerReader::make(hex_bytes("030207ff"))
      ignore(r.read_bit_string())
    }),
    @Asn1.Asn1ErrorKind::NonCanonical,
  )
  // High-tag form encoding tag 31 minimally is fine; leading 0x80 is not.
  assert_eq(
    err_kind_of(() => {
      let r = @Asn1.DerReader::make(hex_bytes("9f800100"))
      ignore(r.peek_tag())
    }),
    @Asn1.Asn1ErrorKind::NonCanonical,
  )
  // Truncated content.
  assert_eq(
    err_kind_of(() => {
      let r = @Asn1.DerReader::make(hex_bytes("3005020101"))
      ignore(r.read_sequence())
    }),
    @Asn1.Asn1ErrorKind::UnexpectedEof,
  )
}

///|
test "time parse and format" {
  assert_eq(
    @Asn1.parse_utc_time_slice(@utf8.encode("700101000000Z"), 0, 13) catch {
      _ => abort("utc parse failed")
    },
    0L,
  )
  assert_eq(
    @Asn1.parse_utc_time_slice(@utf8.encode("000101000000Z"), 0, 13) catch {
      _ => abort("utc parse 2000 failed")
    },
    946684800L,
  )
  assert_eq(
    @Asn1.parse_generalized_time_slice(@utf8.encode("19700101000000Z"), 0, 15) catch {
      _ => abort("gen parse failed")
    },
    0L,
  )
  assert_eq(@Asn1.format_utc_time(946684800L), "000101000000Z")
  assert_eq(@Asn1.format_generalized_time(0L), "19700101000000Z")
  assert_eq(@Asn1.format_utc_time(-1L), "691231235959Z")
  assert_eq(
    err_kind_of(() => {
      ignore(@Asn1.parse_utc_time_slice(@utf8.encode("001301000000Z"), 0, 13))
    }),
    @Asn1.Asn1ErrorKind::InvalidTime,
  )
  assert_eq(
    err_kind_of(() => {
      ignore(@Asn1.parse_utc_time_slice(@utf8.encode("010229000000Z"), 0, 13))
    }),
    @Asn1.Asn1ErrorKind::InvalidTime,
  )
}

///|
test "pem roundtrip and label validation" {
  let pem = @Asn1.encode_pem("CERTIFICATE", hex_bytes("deadbeef00112233")) catch {
    _ => abort("pem encode failed")
  }
  assert_true(pem.has_prefix("-----BEGIN CERTIFICATE-----"))
  let block = @Asn1.parse_pem(pem) catch { _ => abort("pem parse failed") }
  assert_eq(block.label, "CERTIFICATE")
  assert_eq(to_hex(block.data), "deadbeef00112233")

  let pem2 = @Asn1.encode_pem("PUBLIC KEY", hex_bytes("0102")) catch {
    _ => abort("pem encode 2 failed")
  }
  let bundle = pem + pem2
  let blocks = @Asn1.parse_pem_all(bundle) catch {
    _ => abort("pem_all failed")
  }
  assert_eq(blocks.length(), 2)
  assert_eq(blocks[1].label, "PUBLIC KEY")

  assert_eq(
    err_kind_of(() => ignore(@Asn1.encode_pem("BAD--LABEL", hex_bytes("00")))),
    @Asn1.Asn1ErrorKind::InvalidPem,
  )
  assert_eq(
    err_kind_of(() => {
      ignore(
        @Asn1.parse_pem(
          "-----BEGIN CERTIFICATE-----\nZGVhZA==\n-----END OTHER-----\n",
        ),
      )
    }),
    @Asn1.Asn1ErrorKind::InvalidPem,
  )
}

///|
fn name_der(cn : String) -> Bytes {
  let attr = {
    let w = @Asn1.DerWriter::new()
    w.write_oid_str("2.5.4.3") catch {
      _ => abort("oid write failed")
    }
    w.write_utf8_string(cn)
    let seq = @Asn1.DerWriter::new()
    seq.write_sequence(w.to_bytes())
    seq.to_bytes()
  }
  let name = @Asn1.DerWriter::new()
  name.write_sequence(attr)
  name.to_bytes()
}

///|
/// Build a self-signed ES256 certificate and its TBS bytes.
fn build_test_cert(
  rng : @Crypto.SecureRandom,
  not_before : Int64,
  not_after : Int64,
  serial : Bytes,
  version_value : Int64,
  outer_alg_oid : String,
  dup_extension : Bool,
) -> (Bytes, @Crypto.SignaturePrivateKey) {
  let kp = match
    @Jose.Jwk::generate_key_pair(
      @Jose.JwsAlgorithm::ES256,
      random=rng,
      kid="asn1-test-ca",
    ) {
    Success(p) => p
    _ => abort("keygen failed")
  }
  let sk = match
    @Jose.Jwk::import_private(kp.private_key, @Jose.JwsAlgorithm::ES256) {
    Success(k) => k
    _ => abort("import failed")
  }
  let pubjwk = match @Jose.Jwk::export_public(sk) {
    Success(j) => j
    _ => abort("export failed")
  }
  let get_coord = fn(name : String) -> Bytes {
    match pubjwk.to_json() {
      Object(m) =>
        match m.get(name) {
          Some(String(s)) => b64url_decode_test(s)
          _ => abort("missing coord")
        }
      _ => abort("jwk not object")
    }
  }
  let d_str = match kp.private_key.value().to_json() {
    Object(m) =>
      match m.get("d") {
        Some(String(s)) => s
        _ => abort("missing d")
      }
    _ => abort("priv jwk not object")
  }
  let crypto_jwk = @Crypto.JsonWebKey::new(
    kty="EC",
    crv="P-256",
    alg="ES256",
    x=match pubjwk.to_json() {
      Object(m) =>
        match m.get("x") {
          Some(String(s)) => s
          _ => abort("missing x")
        }
      _ => abort("pub jwk not object")
    },
    y=match pubjwk.to_json() {
      Object(m) =>
        match m.get("y") {
          Some(String(s)) => s
          _ => abort("missing y")
        }
      _ => abort("pub jwk not object")
    },
    d=d_str,
  )
  let crypto_key = match
    @Crypto.KeyFormat::jwk().decode_private(
      @Crypto.AsymmetricAlgorithm::Signature(
        @Crypto.SignatureAlgorithm::ecdsa_p256(),
      ),
      crypto_jwk,
    ) {
    Success(@Crypto.PrivateKey::Signature(pk)) => pk
    _ => abort("crypto import failed")
  }
  let alg_id = fn(oid_str : String) -> Bytes {
    let w = @Asn1.DerWriter::new()
    w.write_oid_str(oid_str) catch {
      _ => abort("alg oid failed")
    }
    let seq = @Asn1.DerWriter::new()
    seq.write_sequence(w.to_bytes())
    seq.to_bytes()
  }
  let spki = {
    let inner = @Asn1.DerWriter::new()
    inner.write_oid_str("1.2.840.10045.2.1") catch {
      _ => abort("spki oid")
    }
    inner.write_oid_str("1.2.840.10045.3.1.7") catch {
      _ => abort("curve oid")
    }
    let alg_seq = @Asn1.DerWriter::new()
    alg_seq.write_sequence(inner.to_bytes())
    let point = {
      let buf = Buffer()
      buf.write_byte((0x04).to_byte())
      buf.write_bytesview(get_coord("x")[:])
      buf.write_bytesview(get_coord("y")[:])
      buf.to_bytes()
    }
    let outer = @Asn1.DerWriter::new()
    outer.write_sequence(
      {
        let b = Buffer()
        b.write_bytesview(alg_seq.to_bytes()[:])
        let bs = @Asn1.DerWriter::new()
        bs.write_bit_string(0, point) catch {
          _ => abort("spki bitstring")
        }
        b.write_bytesview(bs.to_bytes()[:])
        b.to_bytes()
      },
    )
    outer.to_bytes()
  }
  let bc_ext = {
    let bc = @Asn1.DerWriter::new()
    bc.write_bool(true)
    bc.write_int64(0L)
    let bc_seq = @Asn1.DerWriter::new()
    bc_seq.write_sequence(bc.to_bytes())
    let fields = @Asn1.DerWriter::new()
    fields.write_oid_str("2.5.29.19") catch {
      _ => abort("bc oid")
    }
    fields.write_octet_string(bc_seq.to_bytes())
    let ext = @Asn1.DerWriter::new()
    ext.write_sequence(fields.to_bytes())
    ext.to_bytes()
  }
  let ku_ext = {
    let fields = @Asn1.DerWriter::new()
    fields.write_oid_str("2.5.29.15") catch {
      _ => abort("ku oid")
    }
    fields.write_octet_string(hex_bytes("03020204"))
    let ext = @Asn1.DerWriter::new()
    ext.write_sequence(fields.to_bytes())
    ext.to_bytes()
  }
  let ski_ext = {
    let fields = @Asn1.DerWriter::new()
    fields.write_oid_str("2.5.29.14") catch {
      _ => abort("ski oid")
    }
    fields.write_octet_string(hex_bytes("04040a0b0c0d"))
    let ext = @Asn1.DerWriter::new()
    ext.write_sequence(fields.to_bytes())
    ext.to_bytes()
  }
  let exts_content = {
    let buf = Buffer()
    buf.write_bytesview(bc_ext[:])
    buf.write_bytesview(ku_ext[:])
    buf.write_bytesview(ski_ext[:])
    if dup_extension {
      buf.write_bytesview(bc_ext[:])
    }
    buf.to_bytes()
  }
  let exts_seq = {
    let w = @Asn1.DerWriter::new()
    w.write_sequence(exts_content)
    w.to_bytes()
  }
  let tbs = {
    let w = @Asn1.DerWriter::new()
    // [0] EXPLICIT version
    let ver = @Asn1.DerWriter::new()
    ver.write_int64(version_value)
    w.write_explicit_context(0, ver.to_bytes())
    w.write_integer_bytes(serial)
    w.push_bytes(alg_id("1.2.840.10045.4.3.2"))
    w.push_bytes(name_der("Test CA"))
    let validity = {
      let v = @Asn1.DerWriter::new()
      v.write_sequence(
        {
          let b = @Asn1.DerWriter::new()
          b.write_utc_time(not_before)
          b.write_utc_time(not_after)
          b.to_bytes()
        },
      )
      v.to_bytes()
    }
    w.push_bytes(validity)
    w.push_bytes(name_der("Test Leaf"))
    w.push_bytes(spki)
    w.write_explicit_context(3, exts_seq)
    let outer = @Asn1.DerWriter::new()
    outer.write_sequence(w.to_bytes())
    outer.to_bytes()
  }
  // Sign TBS: ECDSA-SHA256 raw -> DER SEQ{r,s} for BIT STRING.
  let sig_impl = @Crypto.Signature::make(rng, deterministic_ecdsa=true)
  let raw_sig = match sig_impl.sign(crypto_key, tbs[:]) {
    Success(s) => s
    _ => abort("cert sign failed")
  }
  let sig_der = {
    let w = @Asn1.DerWriter::new()
    w.write_sequence(
      {
        let b = @Asn1.DerWriter::new()
        b.write_integer_bytes(slice_bytes(raw_sig, 0, 32))
        b.write_integer_bytes(slice_bytes(raw_sig, 32, 32))
        b.to_bytes()
      },
    )
    w.to_bytes()
  }
  let cert = {
    let w = @Asn1.DerWriter::new()
    w.write_sequence(
      {
        let b = Buffer()
        b.write_bytesview(tbs[:])
        b.write_bytesview(alg_id(outer_alg_oid)[:])
        let bs = @Asn1.DerWriter::new()
        bs.write_bit_string(0, sig_der) catch {
          _ => abort("sig bitstring")
        }
        b.write_bytesview(bs.to_bytes()[:])
        b.to_bytes()
      },
    )
    w.to_bytes()
  }
  (cert, crypto_key)
}

///|
fn slice_bytes(data : Bytes, start : Int32, len : Int32) -> Bytes {
  let buf = Buffer(capacity=len)
  let mut i = 0
  while i < len {
    buf.write_byte(data[start + i])
    i += 1
  }
  buf.to_bytes()
}

///|
test "x509 parse built certificate and SPKI roundtrip" {
  let rng = @Crypto.SecureRandom::deterministic(seed=31337UL)
  let (cert_der, _) = build_test_cert(
    rng,
    946684800L,
    1893456000L,
    hex_bytes("01"),
    2L,
    "1.2.840.10045.4.3.2",
    false,
  )
  let cert = @Asn1.parse_x509_der(cert_der) catch {
    e => abort("cert parse failed: \{e}")
  }
  assert_eq(cert.version, 3)
  assert_eq(to_hex(cert.serial_number), "01")
  assert_eq(cert.not_before, 946684800L)
  assert_eq(cert.not_after, 1893456000L)
  assert_eq(cert.signature_algorithm.oid, "1.2.840.10045.4.3.2")
  assert_true(to_hex(cert.issuer_der) != to_hex(cert.subject_der))
  assert_true(cert.tbs_bytes.length() > 0)
  assert_true(cert.signature_bytes.length() > 0)
  match cert.basic_constraints {
    Some(bc) => {
      assert_true(bc.is_ca)
      assert_eq(bc.path_len_constraint, Some(0))
    }
    None => fail("missing basic constraints")
  }
  match cert.key_usage {
    Some(ku) => assert_true(ku.key_cert_sign())
    None => fail("missing key usage")
  }
  match cert.subject_key_identifier {
    Some(ski) => assert_eq(to_hex(ski), "0a0b0c0d")
    None => fail("missing ski")
  }
  // SPKI re-encode is byte-identical.
  let spki = cert.subject_public_key_info
  let re_encoded = @Asn1.encode_spki_der(spki) catch {
    _ => abort("spki encode failed")
  }
  assert_eq(to_hex(re_encoded), to_hex(spki.raw))
  // PEM chain parse.
  let pem = @Asn1.encode_pem("CERTIFICATE", cert_der) catch {
    _ => abort("cert pem encode failed")
  }
  let cert2 = @Asn1.parse_x509_pem(pem) catch {
    _ => abort("cert pem parse failed")
  }
  assert_eq(cert2.version, 3)
}

///|
test "x509 strict rejections" {
  let rng = @Crypto.SecureRandom::deterministic(seed=777UL)
  // Inner/outer signature algorithm mismatch.
  let (mismatch_der, _) = build_test_cert(
    rng,
    946684800L,
    1893456000L,
    hex_bytes("01"),
    2L,
    "1.2.840.10045.4.3.3",
    false,
  )
  assert_eq(
    err_kind_of(() => ignore(@Asn1.parse_x509_der(mismatch_der))),
    @Asn1.Asn1ErrorKind::InvalidX509,
  )
  // Explicit default v1 version.
  let (v1_der, _) = build_test_cert(
    rng,
    946684800L,
    1893456000L,
    hex_bytes("01"),
    0L,
    "1.2.840.10045.4.3.2",
    false,
  )
  assert_eq(
    err_kind_of(() => ignore(@Asn1.parse_x509_der(v1_der))),
    @Asn1.Asn1ErrorKind::NonCanonical,
  )
  // Negative serial (0x80...).
  let (neg_der, _) = build_test_cert(
    rng,
    946684800L,
    1893456000L,
    hex_bytes("80"),
    2L,
    "1.2.840.10045.4.3.2",
    false,
  )
  assert_eq(
    err_kind_of(() => ignore(@Asn1.parse_x509_der(neg_der))),
    @Asn1.Asn1ErrorKind::InvalidX509,
  )
  // Duplicate extension OID.
  let (dup_der, _) = build_test_cert(
    rng,
    946684800L,
    1893456000L,
    hex_bytes("01"),
    2L,
    "1.2.840.10045.4.3.2",
    true,
  )
  assert_eq(
    err_kind_of(() => ignore(@Asn1.parse_x509_der(dup_der))),
    @Asn1.Asn1ErrorKind::DuplicateExtension,
  )
  // Trailing bytes after certificate.
  let (valid_der, _) = build_test_cert(
    rng,
    946684800L,
    1893456000L,
    hex_bytes("01"),
    2L,
    "1.2.840.10045.4.3.2",
    false,
  )
  let buf2 = Buffer()
  buf2.write_bytesview(valid_der[:])
  buf2.write_byte((0x00).to_byte())
  assert_eq(
    err_kind_of(() => ignore(@Asn1.parse_x509_der(buf2.to_bytes()))),
    @Asn1.Asn1ErrorKind::TrailingBytes,
  )
}
