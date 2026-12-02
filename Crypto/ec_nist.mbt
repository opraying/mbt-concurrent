/// - **Overlay**: builder-values — NIST P-256 / P-384 / P-521 arithmetic: complete projective formulas, constant-time scalar multiplication, ECDSA and ECDH primitives.

///|
/// A NIST prime curve y^2 = x^3 - 3x + b with its group order and generator.
priv struct NistCurve {
  /// Coordinate (and scalar) size in bytes: 32, 48 or 66.
  size : Int32
  /// Bit length of the group order.
  order_bits : Int32
  p : Mont
  n : Mont
  /// b in Montgomery form.
  b : FixedArray[UInt32]
  g : EcPoint
  hash : DigestAlgorithm
  /// `table[w][j] = j * 16^w * G`, built on first use by `mul_base`.
  mut base_table : Array[Array[EcPoint]]?
}

///|
/// A point in projective coordinates (X:Y:Z), Montgomery form; Z = 0 is infinity.
priv struct EcPoint {
  x : FixedArray[UInt32]
  y : FixedArray[UInt32]
  z : FixedArray[UInt32]
}

///|
fn hex_limbs(hex : String, k : Int32) -> FixedArray[UInt32] {
  limbs_from_be(hex_to_bytes(hex), k)
}

///|
fn hex_to_bytes(hex : String) -> Bytes {
  @hex.decode(hex) catch {
    _ => abort("invalid built-in hex constant")
  }
}

///|
fn NistCurve::new(
  size~ : Int32,
  order_bits~ : Int32,
  p~ : String,
  n~ : String,
  b~ : String,
  gx~ : String,
  gy~ : String,
  hash~ : DigestAlgorithm,
) -> NistCurve {
  let k = (size + 3) / 4
  let pm = Mont::new(hex_limbs(p, k))
  let nm = Mont::new(hex_limbs(n, k))
  let g = {
    x: pm.to_mont(hex_limbs(gx, k)),
    y: pm.to_mont(hex_limbs(gy, k)),
    z: limbs_copy(pm.one),
  }
  {
    size,
    order_bits,
    p: pm,
    n: nm,
    b: pm.to_mont(hex_limbs(b, k)),
    g,
    hash,
    base_table: None,
  }
}

///|
let p256_curve : Ref[NistCurve?] = Ref(None)

///|
let p384_curve : Ref[NistCurve?] = Ref(None)

///|
let p521_curve : Ref[NistCurve?] = Ref(None)

///|
/// The curve parameters (SEC 2 / FIPS 186-5), built on first use.
fn EcCurve::params(self : EcCurve) -> NistCurve {
  match self {
    P256 =>
      match p256_curve.val {
        Some(c) => c
        None => {
          let c = NistCurve::new(
            size=32,
            order_bits=256,
            p="ffffffff00000001000000000000000000000000ffffffffffffffffffffffff",
            n="ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551",
            b="5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b",
            gx="6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296",
            gy="4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5",
            hash=Sha256,
          )
          p256_curve.val = Some(c)
          c
        }
      }
    P384 =>
      match p384_curve.val {
        Some(c) => c
        None => {
          let c = NistCurve::new(
            size=48,
            order_bits=384,
            p="fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff",
            n="ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973",
            b="b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef",
            gx="aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7",
            gy="3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f",
            hash=Sha384,
          )
          p384_curve.val = Some(c)
          c
        }
      }
    P521 =>
      match p521_curve.val {
        Some(c) => c
        None => {
          let c = NistCurve::new(
            size=66,
            order_bits=521,
            p="01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
            n="01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409",
            b="0051953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e156193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00",
            gx="00c6858e06b70404e9cd9e3ecb662395b4429c648139053fb521f828af606b4d3dbaa14b5e77efe75928fe1dc127a2ffa8de3348b3c1856a429bf97e7e31c2e5bd66",
            gy="011839296a789a3bc0045c8a5fb42c7d1bd998f54449579b446817afbd17273e662c97ee72995ef42640c550b9013fad0761353c7086a272c24088be94769fd16650",
            hash=Sha512,
          )
          p521_curve.val = Some(c)
          c
        }
      }
  }
}

