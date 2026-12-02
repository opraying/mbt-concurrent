/// - **Overlay**: builder-values — constant-time multi-precision Montgomery arithmetic (32-bit limbs) shared by the elliptic-curve and RSA modules.

///|
/// Arithmetic modulo an odd modulus `n` in Montgomery form (R = 2^(32k)).
///
/// Every operation runs in time that depends only on the limb count `k`, never on
/// the values: loops have fixed bounds and the final conditional subtractions use
/// masks instead of branches. Inputs and outputs are `k`-limb arrays holding values
/// below `n` (Montgomery form unless stated otherwise); outputs are fresh arrays.
priv struct Mont {
  n : FixedArray[UInt32]
  k : Int32
  n0inv : UInt32
  r2 : FixedArray[UInt32]
  r3 : FixedArray[UInt32]
  one : FixedArray[UInt32]
  t : FixedArray[UInt32]
  u : FixedArray[UInt32]
  /// The modulus in 16-bit limbs and -n^-1 mod 2^16, for targets whose 64-bit
  /// arithmetic is emulated (js).
  n16 : FixedArray[UInt32]
  n0inv16 : UInt32
  a16 : FixedArray[UInt32]
  b16 : FixedArray[UInt32]
  t16 : FixedArray[UInt32]
}

///|
fn limbs_zero(k : Int32) -> FixedArray[UInt32] {
  FixedArray::make(k, 0U)
}

///|
fn limbs_copy(a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  let out = FixedArray::make(a.length(), 0U)
  a.blit_to(out, len=a.length())
  out
}

///|
/// Big-endian bytes into `k` limbs. Bytes beyond `4k` must be zero (callers check
/// lengths first); they are ignored.
fn limbs_from_be(bytes : BytesView, k : Int32) -> FixedArray[UInt32] {
  let out = limbs_zero(k)
  let len = bytes.length()
  for i in 0..<len {
    let limb = i / 4
    if limb < k {
      out[limb] = out[limb] | (bytes[len - 1 - i].to_uint() << (8 * (i % 4)))
    }
  }
  out
}

///|
/// Little-endian bytes into `k` limbs (extra bytes ignored).
fn limbs_from_le(bytes : BytesView, k : Int32) -> FixedArray[UInt32] {
  let out = limbs_zero(k)
  for i in 0..<bytes.length() {
    let limb = i / 4
    if limb < k {
      out[limb] = out[limb] | (bytes[i].to_uint() << (8 * (i % 4)))
    }
  }
  out
}

///|
/// The low `len` bytes of `a`, big-endian.
fn limbs_to_be(a : FixedArray[UInt32], len : Int32) -> Bytes {
  Bytes::makei(len, i => {
    let pos = len - 1 - i
    let limb = pos / 4
    if limb < a.length() {
      ((a[limb] >> (8 * (pos % 4))) & 0xffU).to_byte()
    } else {
      b'\x00'
    }
  })
}

///|
/// The low `len` bytes of `a`, little-endian.
fn limbs_to_le(a : FixedArray[UInt32], len : Int32) -> Bytes {
  Bytes::makei(len, i => {
    let limb = i / 4
    if limb < a.length() {
      ((a[limb] >> (8 * (i % 4))) & 0xffU).to_byte()
    } else {
      b'\x00'
    }
  })
}

///|
/// 1 when `a < b` (same length), else 0; constant time.
fn limbs_lt(a : FixedArray[UInt32], b : FixedArray[UInt32]) -> UInt32 {
  let mut borrow = 0U
  for i in 0..<a.length() {
    let d = a[i] - b[i] - borrow
    borrow = sub_borrow(a[i], b[i], d)
  }
  borrow
}

///|
/// Carry out of `s = a + b + carry_in` (the majority of the top bits); 32-bit
/// arithmetic only, so it is cheap on every target and branch-free.
fn add_carry(a : UInt32, b : UInt32, s : UInt32) -> UInt32 {
  ((a & b) | ((a | b) & (s ^ 0xffffffffU))) >> 31
}

///|
/// Borrow out of `d = a - b - borrow_in`.
fn sub_borrow(a : UInt32, b : UInt32, d : UInt32) -> UInt32 {
  let na = a ^ 0xffffffffU
  ((na & b) | ((na | b) & d)) >> 31
}

///|
/// 1 when every limb is zero, else 0; constant time.
fn limbs_is_zero(a : FixedArray[UInt32]) -> UInt32 {
  let mut acc = 0U
  for i in 0..<a.length() {
    acc = acc | a[i]
  }
  // (acc | -acc) has its top bit set unless acc == 0.
  1U ^ ((acc | (0U - acc)) >> 31)
}

///|
/// 1 when `a == b` (same length), else 0; constant time.
fn limbs_eq(a : FixedArray[UInt32], b : FixedArray[UInt32]) -> UInt32 {
  let mut acc = 0U
  for i in 0..<a.length() {
    acc = acc | (a[i] ^ b[i])
  }
  1U ^ ((acc | (0U - acc)) >> 31)
}

