///|
fn sv_hex(s : StringView) -> Bytes {
  @hex.decode(s) catch {
    _ => abort("bad hex: \{s}")
  }
}

///|
fn[A] sv_reason(
  out : @Concurrent.Outcome[A, @Crypto.CryptoError],
) -> @Crypto.CryptoErrorReason? {
  match out {
    Failure(e) => Some(e.reason())
    _ => None
  }
}

///|
fn[A] sv_error(
  out : @Concurrent.Outcome[A, @Crypto.CryptoError],
) -> @Crypto.CryptoError {
  match out {
    Failure(e) => e
    _ => abort("expected a failure")
  }
}

///|
fn[A] sv_ok(out : @Concurrent.Outcome[A, @Crypto.CryptoError]) -> A {
  match out {
    Success(a) => a
    Failure(e) => abort("unexpected failure: \{e}")
    _ => abort("unexpected outcome")
  }
}

///|
test "CryptoError renders Effect's message format" {
  let e = @Crypto.CryptoError::make(
    module_name="Aead",
    method_name="decrypt",
    DecryptionFailed,
  )
  assert_eq(e.message(), "Aead.decrypt: Could not decrypt the data")
  assert_eq(e.to_string(), "Aead.decrypt: Could not decrypt the data")
  assert_eq(e.reason().tag(), "DecryptionFailed")
  let r : @Crypto.CryptoErrorReason = Unsupported(description="nope")
  assert_eq(r.tag(), "Unsupported")
  assert_eq(r.to_string(), "Unsupported: nope")
  assert_eq(
    @Crypto.CryptoErrorReason::NotExtractable(description="x").message(),
    "x",
  )
}

///|
test "keys never render their bytes" {
  let random = @Crypto.SecureRandom::deterministic(seed=1)
  let aead = @Crypto.Aead::make(random).generate_key(Aes256Gcm)
  let cipher = @Crypto.Cipher::make(random).generate_key(Aes128Cbc)
  let mac = @Crypto.Mac::make(random).generate_key(HmacSha256)
  let kw = @Crypto.KeyWrap::make(random).generate_key(Aes128Kw)
  assert_eq(aead.to_string(), "AeadKey(aes256Gcm, <redacted>)")
  assert_eq(cipher.to_string(), "CipherKey(aes128Cbc, <redacted>)")
  assert_eq(mac.to_string(), "MacKey(hmacSha256, <redacted>)")
  assert_eq(kw.to_string(), "KeyWrapKey(aes128Kw, <redacted>)")
  assert_eq(@debug.to_string(aead), "AeadKey(aes256Gcm, <redacted>)")
  assert_eq(
    @Crypto.SecretKey::Mac(mac).to_string(),
    "MacKey(hmacSha256, <redacted>)",
  )
  assert_false(aead.to_string().contains(@hex.encode(aead.to_bytes())))
}

