/// CBOR encoder (RFC 8949 + Core Deterministic + CTAP2 Canonical CBOR).
/// Iterative explicit-stack traversal (stack-safe for deep values) with
/// encoded-key sorting for deterministic map ordering. sorting strategy simplified from
/// the upstream fast-key introsort to a general mergesort over encoded
/// keys (identical output, less bespoke machinery).

///|
priv struct Encoder {
  buf : Buffer
  shortest_float : Bool
  sort_mode : Int32 // 0 = None, 1 = CoreDeterministic, 2 = Ctap2
}

///|
/// RFC 8949 §4.2.1 minimal CBOR head byte count for a `UInt64` argument
/// (`1`, `2`, `3`, `5`, or `9`).
pub fn head_size_u64(n : UInt64) -> Int32 {
  if n < 24UL {
    1
  } else if n <= 0xFFUL {
    2
  } else if n <= 0xFFFFUL {
    3
  } else if n <= 0xFFFFFFFFUL {
    5
  } else {
    9
  }
}

///|
/// RFC 8949 §4.2.1 minimal CBOR head byte count for a non-negative `Int32`
/// argument (`1`, `2`, `3`, or `5`).
pub fn head_size_int(n : Int32) -> Int32 {
  if n < 24 {
    1
  } else if n <= 0xFF {
    2
  } else if n <= 0xFFFF {
    3
  } else {
    5
  }
}

///|
fn write_head_u64(buf : Buffer, major : Int32, n : UInt64) -> Unit {
  let maj = major << 5
  if n < 24UL {
    buf.write_byte((maj | n.to_int()).to_byte())
  } else if n <= 0xFFUL {
    buf.write_byte((maj | 24).to_byte())
    buf.write_byte((n & 0xFFUL).to_int().to_byte())
  } else if n <= 0xFFFFUL {
    buf.write_byte((maj | 25).to_byte())
    buf.write_byte(((n >> 8) & 0xFFUL).to_int().to_byte())
    buf.write_byte((n & 0xFFUL).to_int().to_byte())
  } else if n <= 0xFFFFFFFFUL {
    buf.write_byte((maj | 26).to_byte())
    buf.write_byte(((n >> 24) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 16) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 8) & 0xFFUL).to_int().to_byte())
    buf.write_byte((n & 0xFFUL).to_int().to_byte())
  } else {
    buf.write_byte((maj | 27).to_byte())
    buf.write_byte(((n >> 56) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 48) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 40) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 32) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 24) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 16) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((n >> 8) & 0xFFUL).to_int().to_byte())
    buf.write_byte((n & 0xFFUL).to_int().to_byte())
  }
}

