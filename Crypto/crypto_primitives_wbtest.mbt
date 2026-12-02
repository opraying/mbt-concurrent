// RFC 8439 Poly1305 vectors (section 2.5.2 and appendix A.3); expected tags regenerated
// with pyca/cryptography's Poly1305 and identical to the RFC. key|message|tag in hex.

///|
let rfc_poly : String =
  #|2.5.2|85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b|43727970746f6772617068696320466f72756d2052657365617263682047726f7570|a8061dc1305136c6c22b8baf0c0127a9
  #|A.3#1|0000000000000000000000000000000000000000000000000000000000000000|00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000|00000000000000000000000000000000
  #|A.3#2|0000000000000000000000000000000036e5f6b5c5e06070f0efca96227a863e|416e79207375626d697373696f6e20746f20746865204945544620696e74656e6465642062792074686520436f6e7472696275746f7220666f72207075626c69636174696f6e20617320616c6c206f722070617274206f6620616e204945544620496e7465726e65742d4472616674206f722052464320616e6420616e792073746174656d656e74206d6164652077697468696e2074686520636f6e74657874206f6620616e204945544620616374697669747920697320636f6e7369646572656420616e20224945544620436f6e747269627574696f6e222e20537563682073746174656d656e747320696e636c756465206f72616c2073746174656d656e747320696e20494554462073657373696f6e732c2061732077656c6c206173207772697474656e20616e6420656c656374726f6e696320636f6d6d756e69636174696f6e73206d61646520617420616e792074696d65206f7220706c6163652c207768696368206172652061646472657373656420746f|36e5f6b5c5e06070f0efca96227a863e
  #|A.3#5|0200000000000000000000000000000000000000000000000000000000000000|ffffffffffffffffffffffffffffffff|03000000000000000000000000000000
  #|A.3#6|02000000000000000000000000000000ffffffffffffffffffffffffffffffff|02000000000000000000000000000000|03000000000000000000000000000000
  #|A.3#7|0100000000000000000000000000000000000000000000000000000000000000|fffffffffffffffffffffffffffffffff0ffffffffffffffffffffffffffffff11000000000000000000000000000000|05000000000000000000000000000000
  #|A.3#8|0100000000000000000000000000000000000000000000000000000000000000|fffffffffffffffffffffffffffffffffbfefefefefefefefefefefefefefefe01010101010101010101010101010101|00000000000000000000000000000000
  #|A.3#9|0200000000000000000000000000000000000000000000000000000000000000|fdffffffffffffffffffffffffffffff|faffffffffffffffffffffffffffffff
  #|A.3#10|0100000000000000040000000000000000000000000000000000000000000000|e33594d7505e43b900000000000000003394d7505e4379cd01000000000000000000000000000000000000000000000001000000000000000000000000000000|14000000000000005500000000000000
  #|A.3#11|0100000000000000040000000000000000000000000000000000000000000000|e33594d7505e43b900000000000000003394d7505e4379cd010000000000000000000000000000000000000000000000|13000000000000000000000000000000

///|
fn wb_hex(s : StringView) -> Bytes {
  @hex.decode(s) catch {
    _ => abort("bad hex in test vector: \{s}")
  }
}

///|
test "RFC 8439 Poly1305 vectors, whole and in uneven chunks" {
  let lines = rfc_poly.split("\n").to_array().filter(l => l.length() > 0)
  assert_eq(lines.length(), 10)
  for line in lines {
    let row = line.split("|").to_array()
    let key = wb_hex(row[1]).to_fixedarray()
    let msg = wb_hex(row[2])
    let tag = wb_hex(row[3])
    let p = Poly1305::new(key)
    p.update(msg)
    assert_eq(fixed_to_bytes(p.finish()), tag)
    // Absorbing the message in 1, 7, 16 and 33-byte pieces gives the same tag.
    for step in [1, 7, 16, 33] {
      let q = Poly1305::new(key)
      let mut off = 0
      while off < msg.length() {
        let end = @cmp.minimum(off + step, msg.length())
        q.update(msg[off:end])
        off = end
      }
      assert_eq(fixed_to_bytes(q.finish()), tag)
    }
  }
}

