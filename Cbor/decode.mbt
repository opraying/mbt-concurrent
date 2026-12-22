/// CBOR decoder (RFC 8949) with OOM protection, strict UTF-8, depth/element
/// limits, O(n) hash duplicate-key detection, RFC 8949 tag validation, and
/// canonical validation.

///|
/// Hard safety cap on nesting depth to prevent native call-stack overflow
/// during decode.
let max_safe_depth : Int32 = 1024

///|
priv struct Decoder {
  data : Bytes
  mut pos : Int32
  len : Int32
  max_depth : Int32
  max_elements : Int32
  reject_duplicate_keys : Bool
  require_canonical : Bool
  canonical_mode : Int32 // 0 = any canonical, 1 = RFC 8949 only, 2 = CTAP2 only
}

///|
/// Copy `len` bytes starting at `start` into a fresh `Bytes`.
fn bytes_slice(data : Bytes, start : Int32, len : Int32) -> Bytes {
  let buf = Buffer(capacity=len)
  let mut i = 0
  while i < len {
    buf.write_byte(data[start + i])
    i += 1
  }
  buf.to_bytes()
}

///|
/// Strict UTF-8 validation over a byte range: rejects overlong forms,
/// UTF-16 surrogates, and code points above U+10FFFF (RFC 8949 §3).
fn is_valid_utf8_range(data : Bytes, start : Int32, len : Int32) -> Bool {
  let end = start + len
  let mut i = start
  while i < end {
    let b0 = data[i].to_int()
    if b0 < 0x80 {
      i += 1
      while i < end && data[i].to_int() < 0x80 {
        i += 1
      }
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= end {
        return false
      }
      let b1 = data[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        return false
      }
      i += 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= end {
        return false
      }
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return false
      }
      // Reject overlong 3-byte (E0 80..9F) and UTF-16 surrogates (ED A0..BF)
      if b0 == 0xE0 && b1 < 0xA0 {
        return false
      }
      if b0 == 0xED && b1 >= 0xA0 {
        return false
      }
      i += 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= end {
        return false
      }
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      let b3 = data[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return false
      }
      // Reject overlong 4-byte (F0 80..8F) and > U+10FFFF (F4 90..BF)
      if b0 == 0xF0 && b1 < 0x90 {
        return false
      }
      if b0 == 0xF4 && b1 > 0x8F {
        return false
      }
      i += 4
    } else {
      return false
    }
  }
  true
}

///|
fn parse_2digits(b : Bytes, i : Int32) -> Int32 {
  let c0 = b[i].to_int()
  let c1 = b[i + 1].to_int()
  if c0 < 48 || c0 > 57 || c1 < 48 || c1 > 57 {
    return -1
  }
  (c0 - 48) * 10 + (c1 - 48)
}

///|
fn parse_4digits(b : Bytes, i : Int32) -> Int32 {
  let hi = parse_2digits(b, i)
  let lo = parse_2digits(b, i + 2)
  if hi < 0 || lo < 0 {
    return -1
  }
  hi * 100 + lo
}

///|
/// RFC 8949 §4.2.1 minimal-length canonical argument check for additional
/// info `ai` (`24..27`).
pub fn is_canonical_arg(ai : Int32, v : UInt64) -> Bool {
  if ai == 24 {
    v >= 24UL
  } else if ai == 25 {
    v > 0xFFUL
  } else if ai == 26 {
    v > 0xFFFFUL
  } else if ai == 27 {
    v > 0xFFFFFFFFUL
  } else {
    ai >= 0 && ai < 24
  }
}

///|
/// Number of days in `month` of `year` (proleptic Gregorian calendar).
pub fn days_in_month(year : Int32, month : Int32) -> Int32 {
  match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 =>
      if (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 {
        29
      } else {
        28
      }
    _ => 0
  }
}