///|
fn write_head_int(buf : Buffer, major : Int32, n : Int32) -> Unit {
  let maj = major << 5
  if n < 24 {
    buf.write_byte((maj | n).to_byte())
  } else if n <= 0xFF {
    buf.write_byte((maj | 24).to_byte())
    buf.write_byte((n & 0xFF).to_byte())
  } else if n <= 0xFFFF {
    buf.write_byte((maj | 25).to_byte())
    buf.write_byte(((n >> 8) & 0xFF).to_byte())
    buf.write_byte((n & 0xFF).to_byte())
  } else {
    let u = n.to_int64().reinterpret_as_uint64()
    buf.write_byte((maj | 26).to_byte())
    buf.write_byte(((u >> 24) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((u >> 16) & 0xFFUL).to_int().to_byte())
    buf.write_byte(((u >> 8) & 0xFFUL).to_int().to_byte())
    buf.write_byte((u & 0xFFUL).to_int().to_byte())
  }
}

///|
fn write_head_or_single(buf : Buffer, major : Int32, n : Int32) -> Unit {
  if n < 24 {
    buf.write_byte(((major << 5) | n).to_byte())
  } else {
    write_head_int(buf, major, n)
  }
}

///|
fn write_float(enc : Encoder, d : Double) -> Unit {
  let buf = enc.buf
  let bits = d.reinterpret_as_int64()
  if enc.shortest_float {
    let exp = ((bits >> 52) & 0x7FFL).to_int()
    if !(exp >= 897 && exp <= 1150 && (bits & 0x1FFFFFFFL) != 0L) {
      match double_to_float16_exact(d) {
        Some(h) => {
          buf.write_byte((0xF9).to_byte())
          buf.write_byte(((h >> 8) & 0xFF).to_byte())
          buf.write_byte((h & 0xFF).to_byte())
          return
        }
        None => ()
      }
      match double_to_float32_exact(d) {
        Some(f32) => {
          buf.write_byte((0xFA).to_byte())
          buf.write_byte(((f32 >> 24) & 0xFFL).to_int().to_byte())
          buf.write_byte(((f32 >> 16) & 0xFFL).to_int().to_byte())
          buf.write_byte(((f32 >> 8) & 0xFFL).to_int().to_byte())
          buf.write_byte((f32 & 0xFFL).to_int().to_byte())
          return
        }
        None => ()
      }
    }
  }
  buf.write_byte((0xFB).to_byte())
  buf.write_byte(((bits >> 56) & 0xFFL).to_int().to_byte())
  buf.write_byte(((bits >> 48) & 0xFFL).to_int().to_byte())
  buf.write_byte(((bits >> 40) & 0xFFL).to_int().to_byte())
  buf.write_byte(((bits >> 32) & 0xFFL).to_int().to_byte())
  buf.write_byte(((bits >> 24) & 0xFFL).to_int().to_byte())
  buf.write_byte(((bits >> 16) & 0xFFL).to_int().to_byte())
  buf.write_byte(((bits >> 8) & 0xFFL).to_int().to_byte())
  buf.write_byte((bits & 0xFFL).to_int().to_byte())
}

///|
/// Index of first non-zero byte in a bignum payload.
fn bignum_first_nonzero(b : Bytes) -> Int32 {
  let n = b.length()
  let mut i = 0
  while i < n && b[i].to_int() == 0 {
    i += 1
  }
  i
}

///|
/// Decode up to 8 big-endian bytes starting at `start` into a `UInt64`.
fn bignum_to_u64(b : Bytes, start : Int32) -> UInt64 {
  let n = b.length()
  let mut v = 0UL
  let mut i = start
  while i < n {
    v = (v << 8) | b[i].to_int().to_int64().reinterpret_as_uint64()
    i += 1
  }
  v
}

///|
/// Lexicographic byte comparison returning -1, 0, or 1.
fn cmp_bytes_lex(a : Bytes, b : Bytes) -> Int32 {
  let la = a.length()
  let lb = b.length()
  let min_len = if la < lb { la } else { lb }
  let mut i = 0
  while i < min_len {
    let x = a[i].to_int()
    let y = b[i].to_int()
    if x != y {
      return if x < y { -1 } else { 1 }
    }
    i += 1
  }
  if la < lb {
    -1
  } else if la > lb {
    1
  } else {
    0
  }
}

///|
/// Map-key ordering comparator over encoded keys: Core Deterministic is
/// pure bytewise lexicographic; CTAP2 is length-first, then bytewise.
fn cmp_encoded_key(a : Bytes, b : Bytes, length_first : Bool) -> Int32 {
  if length_first && a.length() != b.length() {
    return if a.length() < b.length() { -1 } else { 1 }
  }
  cmp_bytes_lex(a, b)
}

///|
/// Stable mergesort of `indices` ordered by `encoded_keys[index]`.
fn sort_key_indices(
  indices : Array[Int32],
  encoded_keys : Array[Bytes],
  length_first : Bool,
) -> Unit {
  let n = indices.length()
  if n <= 1 {
    return
  }
  let aux : Array[Int32] = []
  let mut i = 0
  while i < n {
    aux.push(indices[i])
    i += 1
  }
  let mut width = 1
  while width < n {
    let mut lo = 0
    while lo < n {
      let mid = lo + width
      let hi = if mid + width < n { mid + width } else { n }
      // merge indices[lo:mid] with indices[mid:hi] via aux[lo:hi]
      let mut i1 = lo
      let mut i2 = mid
      let mut t = lo
      while t < hi {
        if i1 >= mid {
          aux[t] = indices[i2]
          i2 += 1
        } else if i2 >= hi {
          aux[t] = indices[i1]
          i1 += 1
        } else if cmp_encoded_key(
            encoded_keys[indices[i1]],
            encoded_keys[indices[i2]],
            length_first,
          ) <=
          0 {
          aux[t] = indices[i1]
          i1 += 1
        } else {
          aux[t] = indices[i2]
          i2 += 1
        }
        t += 1
      }
      let mut c = lo
      while c < hi {
        indices[c] = aux[c]
        c += 1
      }
      lo += width * 2
    }
    width *= 2
  }
}

///|
/// Encode a map's keys to bytes for ordering, returning encoded keys and
/// the sorted index order. Raises `DuplicateMapKey` on duplicate encoded
/// keys (matching upstream deterministic-encode behavior).
fn sorted_map_order(
  pairs : Array[(CborValue, CborValue)],
  opts : EncodeOptions,
  length_first : Bool,
) -> Array[Int32] raise CborError {
  let n = pairs.length()
  let encoded_keys : Array[Bytes] = []
  let indices : Array[Int32] = []
  let mut i = 0
  while i < n {
    let (k, _) = pairs[i]
    encoded_keys.push(encode(k, opts))
    indices.push(i)
    i += 1
  }
  sort_key_indices(indices, encoded_keys, length_first)
  let mut j = 1
  while j < n {
    if bytes_equal(encoded_keys[indices[j - 1]], encoded_keys[indices[j]]) {
      raise cbor_error(DuplicateMapKey, indices[j], 0L)
    }
    j += 1
  }
  indices
}

///|
/// Write one value (and queue container children on `stack`).
fn encode_one(
  enc : Encoder,
  opts : EncodeOptions,
  value : CborValue,
  stack : Array[CborValue],
) -> Unit raise CborError {
  let buf = enc.buf
  match value {
    Unsigned(u) =>
      if u < 24UL {
        buf.write_byte(u.to_int().to_byte())
      } else {
        write_head_u64(buf, 0, u)
      }
    Negative(n) =>
      if n < 24UL {
        buf.write_byte((0x20 | n.to_int()).to_byte())
      } else {
        write_head_u64(buf, 1, n)
      }
    Bytes(b) => {
      write_head_or_single(buf, 2, b.length())
      buf.write_bytesview(b[:])
    }
    Text(s) => {
      let b = @utf8.encode(s)
      write_head_or_single(buf, 3, b.length())
      buf.write_bytesview(b[:])
    }
    Array(items) => {
      write_head_or_single(buf, 4, items.length())
      let mut i = items.length() - 1
      while i >= 0 {
        stack.push(items[i])
        i -= 1
      }
    }
    Map(pairs) => {
      let n = pairs.length()
      write_head_or_single(buf, 5, n)
      if enc.sort_mode == 0 || n <= 1 {
        let mut i = n - 1
        while i >= 0 {
          let (k, v) = pairs[i]
          stack.push(v)
          stack.push(k)
          i -= 1
        }
      } else {
        let order = sorted_map_order(pairs, opts, enc.sort_mode == 2)
        let mut m = n - 1
        while m >= 0 {
          let (k, v) = pairs[order[m]]
          stack.push(v)
          stack.push(k)
          m -= 1
        }
      }
    }
    Tag(t, inner) => {
      // Preferred bignum serialization in deterministic modes.
      if enc.sort_mode != 0 && (t == 2UL || t == 3UL) {
        match inner {
          Bytes(b) => {
            let start = bignum_first_nonzero(b)
            let rem = b.length() - start
            if rem <= 8 {
              let u = bignum_to_u64(b, start)
              if t == 2UL {
                write_head_u64(buf, 0, u)
              } else {
                write_head_u64(buf, 1, u)
              }
              return
            }
            write_head_u64(buf, 6, t)
            write_head_int(buf, 2, rem)
            let tail = Buffer(capacity=rem)
            let mut bi = start
            while bi < b.length() {
              tail.write_byte(b[bi])
              bi += 1
            }
            buf.write_bytesview(tail.to_bytes()[:])
            return
          }
          _ => ()
        }
      }
      write_head_u64(buf, 6, t)
      stack.push(inner)
    }
    Bool(b) => buf.write_byte((if b { 0xF5 } else { 0xF4 }).to_byte())
    Null => buf.write_byte((0xF6).to_byte())
    Undefined => buf.write_byte((0xF7).to_byte())
    Simple(v) =>
      if v >= 0 && v <= 23 {
        buf.write_byte((0xE0 | v).to_byte())
      } else if v >= 32 && v <= 255 {
        buf.write_byte((0xF8).to_byte())
        buf.write_byte(v.to_byte())
      } else {
        raise cbor_error(InvalidSimpleValue, 0, v.to_int64())
      }
    Float(d) => write_float(enc, d)
  }
}

///|
/// Encode `value` to CBOR bytes under `opts`. Map keys are sorted and
/// duplicate-checked in deterministic/CTAP2 modes. Raises `CborError` for
/// invalid simple values and duplicate map keys.
pub fn encode(value : CborValue, opts : EncodeOptions) -> Bytes raise CborError {
  let sort_mode = match opts.sort_mode {
    None => 0
    CoreDeterministic => 1
    Ctap2 => 2
  }
  let enc = Encoder::{
    buf: Buffer(),
    shortest_float: opts.shortest_float,
    sort_mode,
  }
  let stack : Array[CborValue] = [value]
  while true {
    match stack.pop() {
      None => break
      Some(cur) => encode_one(enc, opts, cur, stack)
    }
  }
  enc.buf.to_bytes()
}

///|
/// Encode with `EncodeOptions::default()`.
pub fn encode_default(value : CborValue) -> Bytes raise CborError {
  encode(value, EncodeOptions::default())
}
