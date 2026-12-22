/// X.509 certificate parsing (RFC 5280) plus AlgorithmIdentifier and
/// SPKI envelopes. Ported from AFK-surf/pion-packages `asn1` (MIT);
/// see NOTICE. Deviations: distinguished names are kept as raw DER
/// (no string decoding), SAN/EKU values stay raw in the extension
/// list, duplicate-extension detection is a linear scan, and hostname
/// verification / PKCS#8 are out of scope.

///|
/// Byte-range equality over one buffer.
fn bytes_slice_eq(
  data : Bytes,
  s1 : Int32,
  e1 : Int32,
  s2 : Int32,
  e2 : Int32,
) -> Bool {
  let len = e1 - s1
  if len != e2 - s2 {
    return false
  }
  let mut i = 0
  while i < len {
    if data[s1 + i] != data[s2 + i] {
      return false
    }
    i += 1
  }
  true
}

///|
fn parse_algorithm_identifier(
  r : DerReader,
) -> AlgorithmIdentifier raise Asn1Error {
  let seq = r.read_sequence()
  let oid = seq.read_oid_str()
  let mut params_der : Bytes? = None
  let mut curve_oid : String? = None
  if !seq.is_eof() {
    let h = seq.read_header()
    if h.tag.equals(tag_oid) {
      curve_oid = Some(
        decode_oid_str_slice(seq.data, h.content_start, h.content_len),
      )
    }
    params_der = Some(der_slice(seq.data, h.tlv_start, h.tlv_end))
    if !seq.is_eof() {
      raise asn1_error_msg(
        TrailingBytes,
        seq.pos(),
        "trailing bytes in AlgorithmIdentifier",
      )
    }
  }
  { oid, params_der, curve_oid, }
}

///|
/// Write an `AlgorithmIdentifier`; when `params_der` is set it is emitted
/// verbatim (full TLV), otherwise `curve_oid` (if any) is written as OID.
fn write_algorithm_identifier(
  w : DerWriter,
  alg : AlgorithmIdentifier,
) -> Unit raise Asn1Error {
  let inner = DerWriter::new()
  inner.write_oid_str(alg.oid)
  match alg.params_der {
    // params_der is already a full DER TLV (NULL or curve OID).
    Some(p) => inner.push_bytes(p)
    None =>
      match alg.curve_oid {
        Some(c) => inner.write_oid_str(c)
        None => ()
      }
  }
  w.write_sequence(inner.to_bytes())
}

///|
fn parse_spki_from_reader(
  r : DerReader,
) -> SubjectPublicKeyInfo raise Asn1Error {
  let raw_start = r.pos()
  let seq = r.read_sequence()
  let raw_end = r.pos()
  let alg = parse_algorithm_identifier(seq)
  let pk = seq.read_bit_string()
  if !seq.is_eof() {
    raise asn1_error_msg(TrailingBytes, seq.pos(), "trailing bytes in SPKI")
  }
  {
    algorithm: alg,
    public_key: pk.bytes,
    unused_bits: pk.unused_bits,
    raw: der_slice(r.data, raw_start, raw_end),
  }
}

///|
/// Parse a DER-encoded SubjectPublicKeyInfo (SPKI).
pub fn parse_spki_der(der : Bytes) -> SubjectPublicKeyInfo raise Asn1Error {
  let r = DerReader::make(der)
  let spki = parse_spki_from_reader(r)
  if !r.is_eof() {
    raise asn1_error_msg(TrailingBytes, r.pos(), "trailing bytes after SPKI")
  }
  spki
}

///|
/// Encode a `SubjectPublicKeyInfo` to DER bytes.
pub fn encode_spki_der(spki : SubjectPublicKeyInfo) -> Bytes raise Asn1Error {
  let inner = DerWriter::new()
  write_algorithm_identifier(inner, spki.algorithm)
  inner.write_bit_string(spki.unused_bits, spki.public_key)
  let out = DerWriter::new()
  out.write_sequence(inner.to_bytes())
  out.to_bytes()
}

