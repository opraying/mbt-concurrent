/// - **Overlay**: c-procedural — AES modes on moonbitlang/x's AES block cipher: CTR, GCM (GHASH), CBC with PKCS#7 padding, and AES Key Wrap (RFC 3394).

///|
/// Encrypt whole 16-byte blocks with AES-ECB (one key schedule per call).
fn aes_encrypt_blocks(
  key : BytesView,
  blocks : FixedArray[Byte],
) -> FixedArray[Byte] {
  let out = @crypto.aes_ecb_encrypt(key, fixed_to_bytes(blocks)) catch {
    _ => abort("AES rejected a validated key or block length")
  }
  out.to_fixedarray()
}

///|
let ctr_chunk_blocks : Int32 = 4096

///|
/// XOR `data` with the AES-CTR keystream starting at counter block `counter`
/// (updated in place). `inc32` increments only the low 32 bits (GCM's `inc32`);
/// otherwise the whole 128-bit block is a big-endian counter (Web Crypto
/// `AES-CTR` with `length: 128`).
fn aes_ctr_xor(
  key : BytesView,
  counter : FixedArray[Byte],
  data : BytesView,
  inc32 : Bool,
) -> FixedArray[Byte] {
  let n = data.length()
  let out = FixedArray::make(n, b'\x00')
  let mut off = 0
  while off < n {
    let chunk = @cmp.minimum(n - off, ctr_chunk_blocks * 16)
    let blocks = (chunk + 15) / 16
    let counters = FixedArray::make(blocks * 16, b'\x00')
    for b in 0..<blocks {
      counter.blit_to(counters, len=16, dst_offset=b * 16)
      ctr_increment(counter, inc32)
    }
    let stream = aes_encrypt_blocks(key, counters)
    for i in 0..<chunk {
      out[off + i] = data[off + i] ^ stream[i]
    }
    stream.fill(b'\x00')
    off += chunk
  }
  out
}

///|
fn ctr_increment(counter : FixedArray[Byte], inc32 : Bool) -> Unit {
  let stop = if inc32 { 12 } else { 0 }
  let mut i = 15
  while i >= stop {
    counter[i] = counter[i] + b'\x01'
    if counter[i] != b'\x00' {
      return
    }
    i -= 1
  }
}

///|
/// GHASH accumulator (NIST SP 800-38D section 6.4) over GF(2^128), using a
/// branch-free bitwise multiply so timing does not depend on the key or data.
priv struct Ghash {
  h_hi : UInt64
  h_lo : UInt64
  mut y_hi : UInt64
  mut y_lo : UInt64
}

///|
fn Ghash::new(h : FixedArray[Byte]) -> Ghash {
  { h_hi: load_be64(h, 0), h_lo: load_be64(h, 8), y_hi: 0UL, y_lo: 0UL, }
}

///|
fn Ghash::mul_h(self : Ghash) -> Unit {
  let x_hi = self.y_hi
  let x_lo = self.y_lo
  let mut z_hi = 0UL
  let mut z_lo = 0UL
  let mut v_hi = self.h_hi
  let mut v_lo = self.h_lo
  for i in 0..<128 {
    let bit = if i < 64 {
      (x_hi >> (63 - i)) & 1UL
    } else {
      (x_lo >> (127 - i)) & 1UL
    }
    let mask = 0UL - bit
    z_hi = z_hi ^ (v_hi & mask)
    z_lo = z_lo ^ (v_lo & mask)
    let lsb = v_lo & 1UL
    v_lo = (v_lo >> 1) | (v_hi << 63)
    v_hi = (v_hi >> 1) ^ (0xE100000000000000UL & (0UL - lsb))
  }
  self.y_hi = z_hi
  self.y_lo = z_lo
}