///|
test "HChaCha20 test vector (draft-irtf-cfrg-xchacha-03 section 2.2.1)" {
  let key = wb_hex(
    "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
  )
  let nonce = wb_hex("000000090000004a0000000031415927")
  assert_eq(
    fixed_to_bytes(hchacha20(key, nonce)),
    wb_hex("82413b4227b27bfed30e42508a877d73a0f9e4d58a74a853c12ec41326d3ecdc"),
  )
}

///|
test "constant-time equality" {
  assert_true(ct_equal(b"", b""))
  assert_true(ct_equal(b"abc", b"abc"))
  assert_false(ct_equal(b"abc", b"abd"))
  assert_false(ct_equal(b"abc", b"ab"))
  assert_false(ct_equal(b"\x00", b"\x80"))
}

///|
test "CTR counter increments: full 128-bit and GCM inc32" {
  let full = FixedArray::make(16, b'\xff')
  ctr_increment(full, false)
  assert_eq(fixed_to_bytes(full), wb_hex("00000000000000000000000000000000"))
  let c = wb_hex("0000000000000000000000ffffffffff").to_fixedarray()
  ctr_increment(c, true)
  // inc32 wraps the low 32 bits without carrying into the nonce.
  assert_eq(fixed_to_bytes(c), wb_hex("0000000000000000000000ff00000000"))
  let d = wb_hex("000000000000000000000000000000ff").to_fixedarray()
  ctr_increment(d, false)
  assert_eq(fixed_to_bytes(d), wb_hex("00000000000000000000000000000100"))
}

///|
test "CBC padding check rejects every malformed pad" {
  let key = wb_hex("000102030405060708090a0b0c0d0e0f")
  let iv = wb_hex("0f0e0d0c0b0a09080706050403020100")
  let encrypt_raw = (block : Bytes) => {
    @crypto.aes_cbc_encrypt(key, iv, block) catch {
      _ => abort("encrypt")
    }
  }
  // pad byte 0, pad byte 17, inconsistent pad bytes, and a full valid block of 16s
  let zero = Bytes::make(16, b'\x00')
  let seventeen = Bytes::make(16, b'\x11')
  let mixed = Bytes::makei(16, i => {
    if i == 15 {
      b'\x03'
    } else if i == 14 {
      b'\x02'
    } else {
      b'\x03'
    }
  })
  let full = Bytes::make(16, b'\x10')
  assert_eq(aes_cbc_open(key, iv, encrypt_raw(zero)), None)
  assert_eq(aes_cbc_open(key, iv, encrypt_raw(seventeen)), None)
  assert_eq(aes_cbc_open(key, iv, encrypt_raw(mixed)), None)
  assert_eq(aes_cbc_open(key, iv, encrypt_raw(full)), Some(b""))
  for pad in 1..<=16 {
    let block = Bytes::makei(16, i => {
      if i >= 16 - pad {
        pad.to_byte()
      } else {
        b'\x41'
      }
    })
    assert_eq(
      aes_cbc_open(key, iv, encrypt_raw(block)),
      Some(Bytes::make(16 - pad, b'\x41')),
    )
  }
}

///|
test "GHASH of nothing is zero and AES-GCM tags change with every input" {
  let g = Ghash::new(FixedArray::make(16, b'\x01'))
  assert_eq(fixed_to_bytes(g.finish(0, 0)), Bytes::make(16, b'\x00'))
  let key = Bytes::make(16, b'\x07')
  let nonce = Bytes::make(12, b'\x09')
  let base = aes_gcm_seal(key, nonce, b"payload", b"aad")
  assert_true(aes_gcm_seal(key, nonce, b"payloae", b"aad") != base)
  assert_true(aes_gcm_seal(key, nonce, b"payload", b"aae") != base)
  assert_eq(
    aes_gcm_open(key, nonce, base, b"aad"),
    Some(b"payload"[:].to_owned()),
  )
}
