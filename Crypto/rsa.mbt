/// - **Overlay**: builder-values — RSA (RFC 8017): key generation, blinded CRT private operation in constant-time Montgomery arithmetic, RSASSA-PKCS1-v1_5, RSASSA-PSS and RSAES-OAEP.

///|
/// An RSA public key: big-endian modulus and exponent without leading zeros.
priv struct RsaPublic {
  n : Bytes
  e : Bytes
  /// Modulus length in bits.
  bits : Int32
  mont : Mont
}

///|
/// An RSA private key with its CRT parameters (big-endian, no leading zeros).
priv struct RsaPrivate {
  public : RsaPublic
  d : Bytes
  p : Bytes
  q : Bytes
  dp : Bytes
  dq : Bytes
  qinv : Bytes
  mp : Mont
  mq : Mont
  /// q^-1 mod p in the Montgomery form of p.
  qinv_m : FixedArray[UInt32]
}

///|
let rsa_min_bits : Int32 = 1024

///|
let rsa_max_bits : Int32 = 16384

///|
fn strip_zeros(b : BytesView) -> Bytes {
  let mut i = 0
  while i < b.length() - 1 && b[i] == b'\x00' {
    i += 1
  }
  b[i:].to_owned()
}

///|
fn big_of(b : BytesView) -> @bigint.BigInt {
  @bigint.BigInt::from_octets(b)
}

///|
fn big_bytes(v : @bigint.BigInt) -> Bytes {
  if v.is_zero() {
    b"\x00"
  } else {
    v.to_octets()
  }
}

///|
fn limb_count(bytes : BytesView) -> Int32 {
  (bytes.length() + 3) / 4
}

///|
/// Validate and build a public key. The modulus must be odd and between 1024 and
/// 16384 bits, and the exponent odd, at least 3 and below the modulus.
fn RsaPublic::new(n : BytesView, e : BytesView) -> Result[RsaPublic, String] {
  let n = strip_zeros(n)
  let e = strip_zeros(e)
  let nl = limbs_from_be(n, limb_count(n))
  let bits = limbs_bit_length(nl)
  if bits < rsa_min_bits || bits > rsa_max_bits {
    return Err(
      "RSA moduli must be \{rsa_min_bits} to \{rsa_max_bits} bits, not \{bits}",
    )
  }
  if (n[n.length() - 1].to_int() & 1) == 0 {
    return Err("The RSA modulus must be odd")
  }
  let el = limbs_from_be(e, nl.length())
  if e.length() > n.length() ||
    (e[e.length() - 1].to_int() & 1) == 0 ||
    limbs_bit_length(el) < 2 ||
    limbs_lt(el, nl) == 0U {
    return Err(
      "The RSA public exponent must be odd, at least 3 and below the modulus",
    )
  }
  Ok({ n, e, bits, mont: Mont::new(nl), })
}

///|
/// Modulus length in bytes.
fn RsaPublic::size(self : RsaPublic) -> Int32 {
  (self.bits + 7) / 8
}

///|
/// RSAEP / RSAVP1: `m^e mod n` for a `size`-byte representative; None when it is
/// not below n.
fn RsaPublic::apply(self : RsaPublic, m : BytesView) -> Bytes? {
  let mont = self.mont
  let ml = limbs_from_be(m, mont.k)
  if m.length() > 4 * mont.k || limbs_lt(ml, mont.n) == 0U {
    return None
  }
  let r = mont.from_mont(mont.pow_public(mont.to_mont(ml), self.e))
  Some(limbs_to_be(r, self.size()))
}

