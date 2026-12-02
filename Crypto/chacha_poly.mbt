/// - **Overlay**: c-procedural — Poly1305, HChaCha20 and the ChaCha20-Poly1305 / XChaCha20-Poly1305 AEAD constructions (RFC 8439, draft-irtf-cfrg-xchacha) on moonbitlang/x's ChaCha20.

///|
/// Poly1305 one-time authenticator (RFC 8439 section 2.5) with 26-bit limbs
/// (poly1305-donna); every step is branch-free in the key and message.
priv struct Poly1305 {
  r : FixedArray[UInt64]
  s : FixedArray[UInt64]
  pad : FixedArray[UInt64]
  h : FixedArray[UInt64]
  block : FixedArray[Byte]
  mut fill : Int32
}

///|
let mask26 : UInt64 = 0x3ffffffUL

///|
fn Poly1305::new(key : FixedArray[Byte]) -> Poly1305 {
  let r = FixedArray::make(5, 0UL)
  r[0] = load_le32(key, 0).to_uint64() & 0x3ffffffUL
  r[1] = (load_le32(key, 3).to_uint64() >> 2) & 0x3ffff03UL
  r[2] = (load_le32(key, 6).to_uint64() >> 4) & 0x3ffc0ffUL
  r[3] = (load_le32(key, 9).to_uint64() >> 6) & 0x3f03fffUL
  r[4] = (load_le32(key, 12).to_uint64() >> 8) & 0x00fffffUL
  let s = FixedArray::make(5, 0UL)
  for i in 1..<5 {
    s[i] = r[i] * 5UL
  }
  let pad = FixedArray::make(4, 0UL)
  for i in 0..<4 {
    pad[i] = load_le32(key, 16 + 4 * i).to_uint64()
  }
  {
    r,
    s,
    pad,
    h: FixedArray::make(5, 0UL),
    block: FixedArray::make(16, b'\x00'),
    fill: 0,
  }
}

///|
fn Poly1305::process_block(
  self : Poly1305,
  m : FixedArray[Byte],
  hibit : UInt64,
) -> Unit {
  let r = self.r
  let s = self.s
  let h = self.h
  let h0 = h[0] + (load_le32(m, 0).to_uint64() & mask26)
  let h1 = h[1] + ((load_le32(m, 3).to_uint64() >> 2) & mask26)
  let h2 = h[2] + ((load_le32(m, 6).to_uint64() >> 4) & mask26)
  let h3 = h[3] + ((load_le32(m, 9).to_uint64() >> 6) & mask26)
  let h4 = h[4] + ((load_le32(m, 12).to_uint64() >> 8) | hibit)
  let d0 = h0 * r[0] + h1 * s[4] + h2 * s[3] + h3 * s[2] + h4 * s[1]
  let mut d1 = h0 * r[1] + h1 * r[0] + h2 * s[4] + h3 * s[3] + h4 * s[2]
  let mut d2 = h0 * r[2] + h1 * r[1] + h2 * r[0] + h3 * s[4] + h4 * s[3]
  let mut d3 = h0 * r[3] + h1 * r[2] + h2 * r[1] + h3 * r[0] + h4 * s[4]
  let mut d4 = h0 * r[4] + h1 * r[3] + h2 * r[2] + h3 * r[1] + h4 * r[0]
  let mut c = d0 >> 26
  h[0] = d0 & mask26
  d1 += c
  c = d1 >> 26
  h[1] = d1 & mask26
  d2 += c
  c = d2 >> 26
  h[2] = d2 & mask26
  d3 += c
  c = d3 >> 26
  h[3] = d3 & mask26
  d4 += c
  c = d4 >> 26
  h[4] = d4 & mask26
  h[0] = h[0] + c * 5UL
  c = h[0] >> 26
  h[0] = h[0] & mask26
  h[1] = h[1] + c
}

///|
fn Poly1305::update(self : Poly1305, data : BytesView) -> Unit {
  for b in data {
    self.block[self.fill] = b
    self.fill += 1
    if self.fill == 16 {
      self.process_block(self.block, 1UL << 24)
      self.fill = 0
    }
  }
}

///|
/// Zero-pad the absorbed input to a 16-byte boundary (the AEAD's `pad16`).
fn Poly1305::pad16(self : Poly1305) -> Unit {
  if self.fill > 0 {
    for i in self.fill..<16 {
      self.block[i] = b'\x00'
    }
    self.process_block(self.block, 1UL << 24)
    self.fill = 0
  }
}

