/// - **Overlay**: builder-values — Curve25519 arithmetic: constant-time X25519 (RFC 7748) and Ed25519 (RFC 8032) over GF(2^255 - 19) and the group order L.

///|
priv struct Ed25519Ctx {
  /// GF(2^255 - 19).
  f : Mont
  /// The group order L = 2^252 + 27742317777372353535851937790883648493.
  l : Mont
  /// 2d and d (Montgomery form).
  d2 : FixedArray[UInt32]
  d : FixedArray[UInt32]
  /// sqrt(-1) (Montgomery form).
  sqrt_m1 : FixedArray[UInt32]
  /// The base point B.
  base : EdPoint
  /// a24 = 121665 (Montgomery form) for the X25519 ladder.
  a24 : FixedArray[UInt32]
  /// `table[w][j] = j * 16^w * B`, built on first use by `mul_base`.
  mut base_table : Array[Array[EdPoint]]?
}

///|
/// Extended twisted Edwards coordinates (X:Y:Z:T), x = X/Z, y = Y/Z, xy = T/Z.
priv struct EdPoint {
  x : FixedArray[UInt32]
  y : FixedArray[UInt32]
  z : FixedArray[UInt32]
  t : FixedArray[UInt32]
}

///|
let ed25519_ctx_cell : Ref[Ed25519Ctx?] = Ref(None)

///|
fn small_limbs(v : UInt32, k : Int32) -> FixedArray[UInt32] {
  let x = limbs_zero(k)
  x[0] = v
  x
}

///|
fn ed25519_ctx() -> Ed25519Ctx {
  match ed25519_ctx_cell.val {
    Some(c) => c
    None => {
      let f = Mont::new(
        hex_limbs(
          "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffed", 8,
        ),
      )
      let l = Mont::new(
        hex_limbs(
          "1000000000000000000000000000000014def9dea2f79cd65812631a5cf5d3ed", 8,
        ),
      )
      // d = -121665 / 121666.
      let d = f.neg(
        f.mul(
          f.to_mont(small_limbs(121665U, 8)),
          f.inv(f.to_mont(small_limbs(121666U, 8))),
        ),
      )
      // sqrt(-1) = 2^((p - 1) / 4).
      let e = limbs_shr2(limbs_sub_plain(f.n, small_limbs(1U, 8)))
      let sqrt_m1 = f.pow(f.to_mont(small_limbs(2U, 8)), limbs_to_be(e, 32))
      let partial = {
        f,
        l,
        d2: f.add(d, d),
        d,
        sqrt_m1,
        base: { x: f.one, y: f.one, z: f.one, t: f.one, },
        a24: f.to_mont(small_limbs(121665U, 8)),
        base_table: None,
      }
      // B is the point with y = 4/5 and positive x.
      let base_bytes = Bytes::makei(32, i => {
        if i == 0 {
          b'\x58'
        } else {
          b'\x66'
        }
      })
      let base = partial.decode(base_bytes).unwrap()
      let ctx = { ..partial, base, }
      ed25519_ctx_cell.val = Some(ctx)
      ctx
    }
  }
}

///|
fn Ed25519Ctx::identity(self : Ed25519Ctx) -> EdPoint {
  let k = self.f.k
  {
    x: limbs_zero(k),
    y: limbs_copy(self.f.one),
    z: limbs_copy(self.f.one),
    t: limbs_zero(k),
  }
}

///|
/// Unified addition for a = -1 (RFC 8032 5.1.4, "add-2008-hwcd-3"); complete on
/// edwards25519.
fn Ed25519Ctx::add(self : Ed25519Ctx, p : EdPoint, q : EdPoint) -> EdPoint {
  let f = self.f
  let a = f.mul(f.sub(p.y, p.x), f.sub(q.y, q.x))
  let b = f.mul(f.add(p.y, p.x), f.add(q.y, q.x))
  let c = f.mul(f.mul(p.t, self.d2), q.t)
  let zz = f.mul(p.z, q.z)
  let d = f.add(zz, zz)
  let e = f.sub(b, a)
  let ff = f.sub(d, c)
  let g = f.add(d, c)
  let h = f.add(b, a)
  { x: f.mul(e, ff), y: f.mul(g, h), t: f.mul(e, h), z: f.mul(ff, g), }
}