///|
/// Validate the CRT parameters of a private key: n = p q, d e = 1 mod lcm(p-1, q-1)
/// (via dp, dq), and q qinv = 1 mod p. Variable time (BigInt), on import only.
fn RsaPrivate::new(
  public : RsaPublic,
  d~ : BytesView,
  p~ : BytesView,
  q~ : BytesView,
  dp~ : BytesView,
  dq~ : BytesView,
  qinv~ : BytesView,
) -> Result[RsaPrivate, String] {
  let n = big_of(public.n)
  let e = big_of(public.e)
  let bp = big_of(p)
  let bq = big_of(q)
  let bd = big_of(d)
  let one = @bigint.BigInt::from_int(1)
  let bad = Err("The RSA private key parameters are inconsistent")
  if bp <= one || bq <= one || bp * bq != n {
    return bad
  }
  let p1 = bp - one
  let q1 = bq - one
  if bd <= one ||
    bd >= n ||
    big_of(dp) != bd % p1 ||
    big_of(dq) != bd % q1 ||
    e * big_of(dp) % p1 != one ||
    e * big_of(dq) % q1 != one ||
    bq * big_of(qinv) % bp != one ||
    big_of(qinv) >= bp {
    return bad
  }
  Ok(rsa_private_unchecked(public, d, p, q, dp, dq, qinv))
}

///|
fn rsa_private_unchecked(
  public : RsaPublic,
  d : BytesView,
  p : BytesView,
  q : BytesView,
  dp : BytesView,
  dq : BytesView,
  qinv : BytesView,
) -> RsaPrivate {
  let p = strip_zeros(p)
  let q = strip_zeros(q)
  let mp = Mont::new(limbs_from_be(p, limb_count(p)))
  let mq = Mont::new(limbs_from_be(q, limb_count(q)))
  let qinv = strip_zeros(qinv)
  let qinv_m = mp.reduce(limbs_from_be(qinv, limb_count(qinv)))
  {
    public,
    d: strip_zeros(d),
    p,
    q,
    dp: strip_zeros(dp),
    dq: strip_zeros(dq),
    qinv,
    mp,
    mq,
    qinv_m,
  }
}

///|
/// RSADP / RSASP1 with the CRT (RFC 8017 5.1.2, 2(b)) on a `k`-limb value below n,
/// without blinding. Both half exponentiations and the recombination run in
/// constant-time Montgomery arithmetic. Returns the `k`-limb result.
fn RsaPrivate::crt(
  self : RsaPrivate,
  cl : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let pub_ = self.public
  let mp = self.mp
  let mq = self.mq
  let p_len = 4 * mp.k
  let q_len = 4 * mq.k
  // m1 = c^dp mod p, m2 = c^dq mod q; exponents padded to the prime's width.
  let m1 = mp.pow(mp.reduce(cl), pad_be(self.dp, p_len))
  let m2_m = mq.pow(mq.reduce(cl), pad_be(self.dq, q_len))
  let m2 = mq.from_mont(m2_m)
  // h = qinv (m1 - m2) mod p, all in the Montgomery form of p.
  let diff = mp.sub(m1, mp.reduce(m2))
  let h = mp.from_mont(mp.mul(diff, self.qinv_m))
  // m = m2 + q h < n.
  let m = limbs_add(limbs_mul(mq.n, h), m2)
  limbs_from_be(limbs_to_be(m, pub_.size()), pub_.mont.k)
}

///|
/// A uniform value in [1, n) drawn from `drbg` by rejection sampling.
fn rsa_random_unit(pub_ : RsaPublic, drbg : ChaChaDrbg) -> FixedArray[UInt32] {
  let len = pub_.size()
  let top_mask = (0xff >> (8 * len - pub_.bits)).to_byte()
  let buf = FixedArray::make(len, b'\x00')
  for ;; {
    drbg.fill(buf)
    buf[0] = buf[0] & top_mask
    let v = limbs_from_be(fixed_to_bytes(buf), pub_.mont.k)
    if limbs_lt(v, pub_.mont.n) == 1U && limbs_is_zero(v) == 0U {
      buf.fill(b'\x00')
      return v
    }
  }
}

