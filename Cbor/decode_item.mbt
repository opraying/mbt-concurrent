/// CBOR item dispatch (RFC 8949 §3) and public decoding entry points.

///|
/// Decode one CBOR item at the decoder position, recursively.
fn decode_item(dec : Decoder, depth : Int32) -> CborValue raise CborError {
  let start_pos = dec.pos
  if start_pos >= dec.len {
    raise cbor_error(UnexpectedEof, start_pos, 0L)
  }
  let initial = dec.data[start_pos].to_int()
  dec.pos = start_pos + 1
  let major = (initial >> 5) & 7
  let ai = initial & 31

  match major {
    0 => {
      let v = if ai < 24 {
        ai.to_int64().reinterpret_as_uint64()
      } else {
        read_uint_arg(dec, ai, start_pos)
      }
      Unsigned(v)
    }
    1 => {
      let v = if ai < 24 {
        ai.to_int64().reinterpret_as_uint64()
      } else {
        read_uint_arg(dec, ai, start_pos)
      }
      Negative(v)
    }
    2 => {
      if ai == 31 {
        return Bytes(decode_indef_bytes(dec, start_pos))
      }
      let len = resolve_len_arg(dec, ai, start_pos)
      if len == 0 {
        return Bytes(Bytes::make(0, b'\x00'))
      }
      let p = dec.pos
      dec.pos = p + len
      Bytes(bytes_slice(dec.data, p, len))
    }
    3 => {
      if ai == 31 {
        return Text(decode_indef_text(dec, start_pos))
      }
      let len = resolve_len_arg(dec, ai, start_pos)
      if len == 0 {
        return Text("")
      }
      let p = dec.pos
      if !is_valid_utf8_range(dec.data, p, len) {
        raise cbor_error(InvalidUtf8, p, 0L)
      }
      dec.pos = p + len
      let bytes = bytes_slice(dec.data, p, len)
      Text(
        @utf8.decode(bytes[:]) catch {
          _ => raise cbor_error(InvalidUtf8, p, 0L)
        },
      )
    }
    4 => {
      let next_depth = depth + 1
      if next_depth > dec.max_depth {
        raise cbor_error(MaxDepthExceeded, start_pos, dec.max_depth.to_int64())
      }
      if ai == 31 {
        if dec.require_canonical {
          raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
        }
        let items : Array[CborValue] = []
        while true {
          if dec.pos >= dec.len {
            raise cbor_error(UnexpectedEof, dec.pos, 0L)
          }
          if dec.data[dec.pos].to_int() == 0xFF {
            dec.pos += 1
            break
          }
          if items.length() >= dec.max_elements {
            raise cbor_error(
              MaxElementsExceeded,
              dec.pos,
              dec.max_elements.to_int64(),
            )
          }
          items.push(decode_item(dec, next_depth))
        }
        return Array(items)
      }
      let count = if ai < 24 {
        if ai > dec.max_elements {
          raise cbor_error(
            MaxElementsExceeded,
            dec.pos,
            dec.max_elements.to_int64(),
          )
        }
        if ai > dec.len - dec.pos {
          raise cbor_error(UnexpectedEof, dec.pos, 0L)
        }
        ai
      } else {
        let len_u64 = read_uint_arg(dec, ai, start_pos)
        if len_u64 > dec.max_elements.to_int64().reinterpret_as_uint64() {
          raise cbor_error(
            MaxElementsExceeded,
            dec.pos,
            dec.max_elements.to_int64(),
          )
        }
        let rem_u64 = (dec.len - dec.pos).to_int64().reinterpret_as_uint64()
        if len_u64 > rem_u64 {
          raise cbor_error(UnexpectedEof, dec.pos, 0L)
        }
        len_u64.to_int()
      }
      let items : Array[CborValue] = []
      let mut i = 0
      while i < count {
        items.push(decode_item(dec, next_depth))
        i += 1
      }
      Array(items)
    }
    5 => decode_map(dec, ai, start_pos, depth + 1)
    6 => decode_tag(dec, ai, start_pos, depth)
    _ => decode_simple_or_float(dec, ai, start_pos)
  }
}

