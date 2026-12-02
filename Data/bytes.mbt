/// - **Overlay**: builder-values — Pure byte-sequence concatenation, equivalence, and lexicographic ordering helpers (Effect `Bytes` parity).

///|
/// Concatenate `chunks` into a fresh `Bytes` buffer without aliasing any input.
pub fn bytes_concat(chunks : ArrayView[Bytes]) -> Bytes {
  let mut total = 0
  for chunk in chunks {
    total += chunk.length()
  }
  let out = FixedArray::make(total, b'\x00')
  let mut offset = 0
  for chunk in chunks {
    for i in 0..<chunk.length() {
      out[offset + i] = chunk[i]
    }
    offset += chunk.length()
  }
  Bytes::from_array(out)
}

///|
/// Byte-by-byte `Equivalence[Bytes]` relation (short-circuits on the first mismatch;
/// not constant-time, so do not use for comparing secrets).
pub fn bytes_equivalence() -> Equivalence[Bytes] {
  Equivalence::from_eq()
}

///|
/// Lexicographic unsigned-byte `Order[Bytes]` relation, ordering prefixes before longer sequences.
pub fn bytes_order() -> Order[Bytes] {
  Order::make(fn(left, right) {
    let min_len = if left.length() < right.length() {
      left.length()
    } else {
      right.length()
    }
    for i in 0..<min_len {
      let a = left[i].to_int()
      let b = right[i].to_int()
      if a != b {
        return if a < b { -1 } else { 1 }
      }
    }
    left.length().compare(right.length())
  })
}
