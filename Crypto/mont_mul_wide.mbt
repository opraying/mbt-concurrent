/// - **Overlay**: builder-values — Montgomery multiplication with 32-bit limbs and native 64-bit products (native and wasm).

///|
/// Montgomery product `a * b * R^-1 mod n` (CIOS). Needs `a * b < R * n`, which
/// holds for any `a < R` and `b < n`. Constant time: fixed loop bounds and a
/// masked final subtraction.
fn Mont::mul(
  self : Mont,
  a : FixedArray[UInt32],
  b : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let k = self.k
  let n = self.n
  let t = self.t
  t.fill(0U)
  let n0inv = self.n0inv
  for i in 0..<k {
    let bi = b[i].to_uint64()
    let mut c = 0UL
    for j in 0..<k {
      let s = t[j].to_uint64() + a[j].to_uint64() * bi + c
      t[j] = s.to_uint()
      c = s >> 32
    }
    let s = t[k].to_uint64() + c
    t[k] = s.to_uint()
    t[k + 1] = (s >> 32).to_uint()
    let mm = (t[0] * n0inv).to_uint64()
    let s = t[0].to_uint64() + mm * n[0].to_uint64()
    let mut c = s >> 32
    for j in 1..<k {
      let s = t[j].to_uint64() + mm * n[j].to_uint64() + c
      t[j - 1] = s.to_uint()
      c = s >> 32
    }
    let s = t[k].to_uint64() + c
    t[k - 1] = s.to_uint()
    t[k] = t[k + 1] + (s >> 32).to_uint()
  }
  let out = limbs_zero(k)
  let mut borrow = 0UL
  for i in 0..<k {
    let d = t[i].to_uint64() - n[i].to_uint64() - borrow
    out[i] = d.to_uint()
    borrow = d >> 63
  }
  // Keep t - n when t overflowed k limbs or t >= n.
  let keep_t = 0U - ((1U ^ t[k]) & borrow.to_uint())
  for i in 0..<k {
    out[i] = out[i] ^ ((out[i] ^ t[i]) & keep_t)
  }
  out
}