///|
fn NistCurve::infinity(self : NistCurve) -> EcPoint {
  {
    x: limbs_zero(self.p.k),
    y: limbs_copy(self.p.one),
    z: limbs_zero(self.p.k),
  }
}

///|
/// Complete addition for a = -3 (Renes, Costello, Batina 2016, algorithm 4):
/// correct for every pair of inputs, including doubling and infinity.
fn NistCurve::add(self : NistCurve, p1 : EcPoint, q : EcPoint) -> EcPoint {
  let f = self.p
  let b = self.b
  let mut t0 = f.mul(p1.x, q.x)
  let mut t1 = f.mul(p1.y, q.y)
  let mut t2 = f.mul(p1.z, q.z)
  let mut t3 = f.add(p1.x, p1.y)
  let mut t4 = f.add(q.x, q.y)
  t3 = f.mul(t3, t4)
  t4 = f.add(t0, t1)
  t3 = f.sub(t3, t4)
  t4 = f.add(p1.y, p1.z)
  let mut x3 = f.add(q.y, q.z)
  t4 = f.mul(t4, x3)
  x3 = f.add(t1, t2)
  t4 = f.sub(t4, x3)
  x3 = f.add(p1.x, p1.z)
  let mut y3 = f.add(q.x, q.z)
  x3 = f.mul(x3, y3)
  y3 = f.add(t0, t2)
  y3 = f.sub(x3, y3)
  let mut z3 = f.mul(b, t2)
  x3 = f.sub(y3, z3)
  z3 = f.add(x3, x3)
  x3 = f.add(x3, z3)
  z3 = f.sub(t1, x3)
  x3 = f.add(t1, x3)
  y3 = f.mul(b, y3)
  t1 = f.add(t2, t2)
  t2 = f.add(t1, t2)
  y3 = f.sub(y3, t2)
  y3 = f.sub(y3, t0)
  t1 = f.add(y3, y3)
  y3 = f.add(t1, y3)
  t1 = f.add(t0, t0)
  t0 = f.add(t1, t0)
  t0 = f.sub(t0, t2)
  t1 = f.mul(t4, y3)
  t2 = f.mul(t0, y3)
  y3 = f.mul(x3, z3)
  y3 = f.add(y3, t2)
  x3 = f.mul(t3, x3)
  x3 = f.sub(x3, t1)
  z3 = f.mul(t4, z3)
  t1 = f.mul(t3, t0)
  z3 = f.add(z3, t1)
  { x: x3, y: y3, z: z3, }
}

///|
/// Complete doubling for a = -3 (Renes, Costello, Batina 2016, algorithm 6).
fn NistCurve::double(self : NistCurve, p1 : EcPoint) -> EcPoint {
  let f = self.p
  let b = self.b
  let mut t0 = f.sqr(p1.x)
  let t1 = f.sqr(p1.y)
  let mut t2 = f.sqr(p1.z)
  let mut t3 = f.mul(p1.x, p1.y)
  t3 = f.add(t3, t3)
  let mut z3 = f.mul(p1.x, p1.z)
  z3 = f.add(z3, z3)
  let mut y3 = f.mul(b, t2)
  y3 = f.sub(y3, z3)
  let mut x3 = f.add(y3, y3)
  y3 = f.add(x3, y3)
  x3 = f.sub(t1, y3)
  y3 = f.add(t1, y3)
  y3 = f.mul(x3, y3)
  x3 = f.mul(x3, t3)
  t3 = f.add(t2, t2)
  t2 = f.add(t2, t3)
  z3 = f.mul(b, z3)
  z3 = f.sub(z3, t2)
  z3 = f.sub(z3, t0)
  t3 = f.add(z3, z3)
  z3 = f.add(z3, t3)
  t3 = f.add(t0, t0)
  t0 = f.add(t3, t0)
  t0 = f.sub(t0, t2)
  t0 = f.mul(t0, z3)
  y3 = f.add(y3, t0)
  t0 = f.mul(p1.y, p1.z)
  t0 = f.add(t0, t0)
  z3 = f.mul(t0, z3)
  x3 = f.sub(x3, z3)
  z3 = f.mul(t0, t1)
  z3 = f.add(z3, z3)
  z3 = f.add(z3, z3)
  { x: x3, y: y3, z: z3, }
}

