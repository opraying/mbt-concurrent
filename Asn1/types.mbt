/// Core ASN.1 types: errors, tags, limits, and X.509 structures.
/// Ported from AFK-surf/pion-packages `asn1` (MIT); see NOTICE.

///|
/// Category of an ASN.1 DER / PEM / X.509 failure.
#derive(Eq, @debug.Debug)
pub(all) enum Asn1ErrorKind {
  /// Input ended before a complete element could be read.
  UnexpectedEof
  /// Malformed identifier octet(s).
  InvalidTag
  /// Malformed length octets.
  InvalidLength
  /// BER indefinite length (`0x80`) in DER input.
  IndefiniteLength
  /// Non-canonical DER encoding (non-minimal length/integer, explicit
  /// default values, bad BIT STRING padding, ...).
  NonCanonical
  /// A different tag than the one required by the schema.
  UnexpectedTag
  /// Extra bytes after a complete value.
  TrailingBytes
  /// Integer (or arc) outside the target range.
  IntegerOverflow
  /// Invalid UTF-8 in a string value.
  InvalidUtf8
  /// Invalid character for the string type.
  InvalidString
  /// Malformed OBJECT IDENTIFIER.
  InvalidOid
  /// Malformed UTCTime/GeneralizedTime.
  InvalidTime
  /// Nesting deeper than the decode limit.
  DepthLimitExceeded
  /// Element count above the decode limit.
  ElementLimitExceeded
  /// Input size above the decode limit.
  SizeLimitExceeded
  /// Malformed PEM armour.
  InvalidPem
  /// Duplicate X.509 extension OID.
  DuplicateExtension
  /// Structurally invalid X.509 certificate.
  InvalidX509
  /// Invalid key structure (SPKI / algorithm identifier).
  InvalidKey
}

///|
/// The error raised by DER/PEM/X.509 decoding. `offset` is the byte
/// position related to the failure (absolute in the source buffer).
#derive(Eq, @debug.Debug)
pub(all) suberror Asn1Error {
  Asn1Error(kind~ : Asn1ErrorKind, offset~ : Int32, message~ : String)
}

///|
/// Human-readable message for this error.
pub fn Asn1Error::message(self : Asn1Error) -> String {
  let Asn1Error(kind~, offset~, message~) = self
  if message != "" {
    return message
  }
  match kind {
    UnexpectedEof => "unexpected EOF at offset \{offset}"
    InvalidTag => "invalid tag at offset \{offset}"
    InvalidLength => "invalid length at offset \{offset}"
    IndefiniteLength => "indefinite BER length rejected at offset \{offset}"
    NonCanonical => "non-canonical DER at offset \{offset}"
    UnexpectedTag => "unexpected tag at offset \{offset}"
    TrailingBytes => "trailing bytes at offset \{offset}"
    IntegerOverflow => "integer overflow at offset \{offset}"
    InvalidUtf8 => "invalid UTF-8 at offset \{offset}"
    InvalidString => "invalid string at offset \{offset}"
    InvalidOid => "invalid OID at offset \{offset}"
    InvalidTime => "invalid time at offset \{offset}"
    DepthLimitExceeded => "ASN.1 nesting depth limit exceeded"
    ElementLimitExceeded => "ASN.1 element limit exceeded"
    SizeLimitExceeded => "ASN.1 size limit exceeded"
    InvalidPem => "invalid PEM"
    DuplicateExtension => "duplicate X.509 extension OID"
    InvalidX509 => "invalid X.509 certificate"
    InvalidKey => "invalid key structure"
  }
}

///|
/// Stream the `Asn1Error` message into a logger.
pub impl Show for Asn1Error with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
/// Construct an `Asn1Error` without an explicit message.
fn asn1_error(kind : Asn1ErrorKind, offset : Int32) -> Asn1Error {
  Asn1Error(kind~, offset~, message="")
}

///|
/// Construct an `Asn1Error` with a message.
fn asn1_error_msg(
  kind : Asn1ErrorKind,
  offset : Int32,
  message : String,
) -> Asn1Error {
  Asn1Error(kind~, offset~, message~)
}

///|
/// ASN.1 tag class (top 2 bits of the identifier octet).
#derive(Eq, @debug.Debug)
pub(all) enum TagClass {
  Universal
  Application
  ContextSpecific
  Private
}

///|
/// Return the 2-bit class code (0..3).
pub fn TagClass::code(self : TagClass) -> Int32 {
  match self {
    Universal => 0
    Application => 1
    ContextSpecific => 2
    Private => 3
  }
}

///|
/// Decode a 2-bit class code (0..3) into a `TagClass`.
pub fn tag_class_from_code(code : Int32) -> TagClass {
  if code == 0 {
    Universal
  } else if code == 1 {
    Application
  } else if code == 2 {
    ContextSpecific
  } else {
    Private
  }
}