///|
test "algorithm identifiers carry Effect's names and sizes" {
  let aeads : Array[@Crypto.AeadAlgorithm] = [
    Aes128Gcm,
    Aes256Gcm,
    ChaCha20Poly1305,
    XChaCha20Poly1305,
  ]
  assert_eq(aeads.map(a => a.name()), [
    "aes128Gcm", "aes256Gcm", "chacha20Poly1305", "xchacha20Poly1305",
  ])
  assert_eq(aeads.map(a => a.key_length()), [16, 32, 32, 32])
  assert_eq(aeads.map(a => a.nonce_length()), [12, 12, 12, 24])
  let digests : Array[@Crypto.DigestAlgorithm] = [
    Md5,
    Sha1,
    Sha256,
    Sha384,
    Sha512,
  ]
  assert_eq(digests.map(d => d.name()), [
    "MD5", "SHA-1", "SHA-256", "SHA-384", "SHA-512",
  ])
  assert_eq(digests.map(d => d.name_suffix()), [
    "Md5", "Sha1", "Sha256", "Sha384", "Sha512",
  ])
  assert_eq(@Crypto.KdfAlgorithm::hkdf_sha384().name(), "hkdfSha384")
  assert_eq(@Crypto.KdfAlgorithm::pbkdf2_sha256().name(), "pbkdf2Sha256")
  assert_eq(
    @Crypto.KdfAlgorithm::argon2id(),
    Argon2id(memory=65536, passes=3, parallelism=4),
  )
  assert_eq(@Crypto.MacAlgorithm::hmac_sha512().name(), "hmacSha512")
  assert_eq(@Crypto.CipherAlgorithm::aes256_ctr().mode(), "AES-CTR")
  assert_eq(@Crypto.KeyWrapAlgorithm::aes256_kw().name(), "aes256Kw")
  assert_eq(
    @Crypto.SecretAlgorithm::Cipher(@Crypto.CipherAlgorithm::aes128_cbc()).name(),
    "aes128Cbc",
  )
  // Effect-named constructors are aliases of the enum variants
  assert_eq(@Crypto.DigestAlgorithm::md5(), Md5)
  assert_eq(@Crypto.DigestAlgorithm::sha1(), Sha1)
  assert_eq(@Crypto.DigestAlgorithm::sha256(), Sha256)
  assert_eq(@Crypto.DigestAlgorithm::sha384(), Sha384)
  assert_eq(@Crypto.DigestAlgorithm::sha512(), Sha512)
  assert_eq(@Crypto.MacAlgorithm::hmac_sha1(), HmacSha1)
  assert_eq(@Crypto.MacAlgorithm::hmac_sha256(), HmacSha256)
  assert_eq(@Crypto.MacAlgorithm::hmac_sha384(), HmacSha384)
  assert_eq(@Crypto.MacAlgorithm::hmac_sha512(), HmacSha512)
  assert_eq(@Crypto.AeadAlgorithm::aes128_gcm(), Aes128Gcm)
  assert_eq(@Crypto.AeadAlgorithm::aes256_gcm(), Aes256Gcm)
  assert_eq(@Crypto.AeadAlgorithm::chacha20_poly1305(), ChaCha20Poly1305)
  assert_eq(@Crypto.AeadAlgorithm::xchacha20_poly1305(), XChaCha20Poly1305)
  assert_eq(@Crypto.CipherAlgorithm::aes128_ctr(), Aes128Ctr)
  assert_eq(@Crypto.CipherAlgorithm::aes256_ctr(), Aes256Ctr)
  assert_eq(@Crypto.CipherAlgorithm::aes128_cbc(), Aes128Cbc)
  assert_eq(@Crypto.CipherAlgorithm::aes256_cbc(), Aes256Cbc)
  assert_eq(@Crypto.KeyWrapAlgorithm::aes128_kw(), Aes128Kw)
  assert_eq(@Crypto.KeyWrapAlgorithm::aes256_kw(), Aes256Kw)
  assert_eq(
    @Crypto.KdfAlgorithm::hkdf(@Crypto.DigestAlgorithm::sha256()),
    Hkdf(Sha256),
  )
  assert_eq(@Crypto.KdfAlgorithm::hkdf_sha1(), Hkdf(Sha1))
  assert_eq(@Crypto.KdfAlgorithm::hkdf_sha256(), Hkdf(Sha256))
  assert_eq(@Crypto.KdfAlgorithm::hkdf_sha512(), Hkdf(Sha512))
  assert_eq(
    @Crypto.KdfAlgorithm::pbkdf2(
      hash=@Crypto.DigestAlgorithm::sha256(),
      iterations=600_000,
    ),
    @Crypto.KdfAlgorithm::pbkdf2_sha256(),
  )
}