///|
/// `[scalar] point` for a big-endian scalar: fixed 4-bit window, constant-time table
/// lookups and complete formulas, so the running time depends only on the
/// scalar's byte length.
fn NistCurve::mul(
  self : NistCurve,
  point : EcPoint,
  scalar : BytesView,
) -> EcPoint {
  let table : Array[EcPoint] = Array(capacity=16)
  table.push(self.infinity())
  table.push(point)
  for i in 2..<16 {
    table.push(
      if i % 2 == 0 {
        self.double(table[i / 2])
      } else {
        self.add(table[i - 1], point)
      },
    )
  }
  let k = self.p.k
  let mut acc = self.infinity()
  for i in 0..<scalar.length() {
    let byte = scalar[i].to_uint()
    for half in 0..<2 {
      let nibble = if half == 0 { byte >> 4 } else { byte & 15U }
      for _ in 0..<4 {
        acc = self.double(acc)
      }
      let sel = { x: limbs_zero(k), y: limbs_zero(k), z: limbs_zero(k), }
      for j in 0..<16 {
        let flag = ct_eq_u32(j.reinterpret_as_uint(), nibble)
        limbs_cmov(sel.x, table[j].x, flag)
        limbs_cmov(sel.y, table[j].y, flag)
        limbs_cmov(sel.z, table[j].z, flag)
      }
      acc = self.add(acc, sel)
    }
  }
  acc
}

///|
/// `[scalar] G` for a big-endian scalar of at most `size` bytes, with a fixed-base
/// comb: one complete addition per 4-bit digit and a constant-time lookup in a
/// table of `j * 16^w * G`, so it is about five times faster than `mul` and
/// still independent of the scalar's value.
fn NistCurve::mul_base(self : NistCurve, scalar : BytesView) -> EcPoint {
  let windows = 2 * self.size
  let table = match self.base_table {
    Some(t) => t
    None => {
      let t : Array[Array[EcPoint]] = Array(capacity=windows)
      let mut base = self.g
      for w in 0..<windows {
        let row : Array[EcPoint] = Array(capacity=16)
        row.push(self.infinity())
        row.push(base)
        for j in 2..<16 {
          row.push(self.add(row[j - 1], base))
        }
        t.push(row)
        base = self.double(self.double(self.double(self.double(base))))
        ignore(w)
      }
      self.base_table = Some(t)
      t
    }
  }
  let k = self.p.k
  let mut acc = self.infinity()
  let len = scalar.length()
  for w in 0..<windows {
    // Digit w counts from the least significant nibble.
    let byte_index = len - 1 - w / 2
    let nibble = if byte_index < 0 {
      0U
    } else {
      let byte = scalar[byte_index].to_uint()
      if w % 2 == 0 {
        byte & 15U
      } else {
        byte >> 4
      }
    }
    let sel = { x: limbs_zero(k), y: limbs_zero(k), z: limbs_zero(k), }
    let row = table[w]
    for j in 0..<16 {
      let flag = ct_eq_u32(j.reinterpret_as_uint(), nibble)
      limbs_cmov(sel.x, row[j].x, flag)
      limbs_cmov(sel.y, row[j].y, flag)
      limbs_cmov(sel.z, row[j].z, flag)
    }
    acc = self.add(acc, sel)
  }
  acc
}