///|
/// Decoded ASN.1 tag.
#derive(Eq, @debug.Debug)
pub(all) struct Tag {
  tag_class : TagClass
  constructed : Bool
  number : Int32
}

///|
/// Construct a `Tag`.
pub fn Tag::new(
  tag_class : TagClass,
  constructed : Bool,
  number : Int32,
) -> Tag {
  { tag_class, constructed, number, }
}

///|
/// Construct a Universal primitive tag.
pub fn Tag::universal_primitive(number : Int32) -> Tag {
  { tag_class: Universal, constructed: false, number, }
}

///|
/// Construct a Universal constructed tag.
pub fn Tag::universal_constructed(number : Int32) -> Tag {
  { tag_class: Universal, constructed: true, number, }
}

///|
/// Construct a context-specific tag.
pub fn Tag::context(number : Int32, constructed : Bool) -> Tag {
  { tag_class: ContextSpecific, constructed, number, }
}

///|
/// Compare two `Tag` values for equality.
pub fn Tag::equals(self : Tag, other : Tag) -> Bool {
  self.number == other.number &&
  self.constructed == other.constructed &&
  self.tag_class.code() == other.tag_class.code()
}

///|
/// Universal tag number for BOOLEAN.
pub let tag_num_boolean : Int32 = 0x01

///|
/// Universal tag number for INTEGER.
pub let tag_num_integer : Int32 = 0x02

///|
/// Universal tag number for BIT STRING.
pub let tag_num_bit_string : Int32 = 0x03

///|
/// Universal tag number for OCTET STRING.
pub let tag_num_octet_string : Int32 = 0x04

///|
/// Universal tag number for NULL.
pub let tag_num_null : Int32 = 0x05

///|
/// Universal tag number for OBJECT IDENTIFIER.
pub let tag_num_oid : Int32 = 0x06

///|
/// Universal tag number for UTF8String.
pub let tag_num_utf8_string : Int32 = 0x0C

///|
/// Universal tag number for SEQUENCE.
pub let tag_num_sequence : Int32 = 0x10

///|
/// Universal tag number for SET.
pub let tag_num_set : Int32 = 0x11

///|
/// Universal tag number for PrintableString.
pub let tag_num_printable_string : Int32 = 0x13

///|
/// Universal tag number for IA5String.
pub let tag_num_ia5_string : Int32 = 0x16

///|
/// Universal tag number for UTCTime.
pub let tag_num_utc_time : Int32 = 0x17

///|
/// Universal tag number for GeneralizedTime.
pub let tag_num_generalized_time : Int32 = 0x18

///|
/// BOOLEAN tag.
pub let tag_boolean : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x01,
}

///|
/// INTEGER tag.
pub let tag_integer : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x02,
}

///|
/// BIT STRING tag.
pub let tag_bit_string : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x03,
}

///|
/// OCTET STRING tag.
pub let tag_octet_string : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x04,
}

///|
/// NULL tag.
pub let tag_null : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x05,
}

///|
/// OBJECT IDENTIFIER tag.
pub let tag_oid : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x06,
}

///|
/// UTF8String tag.
pub let tag_utf8_string : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x0C,
}

///|
/// SEQUENCE tag.
pub let tag_sequence : Tag = {
  tag_class: Universal,
  constructed: true,
  number: 0x10,
}

///|
/// SET tag.
pub let tag_set : Tag = {
  tag_class: Universal,
  constructed: true,
  number: 0x11,
}

///|
/// PrintableString tag.
pub let tag_printable_string : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x13,
}

///|
/// IA5String tag.
pub let tag_ia5_string : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x16,
}

///|
/// UTCTime tag.
pub let tag_utc_time : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x17,
}

///|
/// GeneralizedTime tag.
pub let tag_generalized_time : Tag = {
  tag_class: Universal,
  constructed: false,
  number: 0x18,
}

///|
/// Hard upper bound on decode nesting depth.
pub let max_safe_depth : Int32 = 2048

///|
/// Safety limits for DER/X.509 decoding.
pub(all) struct DecodeLimits {
  max_depth : Int32
  max_elements : Int32
  max_bytes : Int32
}

///|
/// Default hardened decode limits (depth 64, elements 65536, bytes 16 MiB).
pub fn DecodeLimits::default() -> DecodeLimits {
  { max_depth: 64, max_elements: 65536, max_bytes: 16777216, }
}

///|
/// Decoded TLV header pointing into an input buffer.
pub(all) struct DerHeader {
  tag : Tag
  tlv_start : Int32
  content_start : Int32
  content_len : Int32
  tlv_end : Int32
}