///|
/// Doubling (RFC 8032 5.1.4, "dbl-2008-hwcd").
fn Ed25519Ctx::double(self : Ed25519Ctx, p : EdPoint) -> EdPoint {
  let f = self.f
  let a = f.sqr(p.x)
  let b = f.sqr(p.y)
  let zz = f.sqr(p.z)
  let c = f.add(zz, zz)
  let h = f.add(a, b)
  let e = f.sub(h, f.sqr(f.add(p.x, p.y)))
  let g = f.sub(a, b)
  let ff = f.add(c, g)
  { x: f.mul(e, ff), y: f.mul(g, h), t: f.mul(e, h), z: f.mul(ff, g), }
}

///|
fn Ed25519Ctx::negate(self : Ed25519Ctx, p : EdPoint) -> EdPoint {
  { x: self.f.neg(p.x), y: p.y, z: p.z, t: self.f.neg(p.t), }
}

///|
/// `[scalar] p` for a 32-byte little-endian scalar: fixed 4-bit window with
/// constant-time table lookups.
fn Ed25519Ctx::mul(
  self : Ed25519Ctx,
  p : EdPoint,
  scalar : BytesView,
) -> EdPoint {
  let k = self.f.k
  let table : Array[EdPoint] = Array(capacity=16)
  table.push(self.identity())
  table.push(p)
  for i in 2..<16 {
    table.push(
      if i % 2 == 0 {
        self.double(table[i / 2])
      } else {
        self.add(table[i - 1], p)
      },
    )
  }
  let mut acc = self.identity()
  let mut i = scalar.length() - 1
  while i >= 0 {
    let byte = scalar[i].to_uint()
    for half in 0..<2 {
      let nibble = if half == 0 { byte >> 4 } else { byte & 15U }
      for _ in 0..<4 {
        acc = self.double(acc)
      }
      let sel = {
        x: limbs_zero(k),
        y: limbs_zero(k),
        z: limbs_zero(k),
        t: limbs_zero(k),
      }
      for j in 0..<16 {
        let flag = ct_eq_u32(j.reinterpret_as_uint(), nibble)
        limbs_cmov(sel.x, table[j].x, flag)
        limbs_cmov(sel.y, table[j].y, flag)
        limbs_cmov(sel.z, table[j].z, flag)
        limbs_cmov(sel.t, table[j].t, flag)
      }
      acc = self.add(acc, sel)
    }
    i -= 1
  }
  acc
}

///|
/// `[scalar] B` for a 32-byte little-endian scalar with a fixed-base comb (one
/// addition and one constant-time table lookup per 4-bit digit).
fn Ed25519Ctx::mul_base(self : Ed25519Ctx, scalar : BytesView) -> EdPoint {
  let table = match self.base_table {
    Some(t) => t
    None => {
      let t : Array[Array[EdPoint]] = Array(capacity=64)
      let mut base = self.base
      for _ in 0..<64 {
        let row : Array[EdPoint] = Array(capacity=16)
        row.push(self.identity())
        row.push(base)
        for j in 2..<16 {
          row.push(self.add(row[j - 1], base))
        }
        t.push(row)
        base = self.double(self.double(self.double(self.double(base))))
      }
      self.base_table = Some(t)
      t
    }
  }
  let k = self.f.k
  let mut acc = self.identity()
  for w in 0..<64 {
    let byte = scalar[w / 2].to_uint()
    let nibble = if w % 2 == 0 { byte & 15U } else { byte >> 4 }
    let sel = {
      x: limbs_zero(k),
      y: limbs_zero(k),
      z: limbs_zero(k),
      t: limbs_zero(k),
    }
    let row = table[w]
    for j in 0..<16 {
      let flag = ct_eq_u32(j.reinterpret_as_uint(), nibble)
      limbs_cmov(sel.x, row[j].x, flag)
      limbs_cmov(sel.y, row[j].y, flag)
      limbs_cmov(sel.z, row[j].z, flag)
      limbs_cmov(sel.t, row[j].t, flag)
    }
    acc = self.add(acc, sel)
  }
  acc
}