///|
/// Decode a map (major type 5), definite or indefinite length.
fn decode_map(
  dec : Decoder,
  ai : Int32,
  start_pos : Int32,
  next_depth : Int32,
) -> CborValue raise CborError {
  if next_depth > dec.max_depth {
    raise cbor_error(MaxDepthExceeded, start_pos, dec.max_depth.to_int64())
  }
  if ai == 31 {
    if dec.require_canonical {
      raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
    }
    let pairs : Array[(CborValue, CborValue)] = []
    let mut hash_set : KeyHashSet? = None
    while true {
      if dec.pos >= dec.len {
        raise cbor_error(UnexpectedEof, dec.pos, 0L)
      }
      if dec.data[dec.pos].to_int() == 0xFF {
        dec.pos += 1
        break
      }
      if pairs.length() >= dec.max_elements {
        raise cbor_error(
          MaxElementsExceeded,
          dec.pos,
          dec.max_elements.to_int64(),
        )
      }
      let key_pos = dec.pos
      let k = decode_item(dec, next_depth)
      if dec.pos >= dec.len {
        raise cbor_error(UnexpectedEof, dec.pos, 0L)
      }
      if dec.data[dec.pos].to_int() == 0xFF {
        raise cbor_error(UnexpectedBreak, dec.pos, 0L)
      }
      let v = decode_item(dec, next_depth)
      if dec.reject_duplicate_keys {
        let cur_len = pairs.length()
        match hash_set {
          Some(set) =>
            if !key_hash_set_insert(set, pairs, k, cur_len) {
              raise cbor_error(DuplicateMapKey, key_pos, 0L)
            }
          None => {
            let mut j = 0
            while j < cur_len {
              let (pk, _) = pairs[j]
              if cbor_key_equals(pk, k) {
                raise cbor_error(DuplicateMapKey, key_pos, 0L)
              }
              j += 1
            }
            if cur_len >= 8 {
              let set = make_key_hash_set(32)
              let mut idx = 0
              while idx < cur_len {
                let (pk, _) = pairs[idx]
                ignore(key_hash_set_insert(set, pairs, pk, idx))
                idx += 1
              }
              ignore(key_hash_set_insert(set, pairs, k, cur_len))
              hash_set = Some(set)
            }
          }
        }
      }
      pairs.push((k, v))
    }
    return Map(pairs)
  }
  let count = if ai < 24 {
    if ai > dec.max_elements {
      raise cbor_error(
        MaxElementsExceeded,
        dec.pos,
        dec.max_elements.to_int64(),
      )
    }
    if ai * 2 > dec.len - dec.pos {
      raise cbor_error(UnexpectedEof, dec.pos, 0L)
    }
    ai
  } else {
    let len_u64 = read_uint_arg(dec, ai, start_pos)
    if len_u64 > dec.max_elements.to_int64().reinterpret_as_uint64() {
      raise cbor_error(
        MaxElementsExceeded,
        dec.pos,
        dec.max_elements.to_int64(),
      )
    }
    let rem_u64 = (dec.len - dec.pos).to_int64().reinterpret_as_uint64()
    if len_u64 * 2UL > rem_u64 {
      raise cbor_error(UnexpectedEof, dec.pos, 0L)
    }
    len_u64.to_int()
  }
  let pairs : Array[(CborValue, CborValue)] = []
  if !dec.require_canonical && !dec.reject_duplicate_keys {
    let mut i = 0
    while i < count {
      let k = decode_item(dec, next_depth)
      let v = decode_item(dec, next_depth)
      pairs.push((k, v))
      i += 1
    }
    return Map(pairs)
  }
  if dec.require_canonical {
    let mut prev_k_start = -1
    let mut prev_k_end = -1
    let mut rfc_ok = dec.canonical_mode != 2
    let mut ctap2_ok = dec.canonical_mode != 1
    let mut i = 0
    while i < count {
      let k_start = dec.pos
      let k = decode_item(dec, next_depth)
      let k_end = dec.pos
      if prev_k_start >= 0 {
        let ord_lex = cmp_slice_lex(
          dec.data,
          prev_k_start,
          prev_k_end,
          k_start,
          k_end,
        )
        if ord_lex == 0 {
          raise cbor_error(DuplicateMapKey, k_start, 0L)
        }
        if ord_lex > 0 {
          rfc_ok = false
        }
        if ctap2_ok {
          let l1 = prev_k_end - prev_k_start
          let l2 = k_end - k_start
          let ord_ctap = if l1 != l2 {
            if l1 < l2 {
              -1
            } else {
              1
            }
          } else {
            ord_lex
          }
          if ord_ctap > 0 {
            ctap2_ok = false
          }
        }
        if !rfc_ok && !ctap2_ok {
          raise cbor_error(NonCanonicalEncoding, k_start, 0L)
        }
      }
      prev_k_start = k_start
      prev_k_end = k_end
      let v = decode_item(dec, next_depth)
      pairs.push((k, v))
      i += 1
    }
    return Map(pairs)
  }
  // reject_duplicate_keys && !require_canonical
  if count <= 8 {
    let mut i = 0
    while i < count {
      let k_start = dec.pos
      let k = decode_item(dec, next_depth)
      let mut j = 0
      while j < pairs.length() {
        let (pk, _) = pairs[j]
        if cbor_key_equals(pk, k) {
          raise cbor_error(DuplicateMapKey, k_start, 0L)
        }
        j += 1
      }
      let v = decode_item(dec, next_depth)
      pairs.push((k, v))
      i += 1
    }
    return Map(pairs)
  }
  let init_table = if count < 4096 { count * 2 } else { 8192 }
  let set = make_key_hash_set(init_table)
  let mut i = 0
  while i < count {
    let k_start = dec.pos
    let k = decode_item(dec, next_depth)
    if !key_hash_set_insert(set, pairs, k, i) {
      raise cbor_error(DuplicateMapKey, k_start, 0L)
    }
    let v = decode_item(dec, next_depth)
    pairs.push((k, v))
    i += 1
  }
  Map(pairs)
}