///|
/// A fresh blinding pair `(r^e, r^-1)` modulo n, both in Montgomery form.
///
/// `r` comes from a ChaCha20 DRBG keyed with HMAC-SHA256 under the private
/// exponent over 32 bytes of `random` and the input, so it stays secret and
/// differs per operation even when `random` is weak or deterministic. The
/// inverse is computed as BoringSSL's `bn_mod_inverse_blinded` does: draw u and s,
/// invert t = u s (uniform and independent of u, so the variable-time inversion
/// leaks nothing about u), and set r = u^-1 = s t^-1; then r^-1 = u needs no
/// inversion at all.
fn RsaPrivate::blinding(
  self : RsaPrivate,
  input : BytesView,
  random : SecureRandom,
) -> (FixedArray[UInt32], FixedArray[UInt32]) {
  let pub_ = self.public
  let mont = pub_.mont
  let seed = hmac_fixed(
    Sha256,
    self.d,
    bytes_concat([b"RSA blinding", random.next_bytes(32), input]),
  )
  let drbg = ChaChaDrbg::new(seed)
  seed.fill(b'\x00')
  let n = big_of(pub_.n)
  for ;; {
    let u_m = mont.to_mont(rsa_random_unit(pub_, drbg))
    let s_m = mont.to_mont(rsa_random_unit(pub_, drbg))
    let t = mont.from_mont(mont.mul(u_m, s_m))
    // None only when t shares a factor with n (probability ~2^-1000)
    guard big_mod_inverse(big_of(limbs_to_be(t, pub_.size())), n) is Some(t_inv) else {
      continue
    }
    let t_inv_m = mont.to_mont(
      limbs_from_be(pad_be(big_bytes(t_inv), pub_.size()), mont.k),
    )
    let r_m = mont.mul(s_m, t_inv_m)
    return (mont.pow_public(r_m, pub_.e), u_m)
  }
}

///|
/// RSADP / RSASP1 with base blinding against timing attacks: the CRT runs on
/// `c r^e` for a fresh secret `r` (see `RsaPrivate::blinding`), and the result
/// is multiplied by `r^-1`. The result is checked against the public key, so a
/// faulty computation never leaks a factor. None when `c` is not below n.
fn RsaPrivate::apply(
  self : RsaPrivate,
  c : BytesView,
  random : SecureRandom,
) -> Bytes? {
  let pub_ = self.public
  let mont = pub_.mont
  let nk = mont.k
  let cl = limbs_from_be(c, nk)
  if c.length() > 4 * nk || limbs_lt(cl, mont.n) == 0U {
    return None
  }
  let (blind_m, unblind_m) = self.blinding(c, random)
  // mul(plain, montgomery) is the plain product: c r^e mod n
  let blinded = mont.mul(cl, blind_m)
  // (c r^e)^d = m r, so multiplying by r^-1 leaves m
  let m = mont.mul(self.crt(blinded), unblind_m)
  let out = limbs_to_be(m, pub_.size())
  match pub_.apply(out) {
    Some(check) if ct_equal(check, limbs_to_be(cl, pub_.size())) => Some(out)
    _ => None
  }
}

///|
fn pad_be(b : BytesView, len : Int32) -> Bytes {
  if b.length() >= len {
    return b.to_owned()
  }
  Bytes::makei(len, i => {
    let j = i - (len - b.length())
    if j >= 0 {
      b[j]
    } else {
      b'\x00'
    }
  })
}

///|
/// Odd primes below 2^12 for trial division.
let small_primes : Ref[Array[UInt32]?] = Ref(None)

///|
fn small_prime_table() -> Array[UInt32] {
  match small_primes.val {
    Some(t) => t
    None => {
      let limit = 4096
      let sieve = FixedArray::make(limit, true)
      let out : Array[UInt32] = []
      for i in 3..<limit {
        if i % 2 == 1 && sieve[i] {
          out.push(i.reinterpret_as_uint())
          let mut j = i * i
          while j < limit {
            sieve[j] = false
            j += i
          }
        }
      }
      small_primes.val = Some(out)
      out
    }
  }
}

///|
fn limbs_mod_small(a : FixedArray[UInt32], m : UInt32) -> UInt32 {
  let mut r = 0UL
  let mm = m.to_uint64()
  let mut i = a.length() - 1
  while i >= 0 {
    r = ((r << 32) | a[i].to_uint64()) % mm
    i -= 1
  }
  r.to_uint()
}