///|
/// RFC 8032 5.1.2 encoding: y little-endian with the sign of x in the top bit.
fn Ed25519Ctx::encode(self : Ed25519Ctx, p : EdPoint) -> Bytes {
  let f = self.f
  let zinv = f.inv(p.z)
  let x = f.from_mont(f.mul(p.x, zinv))
  let y = f.from_mont(f.mul(p.y, zinv))
  let out = limbs_to_le(y, 32)
  let top = out[31] | ((x[0] & 1U) << 7).to_byte()
  Bytes::makei(32, i => if i == 31 { top } else { out[i] })
}

///|
/// RFC 8032 5.1.3 decoding. Rejects y >= p, x = 0 with the sign bit set, and
/// points whose x has no square root.
fn Ed25519Ctx::decode(self : Ed25519Ctx, bytes : BytesView) -> EdPoint? {
  if bytes.length() != 32 {
    return None
  }
  let f = self.f
  let x_sign = (bytes[31].to_uint() >> 7) & 1U
  let y = limbs_from_le(bytes, 8)
  y[7] = y[7] & 0x7fffffffU
  if limbs_lt(y, f.n) == 0U {
    return None
  }
  let ym = f.to_mont(y)
  let yy = f.sqr(ym)
  let u = f.sub(yy, f.one)
  let v = f.add(f.mul(self.d, yy), f.one)
  // x = u v^3 (u v^7)^((p - 5) / 8)
  let v3 = f.mul(f.sqr(v), v)
  let v7 = f.mul(f.sqr(v3), v)
  let e = limbs_shr3(limbs_sub_plain(f.n, small_limbs(5U, 8)))
  let mut x = f.mul(f.mul(u, v3), f.pow(f.mul(u, v7), limbs_to_be(e, 32)))
  let vxx = f.mul(v, f.sqr(x))
  if limbs_eq(vxx, u) == 1U {
    ()
  } else if limbs_eq(vxx, f.neg(u)) == 1U {
    x = f.mul(x, self.sqrt_m1)
  } else {
    return None
  }
  let xp = f.from_mont(x)
  if limbs_is_zero(xp) == 1U && x_sign == 1U {
    return None
  }
  if (xp[0] & 1U) != x_sign {
    x = f.neg(x)
  }
  Some({ x, y: ym, z: limbs_copy(f.one), t: f.mul(x, ym), })
}

///|
/// `a >> 3` for plain limbs.
fn limbs_shr3(a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  let out = limbs_zero(a.length())
  for i in 0..<a.length() {
    let hi = if i + 1 < a.length() { a[i + 1] << 29 } else { 0U }
    out[i] = (a[i] >> 3) | hi
  }
  out
}

///|
/// A 64-byte little-endian value (a SHA-512 output) reduced modulo L, in the
/// Montgomery form of the order field.
fn Ed25519Ctx::reduce64(self : Ed25519Ctx, h : BytesView) -> FixedArray[UInt32] {
  let l = self.l
  let lo = limbs_from_le(h[0:32], 8)
  let hi = limbs_from_le(h[32:64], 8)
  // lo + hi * 2^256 = lo + hi * R; in Montgomery form lo * R + hi * R^2.
  l.add(l.mul(lo, l.r2), l.mul(hi, l.r3))
}

///|
/// SHA-512 of the seed, split into the clamped scalar and the nonce prefix.
fn ed25519_expand(seed : BytesView) -> (Bytes, Bytes) {
  let h = @crypto.sha512(seed)
  let s = Bytes::makei(32, i => {
    let b = h[i]
    if i == 0 {
      b & b'\xf8'
    } else if i == 31 {
      (b & b'\x7f') | b'\x40'
    } else {
      b
    }
  })
  let prefix = Bytes::makei(32, i => h[32 + i])
  h.fill(b'\x00')
  (s, prefix)
}

///|
/// The Ed25519 public key of a 32-byte seed.
fn ed25519_public(seed : BytesView) -> Bytes {
  let ctx = ed25519_ctx()
  let (s, _) = ed25519_expand(seed)
  ctx.encode(ctx.mul_base(s))
}