///|
/// Decode a tagged value (major type 6) with RFC 8949 §3.4 standard-tag
/// content validation for tags 0, 1, 2, and 3.
fn decode_tag(
  dec : Decoder,
  ai : Int32,
  start_pos : Int32,
  depth : Int32,
) -> CborValue raise CborError {
  let tag_num = if ai < 24 {
    ai.to_int64().reinterpret_as_uint64()
  } else {
    read_uint_arg(dec, ai, start_pos)
  }
  if dec.pos >= dec.len {
    raise cbor_error(UnexpectedEof, dec.pos, 0L)
  }
  let next_depth = depth + 1
  if next_depth > dec.max_depth {
    raise cbor_error(MaxDepthExceeded, start_pos, dec.max_depth.to_int64())
  }
  let content = decode_item(dec, next_depth)
  if tag_num == 0UL {
    match content {
      Text(s) =>
        if !is_valid_rfc3339(s) {
          raise cbor_unsupported(
            start_pos, "tag 0 requires valid RFC 3339 date-time string",
          )
        }
      _ => raise cbor_unsupported(start_pos, "tag 0 requires text string")
    }
  } else if tag_num == 1UL {
    match content {
      Unsigned(_) | Negative(_) => ()
      Float(d) => {
        let bits = d.reinterpret_as_int64()
        let exp = ((bits >> 52) & 0x7FFL).to_int()
        if exp == 0x7FF {
          raise cbor_unsupported(
            start_pos, "tag 1 requires finite numeric epoch",
          )
        }
      }
      _ => raise cbor_unsupported(start_pos, "tag 1 requires integer or float")
    }
  } else if tag_num == 2UL || tag_num == 3UL {
    match content {
      Bytes(b) =>
        if dec.require_canonical {
          let blen = b.length()
          if blen <= 8 || b[0].to_int() == 0 {
            raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
          }
        }
      _ => raise cbor_unsupported(start_pos, "tag 2/3 requires byte string")
    }
  }
  Tag(tag_num, content)
}

///|
/// Decode simple values and IEEE-754 floats (major type 7).
fn decode_simple_or_float(
  dec : Decoder,
  ai : Int32,
  start_pos : Int32,
) -> CborValue raise CborError {
  match ai {
    20 => Bool(false)
    21 => Bool(true)
    22 => Null
    23 => Undefined
    24 => {
      if dec.pos >= dec.len {
        raise cbor_error(UnexpectedEof, dec.pos, 0L)
      }
      let sv = dec.data[dec.pos].to_int()
      dec.pos += 1
      if sv < 32 {
        raise cbor_error(InvalidSimpleValue, dec.pos - 1, sv.to_int64())
      }
      Simple(sv)
    }
    25 => {
      let p = dec.pos
      if dec.len - p < 2 {
        raise cbor_error(UnexpectedEof, p, 0L)
      }
      let h = (dec.data[p].to_int() << 8) | dec.data[p + 1].to_int()
      dec.pos = p + 2
      if dec.require_canonical {
        let exp = (h >> 10) & 0x1F
        let frac = h & 0x3FF
        if exp == 31 && frac != 0 && h != 0x7E00 {
          raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
        }
      }
      Float(float16_to_double(h))
    }
    26 => {
      let p = dec.pos
      if dec.len - p < 4 {
        raise cbor_error(UnexpectedEof, p, 0L)
      }
      let data = dec.data
      let b0 = data[p].to_int().to_int64()
      let b1 = data[p + 1].to_int().to_int64()
      let b2 = data[p + 2].to_int().to_int64()
      let b3 = data[p + 3].to_int().to_int64()
      dec.pos = p + 4
      let f32bits = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
      let d = float32_to_double(f32bits)
      if dec.require_canonical {
        match double_to_float16_exact(d) {
          Some(_) => raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
          None => ()
        }
      }
      Float(d)
    }
    27 => {
      let p = dec.pos
      if dec.len - p < 8 {
        raise cbor_error(UnexpectedEof, p, 0L)
      }
      let data = dec.data
      let b0 = data[p].to_int().to_int64()
      let b1 = data[p + 1].to_int().to_int64()
      let b2 = data[p + 2].to_int().to_int64()
      let b3 = data[p + 3].to_int().to_int64()
      let b4 = data[p + 4].to_int().to_int64()
      let b5 = data[p + 5].to_int().to_int64()
      let b6 = data[p + 6].to_int().to_int64()
      let b7 = data[p + 7].to_int().to_int64()
      dec.pos = p + 8
      let f64bits = (b0 << 56) |
        (b1 << 48) |
        (b2 << 40) |
        (b3 << 32) |
        (b4 << 24) |
        (b5 << 16) |
        (b6 << 8) |
        b7
      let d = f64bits.reinterpret_as_double()
      if dec.require_canonical {
        match double_to_float32_exact(d) {
          Some(_) => raise cbor_error(NonCanonicalEncoding, start_pos, 0L)
          None => ()
        }
      }
      Float(d)
    }
    31 => raise cbor_error(UnexpectedBreak, start_pos, 0L)
    _ =>
      if ai < 20 {
        Simple(ai)
      } else {
        raise cbor_error(InvalidAdditionalInfo, start_pos, ai.to_int64())
      }
  }
}