///|
/// Absorb `data` as 16-byte blocks, zero-padding the last partial block.
fn Ghash::update_padded(self : Ghash, data : BytesView) -> Unit {
  let n = data.length()
  let mut off = 0
  while off < n {
    let take = @cmp.minimum(16, n - off)
    let mut hi = 0UL
    let mut lo = 0UL
    for i in 0..<16 {
      let b = if i < take { data[off + i].to_uint64() } else { 0UL }
      if i < 8 {
        hi = (hi << 8) | b
      } else {
        lo = (lo << 8) | b
      }
    }
    self.y_hi = self.y_hi ^ hi
    self.y_lo = self.y_lo ^ lo
    self.mul_h()
    off += take
  }
}

///|
fn Ghash::finish(
  self : Ghash,
  aad_len : Int32,
  ct_len : Int32,
) -> FixedArray[Byte] {
  self.y_hi = self.y_hi ^ (aad_len.to_uint64() * 8UL)
  self.y_lo = self.y_lo ^ (ct_len.to_uint64() * 8UL)
  self.mul_h()
  let out = FixedArray::make(16, b'\x00')
  store_be64(out, 0, self.y_hi)
  store_be64(out, 8, self.y_lo)
  out
}

///|
/// H = E(K, 0^128), E(K, J0) and the first data counter inc32(J0) for a 96-bit IV.
fn gcm_setup(
  key : BytesView,
  nonce : BytesView,
) -> (Ghash, FixedArray[Byte], FixedArray[Byte]) {
  let input = FixedArray::make(32, b'\x00')
  input.blit_from_bytesview(16, nonce)
  input[31] = b'\x01'
  let enc = aes_encrypt_blocks(key, input)
  let h = FixedArray::make(16, b'\x00')
  enc.blit_to(h, len=16)
  let ej0 = FixedArray::make(16, b'\x00')
  enc.blit_to(ej0, len=16, src_offset=16)
  let counter = FixedArray::make(16, b'\x00')
  counter.blit_from_bytesview(0, nonce)
  counter[15] = b'\x02'
  (Ghash::new(h), ej0, counter)
}

///|
fn gcm_tag(
  ghash : Ghash,
  ej0 : FixedArray[Byte],
  aad : BytesView,
  ciphertext : BytesView,
) -> FixedArray[Byte] {
  ghash.update_padded(aad)
  ghash.update_padded(ciphertext)
  let s = ghash.finish(aad.length(), ciphertext.length())
  for i in 0..<16 {
    s[i] = s[i] ^ ej0[i]
  }
  s
}

///|
/// AES-GCM encryption with a 96-bit nonce: returns ciphertext || 16-byte tag.
fn aes_gcm_seal(
  key : BytesView,
  nonce : BytesView,
  plaintext : BytesView,
  aad : BytesView,
) -> Bytes {
  let (ghash, ej0, counter) = gcm_setup(key, nonce)
  let ct = aes_ctr_xor(key, counter, plaintext, true)
  let ct_bytes = fixed_to_bytes(ct)
  let tag = gcm_tag(ghash, ej0, aad, ct_bytes)
  bytes_concat([ct_bytes[:], fixed_to_bytes(tag)[:]])
}

///|
/// AES-GCM decryption of ciphertext || tag; `None` when the tag does not verify
/// (checked in constant time before any plaintext is produced).
fn aes_gcm_open(
  key : BytesView,
  nonce : BytesView,
  boxed : BytesView,
  aad : BytesView,
) -> Bytes? {
  let ct_len = boxed.length() - 16
  let ct = boxed[0:ct_len]
  let (ghash, ej0, counter) = gcm_setup(key, nonce)
  let tag = gcm_tag(ghash, ej0, aad, ct)
  if !ct_equal(fixed_to_bytes(tag), boxed[ct_len:]) {
    return None
  }
  Some(fixed_to_bytes(aes_ctr_xor(key, counter, ct, true)))
}

///|
/// AES-CBC encryption with PKCS#7 padding (Web Crypto `AES-CBC`).
fn aes_cbc_seal(
  key : BytesView,
  iv : BytesView,
  plaintext : BytesView,
) -> Bytes {
  let n = plaintext.length()
  let pad = 16 - n % 16
  let padded = FixedArray::make(n + pad, pad.to_byte())
  padded.blit_from_bytesview(0, plaintext)
  @crypto.aes_cbc_encrypt(key, iv, fixed_to_bytes(padded)) catch {
    _ => abort("AES-CBC rejected validated lengths")
  }
}