///|
/// Parse a BasicConstraints extension value.
fn parse_basic_constraints(
  ext_bytes : Bytes,
) -> BasicConstraints raise Asn1Error {
  let r = DerReader::make(ext_bytes)
  let seq = r.read_sequence()
  if !r.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      r.pos(),
      "trailing bytes after BasicConstraints",
    )
  }
  let mut is_ca = false
  let mut path_len : Int32? = None
  if !seq.is_eof() {
    if seq.peek_tag().equals(tag_boolean) {
      let ca_off = seq.pos()
      is_ca = seq.read_bool()
      // X.690 §11.5: cA BOOLEAN DEFAULT FALSE must not be encoded when
      // FALSE in DER.
      if !is_ca {
        raise asn1_error_msg(
          NonCanonical,
          ca_off,
          "explicit default BasicConstraints.cA=FALSE is forbidden in DER",
        )
      }
    }
  }
  if !seq.is_eof() {
    let pl = seq.read_int64()
    if pl < 0L || pl > 2147483647L {
      raise asn1_error_msg(InvalidX509, seq.pos(), "invalid pathLenConstraint")
    }
    path_len = Some(pl.to_int())
  }
  if !seq.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      seq.pos(),
      "trailing bytes in BasicConstraints",
    )
  }
  { is_ca, path_len_constraint: path_len, }
}

///|
/// Parse a KeyUsage extension value.
fn parse_key_usage(ext_bytes : Bytes) -> KeyUsage raise Asn1Error {
  let r = DerReader::make(ext_bytes)
  let bs = r.read_bit_string()
  if !r.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      r.pos(),
      "trailing bytes after KeyUsage",
    )
  }
  // X.690 §11.2.2: named bit list must be non-empty and drop trailing
  // zero bits.
  let n = bs.bytes.length()
  if n == 0 {
    raise asn1_error_msg(NonCanonical, 0, "empty KeyUsage BIT STRING")
  }
  if (bs.bytes[n - 1].to_int() & (1 << bs.unused_bits)) == 0 {
    raise asn1_error_msg(
      NonCanonical,
      n - 1,
      "KeyUsage BIT STRING has trailing zero bits",
    )
  }
  // KeyUsage bits are numbered MSB-first from the first byte.
  let mut mask = 0
  let b0 = bs.bytes[0].to_int()
  let mut bit = 0
  while bit < 8 {
    if (b0 & (1 << (7 - bit))) != 0 {
      mask = mask | (1 << bit)
    }
    bit += 1
  }
  if n >= 2 {
    let b1 = bs.bytes[1].to_int()
    if (b1 & 0x80) != 0 {
      mask = mask | (1 << 8)
    }
  }
  { bits: mask, }
}

///|
/// Parse a SubjectKeyIdentifier extension value.
fn parse_ski(ext_bytes : Bytes) -> Bytes raise Asn1Error {
  let r = DerReader::make(ext_bytes)
  let b = r.read_octet_string()
  if !r.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      r.pos(),
      "trailing bytes after SubjectKeyIdentifier",
    )
  }
  b
}

///|
/// Parse an AuthorityKeyIdentifier extension value (subset: [0] key id,
/// [2] serial).
fn parse_aki(ext_bytes : Bytes) -> AuthorityKeyIdentifier raise Asn1Error {
  let r = DerReader::make(ext_bytes)
  let seq = r.read_sequence()
  if !r.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      r.pos(),
      "trailing bytes after AuthorityKeyIdentifier",
    )
  }
  let mut key_id : Bytes? = None
  let mut serial : Bytes? = None
  while !seq.is_eof() {
    let h = seq.read_header()
    if h.tag.tag_class == ContextSpecific {
      if h.tag.number == 0 && !h.tag.constructed {
        key_id = Some(der_slice(seq.data, h.content_start, h.tlv_end))
      } else if h.tag.number == 2 && !h.tag.constructed {
        serial = Some(der_slice(seq.data, h.content_start, h.tlv_end))
      }
    }
  }
  { key_id, serial_number: serial, }
}

///|
/// Parse a DER-encoded X.509 certificate with default `DecodeLimits`.
pub fn parse_x509_der(der : Bytes) -> X509Certificate raise Asn1Error {
  parse_x509_der_with_limits(der, DecodeLimits::default())
}