///|
/// Miller-Rabin with `rounds` random bases.
fn miller_rabin(
  candidate : FixedArray[UInt32],
  rounds : Int32,
  random : SecureRandom,
) -> Bool {
  let k = candidate.length()
  let mont = Mont::new(candidate)
  let one = limbs_one(k)
  let n1 = limbs_sub_plain(candidate, one)
  // n - 1 = 2^s * d
  let mut s = 0
  while ((n1[s / 32] >> (s % 32)) & 1U) == 0U {
    s += 1
  }
  let d = limbs_zero(k)
  for i in 0..<k {
    let src = i + s / 32
    let lo = if src < k { n1[src] >> (s % 32) } else { 0U }
    let hi = if s % 32 != 0 && src + 1 < k {
      n1[src + 1] << (32 - s % 32)
    } else {
      0U
    }
    d[i] = lo | hi
  }
  let d_be = limbs_to_be(d, 4 * k)
  let minus_one = mont.to_mont(n1)
  let bits = limbs_bit_length(candidate)
  for _ in 0..<rounds {
    // A base in [2, n - 2]: random bits below the candidate's width.
    let mut base = limbs_zero(k)
    while true {
      base = limbs_from_be(random.next_bytes((bits + 7) / 8), k)
      if limbs_bit_length(base) >= 2 && limbs_lt(base, n1) == 1U {
        break
      }
    }
    let mut x = mont.pow_public(mont.to_mont(base), d_be)
    if limbs_eq(x, mont.one) == 1U || limbs_eq(x, minus_one) == 1U {
      continue
    }
    let mut composite = true
    for _ in 1..<s {
      x = mont.sqr(x)
      if limbs_eq(x, minus_one) == 1U {
        composite = false
        break
      }
    }
    if composite {
      return false
    }
  }
  true
}

///|
/// A random prime of exactly `bits` bits with its top two bits set and
/// p mod e != 1 (so gcd(p - 1, e) = 1 for the prime e = 65537).
fn random_prime(bits : Int32, random : SecureRandom) -> Bytes {
  let nbytes = (bits + 7) / 8
  let k = (nbytes + 3) / 4
  let primes = small_prime_table()
  let rounds = if bits >= 1024 { 5 } else { 8 }
  while true {
    let raw = random.next_fixed(nbytes)
    let excess = nbytes * 8 - bits
    raw[0] = raw[0] & (0xff >> excess).to_byte()
    // Set the top two bits so that p q has exactly 2 * bits bits.
    let top = bits - 1 - (nbytes - 1) * 8
    if top >= 1 {
      raw[0] = raw[0] | (3 << (top - 1)).to_byte()
    } else {
      raw[0] = raw[0] | b'\x01'
      raw[1] = raw[1] | b'\x80'
    }
    raw[nbytes - 1] = raw[nbytes - 1] | b'\x01'
    let base = limbs_from_be(fixed_to_bytes(raw), k)
    raw.fill(b'\x00')
    let rems = primes.map(sp => limbs_mod_small(base, sp))
    let mut delta = 0U
    while delta < 1U << 16 {
      let mut ok = true
      for i, sp in primes {
        if (rems[i] + delta) % sp == 0U {
          ok = false
          break
        }
      }
      if ok {
        let cand = limbs_add(base, small_limbs(delta, k))
        if limbs_bit_length(cand) == bits &&
          limbs_mod_small(cand, 65537U) != 1U &&
          miller_rabin(cand, rounds, random) {
          return limbs_to_be(cand, nbytes)
        }
      }
      delta += 2U
    }
  }
  b""
}

///|
/// Modular inverse with the extended Euclidean algorithm (variable time).
fn big_mod_inverse(a : @bigint.BigInt, m : @bigint.BigInt) -> @bigint.BigInt? {
  let zero = @bigint.BigInt::from_int(0)
  let mut old_r = a % m
  let mut r = m
  let mut old_s = @bigint.BigInt::from_int(1)
  let mut s = zero
  while !r.is_zero() {
    let q = old_r / r
    let nr = old_r - q * r
    old_r = r
    r = nr
    let ns = old_s - q * s
    old_s = s
    s = ns
  }
  if old_r != @bigint.BigInt::from_int(1) {
    return None
  }
  let inv = old_s % m
  Some(if inv < zero { inv + m } else { inv })
}

///|
fn big_gcd(a : @bigint.BigInt, b : @bigint.BigInt) -> @bigint.BigInt {
  let mut x = a
  let mut y = b
  while !y.is_zero() {
    let t = x % y
    x = y
    y = t
  }
  x
}

