/// OBJECT IDENTIFIER parsing, encoding, and formatting.
/// Ported from AFK-surf/pion-packages `asn1` (MIT); see NOTICE.
/// Deviation: dotted-string parsing rejects arcs above `UInt64::MAX`
/// (decoding still renders oversized arcs exactly via limb arithmetic,
/// with the `arcs` array saturating at `UInt64::MAX`).

///|
/// Well-known algorithm & curve OIDs.
pub let oid_rsa_encryption : String = "1.2.840.113549.1.1.1"

///|
/// Well-known OIDs (sha256WithRSAEncryption).
pub let oid_sha256_with_rsa : String = "1.2.840.113549.1.1.11"

///|
/// Well-known OIDs (sha384WithRSAEncryption).
pub let oid_sha384_with_rsa : String = "1.2.840.113549.1.1.12"

///|
/// Well-known OIDs (sha512WithRSAEncryption).
pub let oid_sha512_with_rsa : String = "1.2.840.113549.1.1.13"

///|
/// Well-known OIDs (id-ecPublicKey).
pub let oid_ec_public_key : String = "1.2.840.10045.2.1"

///|
/// Well-known OIDs (ecdsa-with-SHA256).
pub let oid_ecdsa_with_sha256 : String = "1.2.840.10045.4.3.2"

///|
/// Well-known OIDs (ecdsa-with-SHA384).
pub let oid_ecdsa_with_sha384 : String = "1.2.840.10045.4.3.3"

///|
/// Well-known OIDs (prime256v1).
pub let oid_secp256r1 : String = "1.2.840.10045.3.1.7"

///|
/// Well-known OIDs (secp384r1).
pub let oid_secp384r1 : String = "1.3.132.0.34"

///|
/// Well-known OIDs (Ed25519).
pub let oid_ed25519 : String = "1.3.101.112"

///|
/// Well-known OIDs (X25519).
pub let oid_x25519 : String = "1.3.101.110"

///|
/// Well-known DN attribute OIDs (CN).
pub let oid_cn : String = "2.5.4.3"

///|
/// Well-known DN attribute OIDs (C).
pub let oid_c : String = "2.5.4.6"

///|
/// Well-known DN attribute OIDs (L).
pub let oid_l : String = "2.5.4.7"

///|
/// Well-known DN attribute OIDs (ST).
pub let oid_st : String = "2.5.4.8"

///|
/// Well-known DN attribute OIDs (O).
pub let oid_o : String = "2.5.4.10"

///|
/// Well-known DN attribute OIDs (OU).
pub let oid_ou : String = "2.5.4.11"

///|
/// Well-known extension OIDs (subjectKeyIdentifier).
pub let oid_ext_ski : String = "2.5.29.14"

///|
/// Well-known extension OIDs (keyUsage).
pub let oid_ext_key_usage : String = "2.5.29.15"

///|
/// Well-known extension OIDs (subjectAltName).
pub let oid_ext_san : String = "2.5.29.17"

///|
/// Well-known extension OIDs (basicConstraints).
pub let oid_ext_basic_constraints : String = "2.5.29.19"

///|
/// Well-known extension OIDs (authorityKeyIdentifier).
pub let oid_ext_aki : String = "2.5.29.35"

///|
/// Well-known extension OIDs (extKeyUsage).
pub let oid_ext_ext_key_usage : String = "2.5.29.37"

