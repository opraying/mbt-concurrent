///|
fn wp_hex(s : StringView) -> Bytes {
  @hex.decode(s) catch {
    _ => abort("bad hex in test vector: \{s}")
  }
}

///|
fn wp_rows(data : String) -> Array[Array[StringView]] {
  let out = []
  for line in data.split("\n") {
    if line.length() > 0 {
      out.push(line.split("|").to_array())
    }
  }
  out
}

///|
fn wp_cat(a : Bytes, b : Bytes) -> Bytes {
  Bytes::makei(a.length() + b.length(), i => {
    if i < a.length() {
      a[i]
    } else {
      b[i - a.length()]
    }
  })
}

///|
fn wp_int(s : StringView) -> Int32 {
  let mut v = 0
  for c in s {
    v = v * 10 + (c.to_int() - '0'.to_int())
  }
  v
}

///|
fn[A] wp_reason(
  out : @Concurrent.Outcome[A, @Crypto.CryptoError],
) -> @Crypto.CryptoErrorReason? {
  match out {
    Failure(e) => Some(e.reason())
    _ => None
  }
}

///|
fn wp_report(
  name : String,
  total : Int32,
  failed : Array[String],
) -> Unit raise {
  if failed.length() > 0 {
    fail(
      "\{name}: \{failed.length()}/\{total} vectors failed: \{failed.join(", ")}",
    )
  }
  if total < 10 {
    fail("\{name}: only \{total} vectors ran")
  }
}

///|
fn wp_run_aead(
  name : String,
  data : String,
  algorithm_for : (Int32) -> @Crypto.AeadAlgorithm,
) -> Unit raise {
  let aead = @Crypto.Aead::make(@Crypto.SecureRandom::deterministic())
  let failed = []
  let rows = wp_rows(data)
  for row in rows {
    let id = row[0].to_owned()
    let key_bytes = wp_hex(row[1])
    let algorithm = algorithm_for(key_bytes.length())
    guard @Crypto.Aead::key(algorithm, key_bytes) is Success(key) else {
      failed.push(id + ":key")
      continue
    }
    let iv = wp_hex(row[2])
    let aad = wp_hex(row[3])
    let msg = wp_hex(row[4])
    let boxed = wp_cat(wp_hex(row[5]), wp_hex(row[6]))
    let valid = row[7] == "valid"
    let opened = aead.decrypt(key, boxed, nonce=iv, aad~)
    if iv.length() != algorithm.nonce_length() {
      // Other nonce sizes are outside the API: they must be rejected up front.
      if !(wp_reason(opened) is Some(InvalidArgument(..))) ||
        !(wp_reason(aead.encrypt(key, msg, nonce=iv, aad~))
        is Some(InvalidArgument(..))) {
        failed.push(id + ":nonce")
      }
      continue
    }
    if valid {
      if opened != Success(msg) {
        failed.push(id + ":open")
      }
      if aead.encrypt(key, msg, nonce=iv, aad~) != Success(boxed) {
        failed.push(id + ":seal")
      }
    } else if wp_reason(opened) != Some(DecryptionFailed) {
      failed.push(id + ":accepted")
    }
  }
  wp_report(name, rows.length(), failed)
}

///|
test "wycheproof AES-GCM" {
  wp_run_aead("AES-GCM", wycheproof_aes_gcm, n => {
    if n == 16 {
      Aes128Gcm
    } else {
      Aes256Gcm
    }
  })
}

///|
test "wycheproof ChaCha20-Poly1305" {
  wp_run_aead("ChaCha20-Poly1305", wycheproof_chacha20_poly1305, _ => {
    ChaCha20Poly1305
  })
}

///|
test "wycheproof XChaCha20-Poly1305" {
  wp_run_aead("XChaCha20-Poly1305", wycheproof_xchacha20_poly1305, _ => {
    XChaCha20Poly1305
  })
}

///|
fn wp_run_hmac(
  name : String,
  data : String,
  algorithm : @Crypto.MacAlgorithm,
) -> Unit raise {
  let mac = @Crypto.Mac::make(@Crypto.SecureRandom::deterministic())
  let failed = []
  let rows = wp_rows(data)
  for row in rows {
    let id = row[0].to_owned()
    guard @Crypto.Mac::key(algorithm, wp_hex(row[1])) is Success(key) else {
      failed.push(id + ":key")
      continue
    }
    let msg = wp_hex(row[2])
    let tag = wp_hex(row[3])
    let valid = row[4] == "valid"
    if mac.verify(key, tag, msg) != valid {
      failed.push(id + ":verify")
    }
    if valid && mac.sign(key, msg) != tag {
      failed.push(id + ":sign")
    }
  }
  wp_report(name, rows.length(), failed)
}

///|
test "wycheproof HMAC" {
  wp_run_hmac("HMAC-SHA1", wycheproof_hmac_sha1, HmacSha1)
  wp_run_hmac("HMAC-SHA256", wycheproof_hmac_sha256, HmacSha256)
  wp_run_hmac("HMAC-SHA384", wycheproof_hmac_sha384, HmacSha384)
  wp_run_hmac("HMAC-SHA512", wycheproof_hmac_sha512, HmacSha512)
}