///|
/// `dst = flag ? src : dst` for `flag` in {0, 1}; constant time.
fn limbs_cmov(
  dst : FixedArray[UInt32],
  src : FixedArray[UInt32],
  flag : UInt32,
) -> Unit {
  let mask = 0U - flag
  for i in 0..<dst.length() {
    dst[i] = dst[i] ^ ((dst[i] ^ src[i]) & mask)
  }
}

///|
/// Swap `a` and `b` when `flag` is 1; constant time.
fn limbs_cswap(
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
  flag : UInt32,
) -> Unit {
  let mask = 0U - flag
  for i in 0..<a.length() {
    let x = (a[i] ^ b[i]) & mask
    a[i] = a[i] ^ x
    b[i] = b[i] ^ x
  }
}

///|
/// Number of significant bits of `a` (variable time; public values only).
fn limbs_bit_length(a : FixedArray[UInt32]) -> Int32 {
  let mut i = a.length() - 1
  while i >= 0 {
    if a[i] != 0U {
      return i * 32 + 32 - a[i].clz()
    }
    i -= 1
  }
  0
}

///|
/// Plain product of two limb arrays (schoolbook, constant time).
fn limbs_mul(
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let out = limbs_zero(a.length() + b.length())
  for i in 0..<b.length() {
    let bi = b[i].to_uint64()
    let mut c = 0UL
    for j in 0..<a.length() {
      let s = out[i + j].to_uint64() + a[j].to_uint64() * bi + c
      out[i + j] = s.to_uint()
      c = s >> 32
    }
    out[i + a.length()] = c.to_uint()
  }
  out
}

///|
/// `a + b` into a fresh array of `a.length()` limbs (`b` may be shorter; the final
/// carry is dropped, so callers size `a` to hold the sum).
fn limbs_add(
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let out = limbs_zero(a.length())
  let mut c = 0U
  for i in 0..<a.length() {
    let bi = if i < b.length() { b[i] } else { 0U }
    let s = a[i] + bi + c
    c = add_carry(a[i], bi, s)
    out[i] = s
  }
  out
}

///|
/// Build the Montgomery context of an odd modulus `n` (`k` limbs, top limb non-zero).
fn Mont::new(n : FixedArray[UInt32]) -> Mont {
  let k = n.length()
  // Newton iteration for n0^-1 mod 2^32 (each step doubles the correct bits).
  let n0 = n[0]
  let mut inv = n0
  for _ in 0..<5 {
    inv = inv * (2U - n0 * inv)
  }
  let m : Mont = {
    n: limbs_copy(n),
    k,
    n0inv: 0U - inv,
    r2: limbs_zero(k),
    r3: limbs_zero(k),
    one: limbs_zero(k),
    t: limbs_zero(k + 2),
    u: limbs_zero(k + 2),
    n16: FixedArray::makei(2 * k, i => (n[i / 2] >> (16 * (i % 2))) & 0xffffU),
    n0inv16: (0U - inv) & 0xffffU,
    a16: limbs_zero(2 * k),
    b16: limbs_zero(2 * k),
    t16: limbs_zero(2 * k + 2),
  }
  // R^2 mod n by 64k modular doublings of 1 (constant time in n's value).
  let x = limbs_zero(k)
  x[0] = 1U
  for _ in 0..<(64 * k) {
    m.add_into(x, x, x)
  }
  x.blit_to(m.r2, len=k)
  let one = m.mul(m.r2, limbs_one(k))
  one.blit_to(m.one, len=k)
  let r3 = m.mul(m.r2, m.r2)
  r3.blit_to(m.r3, len=k)
  m
}

///|
fn limbs_one(k : Int32) -> FixedArray[UInt32] {
  let x = limbs_zero(k)
  x[0] = 1U
  x
}

