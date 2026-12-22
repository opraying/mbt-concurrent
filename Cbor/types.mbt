/// Core CBOR data model, options, and error types (RFC 8949 + CTAP2).

///|
/// CBOR data-model value (RFC 8949 §3). `Negative(n)` represents `-1 - n`
/// with full `UInt64` precision, mirroring the `Unsigned` payload range.
pub(all) enum CborValue {
  Unsigned(UInt64)
  Negative(UInt64)
  Bytes(Bytes)
  Text(String)
  Array(Array[CborValue])
  Map(Array[(CborValue, CborValue)])
  Tag(UInt64, CborValue)
  Bool(Bool)
  Null
  Undefined
  Simple(Int32)
  Float(Double)
}

///|
/// Category of a CBOR encode/decode failure.
#derive(Eq, @debug.Debug)
pub(all) enum CborErrorKind {
  /// Input ended before a complete item could be read.
  UnexpectedEof
  /// Extra bytes remain after the decoded item.
  TrailingBytes
  /// Reserved or unsupported additional-information value.
  InvalidAdditionalInfo
  /// `break` (`0xFF`) where a value was expected.
  UnexpectedBreak
  /// Indefinite-length chunk of the wrong major type (or indefinite chunk).
  InvalidIndefiniteChunk
  /// Text string payload is not valid UTF-8.
  InvalidUtf8
  /// Simple value outside the encodable ranges.
  InvalidSimpleValue
  /// Nesting deeper than `DecodeOptions::max_depth`.
  MaxDepthExceeded
  /// Container longer than `DecodeOptions::max_elements`.
  MaxElementsExceeded
  /// Duplicate map key.
  DuplicateMapKey
  /// Non-canonical encoding while canonical mode was required.
  NonCanonicalEncoding
  /// Semantically unsupported value (e.g. invalid standard-tag content).
  UnsupportedValue
}

///|
/// The error raised by CBOR decoding and encoding. `offset` is the byte
/// position related to the failure; `value` carries the offending
/// additional-info code, simple value, or limit depending on `kind`.
#derive(Eq, @debug.Debug)
pub(all) suberror CborError {
  CborError(
    kind~ : CborErrorKind,
    offset~ : Int32,
    value~ : Int64,
    message~ : String,
  )
}

///|
/// Human-readable message for an error kind, mirroring the upstream wording.
pub fn CborError::message(self : CborError) -> String {
  let CborError(kind~, offset~, value~, message~) = self
  if message != "" {
    return message
  }
  match kind {
    UnexpectedEof => "cbor: unexpected EOF at offset \{offset}"
    TrailingBytes => "cbor: trailing bytes at offset \{offset}"
    InvalidAdditionalInfo =>
      "cbor: invalid additional info \{value} at offset \{offset}"
    UnexpectedBreak => "cbor: unexpected break code at offset \{offset}"
    InvalidIndefiniteChunk =>
      "cbor: invalid indefinite-length chunk at offset \{offset}"
    InvalidUtf8 => "cbor: invalid UTF-8 text string at offset \{offset}"
    InvalidSimpleValue => "cbor: invalid simple value \{value}"
    MaxDepthExceeded => "cbor: exceeded max nesting depth \{value}"
    MaxElementsExceeded => "cbor: exceeded max elements \{value}"
    DuplicateMapKey => "cbor: duplicate map key at offset \{offset}"
    NonCanonicalEncoding => "cbor: non-canonical encoding at offset \{offset}"
    UnsupportedValue => "cbor: unsupported value"
  }
}

///|
/// Stream the `CborError` message into a logger.
pub impl Show for CborError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
/// Construct a `CborError` without an explicit message.
fn cbor_error(kind : CborErrorKind, offset : Int32, value : Int64) -> CborError {
  CborError(kind~, offset~, value~, message="")
}

///|
/// Construct an `UnsupportedValue` error at `offset` with a message.
fn cbor_unsupported(offset : Int32, message : String) -> CborError {
  CborError(kind=UnsupportedValue, offset~, value=0L, message~)
}

///|
/// Decoder limits and strictness switches.
pub(all) struct DecodeOptions {
  max_depth : Int32
  max_elements : Int32
  reject_duplicate_keys : Bool
  require_canonical : Bool
  allow_trailing_bytes : Bool
}