///|
/// Affine coordinates (plain, not Montgomery form), or None for infinity.
fn NistCurve::to_affine(
  self : NistCurve,
  pt : EcPoint,
) -> (FixedArray[UInt32], FixedArray[UInt32])? {
  let f = self.p
  if limbs_is_zero(pt.z) == 1U {
    return None
  }
  let zinv = f.inv(pt.z)
  Some((f.from_mont(f.mul(pt.x, zinv)), f.from_mont(f.mul(pt.y, zinv))))
}

///|
/// Uncompressed SEC1 encoding `04 || X || Y` (None for infinity).
fn NistCurve::encode_point(self : NistCurve, pt : EcPoint) -> Bytes? {
  guard self.to_affine(pt) is Some((x, y)) else { return None }
  let size = self.size
  let out = FixedArray::make(1 + 2 * size, b'\x00')
  out[0] = b'\x04'
  out.blit_from_bytes(1, limbs_to_be(x, size), 0, size)
  out.blit_from_bytes(1 + size, limbs_to_be(y, size), 0, size)
  Some(fixed_to_bytes(out))
}

///|
/// x^3 - 3x + b (Montgomery form).
fn NistCurve::rhs(
  self : NistCurve,
  x : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let f = self.p
  let x3 = f.mul(f.sqr(x), x)
  let three_x = f.add(f.add(x, x), x)
  f.add(f.sub(x3, three_x), self.b)
}

///|
/// Decode an uncompressed (`04`) or compressed (`02` / `03`) SEC1 point, checking
/// that the coordinates are below p and the point lies on the curve. Infinity and
/// every other encoding are rejected.
fn NistCurve::decode_point(self : NistCurve, bytes : BytesView) -> EcPoint? {
  let size = self.size
  let f = self.p
  let k = f.k
  if bytes.length() == 1 + 2 * size && bytes[0] == b'\x04' {
    let x = limbs_from_be(bytes[1:1 + size], k)
    let y = limbs_from_be(bytes[1 + size:], k)
    if limbs_lt(x, f.n) == 0U || limbs_lt(y, f.n) == 0U {
      return None
    }
    let xm = f.to_mont(x)
    let ym = f.to_mont(y)
    if limbs_eq(f.sqr(ym), self.rhs(xm)) == 0U {
      return None
    }
    Some({ x: xm, y: ym, z: limbs_copy(f.one), })
  } else if bytes.length() == 1 + size &&
    (bytes[0] == b'\x02' || bytes[0] == b'\x03') {
    let x = limbs_from_be(bytes[1:], k)
    if limbs_lt(x, f.n) == 0U {
      return None
    }
    let xm = f.to_mont(x)
    let rhs = self.rhs(xm)
    // Every NIST prime is 3 mod 4, so a square root is rhs^((p + 1) / 4).
    let e = limbs_add(f.n, limbs_one(k))
    let e = limbs_shr2(e)
    let mut ym = f.pow(rhs, limbs_to_be(e, 4 * k))
    if limbs_eq(f.sqr(ym), rhs) == 0U {
      return None
    }
    let y = f.from_mont(ym)
    let want_odd = (bytes[0] == b'\x03').to_int().reinterpret_as_uint()
    if (y[0] & 1U) != want_odd {
      ym = f.neg(ym)
    }
    Some({ x: xm, y: ym, z: limbs_copy(f.one), })
  } else {
    None
  }
}

///|
/// `a >> 2` for plain limbs.
fn limbs_shr2(a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  let out = limbs_zero(a.length())
  for i in 0..<a.length() {
    let hi = if i + 1 < a.length() { a[i + 1] << 30 } else { 0U }
    out[i] = (a[i] >> 2) | hi
  }
  out
}