///|
test "Aead round-trips every algorithm and rejects any tampering" {
  let random = @Crypto.SecureRandom::deterministic(seed=7)
  let aead = @Crypto.Aead::make(random)
  let algorithms : Array[@Crypto.AeadAlgorithm] = [
    Aes128Gcm,
    Aes256Gcm,
    ChaCha20Poly1305,
    XChaCha20Poly1305,
  ]
  for algorithm in algorithms {
    let key = aead.generate_key(algorithm)
    assert_eq(key.to_bytes().length(), algorithm.key_length())
    assert_eq(key.algorithm(), algorithm)
    for size in [0, 1, 15, 16, 17, 63, 64, 65, 300] {
      let plaintext = sv_ok(random.random_bytes(size))
      let nonce = sv_ok(random.random_bytes(algorithm.nonce_length()))
      let aad = sv_ok(random.random_bytes(size % 20))
      let boxed = sv_ok(aead.encrypt(key, plaintext, nonce~, aad~))
      assert_eq(boxed.length(), size + 16)
      assert_eq(aead.decrypt(key, boxed, nonce~, aad~), Success(plaintext))
      // Flip one bit anywhere: decryption must fail.
      for i in [0, boxed.length() / 2, boxed.length() - 1] {
        let bad = Bytes::makei(boxed.length(), j => {
          if j == i {
            boxed[j] ^ b'\x01'
          } else {
            boxed[j]
          }
        })
        assert_eq(
          sv_reason(aead.decrypt(key, bad, nonce~, aad~)),
          Some(DecryptionFailed),
        )
      }
      // Wrong associated data or a truncated tag.
      assert_eq(
        sv_reason(aead.decrypt(key, boxed, nonce~, aad=b"other")),
        Some(DecryptionFailed),
      )
      assert_eq(
        sv_reason(aead.decrypt(key, boxed[0:boxed.length() - 1], nonce~, aad~)),
        Some(DecryptionFailed),
      )
    }
    // A missing aad is the empty aad.
    let nonce = Bytes::make(algorithm.nonce_length(), b'\x05')
    assert_eq(
      aead.encrypt(key, b"m", nonce~),
      aead.encrypt(key, b"m", nonce~, aad=b""),
    )
    // Another key cannot open it.
    let other = aead.generate_key(algorithm)
    let boxed = sv_ok(aead.encrypt(key, b"secret", nonce~))
    assert_eq(
      sv_reason(aead.decrypt(other, boxed, nonce~)),
      Some(DecryptionFailed),
    )
  }
}

///|
test "Aead argument errors" {
  let aead = @Crypto.Aead::make(@Crypto.SecureRandom::deterministic())
  let e = sv_error(@Crypto.Aead::key(Aes256Gcm, b"short"))
  assert_eq(
    e.message(),
    "Aead.key: Expected a 32-byte key for aes256Gcm, not 5 bytes",
  )
  let key = sv_ok(
    @Crypto.Aead::key(XChaCha20Poly1305, Bytes::make(32, b'\x01')),
  )
  let e2 = sv_error(aead.encrypt(key, b"", nonce=Bytes::make(12, b'\x00')))
  assert_eq(
    e2.message(),
    "Aead.encrypt: xchacha20Poly1305 nonces must contain exactly 24 bytes",
  )
  assert_eq(
    sv_error(
      aead.decrypt(key, b"0123456789abcde", nonce=Bytes::make(24, b'\x00')),
    ).message(),
    "Aead.decrypt: Could not decrypt the data",
  )
}

///|
test "Cipher round-trips CTR and CBC and reports errors" {
  let random = @Crypto.SecureRandom::deterministic(seed=3)
  let cipher = @Crypto.Cipher::make(random)
  let algorithms : Array[@Crypto.CipherAlgorithm] = [
    Aes128Ctr,
    Aes256Ctr,
    Aes128Cbc,
    Aes256Cbc,
  ]
  for algorithm in algorithms {
    let key = cipher.generate_key(algorithm)
    assert_eq(key.to_bytes().length(), algorithm.key_length())
    for size in [0, 1, 15, 16, 17, 100] {
      let plaintext = sv_ok(random.random_bytes(size))
      let iv = sv_ok(random.random_bytes(16))
      let ct = sv_ok(cipher.encrypt(key, plaintext, iv~))
      if algorithm.mode() == "AES-CTR" {
        assert_eq(ct.length(), size)
      } else {
        assert_eq(ct.length(), (size / 16 + 1) * 16)
      }
      assert_eq(cipher.decrypt(key, ct, iv~), Success(plaintext))
    }
    assert_eq(
      sv_error(cipher.encrypt(key, b"x", iv=b"short")).message(),
      "Cipher.encrypt: IVs must contain exactly 16 bytes",
    )
  }
  let cbc = cipher.generate_key(Aes128Cbc)
  let iv = Bytes::make(16, b'\x00')
  assert_eq(sv_reason(cipher.decrypt(cbc, b"", iv~)), Some(DecryptionFailed))
  assert_eq(
    sv_reason(cipher.decrypt(cbc, Bytes::make(17, b'\x00'), iv~)),
    Some(DecryptionFailed),
  )
  assert_true(
    sv_reason(@Crypto.Cipher::key(Aes128Ctr, Bytes::make(32, b'\x00')))
    is Some(InvalidKey(..)),
  )
}