///|
fn Poly1305::finish(self : Poly1305) -> FixedArray[Byte] {
  if self.fill > 0 {
    // Final partial block: append 0x01, zero-fill, no high bit.
    self.block[self.fill] = b'\x01'
    for i in (self.fill + 1)..<16 {
      self.block[i] = b'\x00'
    }
    self.process_block(self.block, 0UL)
    self.fill = 0
  }
  let h = self.h
  let mut c = h[1] >> 26
  h[1] = h[1] & mask26
  h[2] = h[2] + c
  c = h[2] >> 26
  h[2] = h[2] & mask26
  h[3] = h[3] + c
  c = h[3] >> 26
  h[3] = h[3] & mask26
  h[4] = h[4] + c
  c = h[4] >> 26
  h[4] = h[4] & mask26
  h[0] = h[0] + c * 5UL
  c = h[0] >> 26
  h[0] = h[0] & mask26
  h[1] = h[1] + c
  // g = h + 5 - 2^130; keep g when it is non-negative (h >= p).
  let g = FixedArray::make(5, 0UL)
  g[0] = h[0] + 5UL
  c = g[0] >> 26
  g[0] = g[0] & mask26
  for i in 1..<4 {
    g[i] = h[i] + c
    c = g[i] >> 26
    g[i] = g[i] & mask26
  }
  g[4] = h[4] + c - (1UL << 26)
  let keep_g = (g[4] >> 63) - 1UL // all ones when g4 did not underflow
  for i in 0..<5 {
    h[i] = (h[i] & (keep_g ^ 0xFFFFFFFFFFFFFFFFUL)) | (g[i] & keep_g)
  }
  let mask32 = 0xffffffffUL
  let w0 = (h[0] | (h[1] << 26)) & mask32
  let w1 = ((h[1] >> 6) | (h[2] << 20)) & mask32
  let w2 = ((h[2] >> 12) | (h[3] << 14)) & mask32
  let w3 = ((h[3] >> 18) | (h[4] << 8)) & mask32
  let out = FixedArray::make(16, b'\x00')
  let mut f = w0 + self.pad[0]
  store_le32(out, 0, (f & mask32).to_uint())
  f = w1 + self.pad[1] + (f >> 32)
  store_le32(out, 4, (f & mask32).to_uint())
  f = w2 + self.pad[2] + (f >> 32)
  store_le32(out, 8, (f & mask32).to_uint())
  f = w3 + self.pad[3] + (f >> 32)
  store_le32(out, 12, (f & mask32).to_uint())
  for i in 0..<5 {
    h[i] = 0UL
    g[i] = 0UL
  }
  out
}

///|
fn rotl32(x : UInt32, n : Int32) -> UInt32 {
  (x << n) | (x >> (32 - n))
}

///|
fn quarter_round(
  s : FixedArray[UInt32],
  a : Int32,
  b : Int32,
  c : Int32,
  d : Int32,
) -> Unit {
  s[a] = s[a] + s[b]
  s[d] = rotl32(s[d] ^ s[a], 16)
  s[c] = s[c] + s[d]
  s[b] = rotl32(s[b] ^ s[c], 12)
  s[a] = s[a] + s[b]
  s[d] = rotl32(s[d] ^ s[a], 8)
  s[c] = s[c] + s[d]
  s[b] = rotl32(s[b] ^ s[c], 7)
}

///|
/// HChaCha20 (draft-irtf-cfrg-xchacha section 2.2): derive a 32-byte subkey from a
/// 32-byte key and the first 16 nonce bytes.
fn hchacha20(key : BytesView, nonce16 : BytesView) -> FixedArray[Byte] {
  let s : FixedArray[UInt32] = FixedArray::make(16, 0U)
  s[0] = 0x61707865U
  s[1] = 0x3320646eU
  s[2] = 0x79622d32U
  s[3] = 0x6b206574U
  for i in 0..<8 {
    s[4 + i] = load_le32_view(key, 4 * i)
  }
  for i in 0..<4 {
    s[12 + i] = load_le32_view(nonce16, 4 * i)
  }
  for _ in 0..<10 {
    quarter_round(s, 0, 4, 8, 12)
    quarter_round(s, 1, 5, 9, 13)
    quarter_round(s, 2, 6, 10, 14)
    quarter_round(s, 3, 7, 11, 15)
    quarter_round(s, 0, 5, 10, 15)
    quarter_round(s, 1, 6, 11, 12)
    quarter_round(s, 2, 7, 8, 13)
    quarter_round(s, 3, 4, 9, 14)
  }
  let out = FixedArray::make(32, b'\x00')
  for i in 0..<4 {
    store_le32(out, 4 * i, s[i])
    store_le32(out, 16 + 4 * i, s[12 + i])
  }
  s.fill(0U)
  out
}