///|
/// Fast zero-allocation lookup for common X.509 OID DER content slices.
pub fn fast_oid_str_from_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
) -> String? {
  if len == 3 {
    let b0 = data[start].to_int()
    let b1 = data[start + 1].to_int()
    let b2 = data[start + 2].to_int()
    if b0 == 0x55 {
      if b1 == 0x04 {
        if b2 == 3 {
          return Some(oid_cn)
        } else if b2 == 6 {
          return Some(oid_c)
        } else if b2 == 7 {
          return Some(oid_l)
        } else if b2 == 8 {
          return Some(oid_st)
        } else if b2 == 10 {
          return Some(oid_o)
        } else if b2 == 11 {
          return Some(oid_ou)
        }
      } else if b1 == 0x1D {
        if b2 == 14 {
          return Some(oid_ext_ski)
        } else if b2 == 15 {
          return Some(oid_ext_key_usage)
        } else if b2 == 17 {
          return Some(oid_ext_san)
        } else if b2 == 19 {
          return Some(oid_ext_basic_constraints)
        } else if b2 == 35 {
          return Some(oid_ext_aki)
        } else if b2 == 37 {
          return Some(oid_ext_ext_key_usage)
        }
      }
    } else if b0 == 0x2B && b1 == 0x65 {
      if b2 == 112 {
        return Some(oid_ed25519)
      } else if b2 == 110 {
        return Some(oid_x25519)
      }
    }
    return None
  }
  if len == 5 {
    if data[start].to_int() == 0x2B &&
      data[start + 1].to_int() == 0x81 &&
      data[start + 2].to_int() == 0x04 &&
      data[start + 3].to_int() == 0x00 &&
      data[start + 4].to_int() == 0x22 {
      return Some(oid_secp384r1)
    }
    return None
  }
  if len == 7 {
    if data[start].to_int() == 0x2A &&
      data[start + 1].to_int() == 0x86 &&
      data[start + 2].to_int() == 0x48 &&
      data[start + 3].to_int() == 0xCE &&
      data[start + 4].to_int() == 0x3D &&
      data[start + 5].to_int() == 0x02 &&
      data[start + 6].to_int() == 0x01 {
      return Some(oid_ec_public_key)
    }
    return None
  }
  if len == 8 {
    if data[start].to_int() == 0x2A &&
      data[start + 1].to_int() == 0x86 &&
      data[start + 2].to_int() == 0x48 &&
      data[start + 3].to_int() == 0xCE &&
      data[start + 4].to_int() == 0x3D {
      let b5 = data[start + 5].to_int()
      let b6 = data[start + 6].to_int()
      let b7 = data[start + 7].to_int()
      if b5 == 0x03 && b6 == 0x01 && b7 == 0x07 {
        return Some(oid_secp256r1)
      }
      if b5 == 0x04 && b6 == 0x03 {
        if b7 == 0x02 {
          return Some(oid_ecdsa_with_sha256)
        } else if b7 == 0x03 {
          return Some(oid_ecdsa_with_sha384)
        }
      }
    }
    return None
  }
  if len == 9 {
    if data[start].to_int() == 0x2A &&
      data[start + 1].to_int() == 0x86 &&
      data[start + 2].to_int() == 0x48 &&
      data[start + 3].to_int() == 0x86 &&
      data[start + 4].to_int() == 0xF7 &&
      data[start + 5].to_int() == 0x0D &&
      data[start + 6].to_int() == 0x01 &&
      data[start + 7].to_int() == 0x01 {
      let b8 = data[start + 8].to_int()
      if b8 == 1 {
        return Some(oid_rsa_encryption)
      } else if b8 == 11 {
        return Some(oid_sha256_with_rsa)
      } else if b8 == 12 {
        return Some(oid_sha384_with_rsa)
      } else if b8 == 13 {
        return Some(oid_sha512_with_rsa)
      }
    }
    return None
  }
  None
}

///|
/// Append a decimal `UInt64` to `buf` (ASCII bytes).
fn oid_write_u64(buf : Buffer, v : UInt64) -> Unit {
  if v < 10UL {
    buf.write_byte((48 + v.to_int()).to_byte())
    return ()
  }
  let digs : Array[Int32] = []
  let mut x = v
  while x > 0UL {
    digs.push((x % 10UL).to_int())
    x = x / 10UL
  }
  let mut i = digs.length() - 1
  while i >= 0 {
    buf.write_byte((48 + digs[i]).to_byte())
    i -= 1
  }
}