///|
test "Mac signs, verifies in constant time and validates keys" {
  let mac = @Crypto.Mac::make(@Crypto.SecureRandom::deterministic(seed=9))
  let algorithms : Array[@Crypto.MacAlgorithm] = [
    HmacSha1,
    HmacSha256,
    HmacSha384,
    HmacSha512,
  ]
  for algorithm in algorithms {
    let key = mac.generate_key(algorithm)
    assert_eq(key.to_bytes().length(), algorithm.hash().block_size())
    let tag = mac.sign(key, b"message")
    assert_eq(tag.length(), algorithm.tag_length())
    assert_true(mac.verify(key, tag, b"message"))
    assert_false(mac.verify(key, tag, b"messagf"))
    assert_false(mac.verify(key, tag[0:tag.length() - 1], b"message"))
    assert_false(mac.verify(key, b"", b"message"))
  }
  assert_eq(
    sv_error(@Crypto.Mac::key(HmacSha256, b"")).message(),
    "Mac.key: An HMAC key cannot be empty",
  )
  assert_true(@Crypto.Mac::timing_safe_equal(b"abc", b"abc"))
  assert_false(@Crypto.Mac::timing_safe_equal(b"abc", b"abcd"))
}

///|
test "Kdf validates its arguments like Effect" {
  let kdf = @Crypto.Kdf::make()
  let msg = (out : @Concurrent.Outcome[Bytes, @Crypto.CryptoError]) => {
    sv_error(out).message()
  }
  assert_eq(
    msg(
      kdf.derive_key(
        Pbkdf2(hash=Sha256, iterations=1),
        b"p",
        salt=b"s",
        length=16,
        info=b"i",
      ),
    ),
    "Kdf.derive: info only applies to HKDF",
  )
  assert_eq(
    msg(kdf.derive_key(Hkdf(Md5), b"p", salt=b"s", length=16)),
    "Kdf.derive: Hkdf needs a SHA hash, not MD5",
  )
  assert_eq(
    msg(kdf.derive_key(Hkdf(Sha256), b"p", salt=b"s", length=8161)),
    "Kdf.derive: length must be between 1 and 8160 bytes for hkdfSha256",
  )
  assert_eq(
    msg(kdf.derive_key(Hkdf(Sha256), b"p", salt=b"s", length=0)),
    "Kdf.derive: length must be between 1 and 8160 bytes for hkdfSha256",
  )
  assert_eq(
    msg(
      kdf.derive_key(
        Pbkdf2(hash=Sha256, iterations=0),
        b"p",
        salt=b"s",
        length=16,
      ),
    ),
    "Kdf.derive: iterations must be between 1 and 2^31 - 1",
  )
  assert_eq(
    msg(
      kdf.derive_key(Pbkdf2(hash=Sha1, iterations=1), b"p", salt=b"s", length=0),
    ),
    "Kdf.derive: length must be between 1 and 2^29 - 1 bytes",
  )
  assert_eq(
    sv_reason(
      kdf.derive_key(
        @Crypto.KdfAlgorithm::argon2id(),
        b"p",
        salt=b"s",
        length=16,
      ),
    ),
    Some(Unsupported(description="Kdf.make does not provide argon2id")),
  )
  // HKDF at the maximum length, and a PBKDF2 password longer than a block.
  assert_eq(
    sv_ok(kdf.derive_key(Hkdf(Sha1), b"k", salt=b"", length=255 * 20)).length(),
    5100,
  )
  let long = Bytes::make(200, b'\x61')
  let direct = sv_ok(
    kdf.derive_key(
      Pbkdf2(hash=Sha256, iterations=3),
      long,
      salt=b"salt",
      length=40,
    ),
  )
  let digest = @Crypto.Digest::make().digest(Sha256, long)
  // HMAC hashes over-long keys first, so the digest derives the same bytes.
  assert_eq(
    kdf.derive_key(
      Pbkdf2(hash=Sha256, iterations=3),
      digest,
      salt=b"salt",
      length=40,
    ),
    Success(direct),
  )
}