///|
/// Generate an RSA key with e = 65537 (FIPS 186-5 A.1.3 style probable primes).
fn rsa_generate(bits : Int32, random : SecureRandom) -> RsaPrivate {
  let e = b"\x01\x00\x01"
  let be = big_of(e)
  let one = @bigint.BigInt::from_int(1)
  while true {
    let p = random_prime(bits - bits / 2, random)
    let q = random_prime(bits / 2, random)
    let bp = big_of(p)
    let bq = big_of(q)
    let diff = if bp > bq { bp - bq } else { bq - bp }
    // |p - q| > 2^(bits/2 - 100) (FIPS 186-5 A.1.3).
    if diff.bit_length() <= bits / 2 - 100 {
      continue
    }
    let n = bp * bq
    if n.bit_length() != bits {
      continue
    }
    let p1 = bp - one
    let q1 = bq - one
    let lambda = p1 * q1 / big_gcd(p1, q1)
    guard big_mod_inverse(be, lambda) is Some(d) else { continue }
    if d.bit_length() <= bits / 2 {
      continue
    }
    guard big_mod_inverse(bq, bp) is Some(qinv) else { continue }
    let public = match RsaPublic::new(big_bytes(n), e) {
      Ok(k) => k
      Err(_) => continue
    }
    return rsa_private_unchecked(
      public,
      big_bytes(d),
      p,
      q,
      big_bytes(d % p1),
      big_bytes(d % q1),
      big_bytes(qinv),
    )
  }
  abort("unreachable")
}

///|
/// MGF1 (RFC 8017 B.2.1).
fn mgf1(
  hash : DigestAlgorithm,
  seed : BytesView,
  len : Int32,
) -> FixedArray[Byte] {
  let out = FixedArray::make(len, b'\x00')
  let hlen = hash.output_length()
  let mut counter = 0
  let mut off = 0
  let c = FixedArray::make(4, b'\x00')
  while off < len {
    c[0] = (counter >> 24).to_byte()
    c[1] = (counter >> 16).to_byte()
    c[2] = (counter >> 8).to_byte()
    c[3] = counter.to_byte()
    let block = digest_fixed(hash, bytes_concat([seed, fixed_to_bytes(c)]))
    let take = @cmp.minimum(hlen, len - off)
    block.blit_to(out, len=take, dst_offset=off)
    off += take
    counter += 1
  }
  out
}

///|
/// The DER DigestInfo prefix of EMSA-PKCS1-v1_5 (RFC 8017 9.2, note 1).
fn digest_info_prefix(hash : DigestAlgorithm) -> Bytes? {
  match hash {
    Sha1 =>
      Some(b"\x30\x21\x30\x09\x06\x05\x2b\x0e\x03\x02\x1a\x05\x00\x04\x14")
    Sha256 =>
      Some(
        b"\x30\x31\x30\x0d\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x01\x05\x00\x04\x20",
      )
    Sha384 =>
      Some(
        b"\x30\x41\x30\x0d\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x02\x05\x00\x04\x30",
      )
    Sha512 =>
      Some(
        b"\x30\x51\x30\x0d\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x03\x05\x00\x04\x40",
      )
    Md5 => None
  }
}

///|
/// EMSA-PKCS1-v1_5 encoding of `data` into `em_len` bytes; None when the modulus
/// is too short.
fn emsa_pkcs1_v15(
  hash : DigestAlgorithm,
  data : BytesView,
  em_len : Int32,
) -> Bytes? {
  guard digest_info_prefix(hash) is Some(prefix) else { return None }
  let h = fixed_to_bytes(digest_fixed(hash, data))
  let t_len = prefix.length() + h.length()
  if em_len < t_len + 11 {
    return None
  }
  let ps = Bytes::make(em_len - t_len - 3, b'\xff')
  Some(bytes_concat([b"\x00\x01", ps, b"\x00", prefix, h]))
}

///|
/// RSASSA-PKCS1-v1_5 signature (RFC 8017 8.2.1).
fn rsa_pkcs1_sign(
  key : RsaPrivate,
  hash : DigestAlgorithm,
  data : BytesView,
  random : SecureRandom,
) -> Bytes? {
  guard emsa_pkcs1_v15(hash, data, key.public.size()) is Some(em) else {
    return None
  }
  key.apply(em, random)
}