///|
/// Lenient default options: depth 32, at most 131072 elements per
/// container, duplicate keys and non-canonical forms accepted.
pub fn DecodeOptions::default() -> DecodeOptions {
  {
    max_depth: 32,
    max_elements: 131072,
    reject_duplicate_keys: false,
    require_canonical: false,
    allow_trailing_bytes: false,
  }
}

///|
/// Strict options: duplicate keys rejected (O(n) hash detection) and
/// canonical encoding required (minimal heads, canonical NaN, no
/// indefinite lengths, ordered map keys).
pub fn DecodeOptions::strict() -> DecodeOptions {
  {
    max_depth: 32,
    max_elements: 131072,
    reject_duplicate_keys: true,
    require_canonical: true,
    allow_trailing_bytes: false,
  }
}

///|
/// Map key ordering applied by the encoder.
pub(all) enum SortMode {
  /// Preserve the order given by the caller.
  None
  /// RFC 8949 §4.2.1 Core Deterministic: bytewise lexicographic order of
  /// the encoded keys.
  CoreDeterministic
  /// RFC 7049 §3.9 / CTAP2 canonical: shorter encoded keys first, then
  /// bytewise lexicographic order.
  Ctap2
}

///|
/// Encoder switches: key ordering and shortest-form float selection.
pub(all) struct EncodeOptions {
  sort_mode : SortMode
  shortest_float : Bool
}

///|
/// Default encoder options: caller key order, shortest float form.
pub fn EncodeOptions::default() -> EncodeOptions {
  { sort_mode: None, shortest_float: true, }
}

///|
/// Core Deterministic encoder options (RFC 8949 §4.2).
pub fn EncodeOptions::deterministic() -> EncodeOptions {
  { sort_mode: CoreDeterministic, shortest_float: true, }
}

///|
/// CTAP2 canonical encoder options (as required by WebAuthn/CTAP2).
pub fn EncodeOptions::ctap2() -> EncodeOptions {
  { sort_mode: Ctap2, shortest_float: true, }
}

///|
/// Bytewise equality for two byte strings.
pub fn bytes_equal(a : Bytes, b : Bytes) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut i = 0
  while i < a.length() {
    if a[i] != b[i] {
      return false
    }
    i += 1
  }
  true
}

///|
/// Structural CBOR value equality for tests and map-key processing. All
/// NaN payloads compare equal; `-0.0` and `+0.0` remain distinct.
pub fn cbor_equals(lhs : CborValue, rhs : CborValue) -> Bool {
  match (lhs, rhs) {
    (Unsigned(a), Unsigned(b)) => a == b
    (Negative(a), Negative(b)) => a == b
    (Bytes(a), Bytes(b)) => bytes_equal(a, b)
    (Text(a), Text(b)) => a == b
    (Bool(a), Bool(b)) => a == b
    (Null, Null) => true
    (Undefined, Undefined) => true
    (Simple(a), Simple(b)) => a == b
    (Float(a), Float(b)) => {
      let ba = a.reinterpret_as_int64()
      let bb = b.reinterpret_as_int64()
      let exp_mask : Int64 = 0x7FF0000000000000L
      let frac_mask : Int64 = 0x000FFFFFFFFFFFFFL
      let a_nan = (ba & exp_mask) == exp_mask && (ba & frac_mask) != 0L
      let b_nan = (bb & exp_mask) == exp_mask && (bb & frac_mask) != 0L
      if a_nan && b_nan {
        true
      } else {
        ba == bb
      }
    }
    (Tag(ta, va), Tag(tb, vb)) => ta == tb && cbor_equals(va, vb)
    (Array(a), Array(b)) => {
      if a.length() != b.length() {
        return false
      }
      let mut i = 0
      while i < a.length() {
        if !cbor_equals(a[i], b[i]) {
          return false
        }
        i += 1
      }
      true
    }
    (Map(a), Map(b)) => {
      if a.length() != b.length() {
        return false
      }
      let mut i = 0
      while i < a.length() {
        let (ka, va) = a[i]
        let (kb, vb) = b[i]
        if !cbor_equals(ka, kb) || !cbor_equals(va, vb) {
          return false
        }
        i += 1
      }
      true
    }
    _ => false
  }
}