///|
test "KeyWrap wraps every secret key family and rejects the wrong KEK" {
  let random = @Crypto.SecureRandom::deterministic(seed=11)
  let wrap = @Crypto.KeyWrap::make(random)
  let kek = wrap.generate_key(Aes256Kw)
  let other = wrap.generate_key(Aes256Kw)
  let keys : Array[@Crypto.SecretKey] = [
    Aead(@Crypto.Aead::make(random).generate_key(ChaCha20Poly1305)),
    Cipher(@Crypto.Cipher::make(random).generate_key(Aes128Ctr)),
    Mac(@Crypto.Mac::make(random).generate_key(HmacSha512)),
    KeyWrap(wrap.generate_key(Aes128Kw)),
  ]
  for key in keys {
    let wrapped = sv_ok(wrap.wrap(kek, key))
    assert_eq(wrapped.length(), key.to_bytes().length() + 8)
    let back = sv_ok(wrap.unwrap(kek, key.algorithm(), wrapped))
    assert_eq(back.to_bytes(), key.to_bytes())
    assert_eq(back.algorithm(), key.algorithm())
    let e = sv_error(wrap.unwrap(other, key.algorithm(), wrapped))
    assert_eq(e.message(), "KeyWrap.unwrap: Could not decrypt the data")
  }
  // Unwrapping into an algorithm of another key size is an InvalidKey from KeyWrap.unwrap.
  let aes128 = @Crypto.SecretKey::Cipher(
    sv_ok(@Crypto.Cipher::key(Aes128Ctr, Bytes::make(16, b'\x02'))),
  )
  let wrapped = sv_ok(wrap.wrap(kek, aes128))
  let e = sv_error(wrap.unwrap(kek, Aead(Aes256Gcm), wrapped))
  assert_eq(e.module_name(), "KeyWrap")
  assert_eq(e.method_name(), "unwrap")
  assert_true(e.reason() is InvalidKey(..))
  assert_true(
    sv_reason(wrap.unwrap(kek, Mac(HmacSha256), Bytes::make(20, b'\x00')))
    is Some(InvalidArgument(..)),
  )
}

///|
test "SecureRandom DRBG matches the RFC 8439 ChaCha20 keystream" {
  // Key 0, nonce 0: RFC 8439 A.1 block 0 is 76b8e0ad...; its first 32 bytes become the
  // next key and the generator serves bytes 32.. of the block.
  let random = sv_ok(
    @Crypto.SecureRandom::from_seed(
      Bytes::make(32, b'\x00'),
      clock=@Concurrent.Clock::fake(),
    ),
  )
  assert_eq(
    random.random_bytes(32),
    Success(
      sv_hex("da41597c5157488d7724e03fb8d84a376a43b8f41518a11cc387b669b2ee6586"),
    ),
  )
  // 5000 bytes in uneven requests cross several rekeys; the stream is unchanged.
  let again = sv_ok(
    @Crypto.SecureRandom::from_seed(
      Bytes::make(32, b'\x00'),
      clock=@Concurrent.Clock::fake(),
    ),
  )
  let parts = []
  let mut total = 0
  let sizes = [1, 31, 960, 1, 991, 993, 7, 2016]
  for size in sizes {
    parts.push(sv_ok(again.random_bytes(size)))
    total += size
  }
  assert_eq(total, 5000)
  let all = Bytes::makei(5000, i => {
    let mut k = i
    let mut p = 0
    while k >= parts[p].length() {
      k -= parts[p].length()
      p += 1
    }
    parts[p][k]
  })
  assert_eq(
    @Crypto.Digest::make().digest_hex(Sha256, all),
    "1055af535b0876829cc889a7ce6ac80f01ece0865cfc9752cad98652bcb2d3c8",
  )
  // Longer seeds are hashed with SHA-256 first; short ones are refused.
  let seeded = sv_ok(
    @Crypto.SecureRandom::from_seed(
      Bytes::makei(40, i => i.to_byte()),
      clock=@Concurrent.Clock::fake(),
    ),
  )
  assert_eq(
    seeded.random_bytes(16),
    Success(sv_hex("ad52ec2898d17b1b35d3e9b4876eba91")),
  )
  assert_true(
    sv_reason(
      @Crypto.SecureRandom::from_seed(
        Bytes::make(31, b'\x00'),
        clock=@Concurrent.Clock::fake(),
      ),
    )
    is Some(InvalidArgument(..)),
  )
  assert_eq(
    @Crypto.SecureRandom::deterministic().random_bytes(32),
    Success(
      sv_hex("28d3e3dfcaf03f8f1d5e0618b437050d7d1d688b59789b6989358646f9b9ba75"),
    ),
  )
  assert_eq(
    @Crypto.SecureRandom::deterministic(seed=42).random_bytes(32),
    Success(
      sv_hex("53df2440ea55fc6b27e518fad56741eefd5e66661996b31a1c64802d686f307a"),
    ),
  )
}