///|
/// A private scalar as `size` big-endian bytes, checked to be in [1, n - 1].
fn NistCurve::scalar_limbs(
  self : NistCurve,
  d : BytesView,
) -> FixedArray[UInt32]? {
  if d.length() > self.size {
    return None
  }
  let s = limbs_from_be(d, self.n.k)
  if limbs_is_zero(s) == 1U || limbs_lt(s, self.n.n) == 0U {
    return None
  }
  Some(s)
}

///|
/// The public point of a private scalar, uncompressed.
fn NistCurve::public_of(self : NistCurve, d : FixedArray[UInt32]) -> Bytes {
  self.encode_point(self.mul_base(limbs_to_be(d, self.size))).unwrap()
}

///|
/// A uniformly random private scalar in [1, n - 1] (rejection sampling).
fn NistCurve::random_scalar(
  self : NistCurve,
  random : SecureRandom,
) -> FixedArray[UInt32] {
  let top_bits = self.order_bits % 8
  while true {
    let bytes = random.next_fixed(self.size)
    if top_bits != 0 {
      bytes[0] = bytes[0] & ((1 << top_bits) - 1).to_byte()
    }
    let s = limbs_from_be(fixed_to_bytes(bytes), self.n.k)
    bytes.fill(b'\x00')
    if limbs_is_zero(s) == 0U && limbs_lt(s, self.n.n) == 1U {
      return s
    }
  }
  limbs_zero(self.n.k)
}

///|
/// ECDH (SEC1 3.3.1): the x coordinate of `[d] Q`; None when the result is
/// infinity (impossible for a valid key on these prime-order curves).
fn NistCurve::ecdh(
  self : NistCurve,
  d : FixedArray[UInt32],
  peer : EcPoint,
) -> Bytes? {
  let shared = self.mul(peer, limbs_to_be(d, self.size))
  guard self.to_affine(shared) is Some((x, _)) else { return None }
  Some(limbs_to_be(x, self.size))
}

///|
/// `bits2int` (RFC 6979 2.3.2): the leftmost `order_bits` bits of `h` as limbs.
fn NistCurve::bits2int(self : NistCurve, h : BytesView) -> FixedArray[UInt32] {
  let k = self.n.k
  let hbits = h.length() * 8
  if hbits <= self.order_bits {
    return limbs_from_be(h, k)
  }
  // Keep the leftmost order_bits bits: take enough bytes, then shift right.
  let nbytes = (self.order_bits + 7) / 8
  let v = limbs_from_be(h[0:nbytes], k + 1)
  let shift = nbytes * 8 - self.order_bits
  let out = limbs_zero(k)
  for i in 0..<k {
    let lo = v[i] >> shift
    let hi = if shift == 0 { 0U } else { v[i + 1] << (32 - shift) }
    out[i] = lo | hi
  }
  out
}

///|
/// RFC 6979 3.2 nonce generation with HMAC-DRBG over the curve's hash; `extra`
/// is the optional additional input k' of section 3.6 (empty for the
/// deterministic variant). Calls `accept` on each candidate in [1, n - 1] until it
/// returns a signature.
fn NistCurve::rfc6979(
  self : NistCurve,
  d : FixedArray[UInt32],
  h : BytesView,
  extra : BytesView,
  accept : (FixedArray[UInt32]) -> Bytes?,
) -> Bytes {
  let hash = self.hash
  let hlen = hash.output_length()
  let rlen = (self.order_bits + 7) / 8
  let x = limbs_to_be(d, rlen)
  // bits2octets(h) = int2octets(bits2int(h) mod n); bits2int(h) < 2n.
  let z = self.bits2int(h)
  let zr = limbs_sub_plain(z, self.n.n)
  limbs_cmov(zr, z, limbs_lt(z, self.n.n))
  let h1 = limbs_to_be(zr, rlen)
  let mut v = Bytes::make(hlen, b'\x01')
  let mut key = Bytes::make(hlen, b'\x00')
  key = fixed_to_bytes(
    hmac_fixed(hash, key, bytes_concat([v, b"\x00", x, h1, extra])),
  )
  v = fixed_to_bytes(hmac_fixed(hash, key, v))
  key = fixed_to_bytes(
    hmac_fixed(hash, key, bytes_concat([v, b"\x01", x, h1, extra])),
  )
  v = fixed_to_bytes(hmac_fixed(hash, key, v))
  while true {
    let mut tbytes : Array[Bytes] = []
    let mut tlen = 0
    while tlen < rlen {
      v = fixed_to_bytes(hmac_fixed(hash, key, v))
      tbytes.push(v)
      tlen += hlen
    }
    let tv = bytes_concat(tbytes.map(b => b[:]))
    tbytes = []
    let kk = self.bits2int(tv)
    if limbs_is_zero(kk) == 0U && limbs_lt(kk, self.n.n) == 1U {
      match accept(kk) {
        Some(sig) => return sig
        None => ()
      }
    }
    key = fixed_to_bytes(hmac_fixed(hash, key, bytes_concat([v, b"\x00"])))
    v = fixed_to_bytes(hmac_fixed(hash, key, v))
  }
  b""
}