///|
/// Append a big-endian base-128 subidentifier (with optional -80 for
/// the combined first subidentifiers) as decimal into `buf`, using
/// base-1e9 limbs so oversized arcs render exactly.
fn oid_write_big_subid(
  buf : Buffer,
  data : Bytes,
  sub_start : Int32,
  sub_end : Int32,
  sub80 : Bool,
) -> Unit {
  let limbs : Array[Int64] = [0L]
  let mut i = sub_start
  while i < sub_end {
    let chunk = (data[i].to_int() & 0x7F).to_int64()
    let mut carry = chunk
    let mut j = 0
    while j < limbs.length() {
      let t = limbs[j] * 128L + carry
      limbs[j] = t % 1000000000L
      carry = t / 1000000000L
      j += 1
    }
    if carry > 0L {
      limbs.push(carry)
    }
    i += 1
  }
  if sub80 {
    let mut borrow = 80L
    let mut j = 0
    while borrow > 0L && j < limbs.length() {
      if limbs[j] >= borrow {
        limbs[j] -= borrow
        borrow = 0L
      } else {
        limbs[j] = limbs[j] + 1000000000L - borrow
        borrow = 1L
      }
      j += 1
    }
    while limbs.length() > 1 && limbs[limbs.length() - 1] == 0L {
      ignore(limbs.pop())
    }
  }
  let top = limbs.length() - 1
  oid_write_u64(buf, limbs[top].reinterpret_as_uint64())
  let mut k = top - 1
  while k >= 0 {
    let mut x = limbs[k].to_int()
    let digs : Array[Int32] = []
    let mut d = 0
    while d < 9 {
      digs.push(x % 10)
      x /= 10
      d += 1
    }
    let mut di = 8
    while di >= 0 {
      buf.write_byte((48 + digs[di]).to_byte())
      di -= 1
    }
    k -= 1
  }
}

///|
/// Decode strict DER OID content slice `[start, start + len)` into an
/// `Oid` (supports >64-bit arcs in `text`; `arcs` saturates).
pub fn decode_oid_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
) -> Oid raise Asn1Error {
  if len <= 0 {
    raise asn1_error_msg(InvalidOid, start, "empty OID content")
  }
  let end = start + len
  let arcs : Array[UInt64] = []
  let buf = Buffer()
  let mut i = start
  let mut first_sub = true
  while i < end {
    let sub_start = i
    let b0 = data[i].to_int()
    if b0 == 0x80 {
      raise asn1_error_msg(
        InvalidOid,
        sub_start,
        "non-minimal OID subidentifier (leading 0x80)",
      )
    }
    let mut acc = 0UL
    let mut overflow = false
    let mut cont = true
    while cont {
      if i >= end {
        raise asn1_error_msg(
          InvalidOid,
          sub_start,
          "truncated OID subidentifier",
        )
      }
      let b = data[i].to_int()
      i += 1
      if i - sub_start > 64 {
        raise asn1_error_msg(
          InvalidOid,
          sub_start,
          "OID subidentifier exceeds 64 bytes",
        )
      }
      if !overflow {
        if acc > 18446744073709551615UL >> 7 {
          overflow = true
        } else {
          acc = (acc << 7) | (b & 0x7F).to_int64().reinterpret_as_uint64()
        }
      }
      cont = (b & 0x80) != 0
    }
    if first_sub {
      first_sub = false
      if overflow {
        arcs.push(2UL)
        arcs.push(18446744073709551615UL)
        buf.write_bytesview(@utf8.encode("2.")[:])
        oid_write_big_subid(buf, data, sub_start, i, true)
      } else if acc < 40UL {
        arcs.push(0UL)
        arcs.push(acc)
        buf.write_bytesview(@utf8.encode("0.")[:])
        oid_write_u64(buf, acc)
      } else if acc < 80UL {
        arcs.push(1UL)
        arcs.push(acc - 40UL)
        buf.write_bytesview(@utf8.encode("1.")[:])
        oid_write_u64(buf, acc - 40UL)
      } else {
        arcs.push(2UL)
        arcs.push(acc - 80UL)
        buf.write_bytesview(@utf8.encode("2.")[:])
        oid_write_u64(buf, acc - 80UL)
      }
    } else {
      arcs.push(if overflow { 18446744073709551615UL } else { acc })
      buf.write_byte((46).to_byte())
      if overflow {
        oid_write_big_subid(buf, data, sub_start, i, false)
      } else {
        oid_write_u64(buf, acc)
      }
    }
  }
  { arcs, text: @utf8.decode_lossy(buf.to_bytes()[:]), }
}