///|
fn chacha20_stream(
  key : BytesView,
  nonce : BytesView,
  counter : UInt32,
) -> @crypto.ChaCha {
  @crypto.ChaCha::chacha20(key, nonce, counter~) catch {
    _ => abort("ChaCha20 rejected a validated key or nonce length")
  }
}

///|
fn chacha_poly_tag(
  otk : FixedArray[Byte],
  aad : BytesView,
  ciphertext : BytesView,
) -> FixedArray[Byte] {
  let p = Poly1305::new(otk)
  p.update(aad)
  p.pad16()
  p.update(ciphertext)
  p.pad16()
  let lengths = FixedArray::make(16, b'\x00')
  store_le64(lengths, 0, aad.length().to_uint64())
  store_le64(lengths, 8, ciphertext.length().to_uint64())
  p.update(fixed_to_bytes(lengths))
  p.finish()
}

///|
fn chacha_poly_otk(key : BytesView, nonce : BytesView) -> FixedArray[Byte] {
  let block = FixedArray::make(64, b'\x00')
  chacha20_stream(key, nonce, 0U).transform(block, block)
  let otk = FixedArray::make(32, b'\x00')
  block.blit_to(otk, len=32)
  block.fill(b'\x00')
  otk
}

///|
/// ChaCha20-Poly1305 (RFC 8439 section 2.8): returns ciphertext || 16-byte tag.
fn chacha20_poly1305_seal(
  key : BytesView,
  nonce : BytesView,
  plaintext : BytesView,
  aad : BytesView,
) -> Bytes {
  let otk = chacha_poly_otk(key, nonce)
  let n = plaintext.length()
  let out = FixedArray::make(n + 16, b'\x00')
  chacha20_stream(key, nonce, 1U).transform(plaintext, out)
  let ct = Bytes::makei(n, i => out[i])
  let tag = chacha_poly_tag(otk, aad, ct)
  otk.fill(b'\x00')
  tag.blit_to(out, len=16, dst_offset=n)
  fixed_to_bytes(out)
}

///|
/// ChaCha20-Poly1305 decryption; `None` when the tag does not verify (checked in
/// constant time before decrypting).
fn chacha20_poly1305_open(
  key : BytesView,
  nonce : BytesView,
  boxed : BytesView,
  aad : BytesView,
) -> Bytes? {
  let n = boxed.length() - 16
  let ct = boxed[0:n]
  let otk = chacha_poly_otk(key, nonce)
  let tag = chacha_poly_tag(otk, aad, ct)
  otk.fill(b'\x00')
  if !ct_equal(fixed_to_bytes(tag), boxed[n:]) {
    return None
  }
  let out = FixedArray::make(n, b'\x00')
  chacha20_stream(key, nonce, 1U).transform(ct, out)
  Some(fixed_to_bytes(out))
}

///|
/// The XChaCha20 subkey and 12-byte ChaCha20 nonce for a 24-byte nonce.
fn xchacha_derive(key : BytesView, nonce : BytesView) -> (Bytes, Bytes) {
  let subkey = hchacha20(key, nonce[0:16])
  let n12 = FixedArray::make(12, b'\x00')
  n12.blit_from_bytesview(4, nonce[16:24])
  let k = fixed_to_bytes(subkey)
  subkey.fill(b'\x00')
  (k, fixed_to_bytes(n12))
}

///|
/// XChaCha20-Poly1305 encryption with a 24-byte nonce.
fn xchacha20_poly1305_seal(
  key : BytesView,
  nonce : BytesView,
  plaintext : BytesView,
  aad : BytesView,
) -> Bytes {
  let (subkey, n12) = xchacha_derive(key, nonce)
  chacha20_poly1305_seal(subkey, n12, plaintext, aad)
}

///|
/// XChaCha20-Poly1305 decryption; `None` when the tag does not verify.
fn xchacha20_poly1305_open(
  key : BytesView,
  nonce : BytesView,
  boxed : BytesView,
  aad : BytesView,
) -> Bytes? {
  let (subkey, n12) = xchacha_derive(key, nonce)
  chacha20_poly1305_open(subkey, n12, boxed, aad)
}
