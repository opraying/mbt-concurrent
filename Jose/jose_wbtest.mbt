///|
/// RFC 7518 B.1 AES_128_CBC_HMAC_SHA_256 test case (hex): K, P, IV, A, E, T.
let rfc7518_b1 : (String, String, String, String, String, String) = (
  "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "41206369706865722073797374656d206d757374206e6f7420626520726571756972656420746f206265207365637265742c20616e64206974206d7573742062652061626c6520746f2066616c6c20696e746f207468652068616e6473206f662074686520656e656d7920776974686f757420696e636f6e76656e69656e6365",
  "1af38c2dc2b96ffdd86694092341bc04", "546865207365636f6e64207072696e6369706c65206f662041756775737465204b6572636b686f666673",
  "c80edfa32ddf39d5ef00c0b468834279a2e46a1b8049f792f76bfe54b903a9c9a94ac9b47ad2655c5f10f9aef71427e2fc6f9b3f399a221489f16362c703233609d45ac69864e3321cf82935ac4096c86e133314c54019e8ca7980dfa4b9cf1b384c486f3a54c51078158ee5d79de59fbd34d848b3d69550a67646344427ade54b8851ffb598f7f80074b9473c82e2db",
  "652c3fa36b0a7c5b3219fab3a30bc1c4",
)

///|
/// RFC 7518 B.3 AES_256_CBC_HMAC_SHA_512 test case (hex): K, P, IV, A, E, T.
let rfc7518_b3 : (String, String, String, String, String, String) = (
  "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f",
  "41206369706865722073797374656d206d757374206e6f7420626520726571756972656420746f206265207365637265742c20616e64206974206d7573742062652061626c6520746f2066616c6c20696e746f207468652068616e6473206f662074686520656e656d7920776974686f757420696e636f6e76656e69656e6365",
  "1af38c2dc2b96ffdd86694092341bc04", "546865207365636f6e64207072696e6369706c65206f662041756775737465204b6572636b686f666673",
  "4affaaadb78c31c5da4b1b590d10ffbd3dd8d5d302423526912da037ecbcc7bd822c301dd67c373bccb584ad3e9279c2e6d12a1374b77f077553df829410446b36ebd97066296ae6427ea75c2e0846a11a09ccf5370dc80bfecbad28c73f09b3a3b75e662a2594410ae496b2e2e6609e31e6e02cc837f053d21f37ff4f51950bbe2638d09dd7a4930930806d0703b1f6",
  "4dd3b4c088a7f45c216839645b2012bf2e6269a8c56a816dbc1b267761955bc5",
)

///|
fn wb_hex(text : String) -> Bytes {
  let digit = (c : Char) => {
    let code = c.to_int()
    if code >= 0x30 && code <= 0x39 {
      code - 0x30
    } else {
      code - 0x61 + 10
    }
  }
  let chars = text.to_array()
  Bytes::makei(chars.length() / 2, i => {
    (digit(chars[2 * i]) * 16 + digit(chars[2 * i + 1])).to_byte()
  })
}

///|
fn wb_reason(f : () -> Unit raise JoseError) -> String {
  f() catch {
    e => return e.reason().tag()
  }
  "ok"
}

///|
test "RFC 7518 B.1 and B.3: AES_CBC_HMAC_SHA2 content encryption vectors" {
  for case in [(A128CbcHs256, rfc7518_b1), (A256CbcHs512, rfc7518_b3)] {
    let (enc, (k, p, iv, a, e, t)) = case
    let (ciphertext, tag) = content_encrypt(
      enc,
      wb_hex(k),
      wb_hex(iv),
      wb_hex(p),
      wb_hex(a),
    )
    assert_eq(ciphertext, wb_hex(e))
    assert_eq(tag, wb_hex(t))
    let plaintext = content_decrypt(
      enc,
      wb_hex(k),
      wb_hex(iv),
      ciphertext,
      tag,
      wb_hex(a),
    )
    assert_eq(plaintext, wb_hex(p))
    // A changed AAD, tag, IV or ciphertext byte, or a truncated tag, never
    // decrypts, and every case is the same DecryptionFailed.
    let flip = (bytes : Bytes, i : Int32) => {
      let out = bytes.to_array()
      out[i] = out[i] ^ b'\x01'
      Bytes::from_array(out)
    }
    let aad = wb_hex(a)
    let iv_bytes = wb_hex(iv)
    let key = wb_hex(k)
    for
      attempt in [
        () => {
          ignore(
            content_decrypt(enc, key, iv_bytes, ciphertext, tag, flip(aad, 0)),
          )
        },
        () => {
          ignore(
            content_decrypt(enc, key, iv_bytes, ciphertext, flip(tag, 3), aad),
          )
        },
        () => {
          ignore(
            content_decrypt(enc, key, flip(iv_bytes, 0), ciphertext, tag, aad),
          )
        },
        () => {
          ignore(
            content_decrypt(enc, key, iv_bytes, flip(ciphertext, 100), tag, aad),
          )
        },
        () => {
          ignore(content_decrypt(enc, key, iv_bytes, ciphertext, tag[0:8], aad))
        },
        () => {
          ignore(
            content_decrypt(
              enc,
              flip(key, key.length() - 1),
              iv_bytes,
              ciphertext,
              tag,
              aad,
            ),
          )
        },
      ] {
      assert_eq(wb_reason(attempt), "DecryptionFailed")
    }
  }
}

///|
test "AL is the big-endian bit length of the AAD" {
  assert_eq(be64(42L * 8L), b"\x00\x00\x00\x00\x00\x00\x01\x50")
}

///|
test "canonical base64url segments follow Effect's rules" {
  assert_true(is_canonical_segment("AQAB"))
  assert_true(is_canonical_segment(""))
  assert_true(is_canonical_segment("AQ"))
  assert_false(is_canonical_segment("AR"))
  assert_false(is_canonical_segment("AQAB="))
  assert_false(is_canonical_segment("A"))
  assert_false(is_canonical_segment("AQ+/"))
  assert_true(is_canonical_segment("AQE"))
  assert_false(is_canonical_segment("AQF"))
}