///|
test "SecureRandom integers, shuffle and size checks" {
  let random = @Crypto.SecureRandom::deterministic(seed=5)
  assert_eq(random.random_bytes(0), Success(b""))
  assert_true(sv_reason(random.random_bytes(-1)) is Some(InvalidArgument(..)))
  assert_true(
    sv_reason(random.int_between(5L, 4L)) is Some(InvalidArgument(..)),
  )
  assert_true(
    sv_reason(random.int_between(5L, 5L, half_open=true))
    is Some(InvalidArgument(..)),
  )
  assert_eq(random.int_between(5L, 5L), Success(5L))
  assert_eq(random.int_between(-3L, -2L, half_open=true), Success(-3L))
  // Full Int64 range is allowed.
  assert_true(
    random.int_between(-9223372036854775808L, 9223372036854775807L)
    is Success(_),
  )
  // Every value of a small range appears with roughly equal frequency.
  let counts = Array::make(6, 0)
  for _ in 0..<6000 {
    let v = sv_ok(random.int_between(1L, 6L))
    assert_true(v >= 1L && v <= 6L)
    counts[(v - 1L).to_int()] += 1
  }
  for c in counts {
    assert_true(c > 850 && c < 1150)
  }
  for _ in 0..<200 {
    let v = sv_ok(random.int_between(0L, 10L, half_open=true))
    assert_true(v >= 0L && v < 10L)
  }
  let items = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
  let shuffled = random.shuffle(items[:])
  assert_eq(shuffled.length(), 10)
  let sorted = shuffled.copy()
  sorted.sort()
  assert_eq(sorted, items)
  assert_true(shuffled != items)
  assert_eq(random.shuffle(([] : Array[Int32])[:]), [])
  // Reproducible from the seed.
  assert_eq(
    @Crypto.SecureRandom::deterministic(seed=5).uuid_v4(),
    @Crypto.SecureRandom::deterministic(seed=5).uuid_v4(),
  )
}

///|
test "uuid_v7 and ulid are time-ordered and monotonic under a stalled clock" {
  let clock = @Concurrent.Clock::fake(start_ms=1_700_000_000_000L)
  let random = @Crypto.SecureRandom::deterministic(seed=2, clock~)
  let v4 = random.uuid_v4()
  assert_eq(v4.length(), 36)
  assert_eq(v4.get_char(14), Some('4'))
  assert_eq(random.uuid_v4_bytes().length(), 16)
  let mut last_uuid = ""
  let mut last_ulid = ""
  for i in 0..<50 {
    if i % 10 == 0 {
      clock.advance_ms(1L)
    }
    let u = random.uuid_v7()
    let l = random.ulid()
    assert_eq(u.get_char(14), Some('7'))
    assert_eq(l.length(), 26)
    assert_true(u > last_uuid)
    assert_true(l > last_ulid)
    last_uuid = u
    last_ulid = l
  }
  // 1_700_000_000_005 ms = 0x018bcfe56805
  assert_true(last_uuid.has_prefix("018bcfe5-6805-7"))
  assert_eq(random.uuid_v7_bytes().length(), 16)
}

///|
test "Password hashes, verifies and detects rehash needs" {
  let random = @Crypto.SecureRandom::deterministic(seed=13)
  let password = @Crypto.Password::make(
    algorithm=Pbkdf2(hash=Sha256, iterations=1000),
    kdf=@Crypto.Kdf::make(),
    random~,
  )
  let stored = sv_ok(password.hash("hunter2"))
  assert_true(stored.has_prefix("$pbkdf2-sha256$i=1000,l=32$"))
  assert_eq(password.verify("hunter2", stored), Success(true))
  assert_eq(password.verify("hunter3", stored), Success(false))
  let secret = @Config.Redacted::make("hunter2")
  assert_eq(password.verify(secret, stored), Success(true))
  assert_true(sv_ok(password.hash(secret)) != stored)
  assert_eq(password.needs_rehash(stored), Success(false))
  let stronger = @Crypto.Password::make(
    algorithm=Pbkdf2(hash=Sha256, iterations=2000),
    kdf=@Crypto.Kdf::make(),
    random~,
  )
  assert_eq(stronger.needs_rehash(stored), Success(true))
  // Verification works whatever the configured algorithm.
  assert_eq(stronger.verify("hunter2", stored), Success(true))
  assert_true(
    sv_reason(password.verify("x", "not a hash")) is Some(InvalidArgument(..)),
  )
  let argon = @Crypto.Password::make(
    algorithm=Argon2id(memory=64, passes=1, parallelism=1),
    kdf=@Crypto.Kdf::make(),
    random~,
  )
  let e = sv_error(argon.hash("x"))
  assert_eq(e.module_name(), "Password")
  assert_true(e.reason() is Unsupported(..))
  assert_eq(argon.needs_rehash(stored), Success(true))
}