///|
/// Decoded BIT STRING value.
pub(all) struct BitString {
  unused_bits : Int32
  bytes : Bytes
}

///|
/// Parsed OBJECT IDENTIFIER. `arcs` saturates at `UInt64::MAX` on
/// overflow (the dotted `text` form remains exact).
pub(all) struct Oid {
  arcs : Array[UInt64]
  text : String
}

///|
/// Dotted-decimal string representation (e.g. `"1.2.840.113549.1.1.11"`).
pub fn Oid::to_string(self : Oid) -> String {
  self.text
}

///|
/// Decoded PEM block (RFC 7468).
pub(all) struct PemBlock {
  label : String
  data : Bytes
}

///|
/// ASN.1 AlgorithmIdentifier (RFC 5280 §4.1.1.2). `params_der` holds the
/// full DER TLV of the parameters when present; `curve_oid` is set when
/// the parameters are an OID (e.g. EC curves).
pub(all) struct AlgorithmIdentifier {
  oid : String
  params_der : Bytes?
  curve_oid : String?
}

///|
/// RFC 5280 SubjectPublicKeyInfo (SPKI).
pub(all) struct SubjectPublicKeyInfo {
  algorithm : AlgorithmIdentifier
  public_key : Bytes
  unused_bits : Int32
  raw : Bytes
}

///|
/// X.509 BasicConstraints extension (OID 2.5.29.19).
pub(all) struct BasicConstraints {
  is_ca : Bool
  path_len_constraint : Int32?
}

///|
/// X.509 KeyUsage extension bitmask (OID 2.5.29.15). Bit 0 = digital
/// signature, 1 = content commitment, 2 = key encipherment, 3 = data
/// encipherment, 4 = key agreement, 5 = key cert sign, 6 = CRL sign,
/// 7 = encipher only, 8 = decipher only.
pub(all) struct KeyUsage {
  bits : Int32
}

///|
/// Whether the digital-signature key-usage bit is set.
pub fn KeyUsage::digital_signature(self : KeyUsage) -> Bool {
  (self.bits & 1) != 0
}

///|
/// Whether the content-commitment key-usage bit is set.
pub fn KeyUsage::content_commitment(self : KeyUsage) -> Bool {
  (self.bits & 2) != 0
}

///|
/// Whether the key-encipherment key-usage bit is set.
pub fn KeyUsage::key_encipherment(self : KeyUsage) -> Bool {
  (self.bits & 4) != 0
}

///|
/// Whether the data-encipherment key-usage bit is set.
pub fn KeyUsage::data_encipherment(self : KeyUsage) -> Bool {
  (self.bits & 8) != 0
}

///|
/// Whether the key-agreement key-usage bit is set.
pub fn KeyUsage::key_agreement(self : KeyUsage) -> Bool {
  (self.bits & 16) != 0
}

///|
/// Whether the key-cert-sign key-usage bit is set.
pub fn KeyUsage::key_cert_sign(self : KeyUsage) -> Bool {
  (self.bits & 32) != 0
}

///|
/// Whether the CRL-sign key-usage bit is set.
pub fn KeyUsage::crl_sign(self : KeyUsage) -> Bool {
  (self.bits & 64) != 0
}

///|
/// Whether the encipher-only key-usage bit is set.
pub fn KeyUsage::encipher_only(self : KeyUsage) -> Bool {
  (self.bits & 128) != 0
}

///|
/// Whether the decipher-only key-usage bit is set.
pub fn KeyUsage::decipher_only(self : KeyUsage) -> Bool {
  (self.bits & 256) != 0
}

///|
/// X.509 AuthorityKeyIdentifier extension (OID 2.5.29.35), subset.
pub(all) struct AuthorityKeyIdentifier {
  key_id : Bytes?
  serial_number : Bytes?
}

///|
/// Raw X.509 extension.
pub(all) struct X509Extension {
  oid : String
  critical : Bool
  value : Bytes
}

///|
/// Parsed RFC 5280 X.509 certificate. `issuer_der`/`subject_der` hold
/// the full Name TLV bytes for byte-exact chain name comparison; `raw`
/// is the full certificate DER.
pub(all) struct X509Certificate {
  version : Int32
  serial_number : Bytes
  signature_algorithm : AlgorithmIdentifier
  issuer_der : Bytes
  not_before : Int64
  not_after : Int64
  subject_der : Bytes
  subject_public_key_info : SubjectPublicKeyInfo
  tbs_bytes : Bytes
  signature_bytes : Bytes
  extensions : Array[X509Extension]
  basic_constraints : BasicConstraints?
  key_usage : KeyUsage?
  subject_key_identifier : Bytes?
  authority_key_identifier : AuthorityKeyIdentifier?
  raw : Bytes
}