///|
fn clamp_max_depth(d : Int32) -> Int32 {
  if d < 0 {
    0
  } else if d > max_safe_depth {
    max_safe_depth
  } else {
    d
  }
}

///|
/// Decode one item starting at `offset`; returns the value and the number
/// of bytes consumed from `offset`.
fn decode_internal(
  data : Bytes,
  offset : Int32,
  opts : DecodeOptions,
  canonical_mode : Int32,
  allow_trailing : Bool,
) -> (CborValue, Int32) raise CborError {
  let n = data.length()
  if offset < 0 || offset >= n {
    raise cbor_error(UnexpectedEof, if offset < 0 { 0 } else { offset }, 0L)
  }
  let dec = Decoder::{
    data,
    pos: offset,
    len: n,
    max_depth: clamp_max_depth(opts.max_depth),
    max_elements: opts.max_elements,
    reject_duplicate_keys: opts.reject_duplicate_keys,
    require_canonical: opts.require_canonical,
    canonical_mode,
  }
  let v = decode_item(dec, 0)
  if !allow_trailing && dec.pos != n {
    raise cbor_error(TrailingBytes, dec.pos, 0L)
  }
  (v, dec.pos - offset)
}

///|
/// Decode a single CBOR item from `data` with `opts`. Raises `CborError`
/// on malformed input, limit violations, or (when
/// `opts.allow_trailing_bytes` is false) trailing bytes.
pub fn decode(data : Bytes, opts : DecodeOptions) -> CborValue raise CborError {
  let (v, _) = decode_internal(data, 0, opts, 0, opts.allow_trailing_bytes)
  v
}

///|
/// Decode strictly enforcing a specific canonical map key ordering
/// (Core Deterministic or CTAP2).
pub fn decode_strict(
  data : Bytes,
  mode : SortMode,
) -> CborValue raise CborError {
  let cm = match mode {
    CoreDeterministic => 1
    Ctap2 => 2
    None => 0
  }
  let (v, _) = decode_internal(data, 0, DecodeOptions::strict(), cm, false)
  v
}

///|
/// Decode a single CBOR item from the start of `data`, returning the value
/// and bytes consumed. Trailing bytes are left unconsumed (ideal for CBOR
/// sequences and WebAuthn `attestedCredentialData`, where a `COSE_Key` is
/// followed by extensions).
pub fn decode_prefix(
  data : Bytes,
  opts : DecodeOptions,
) -> (CborValue, Int32) raise CborError {
  decode_internal(data, 0, opts, 0, true)
}

///|
/// Decode a single CBOR item starting at `offset`, returning the value and
/// bytes consumed from `offset`.
pub fn decode_prefix_at(
  data : Bytes,
  offset : Int32,
  opts : DecodeOptions,
) -> (CborValue, Int32) raise CborError {
  decode_internal(data, offset, opts, 0, true)
}

///|
/// Alias for `decode_prefix` (matching Go `fxamacker/cbor` `UnmarshalFirst`).
pub fn decode_first(
  data : Bytes,
  opts : DecodeOptions,
) -> (CborValue, Int32) raise CborError {
  decode_internal(data, 0, opts, 0, true)
}

///|
/// Decode with `DecodeOptions::default()`.
pub fn decode_default(data : Bytes) -> CborValue raise CborError {
  decode(data, DecodeOptions::default())
}

///|
/// Validate `data` as exactly one CBOR item under `opts`.
pub fn validate(data : Bytes, opts : DecodeOptions) -> Unit raise CborError {
  ignore(decode(data, opts))
}