///|
/// `out = a + b mod n` (`out` may alias the inputs).
fn Mont::add_into(
  self : Mont,
  out : FixedArray[UInt32],
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> Unit {
  let k = self.k
  let t = self.t
  let u = self.u
  let mut c = 0U
  for i in 0..<k {
    let s = a[i] + b[i] + c
    c = add_carry(a[i], b[i], s)
    t[i] = s
  }
  let mut borrow = 0U
  for i in 0..<k {
    let d = t[i] - self.n[i] - borrow
    borrow = sub_borrow(t[i], self.n[i], d)
    u[i] = d
  }
  // Keep t - n when the sum overflowed or t >= n.
  let mask = 0U - (c | (1U ^ borrow))
  for i in 0..<k {
    out[i] = t[i] ^ ((t[i] ^ u[i]) & mask)
  }
}

///|
/// `a + b mod n`.
fn Mont::add(
  self : Mont,
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let out = limbs_zero(self.k)
  self.add_into(out, a, b)
  out
}

///|
/// `a - b mod n`.
fn Mont::sub(
  self : Mont,
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let k = self.k
  let out = limbs_zero(k)
  let mut borrow = 0U
  for i in 0..<k {
    let d = a[i] - b[i] - borrow
    borrow = sub_borrow(a[i], b[i], d)
    out[i] = d
  }
  let mask = 0U - borrow
  let mut c = 0U
  for i in 0..<k {
    let addend = self.n[i] & mask
    let s = out[i] + addend + c
    c = add_carry(out[i], addend, s)
    out[i] = s
  }
  out
}

///|
/// `-a mod n`.
fn Mont::neg(self : Mont, a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  self.sub(limbs_zero(self.k), a)
}

///|
fn Mont::sqr(self : Mont, a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  self.mul(a, a)
}

///|
/// Plain `a` (any value below R) into Montgomery form `a * R mod n`.
fn Mont::to_mont(self : Mont, a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  self.mul(a, self.r2)
}

///|
/// Montgomery form back to the plain value below `n`.
fn Mont::from_mont(self : Mont, a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  self.mul(a, limbs_one(self.k))
}

///|
/// Montgomery form of a plain value of any length (little-endian limbs), reduced
/// modulo `n` with Horner's rule over `k`-limb chunks; constant time in the value.
fn Mont::reduce(self : Mont, value : FixedArray[UInt32]) -> FixedArray[UInt32] {
  let k = self.k
  let chunks = (value.length() + k - 1) / k
  let mut acc = limbs_zero(k)
  let mut c = chunks - 1
  while c >= 0 {
    let chunk = limbs_zero(k)
    for i in 0..<k {
      let idx = c * k + i
      if idx < value.length() {
        chunk[i] = value[idx]
      }
    }
    // acc * R (shift by one chunk) plus the chunk, both in Montgomery form.
    acc = self.add(self.mul(acc, self.r2), self.mul(chunk, self.r2))
    c -= 1
  }
  acc
}

///|
/// `base^exp` in Montgomery form, `exp` given big-endian. A fixed 4-bit window
/// with constant-time table lookups: the running time depends only on the
/// exponent's byte length, never on its bits or on the base.
fn Mont::pow(
  self : Mont,
  base : FixedArray[UInt32],
  exp : BytesView,
) -> FixedArray[UInt32] {
  let k = self.k
  let table : Array[FixedArray[UInt32]] = Array(capacity=16)
  table.push(limbs_copy(self.one))
  table.push(limbs_copy(base))
  for i in 2..<16 {
    table.push(self.mul(table[i - 1], base))
  }
  let mut acc = limbs_copy(self.one)
  let sel = limbs_zero(k)
  for i in 0..<exp.length() {
    let byte = exp[i].to_uint()
    for half in 0..<2 {
      let nibble = if half == 0 { byte >> 4 } else { byte & 15U }
      for _ in 0..<4 {
        acc = self.sqr(acc)
      }
      sel.fill(0U)
      for j in 0..<16 {
        limbs_cmov(sel, table[j], ct_eq_u32(j.reinterpret_as_uint(), nibble))
      }
      acc = self.mul(acc, sel)
    }
  }
  acc
}

///|
/// `base^exp` in Montgomery form by left-to-right square-and-multiply. Variable
/// time: only for public exponents (the RSA public exponent, Miller-Rabin).
fn Mont::pow_public(
  self : Mont,
  base : FixedArray[UInt32],
  exp : BytesView,
) -> FixedArray[UInt32] {
  let mut acc = limbs_copy(self.one)
  let mut started = false
  for i in 0..<exp.length() {
    let byte = exp[i].to_int()
    let mut bit = 7
    while bit >= 0 {
      if started {
        acc = self.sqr(acc)
      }
      if ((byte >> bit) & 1) == 1 {
        acc = if started { self.mul(acc, base) } else { limbs_copy(base) }
        started = true
      }
      bit -= 1
    }
  }
  acc
}

///|
/// Multiplicative inverse in Montgomery form for a prime modulus (Fermat:
/// `a^(n-2)`); 0 maps to 0.
fn Mont::inv(self : Mont, a : FixedArray[UInt32]) -> FixedArray[UInt32] {
  let two = limbs_zero(self.k)
  two[0] = 2U
  let e = limbs_sub_plain(self.n, two)
  self.pow(a, limbs_to_be(e, 4 * self.k))
}

///|
/// Plain `a - b` for `a >= b` (same length).
fn limbs_sub_plain(
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let out = limbs_zero(a.length())
  let mut borrow = 0U
  for i in 0..<a.length() {
    let bi = if i < b.length() { b[i] } else { 0U }
    let d = a[i] - bi - borrow
    borrow = sub_borrow(a[i], bi, d)
    out[i] = d
  }
  out
}

///|
/// 1 when `a == b`, else 0; constant time.
fn ct_eq_u32(a : UInt32, b : UInt32) -> UInt32 {
  let x = a ^ b
  1U ^ ((x | (0U - x)) >> 31)
}