///|
/// Validate an RFC 3339 date-time string (RFC 8949 §3.4.1, tag 0).
fn is_valid_rfc3339(s : String) -> Bool {
  let b = @utf8.encode(s)
  let n = b.length()
  // Shortest valid RFC 3339: "YYYY-MM-DDTHH:MM:SSZ" (20 chars)
  if n < 20 {
    return false
  }
  let year = parse_4digits(b, 0)
  if year < 0 || b[4].to_int() != 45 {
    return false
  }
  let month = parse_2digits(b, 5)
  if month < 1 || month > 12 || b[7].to_int() != 45 {
    return false
  }
  let day = parse_2digits(b, 8)
  if day < 1 || day > days_in_month(year, month) {
    return false
  }
  let sep = b[10].to_int()
  // 'T' (84) or 't' (116)
  if sep != 84 && sep != 116 {
    return false
  }
  let hour = parse_2digits(b, 11)
  if hour < 0 || hour > 23 || b[13].to_int() != 58 {
    return false
  }
  let minute = parse_2digits(b, 14)
  if minute < 0 || minute > 59 || b[16].to_int() != 58 {
    return false
  }
  let second = parse_2digits(b, 17)
  if second < 0 || second > 60 {
    return false
  }
  let mut pos = 19
  // Optional fractional seconds: '.' followed by 1+ digits
  if pos < n && b[pos].to_int() == 46 {
    pos += 1
    let frac_start = pos
    while pos < n {
      let c = b[pos].to_int()
      if c >= 48 && c <= 57 {
        pos += 1
      } else {
        break
      }
    }
    if pos == frac_start {
      return false
    }
  }
  if pos >= n {
    return false
  }
  let tz = b[pos].to_int()
  // 'Z' (90) or 'z' (122)
  if tz == 90 || tz == 122 {
    return pos + 1 == n
  }
  // '+' (43) or '-' (45) followed by HH:MM
  if tz == 43 || tz == 45 {
    if pos + 6 != n {
      return false
    }
    let off_h = parse_2digits(b, pos + 1)
    if off_h < 0 || off_h > 23 || b[pos + 3].to_int() != 58 {
      return false
    }
    let off_m = parse_2digits(b, pos + 4)
    return off_m >= 0 && off_m <= 59
  }
  false
}

///|
/// Lexicographic comparison of two byte ranges of `data`; -1, 0, or 1.
fn cmp_slice_lex(
  data : Bytes,
  s1 : Int32,
  e1 : Int32,
  s2 : Int32,
  e2 : Int32,
) -> Int32 {
  let l1 = e1 - s1
  let l2 = e2 - s2
  let min_len = if l1 < l2 { l1 } else { l2 }
  let mut i = 0
  while i < min_len {
    let a = data[s1 + i].to_int()
    let b = data[s2 + i].to_int()
    if a != b {
      return if a < b { -1 } else { 1 }
    }
    i += 1
  }
  if l1 < l2 {
    -1
  } else if l1 > l2 {
    1
  } else {
    0
  }
}

///|
/// Exact CBOR data-model key equality for duplicate-key detection.
/// Unlike `cbor_equals` (which equates all NaNs for test assertions), this
/// preserves IEEE-754 bit patterns so NaNs with different payloads or signs
/// are distinct keys, while equal-value integers/floats (e.g. f16 1.0 vs
/// f64 1.0, 0 vs overlong 0) match.
fn cbor_key_equals(lhs : CborValue, rhs : CborValue) -> Bool {
  match (lhs, rhs) {
    (Unsigned(a), Unsigned(b)) => a == b
    (Negative(a), Negative(b)) => a == b
    (Bytes(a), Bytes(b)) => bytes_equal(a, b)
    (Text(a), Text(b)) => a == b
    (Bool(a), Bool(b)) => a == b
    (Null, Null) => true
    (Undefined, Undefined) => true
    (Simple(a), Simple(b)) => a == b
    (Float(a), Float(b)) => a.reinterpret_as_int64() == b.reinterpret_as_int64()
    (Tag(ta, va), Tag(tb, vb)) => ta == tb && cbor_key_equals(va, vb)
    (Array(a), Array(b)) => {
      let n = a.length()
      if n != b.length() {
        return false
      }
      let mut i = 0
      while i < n {
        if !cbor_key_equals(a[i], b[i]) {
          return false
        }
        i += 1
      }
      true
    }
    (Map(a), Map(b)) => {
      let n = a.length()
      if n != b.length() {
        return false
      }
      let mut i = 0
      while i < n {
        let (ka, va) = a[i]
        let (kb, vb) = b[i]
        if !cbor_key_equals(ka, kb) || !cbor_key_equals(va, vb) {
          return false
        }
        i += 1
      }
      true
    }
    _ => false
  }
}

