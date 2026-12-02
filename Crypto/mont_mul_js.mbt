/// - **Overlay**: builder-values — Montgomery multiplication with 16-bit half-limbs in 32-bit integer arithmetic (js, where 64-bit integers are emulated).

///|
/// Montgomery product `a * b * R^-1 mod n` (CIOS over 16-bit digits, so every
/// product and sum fits in 32 bits). Needs `a * b < R * n`, which holds for any
/// `a < R` and `b < n`. Constant time: fixed loop bounds and a masked final
/// subtraction.
fn Mont::mul(
  self : Mont,
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let k = self.k
  let k2 = 2 * k
  let n = self.n16
  let a16 = self.a16
  let b16 = self.b16
  let t = self.t16
  for i in 0..<k {
    a16[2 * i] = a[i] & 0xffffU
    a16[2 * i + 1] = a[i] >> 16
    b16[2 * i] = b[i] & 0xffffU
    b16[2 * i + 1] = b[i] >> 16
  }
  t.fill(0U)
  let n0inv = self.n0inv16
  // Mutable state lives at function level so the js backend keeps it in plain
  // locals.
  let mut c = 0U
  let mut s = 0U
  let mut i = 0
  let mut j = 0
  while i < k2 {
    let bi = b16[i]
    c = 0U
    j = 0
    while j < k2 {
      s = t[j] + a16[j] * bi + c
      t[j] = s & 0xffffU
      c = s >> 16
      j += 1
    }
    s = t[k2] + c
    t[k2] = s & 0xffffU
    t[k2 + 1] = s >> 16
    let mm = (t[0] * n0inv) & 0xffffU
    s = t[0] + mm * n[0]
    c = s >> 16
    j = 1
    while j < k2 {
      s = t[j] + mm * n[j] + c
      t[j - 1] = s & 0xffffU
      c = s >> 16
      j += 1
    }
    s = t[k2] + c
    t[k2 - 1] = s & 0xffffU
    t[k2] = t[k2 + 1] + (s >> 16)
    i += 1
  }
  // u = t - n over 16-bit digits; keep t when t < n (and t did not overflow).
  let u = self.a16
  let mut borrow = 0U
  for j in 0..<k2 {
    let d = t[j] - n[j] - borrow
    u[j] = d & 0xffffU
    borrow = (d >> 16) & 1U
  }
  let keep_t = 0U - ((1U ^ t[k2]) & borrow)
  let out = limbs_zero(k)
  for i in 0..<k {
    let lo = u[2 * i] ^ ((u[2 * i] ^ t[2 * i]) & keep_t)
    let hi = u[2 * i + 1] ^ ((u[2 * i + 1] ^ t[2 * i + 1]) & keep_t)
    out[i] = lo | (hi << 16)
  }
  out
}