///|
/// Parse a DER-encoded X.509 certificate with explicit `DecodeLimits`.
pub fn parse_x509_der_with_limits(
  der : Bytes,
  limits : DecodeLimits,
) -> X509Certificate raise Asn1Error {
  if der.length() > limits.max_bytes {
    raise asn1_error_msg(
      SizeLimitExceeded,
      der.length(),
      "certificate exceeds size limit",
    )
  }
  let r = DerReader::make(der)
  let cert_seq = r.read_sequence()
  if !r.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      r.pos(),
      "trailing bytes after certificate",
    )
  }

  // 1. TBSCertificate
  let tbs_start = cert_seq.pos()
  let tbs = cert_seq.read_sequence()
  let tbs_end = cert_seq.pos()
  let tbs_bytes = der_slice(der, tbs_start, tbs_end)

  // version [0] EXPLICIT Version DEFAULT v1(0)
  let mut version = 1
  if !tbs.is_eof() {
    let t = tbs.peek_tag()
    if t.equals(Tag::context(0, true)) {
      let ver_off = tbs.pos()
      let ver_ctx = tbs.read_explicit_context(0)
      let v64 = ver_ctx.read_int64()
      if !ver_ctx.is_eof() {
        raise asn1_error_msg(
          TrailingBytes,
          ver_ctx.pos(),
          "trailing bytes in version",
        )
      }
      // X.690 §11.5: version DEFAULT v1(0) must not be explicit in DER.
      if v64 == 0L {
        raise asn1_error_msg(
          NonCanonical,
          ver_off,
          "explicit default X.509 version v1 is forbidden in DER",
        )
      }
      if v64 < 1L || v64 > 2L {
        raise asn1_error_msg(InvalidX509, ver_off, "unsupported X.509 version")
      }
      version = v64.to_int() + 1
    }
  }

  let serial_number = tbs.read_integer_bytes()
  // RFC 5280 §4.1.2.2: serialNumber MUST be a positive integer.
  if serial_number.length() == 0 || (serial_number[0].to_int() & 0x80) != 0 {
    raise asn1_error_msg(
      InvalidX509,
      tbs.pos(),
      "certificate serialNumber must not be negative",
    )
  }

  let inner_sig_start = tbs.pos()
  let sig_alg = parse_algorithm_identifier(tbs)
  let inner_sig_end = tbs.pos()

  let issuer_start = tbs.pos()
  ignore(tbs.read_sequence())
  let issuer_der = der_slice(der, issuer_start, tbs.pos())

  let val_seq = tbs.read_sequence()
  let not_before = val_seq.read_time()
  let not_after = val_seq.read_time()
  if !val_seq.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      val_seq.pos(),
      "trailing bytes in validity",
    )
  }
  let subject_start = tbs.pos()
  ignore(tbs.read_sequence())
  let subject_der = der_slice(der, subject_start, tbs.pos())
  let spki = parse_spki_from_reader(tbs)

  let extensions : Array[X509Extension] = []
  let mut basic_constraints : BasicConstraints? = None
  let mut key_usage : KeyUsage? = None
  let mut ski : Bytes? = None
  let mut aki : AuthorityKeyIdentifier? = None

  // Optional issuerUniqueID [1] / subjectUniqueID [2] (IMPLICIT BIT
  // STRING, primitive, v2+ only), validated in strict order.
  for uid_num in [1, 2] {
    if !tbs.is_eof() {
      let t = tbs.peek_tag()
      if t.tag_class == ContextSpecific && t.number == uid_num {
        if t.constructed {
          raise asn1_error_msg(
            UnexpectedTag,
            tbs.pos(),
            "uniqueID must be primitive IMPLICIT BIT STRING",
          )
        }
        if version < 2 {
          raise asn1_error_msg(
            InvalidX509,
            tbs.pos(),
            "uniqueIDs require X.509 v2 or v3",
          )
        }
        let h = tbs.read_header()
        ignore(
          validate_implicit_bit_string_slice(
            tbs.data,
            h.content_start,
            h.content_len,
          ),
        )
      }
    }
  }

  // Optional extensions [3] EXPLICIT SEQUENCE (v3 only).
  if !tbs.is_eof() {
    let t = tbs.peek_tag()
    if t.equals(Tag::context(3, true)) {
      if version < 3 {
        raise asn1_error_msg(
          InvalidX509,
          tbs.pos(),
          "extensions require X.509 v3",
        )
      }
      let ext_ctx = tbs.read_explicit_context(3)
      let ext_seq = ext_ctx.read_sequence()
      if !ext_ctx.is_eof() {
        raise asn1_error_msg(
          TrailingBytes,
          ext_ctx.pos(),
          "trailing bytes in extensions wrapper",
        )
      }
      // RFC 5280 §4.1: Extensions ::= SEQUENCE SIZE (1..MAX) OF Extension
      if ext_seq.is_eof() {
        raise asn1_error_msg(
          InvalidX509,
          ext_seq.pos(),
          "empty extensions SEQUENCE",
        )
      }
      let oid_starts : Array[Int32] = []
      let oid_ends : Array[Int32] = []
      while !ext_seq.is_eof() {
        let one = ext_seq.read_sequence()
        let oid_hdr = one.read_header()
        if !oid_hdr.tag.equals(tag_oid) {
          raise asn1_error_msg(
            UnexpectedTag,
            oid_hdr.tlv_start,
            "expected OBJECT IDENTIFIER",
          )
        }
        let os = oid_hdr.content_start
        let oe = oid_hdr.tlv_end
        let oid = decode_oid_str_slice(one.data, os, oid_hdr.content_len)
        // RFC 5280 §4.2: duplicate extension OIDs are rejected. (Linear
        // scan; certificate extension counts are small. Upstream uses a
        // hybrid hash table beyond 16 entries.)
        let mut ei = 0
        while ei < oid_starts.length() {
          if bytes_slice_eq(der, oid_starts[ei], oid_ends[ei], os, oe) {
            raise asn1_error_msg(
              DuplicateExtension,
              os,
              "duplicate X.509 extension OID: \{oid}",
            )
          }
          ei += 1
        }
        oid_starts.push(os)
        oid_ends.push(oe)
        let mut critical = false
        if !one.is_eof() && one.data[one.pos()].to_int() == 0x01 {
          let crit_off = one.pos()
          critical = one.read_bool()
          // X.690 §11.5: critical DEFAULT FALSE must not be explicit.
          if !critical {
            raise asn1_error_msg(
              NonCanonical,
              crit_off,
              "explicit default Extension.critical=FALSE is forbidden in DER",
            )
          }
        }
        let ext_val = one.read_octet_string()
        if !one.is_eof() {
          raise asn1_error_msg(
            TrailingBytes,
            one.pos(),
            "trailing bytes in extension",
          )
        }
        extensions.push({ oid, critical, value: ext_val, })
        if oid == oid_ext_basic_constraints {
          basic_constraints = Some(parse_basic_constraints(ext_val))
        } else if oid == oid_ext_key_usage {
          key_usage = Some(parse_key_usage(ext_val))
        } else if oid == oid_ext_ski {
          ski = Some(parse_ski(ext_val))
        } else if oid == oid_ext_aki {
          aki = Some(parse_aki(ext_val))
        }
      }
    }
  }

  if !tbs.is_eof() {
    raise asn1_error_msg(
      UnexpectedTag,
      tbs.pos(),
      "unexpected trailing element in TBSCertificate",
    )
  }

  // 2. signatureAlgorithm (RFC 5280 §4.1.1.2: MUST byte-match the TBS copy)
  let outer_sig_start = cert_seq.pos()
  ignore(parse_algorithm_identifier(cert_seq))
  let outer_sig_end = cert_seq.pos()
  if !bytes_slice_eq(
      der, inner_sig_start, inner_sig_end, outer_sig_start, outer_sig_end,
    ) {
    raise asn1_error_msg(
      InvalidX509,
      outer_sig_start,
      "inner and outer signature algorithm identifiers do not match",
    )
  }

  // 3. signatureValue (BIT STRING, unused bits must be 0)
  let sig_bs = cert_seq.read_bit_string()
  if sig_bs.unused_bits != 0 {
    raise asn1_error_msg(
      InvalidX509,
      cert_seq.pos(),
      "signatureValue BIT STRING must have unused_bits == 0",
    )
  }
  if !cert_seq.is_eof() {
    raise asn1_error_msg(
      TrailingBytes,
      cert_seq.pos(),
      "trailing bytes in certificate",
    )
  }

  {
    version,
    serial_number,
    signature_algorithm: sig_alg,
    issuer_der,
    not_before,
    not_after,
    subject_der,
    subject_public_key_info: spki,
    tbs_bytes,
    signature_bytes: sig_bs.bytes,
    extensions,
    basic_constraints,
    key_usage,
    subject_key_identifier: ski,
    authority_key_identifier: aki,
    raw: der_slice(der, 0, der.length()),
  }
}

///|
/// Parse a PEM-encoded X.509 certificate (`CERTIFICATE` label).
pub fn parse_x509_pem(pem : String) -> X509Certificate raise Asn1Error {
  let block = parse_pem(pem)
  if block.label != "CERTIFICATE" {
    raise asn1_error_msg(
      InvalidPem,
      0,
      "expected CERTIFICATE label, got \{block.label}",
    )
  }
  parse_x509_der(block.data)
}

///|
/// Parse a PEM certificate chain bundle (`CERTIFICATE` blocks).
pub fn parse_x509_pem_chain(
  pem : String,
) -> Array[X509Certificate] raise Asn1Error {
  let blocks = parse_pem_all(pem)
  let certs : Array[X509Certificate] = []
  let mut i = 0
  while i < blocks.length() {
    if blocks[i].label == "CERTIFICATE" {
      certs.push(parse_x509_der(blocks[i].data))
    }
    i += 1
  }
  if certs.length() == 0 {
    raise asn1_error_msg(InvalidPem, 0, "no CERTIFICATE blocks found")
  }
  certs
}