///|
/// SplitMix64 finalizer for fast, low-collision 64-bit hashing.
fn mix64(x : UInt64) -> UInt64 {
  let mut z = x + 0x9E3779B97F4A7C15UL
  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL
  z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL
  z ^ (z >> 31)
}

///|
/// Fast 64-bit structural hash consistent with `cbor_key_equals`.
fn cbor_key_hash(v : CborValue) -> UInt64 {
  match v {
    Unsigned(u) => mix64(u ^ 0x1111111111111111UL)
    Negative(n) => mix64(n ^ 0x2222222222222222UL)
    Bytes(b) => {
      let n = b.length()
      let mut h = 0xCBF29CE484222325UL ^ n.to_int64().reinterpret_as_uint64()
      let mut i = 0
      while i < n {
        h = (h ^ b[i].to_int().to_int64().reinterpret_as_uint64()) *
          0x100000001B3UL
        i += 1
      }
      mix64(h ^ 0x3333333333333333UL)
    }
    Text(s) => {
      let b = @utf8.encode(s)
      let n = b.length()
      let mut h = 0xCBF29CE484222325UL ^ n.to_int64().reinterpret_as_uint64()
      let mut i = 0
      while i < n {
        h = (h ^ b[i].to_int().to_int64().reinterpret_as_uint64()) *
          0x100000001B3UL
        i += 1
      }
      mix64(h ^ 0x4444444444444444UL)
    }
    Bool(b) => if b { 0x5555555555555551UL } else { 0x5555555555555550UL }
    Null => 0x6666666666666660UL
    Undefined => 0x6666666666666661UL
    Simple(s) =>
      mix64(s.to_int64().reinterpret_as_uint64() ^ 0x6666666666666662UL)
    Float(d) =>
      mix64(
        d.reinterpret_as_int64().reinterpret_as_uint64() ^ 0x7777777777777777UL,
      )
    Tag(t, inner) =>
      mix64(t ^ (cbor_key_hash(inner) * 0x100000001B3UL) ^ 0x8888888888888888UL)
    Array(items) => {
      let n = items.length()
      let mut h = mix64(
        n.to_int64().reinterpret_as_uint64() ^ 0x9999999999999999UL,
      )
      let mut i = 0
      while i < n {
        h = mix64(h ^ cbor_key_hash(items[i]))
        i += 1
      }
      h
    }
    Map(pairs) => {
      let n = pairs.length()
      let mut h = mix64(
        n.to_int64().reinterpret_as_uint64() ^ 0xAAAAAAAAAAAAAAAAUL,
      )
      let mut i = 0
      while i < n {
        let (k, x) = pairs[i]
        h = mix64(h ^ cbor_key_hash(k) ^ (cbor_key_hash(x) * 0x100000001B3UL))
        i += 1
      }
      h
    }
  }
}

///|
/// Open-addressing hash set referencing indices into a pairs array for
/// O(n) duplicate-key detection.
priv struct KeyHashSet {
  mut table : Array[Int32]
  mut mask : Int32
  mut count : Int32
  hashes : Array[UInt64]
}

///|
fn make_key_hash_set(initial_cap : Int32) -> KeyHashSet {
  let mut cap = 32
  while cap < initial_cap {
    cap = cap * 2
  }
  let table : Array[Int32] = []
  let mut i = 0
  while i < cap {
    table.push(-1)
    i += 1
  }
  { table, mask: cap - 1, count: 0, hashes: [], }
}