///|
fn wp_run_hkdf(
  name : String,
  data : String,
  hash : @Crypto.DigestAlgorithm,
) -> Unit raise {
  let kdf = @Crypto.Kdf::make()
  let failed = []
  let rows = wp_rows(data)
  for row in rows {
    let id = row[0].to_owned()
    let out = kdf.derive_key(
      Hkdf(hash),
      wp_hex(row[1]),
      salt=wp_hex(row[2]),
      info=wp_hex(row[3]),
      length=wp_int(row[4]),
    )
    if row[6] == "valid" {
      if out != Success(wp_hex(row[5])) {
        failed.push(id)
      }
    } else if !(wp_reason(out) is Some(InvalidArgument(..))) {
      failed.push(id + ":accepted")
    }
  }
  wp_report(name, rows.length(), failed)
}

///|
test "wycheproof HKDF" {
  wp_run_hkdf("HKDF-SHA1", wycheproof_hkdf_sha1, Sha1)
  wp_run_hkdf("HKDF-SHA256", wycheproof_hkdf_sha256, Sha256)
  wp_run_hkdf("HKDF-SHA512", wycheproof_hkdf_sha512, Sha512)
}

///|
fn wp_run_pbkdf2(
  name : String,
  data : String,
  hash : @Crypto.DigestAlgorithm,
) -> Unit raise {
  let kdf = @Crypto.Kdf::make()
  let failed = []
  let rows = wp_rows(data)
  for row in rows {
    let id = row[0].to_owned()
    let out = kdf.derive_key(
      Pbkdf2(hash~, iterations=wp_int(row[3])),
      wp_hex(row[1]),
      salt=wp_hex(row[2]),
      length=wp_int(row[4]),
    )
    if row[6] == "valid" && out != Success(wp_hex(row[5])) {
      failed.push(id)
    }
  }
  wp_report(name, rows.length(), failed)
}

///|
test "wycheproof PBKDF2" {
  wp_run_pbkdf2("PBKDF2-SHA1", wycheproof_pbkdf2_sha1, Sha1)
  wp_run_pbkdf2("PBKDF2-SHA256", wycheproof_pbkdf2_sha256, Sha256)
  wp_run_pbkdf2("PBKDF2-SHA512", wycheproof_pbkdf2_sha512, Sha512)
}

///|
test "wycheproof AES-CBC-PKCS5" {
  let cipher = @Crypto.Cipher::make(@Crypto.SecureRandom::deterministic())
  let failed = []
  let rows = wp_rows(wycheproof_aes_cbc_pkcs5)
  for row in rows {
    let id = row[0].to_owned()
    let key_bytes = wp_hex(row[1])
    let algorithm : @Crypto.CipherAlgorithm = if key_bytes.length() == 16 {
      Aes128Cbc
    } else {
      Aes256Cbc
    }
    guard @Crypto.Cipher::key(algorithm, key_bytes) is Success(key) else {
      failed.push(id + ":key")
      continue
    }
    let iv = wp_hex(row[2])
    let msg = wp_hex(row[3])
    let ct = wp_hex(row[4])
    if row[5] == "valid" {
      if cipher.encrypt(key, msg, iv~) != Success(ct) {
        failed.push(id + ":encrypt")
      }
      if cipher.decrypt(key, ct, iv~) != Success(msg) {
        failed.push(id + ":decrypt")
      }
    } else if wp_reason(cipher.decrypt(key, ct, iv~)) != Some(DecryptionFailed) {
      failed.push(id + ":accepted")
    }
  }
  wp_report("AES-CBC-PKCS5", rows.length(), failed)
}

///|
test "wycheproof AES-KW" {
  let wrap = @Crypto.KeyWrap::make(@Crypto.SecureRandom::deterministic())
  let failed = []
  let rows = wp_rows(wycheproof_aes_kw)
  for row in rows {
    let id = row[0].to_owned()
    let kek_bytes = wp_hex(row[1])
    let algorithm : @Crypto.KeyWrapAlgorithm = if kek_bytes.length() == 16 {
      Aes128Kw
    } else {
      Aes256Kw
    }
    guard @Crypto.KeyWrap::key(algorithm, kek_bytes) is Success(kek) else {
      failed.push(id + ":kek")
      continue
    }
    let msg = wp_hex(row[2])
    let ct = wp_hex(row[3])
    let unwrapped = wrap.unwrap(kek, Mac(HmacSha256), ct)
    if row[4] == "valid" {
      guard @Crypto.Mac::key(HmacSha256, msg) is Success(mk) else {
        failed.push(id + ":mac")
        continue
      }
      if wrap.wrap(kek, Mac(mk)) != Success(ct) {
        failed.push(id + ":wrap")
      }
      match unwrapped {
        Success(k) => if k.to_bytes() != msg { failed.push(id + ":unwrap") }
        _ => failed.push(id + ":unwrap")
      }
    } else {
      if unwrapped is Success(_) {
        failed.push(id + ":accepted")
      }
      // Inputs RFC 3394 cannot wrap must be refused.
      if msg.length() > 0 &&
        (msg.length() % 8 != 0 || msg.length() < 16) &&
        @Crypto.Mac::key(HmacSha256, msg) is Success(mk) &&
        !(wp_reason(wrap.wrap(kek, Mac(mk))) is Some(InvalidArgument(..))) {
        failed.push(id + ":wrapped")
      }
    }
  }
  wp_report("AES-KW", rows.length(), failed)
}