///|
/// AES-CBC decryption with PKCS#7 padding; `None` for bad padding. The padding
/// check inspects all of the last block without data-dependent branches.
fn aes_cbc_open(
  key : BytesView,
  iv : BytesView,
  ciphertext : BytesView,
) -> Bytes? {
  let plain = @crypto.aes_cbc_decrypt(key, iv, ciphertext) catch {
    _ => abort("AES-CBC rejected validated lengths")
  }
  let n = plain.length()
  let pad = plain[n - 1].to_int()
  // bad != 0 unless 1 <= pad <= 16 and the last pad bytes all equal pad.
  let mut bad = ((pad - 1) >> 31) | ((16 - pad) >> 31)
  for i in 0..<16 {
    let in_pad = (i - pad) >> 31 // -1 when i < pad
    bad = bad | (in_pad & (plain[n - 1 - i].to_int() ^ pad))
  }
  if bad != 0 {
    return None
  }
  Some(plain[0:n - pad].to_owned())
}

///|
let kw_iv : UInt64 = 0xA6A6A6A6A6A6A6A6UL

///|
/// AES Key Wrap (RFC 3394 section 2.2.1). `plaintext` is a multiple of 8 bytes,
/// at least 16.
fn aes_kw_wrap(kek : BytesView, plaintext : BytesView) -> Bytes {
  let n = plaintext.length() / 8
  let r = plaintext.to_fixedarray()
  let block = FixedArray::make(16, b'\x00')
  let mut a = kw_iv
  for j in 0..<6 {
    for i in 1..<=n {
      store_be64(block, 0, a)
      r.blit_to(block, len=8, src_offset=(i - 1) * 8, dst_offset=8)
      let b = aes_encrypt_blocks(kek, block)
      a = load_be64(b, 0) ^ (n * j + i).to_uint64()
      b.blit_to(r, len=8, src_offset=8, dst_offset=(i - 1) * 8)
    }
  }
  let out = FixedArray::make(8 * (n + 1), b'\x00')
  store_be64(out, 0, a)
  r.blit_to(out, len=8 * n, dst_offset=8)
  r.fill(b'\x00')
  block.fill(b'\x00')
  fixed_to_bytes(out)
}

///|
/// AES Key Unwrap (RFC 3394 section 2.2.2); `None` when the integrity check value
/// does not match (compared in constant time).
fn aes_kw_unwrap(kek : BytesView, wrapped : BytesView) -> Bytes? {
  let n = wrapped.length() / 8 - 1
  let w = wrapped.to_fixedarray()
  let mut a = load_be64(w, 0)
  let r = FixedArray::make(8 * n, b'\x00')
  w.blit_to(r, len=8 * n, src_offset=8)
  let block = FixedArray::make(16, b'\x00')
  let mut j = 5
  while j >= 0 {
    let mut i = n
    while i >= 1 {
      store_be64(block, 0, a ^ (n * j + i).to_uint64())
      r.blit_to(block, len=8, src_offset=(i - 1) * 8, dst_offset=8)
      let b = @crypto.aes_ecb_decrypt(kek, fixed_to_bytes(block)) catch {
        _ => abort("AES rejected a validated key or block length")
      }
      let bf = b.to_fixedarray()
      a = load_be64(bf, 0)
      bf.blit_to(r, len=8, src_offset=8, dst_offset=(i - 1) * 8)
      i -= 1
    }
    j -= 1
  }
  let check = FixedArray::make(8, b'\x00')
  store_be64(check, 0, a)
  let expected = FixedArray::make(8, b'\x00')
  store_be64(expected, 0, kw_iv)
  if !ct_equal(fixed_to_bytes(check), fixed_to_bytes(expected)) {
    r.fill(b'\x00')
    return None
  }
  Some(fixed_to_bytes(r))
}