///|
fn key_hash_set_grow(set : KeyHashSet) -> Unit {
  let new_cap = (set.mask + 1) * 2
  let new_mask = new_cap - 1
  let new_table : Array[Int32] = []
  let mut i = 0
  while i < new_cap {
    new_table.push(-1)
    i += 1
  }
  let old_table = set.table
  let old_len = old_table.length()
  let hashes = set.hashes
  let mut j = 0
  while j < old_len {
    let idx = old_table[j]
    if idx >= 0 {
      let mut slot = (hashes[idx] & new_mask.to_int64().reinterpret_as_uint64()).to_int()
      while new_table[slot] >= 0 {
        slot = (slot + 1) & new_mask
      }
      new_table[slot] = idx
    }
    j += 1
  }
  set.table = new_table
  set.mask = new_mask
}

///|
/// Insert key `k` (stored at `pairs[pair_idx]`). Returns `false` when a
/// duplicate key already exists in `pairs`.
fn key_hash_set_insert(
  set : KeyHashSet,
  pairs : Array[(CborValue, CborValue)],
  k : CborValue,
  pair_idx : Int32,
) -> Bool {
  if (set.count + 1) * 10 >= (set.mask + 1) * 7 {
    key_hash_set_grow(set)
  }
  let h = cbor_key_hash(k)
  let mask = set.mask
  let table = set.table
  let hashes = set.hashes
  let mut slot = (h & mask.to_int64().reinterpret_as_uint64()).to_int()
  while true {
    let existing = table[slot]
    if existing < 0 {
      table[slot] = pair_idx
      hashes.push(h)
      set.count += 1
      return true
    }
    if hashes[existing] == h {
      let (pk, _) = pairs[existing]
      if cbor_key_equals(pk, k) {
        return false
      }
    }
    slot = (slot + 1) & mask
  }
  false // unreachable: the loop above exits only via return
}

///|
/// Read an additional-information argument (`ai` in 24..27) as `UInt64`,
/// enforcing EOF bounds and minimal-length canonical form when required.
fn read_uint_arg(
  dec : Decoder,
  ai : Int32,
  start_pos : Int32,
) -> UInt64 raise CborError {
  let pos = dec.pos
  let rem = dec.len - pos
  let data = dec.data
  if ai == 24 {
    if rem < 1 {
      raise cbor_error(UnexpectedEof, pos, 0L)
    }
    let v = data[pos].to_int().to_int64().reinterpret_as_uint64()
    dec.pos = pos + 1
    if dec.require_canonical && !is_canonical_arg(24, v) {
      raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
    }
    return v
  }
  if ai == 25 {
    if rem < 2 {
      raise cbor_error(UnexpectedEof, pos, 0L)
    }
    let b0 = data[pos].to_int().to_int64().reinterpret_as_uint64()
    let b1 = data[pos + 1].to_int().to_int64().reinterpret_as_uint64()
    dec.pos = pos + 2
    let v = (b0 << 8) | b1
    if dec.require_canonical && !is_canonical_arg(25, v) {
      raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
    }
    return v
  }
  if ai == 26 {
    if rem < 4 {
      raise cbor_error(UnexpectedEof, pos, 0L)
    }
    let b0 = data[pos].to_int().to_int64().reinterpret_as_uint64()
    let b1 = data[pos + 1].to_int().to_int64().reinterpret_as_uint64()
    let b2 = data[pos + 2].to_int().to_int64().reinterpret_as_uint64()
    let b3 = data[pos + 3].to_int().to_int64().reinterpret_as_uint64()
    dec.pos = pos + 4
    let v = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    if dec.require_canonical && !is_canonical_arg(26, v) {
      raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
    }
    return v
  }
  if ai == 27 {
    if rem < 8 {
      raise cbor_error(UnexpectedEof, pos, 0L)
    }
    let b0 = data[pos].to_int().to_int64().reinterpret_as_uint64()
    let b1 = data[pos + 1].to_int().to_int64().reinterpret_as_uint64()
    let b2 = data[pos + 2].to_int().to_int64().reinterpret_as_uint64()
    let b3 = data[pos + 3].to_int().to_int64().reinterpret_as_uint64()
    let b4 = data[pos + 4].to_int().to_int64().reinterpret_as_uint64()
    let b5 = data[pos + 5].to_int().to_int64().reinterpret_as_uint64()
    let b6 = data[pos + 6].to_int().to_int64().reinterpret_as_uint64()
    let b7 = data[pos + 7].to_int().to_int64().reinterpret_as_uint64()
    dec.pos = pos + 8
    let v = (b0 << 56) |
      (b1 << 48) |
      (b2 << 40) |
      (b3 << 32) |
      (b4 << 24) |
      (b5 << 16) |
      (b6 << 8) |
      b7
    if dec.require_canonical && !is_canonical_arg(27, v) {
      raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
    }
    return v
  }
  raise cbor_error(InvalidAdditionalInfo, start_pos, ai.to_int64())
}