///|
/// RSASSA-PKCS1-v1_5 verification (RFC 8017 8.2.2): re-encode and compare.
fn rsa_pkcs1_verify(
  key : RsaPublic,
  hash : DigestAlgorithm,
  sig : BytesView,
  data : BytesView,
) -> Bool {
  let k = key.size()
  if sig.length() != k {
    return false
  }
  guard key.apply(sig) is Some(em) else { return false }
  guard emsa_pkcs1_v15(hash, data, k) is Some(expected) else { return false }
  ct_equal(em, expected)
}

///|
/// EMSA-PSS encoding (RFC 8017 9.1.1) for `em_bits` = modBits - 1.
fn emsa_pss_encode(
  hash : DigestAlgorithm,
  data : BytesView,
  salt : BytesView,
  em_bits : Int32,
) -> Bytes? {
  let hlen = hash.output_length()
  let em_len = (em_bits + 7) / 8
  if em_len < hlen + salt.length() + 2 {
    return None
  }
  let m_hash = fixed_to_bytes(digest_fixed(hash, data))
  let h = fixed_to_bytes(
    digest_fixed(hash, bytes_concat([Bytes::make(8, b'\x00'), m_hash, salt])),
  )
  let db_len = em_len - hlen - 1
  let db = FixedArray::make(db_len, b'\x00')
  db[db_len - salt.length() - 1] = b'\x01'
  db.blit_from_bytesview(db_len - salt.length(), salt)
  let mask = mgf1(hash, h, db_len)
  for i in 0..<db_len {
    db[i] = db[i] ^ mask[i]
  }
  db[0] = db[0] & (0xff >> (8 * em_len - em_bits)).to_byte()
  Some(bytes_concat([fixed_to_bytes(db), h, b"\xbc"]))
}

///|
/// EMSA-PSS verification (RFC 8017 9.1.2) with a fixed salt length.
fn emsa_pss_verify(
  hash : DigestAlgorithm,
  data : BytesView,
  em : BytesView,
  em_bits : Int32,
  salt_len : Int32,
) -> Bool {
  let hlen = hash.output_length()
  let em_len = (em_bits + 7) / 8
  if em.length() != em_len || em_len < hlen + salt_len + 2 {
    return false
  }
  if em[em_len - 1] != b'\xbc' {
    return false
  }
  let db_len = em_len - hlen - 1
  let masked = em[0:db_len]
  let h = em[db_len:db_len + hlen]
  let top_mask = (0xff >> (8 * em_len - em_bits)).to_byte()
  if (masked[0] & (top_mask ^ b'\xff')) != b'\x00' {
    return false
  }
  let mask = mgf1(hash, h, db_len)
  let db = FixedArray::make(db_len, b'\x00')
  for i in 0..<db_len {
    db[i] = masked[i] ^ mask[i]
  }
  db[0] = db[0] & top_mask
  let ps_len = db_len - salt_len - 1
  for i in 0..<ps_len {
    if db[i] != b'\x00' {
      return false
    }
  }
  if db[ps_len] != b'\x01' {
    return false
  }
  let salt = Bytes::makei(salt_len, i => db[ps_len + 1 + i])
  let m_hash = fixed_to_bytes(digest_fixed(hash, data))
  let h2 = fixed_to_bytes(
    digest_fixed(hash, bytes_concat([Bytes::make(8, b'\x00'), m_hash, salt])),
  )
  ct_equal(h, h2)
}

///|
/// RSASSA-PSS signature (RFC 8017 8.1.1).
fn rsa_pss_sign(
  key : RsaPrivate,
  hash : DigestAlgorithm,
  salt : BytesView,
  data : BytesView,
  random : SecureRandom,
) -> Bytes? {
  let em_bits = key.public.bits - 1
  guard emsa_pss_encode(hash, data, salt, em_bits) is Some(em) else {
    return None
  }
  key.apply(em, random)
}