///|
/// ECDSA signature `r || s` (FIPS 186-5 6.4.1) of `data` hashed with the curve's
/// hash. The nonce comes from RFC 6979; `extra` (random bytes, or empty for the
/// deterministic variant) is mixed in as RFC 6979 3.6 additional input.
fn NistCurve::ecdsa_sign(
  self : NistCurve,
  d : FixedArray[UInt32],
  data : BytesView,
  extra : BytesView,
) -> Bytes {
  let n = self.n
  let size = self.size
  let h = digest_fixed(self.hash, data)
  let hb = fixed_to_bytes(h)
  let z_m = n.to_mont(self.bits2int(hb))
  let d_m = n.to_mont(d)
  self.rfc6979(d, hb, extra, kk => {
    let point = self.mul_base(limbs_to_be(kk, size))
    guard self.to_affine(point) is Some((x, _)) else { return None }
    // r = x mod n; x < p < 2n for these curves, and Mont reduces any x < R.
    let r_m = n.to_mont(x)
    let r = n.from_mont(r_m)
    if limbs_is_zero(r) == 1U {
      return None
    }
    let k_inv = n.inv(n.to_mont(kk))
    let s = n.from_mont(n.mul(k_inv, n.add(z_m, n.mul(r_m, d_m))))
    if limbs_is_zero(s) == 1U {
      return None
    }
    Some(bytes_concat([limbs_to_be(r, size), limbs_to_be(s, size)]))
  })
}

///|
/// ECDSA verification (FIPS 186-5 6.4.2) of a raw `r || s` signature. Any malformed
/// signature is simply invalid.
fn NistCurve::ecdsa_verify(
  self : NistCurve,
  q : EcPoint,
  signature : BytesView,
  data : BytesView,
) -> Bool {
  let size = self.size
  if signature.length() != 2 * size {
    return false
  }
  let n = self.n
  let k = n.k
  let r = limbs_from_be(signature[0:size], k)
  let s = limbs_from_be(signature[size:], k)
  if limbs_is_zero(r) == 1U ||
    limbs_lt(r, n.n) == 0U ||
    limbs_is_zero(s) == 1U ||
    limbs_lt(s, n.n) == 0U {
    return false
  }
  let h = fixed_to_bytes(digest_fixed(self.hash, data))
  let z_m = n.to_mont(self.bits2int(h))
  let w = n.inv(n.to_mont(s))
  let u1 = n.from_mont(n.mul(z_m, w))
  let u2 = n.from_mont(n.mul(n.to_mont(r), w))
  let point = self.add(
    self.mul_base(limbs_to_be(u1, size)),
    self.mul(q, limbs_to_be(u2, size)),
  )
  guard self.to_affine(point) is Some((x, _)) else { return false }
  let v = n.from_mont(n.to_mont(x))
  limbs_eq(v, r) == 1U
}