///|
/// Shared tail of definite-length byte/text string length resolution.
fn resolve_len_arg(
  dec : Decoder,
  ai : Int32,
  start_pos : Int32,
) -> Int32 raise CborError {
  if ai < 24 {
    if ai > dec.len - dec.pos {
      raise cbor_error(UnexpectedEof, dec.pos, 0L)
    }
    return ai
  }
  let len_u64 = read_uint_arg(dec, ai, start_pos)
  let rem_u64 = (dec.len - dec.pos).to_int64().reinterpret_as_uint64()
  if len_u64 > rem_u64 {
    raise cbor_error(UnexpectedEof, dec.pos, 0L)
  }
  len_u64.to_int()
}

///|
/// Decode an indefinite-length byte string (major 2, `ai == 31`).
fn decode_indef_bytes(
  dec : Decoder,
  start_pos : Int32,
) -> Bytes raise CborError {
  if dec.require_canonical {
    raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
  }
  let buf = Buffer()
  let data = dec.data
  while true {
    if dec.pos >= dec.len {
      raise cbor_error(UnexpectedEof, dec.pos, 0L)
    }
    let b = data[dec.pos].to_int()
    if b == 0xFF {
      dec.pos += 1
      break
    }
    let major = (b >> 5) & 7
    let ai = b & 31
    if major != 2 || ai == 31 {
      raise cbor_error(InvalidIndefiniteChunk, dec.pos, 0L)
    }
    let chunk_start = dec.pos
    dec.pos += 1
    let len = resolve_len_arg(dec, ai, chunk_start)
    let mut k = 0
    while k < len {
      buf.write_byte(data[dec.pos + k])
      k += 1
    }
    dec.pos += len
  }
  buf.to_bytes()
}

///|
/// Decode an indefinite-length text string (major 3, `ai == 31`), strictly
/// validating UTF-8 per chunk.
fn decode_indef_text(
  dec : Decoder,
  start_pos : Int32,
) -> String raise CborError {
  if dec.require_canonical {
    raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
  }
  let buf = Buffer()
  let data = dec.data
  while true {
    if dec.pos >= dec.len {
      raise cbor_error(UnexpectedEof, dec.pos, 0L)
    }
    let b = data[dec.pos].to_int()
    if b == 0xFF {
      dec.pos += 1
      break
    }
    let major = (b >> 5) & 7
    let ai = b & 31
    if major != 3 || ai == 31 {
      raise cbor_error(InvalidIndefiniteChunk, dec.pos, 0L)
    }
    let chunk_start = dec.pos
    dec.pos += 1
    let len = resolve_len_arg(dec, ai, chunk_start)
    if !is_valid_utf8_range(data, dec.pos, len) {
      raise cbor_error(InvalidUtf8, dec.pos, 0L)
    }
    let mut k = 0
    while k < len {
      buf.write_byte(data[dec.pos + k])
      k += 1
    }
    dec.pos += len
  }
  let bytes = buf.to_bytes()
  @utf8.decode(bytes[:]) catch {
    _ => raise cbor_error(InvalidUtf8, start_pos, 0L)
  }
}