///|
/// Ed25519 signature (RFC 8032 5.1.6) of `msg`.
fn ed25519_sign(seed : BytesView, public : BytesView, msg : BytesView) -> Bytes {
  let ctx = ed25519_ctx()
  let l = ctx.l
  let (s, prefix) = ed25519_expand(seed)
  let r_m = ctx.reduce64(
    @crypto.sha512(bytes_concat([prefix, msg])).unsafe_reinterpret_as_bytes(),
  )
  let r = limbs_to_le(l.from_mont(r_m), 32)
  let big_r = ctx.encode(ctx.mul_base(r))
  let k_m = ctx.reduce64(
    @crypto.sha512(bytes_concat([big_r, public, msg])).unsafe_reinterpret_as_bytes(),
  )
  let s_m = l.to_mont(limbs_from_le(s, 8))
  let big_s = l.from_mont(l.add(r_m, l.mul(k_m, s_m)))
  bytes_concat([big_r, limbs_to_le(big_s, 32)])
}

///|
/// Ed25519 verification (RFC 8032 5.1.7, cofactorless): rejects non-canonical S,
/// undecodable A or R, and any signature that is not exactly 64 bytes.
fn ed25519_verify(public : BytesView, msg : BytesView, sig : BytesView) -> Bool {
  if sig.length() != 64 || public.length() != 32 {
    return false
  }
  let ctx = ed25519_ctx()
  let l = ctx.l
  let s = limbs_from_le(sig[32:64], 8)
  if limbs_lt(s, l.n) == 0U {
    return false
  }
  guard ctx.decode(public) is Some(a) else { return false }
  guard ctx.decode(sig[0:32]) is Some(_) else { return false }
  let k_m = ctx.reduce64(
    @crypto.sha512(bytes_concat([sig[0:32], public, msg])).unsafe_reinterpret_as_bytes(),
  )
  let k = limbs_to_le(l.from_mont(k_m), 32)
  let check = ctx.add(ctx.mul_base(sig[32:64]), ctx.negate(ctx.mul(a, k)))
  ct_equal(ctx.encode(check), sig[0:32])
}

///|
/// X25519 (RFC 7748 5): the Montgomery ladder with constant-time swaps.
fn x25519(scalar : BytesView, u : BytesView) -> Bytes {
  let ctx = ed25519_ctx()
  let f = ctx.f
  let k = Bytes::makei(32, i => {
    let b = scalar[i]
    if i == 0 {
      b & b'\xf8'
    } else if i == 31 {
      (b & b'\x7f') | b'\x40'
    } else {
      b
    }
  })
  let uu = limbs_from_le(u, 8)
  uu[7] = uu[7] & 0x7fffffffU
  // Montgomery multiplication reduces any u < 2^256, so non-canonical u is fine.
  let x1 = f.to_mont(uu)
  let mut x2 = limbs_copy(f.one)
  let mut z2 = limbs_zero(8)
  let mut x3 = limbs_copy(x1)
  let mut z3 = limbs_copy(f.one)
  let mut swap = 0U
  let mut t = 254
  while t >= 0 {
    let kt = (k[t / 8].to_uint() >> (t % 8)) & 1U
    swap = swap ^ kt
    limbs_cswap(x2, x3, swap)
    limbs_cswap(z2, z3, swap)
    swap = kt
    let a = f.add(x2, z2)
    let aa = f.sqr(a)
    let b = f.sub(x2, z2)
    let bb = f.sqr(b)
    let e = f.sub(aa, bb)
    let c = f.add(x3, z3)
    let d = f.sub(x3, z3)
    let da = f.mul(d, a)
    let cb = f.mul(c, b)
    x3 = f.sqr(f.add(da, cb))
    z3 = f.mul(x1, f.sqr(f.sub(da, cb)))
    x2 = f.mul(aa, bb)
    z2 = f.mul(e, f.add(aa, f.mul(ctx.a24, e)))
    t -= 1
  }
  limbs_cswap(x2, x3, swap)
  limbs_cswap(z2, z3, swap)
  limbs_to_le(f.from_mont(f.mul(x2, f.inv(z2))), 32)
}

///|
/// The X25519 public key of a 32-byte private key (`X25519(k, 9)`).
fn x25519_public(scalar : BytesView) -> Bytes {
  x25519(scalar, Bytes::makei(32, i => if i == 0 { b'\x09' } else { b'\x00' }))
}