///|
test "Password with bcrypt" {
  let random = @Crypto.SecureRandom::deterministic(seed=17)
  let password = @Crypto.Password::make(
    algorithm=Bcrypt(cost=4),
    kdf=@Crypto.Kdf::make(),
    random~,
  )
  let stored = sv_ok(password.hash("correct horse"))
  assert_true(stored.has_prefix("$2b$04$"))
  assert_eq(stored.length(), 60)
  assert_eq(password.verify("correct horse", stored), Success(true))
  assert_eq(password.verify("correct horsf", stored), Success(false))
  assert_eq(password.needs_rehash(stored), Success(false))
  // A hash produced by pyca/bcrypt 5.0.0 (OpenBSD $2b$).
  let reference = "$2b$04$EORvbWA.xFnnQ2PwtMazH.D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe"
  assert_eq(password.verify("correct horse", reference), Success(true))
  assert_eq(password.verify("correct house", reference), Success(false))
  // decode / encode round-trip the bcrypt form.
  let decoded = sv_ok(@Crypto.Password::decode(reference))
  assert_eq(decoded.algorithm, Bcrypt(cost=4))
  assert_eq(decoded.salt.length(), 16)
  assert_eq(decoded.hash.length(), 23)
  assert_eq(@Crypto.Password::encode(decoded), reference)
  // bcrypt ignores bytes past 72, so longer passwords are refused instead.
  let long = "a".repeat(73)
  assert_true(sv_reason(password.hash(long)) is Some(InvalidArgument(..)))
  assert_eq(password.verify(long, stored), Success(false))
  let costlier = @Crypto.Password::make(
    algorithm=Bcrypt(cost=5),
    kdf=@Crypto.Kdf::make(),
    random~,
  )
  assert_eq(costlier.needs_rehash(stored), Success(true))
  let pbkdf2 = @Crypto.Password::make(
    algorithm=@Crypto.PasswordAlgorithm::pbkdf2_sha256(),
    kdf=@Crypto.Kdf::make(),
    random~,
  )
  assert_eq(pbkdf2.needs_rehash(stored), Success(true))
  assert_eq(pbkdf2.verify("correct horse", stored), Success(true))
  assert_true(
    sv_reason(
      @Crypto.Password::decode(
        "$2b$03$EORvbWA.xFnnQ2PwtMazH.D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe",
      ),
    )
    is Some(InvalidArgument(..)),
  )
  // needs_rehash rejects malformed 60-char bcrypt strings (cost out of range or invalid base64)
  for
    bad in [
      "$2b$03$EORvbWA.xFnnQ2PwtMazH.D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe", "$2b$32$EORvbWA.xFnnQ2PwtMazH.D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe",
      "$2b$04$!!!!!!!!!!!!!!!!!!!!!!D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe", "$2b$04$EORvbWA.xFnnQ2PwtMazH.!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!",
      "$2a$00$EORvbWA.xFnnQ2PwtMazH.D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe",
    ] {
    assert_true(
      sv_reason(password.needs_rehash(bad)) is Some(InvalidArgument(..)),
    )
  }
  // Valid $2a$ / $2y$ hashes with valid cost & base64 still signal needs_rehash = true
  assert_eq(
    password.needs_rehash(
      "$2a$04$EORvbWA.xFnnQ2PwtMazH.D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe",
    ),
    Success(true),
  )
  assert_eq(
    password.needs_rehash(
      "$2y$04$EORvbWA.xFnnQ2PwtMazH.D4oGNpf.yLuzVrxhFVcg/Be3E5bSPwe",
    ),
    Success(true),
  )
}

///|
test "Digest service" {
  let digest = @Crypto.Digest::make()
  assert_eq(
    digest.digest_hex(Sha256, b"abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(digest.digest(Md5, b"").length(), 16)
}