///|
/// RSASSA-PSS verification (RFC 8017 8.1.2).
fn rsa_pss_verify(
  key : RsaPublic,
  hash : DigestAlgorithm,
  salt_len : Int32,
  sig : BytesView,
  data : BytesView,
) -> Bool {
  let k = key.size()
  if sig.length() != k {
    return false
  }
  guard key.apply(sig) is Some(m) else { return false }
  let em_bits = key.bits - 1
  let em_len = (em_bits + 7) / 8
  // I2OSP(m, emLen): when emLen < k the leading byte must be zero.
  if em_len < k && m[0] != b'\x00' {
    return false
  }
  emsa_pss_verify(hash, data, m[k - em_len:], em_bits, salt_len)
}

///|
/// The largest message RSAES-OAEP takes for this key and hash.
fn rsa_oaep_max(key : RsaPublic, hash : DigestAlgorithm) -> Int32 {
  key.size() - 2 * hash.output_length() - 2
}

///|
/// RSAES-OAEP encryption (RFC 8017 7.1.1) with an empty label; None when the
/// message is too long.
fn rsa_oaep_encrypt(
  key : RsaPublic,
  hash : DigestAlgorithm,
  msg : BytesView,
  seed : BytesView,
) -> Bytes? {
  let k = key.size()
  let hlen = hash.output_length()
  if msg.length() > rsa_oaep_max(key, hash) {
    return None
  }
  let l_hash = digest_fixed(hash, b"")
  let db_len = k - hlen - 1
  let db = FixedArray::make(db_len, b'\x00')
  l_hash.blit_to(db, len=hlen)
  db[db_len - msg.length() - 1] = b'\x01'
  db.blit_from_bytesview(db_len - msg.length(), msg)
  let db_mask = mgf1(hash, seed, db_len)
  for i in 0..<db_len {
    db[i] = db[i] ^ db_mask[i]
  }
  let masked_db = fixed_to_bytes(db)
  let seed_mask = mgf1(hash, masked_db, hlen)
  let masked_seed = Bytes::makei(hlen, i => seed[i] ^ seed_mask[i])
  key.apply(bytes_concat([b"\x00", masked_seed, masked_db]))
}

///|
/// RSAES-OAEP decryption (RFC 8017 7.1.2) with an empty label. The padding checks
/// run in constant time and every failure looks the same (None), which keeps
/// Manger's attack out of reach.
fn rsa_oaep_decrypt(
  key : RsaPrivate,
  hash : DigestAlgorithm,
  c : BytesView,
  random : SecureRandom,
) -> Bytes? {
  let k = key.public.size()
  let hlen = hash.output_length()
  if c.length() != k || k < 2 * hlen + 2 {
    return None
  }
  guard key.apply(c, random) is Some(em) else { return None }
  let masked_seed = em[1:1 + hlen]
  let masked_db = em[1 + hlen:]
  let db_len = k - hlen - 1
  let seed_mask = mgf1(hash, masked_db, hlen)
  let seed = Bytes::makei(hlen, i => masked_seed[i] ^ seed_mask[i])
  let db_mask = mgf1(hash, seed, db_len)
  let db = FixedArray::makei(db_len, i => masked_db[i] ^ db_mask[i])
  let l_hash = digest_fixed(hash, b"")
  // bad accumulates any failure; found / index locate the 0x01 separator
  // without data-dependent branches.
  let mut bad = em[0].to_int()
  for i in 0..<hlen {
    bad = bad | (db[i].to_int() ^ l_hash[i].to_int())
  }
  let mut found = 0
  let mut index = 0
  for i in hlen..<db_len {
    let b = db[i].to_int()
    let is_one = ct_byte_eq(b, 1)
    let is_zero = ct_byte_eq(b, 0)
    let first = is_one & (found ^ 1)
    index = index | (i & (0 - first))
    // Before the separator only zero bytes are allowed.
    bad = bad | ((found ^ 1) & (is_zero ^ 1) & (is_one ^ 1))
    found = found | is_one
  }
  bad = bad | (found ^ 1)
  if bad != 0 {
    return None
  }
  Some(Bytes::makei(db_len - index - 1, i => db[index + 1 + i]))
}

///|
/// 1 when bytes `a == b` (values 0..255), else 0, without branches.
fn ct_byte_eq(a : Int32, b : Int32) -> Int32 {
  let x = (a ^ b) & 0xff
  ((x - 1) >> 8) & 1
}