///|
/// Decode strict DER OID content bytes into an `Oid`.
pub fn decode_oid_bytes(raw : Bytes) -> Oid raise Asn1Error {
  decode_oid_slice(raw, 0, raw.length())
}

///|
/// Decode strict DER OID content slice into its dotted string.
pub fn decode_oid_str_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
) -> String raise Asn1Error {
  match fast_oid_str_from_slice(data, start, len) {
    Some(s) => s
    None => decode_oid_slice(data, start, len).text
  }
}

///|
/// Parse a dotted-decimal OID string into an `Oid`. Arcs above
/// `UInt64::MAX` are rejected (deviation from upstream bignum arcs).
pub fn parse_oid_str(s : String) -> Oid raise Asn1Error {
  let b = @utf8.encode(s)
  let n = b.length()
  if n == 0 {
    raise asn1_error_msg(InvalidOid, 0, "empty OID string")
  }
  let arcs : Array[UInt64] = []
  let mut arc_count = 0
  let mut first_arc = 0UL
  let mut i = 0
  while i < n {
    let start = i
    let mut acc = 0UL
    let mut digits = 0
    while i < n && b[i].to_int() != 46 {
      let c = b[i].to_int()
      if c < 48 || c > 57 {
        raise asn1_error_msg(InvalidOid, i, "non-digit in OID")
      }
      if digits == 1 && acc == 0UL {
        raise asn1_error_msg(InvalidOid, start, "leading zero in OID arc")
      }
      digits += 1
      if digits > 20 {
        raise asn1_error_msg(IntegerOverflow, start, "OID arc exceeds UInt64")
      }
      let d = (c - 48).to_int64().reinterpret_as_uint64()
      if acc > (18446744073709551615UL - d) / 10UL {
        raise asn1_error_msg(IntegerOverflow, start, "OID arc exceeds UInt64")
      }
      acc = acc * 10UL + d
      i += 1
    }
    if digits == 0 {
      raise asn1_error_msg(InvalidOid, start, "empty OID arc")
    }
    if arc_count == 0 {
      if acc > 2UL {
        raise asn1_error_msg(InvalidOid, 0, "first OID arc must be 0, 1, or 2")
      }
      first_arc = acc
    } else if arc_count == 1 {
      if first_arc < 2UL && acc >= 40UL {
        raise asn1_error_msg(
          InvalidOid,
          0,
          "second OID arc must be < 40 when first < 2",
        )
      }
    }
    arcs.push(acc)
    arc_count += 1
    if i < n {
      i += 1
      if i == n {
        raise asn1_error_msg(InvalidOid, i, "trailing dot in OID")
      }
    }
  }
  if arc_count < 2 {
    raise asn1_error_msg(InvalidOid, 0, "OID must have at least 2 arcs")
  }
  { arcs, text: s, }
}

///|
/// Append one base-128 subidentifier to `out`.
fn encode_subid(v : UInt64, out : Buffer) -> Unit {
  if v < 128UL {
    out.write_byte(v.to_int().to_byte())
    return ()
  }
  let tmp : Array[Byte] = []
  let mut x = v
  while x > 0UL {
    tmp.push((x & 0x7FUL).to_int().to_byte())
    x = x >> 7
  }
  let mut i = tmp.length() - 1
  while i >= 0 {
    let b = tmp[i].to_int()
    out.write_byte((if i > 0 { b | 0x80 } else { b }).to_byte())
    i -= 1
  }
}

///|
/// Encode an `Oid` to DER content bytes (minimal base-128 arcs).
pub fn encode_oid_bytes(oid : Oid) -> Bytes raise Asn1Error {
  if oid.arcs.length() < 2 {
    raise asn1_error_msg(InvalidOid, 0, "OID must have at least 2 arcs")
  }
  let first = oid.arcs[0]
  let second = oid.arcs[1]
  if first > 2UL || (first < 2UL && second >= 40UL) {
    raise asn1_error_msg(InvalidOid, 0, "invalid first OID arcs")
  }
  let out = Buffer()
  encode_subid(40UL * first + second, out)
  let mut i = 2
  while i < oid.arcs.length() {
    encode_subid(oid.arcs[i], out)
    i += 1
  }
  out.to_bytes()
}
