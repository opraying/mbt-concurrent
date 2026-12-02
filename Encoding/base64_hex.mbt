/// - **Overlay**: builder-values — RFC 4648 `Base64`, URL-safe `Base64Url`, and hexadecimal `Hex` codecs over `moonbitlang/core/encoding`.

///|
/// Namespace for RFC 4648 standard Base64 encoding and decoding helpers.
pub(all) struct Base64 {}

///|
/// Namespace for URL-safe Base64 (RFC 4648 Section 5) encoding and decoding helpers.
pub(all) struct Base64Url {}

///|
/// Namespace for lowercase hexadecimal encoding, decoding, and random hex generation.
pub(all) struct Hex {}

///|
fn strip_crlf(input : StringView) -> String {
  let buf = StringBuilder()
  for ch in input {
    if ch != '\r' && ch != '\n' {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn is_ascii_ws(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n'
}

///|
fn is_std_base64_char(ch : Char) -> Bool {
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= 'a' && ch <= 'z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '+' ||
  ch == '/'
}

///|
fn is_url_base64_char(ch : Char) -> Bool {
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= 'a' && ch <= 'z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '-' ||
  ch == '_'
}

///|
fn std_base64_value(ch : Char) -> Int32 {
  if ch >= 'A' && ch <= 'Z' {
    ch.to_int() - 'A'.to_int()
  } else if ch >= 'a' && ch <= 'z' {
    ch.to_int() - 'a'.to_int() + 26
  } else if ch >= '0' && ch <= '9' {
    ch.to_int() - '0'.to_int() + 52
  } else if ch == '+' {
    62
  } else {
    63
  }
}

///|
/// Clear the unused low bits of the last sextet of a validated, padded,
/// standard-alphabet Base64 string. Effect's decoders (and the default
/// `loose` mode of `Uint8Array.fromBase64`) ignore those bits, so `"QR=="`
/// decodes like `"QQ=="`; the core decoder rejects them.
fn base64_clear_trailing_bits(padded : String) -> String {
  let len = padded.length()
  if len < 4 || padded.at(len - 1) != ('=' : Char).to_int().to_uint16() {
    return padded
  }
  let (idx, mask) = if padded.at(len - 2) == ('=' : Char).to_int().to_uint16() {
    (len - 3, 0x30)
  } else {
    (len - 2, 0x3C)
  }
  let ch = padded.get_char(idx).unwrap_or('A')
  let value = std_base64_value(ch)
  let canonical = value & mask
  if canonical == value {
    return padded
  }
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  padded[:idx].to_owned() +
  alphabet.get_char(canonical).unwrap_or('A').to_string() +
  padded[idx + 1:].to_owned()
}

///|
/// Sextet lookup tables for ASCII code units: -1 = not in the alphabet.
let base64_std_table : FixedArray[Int32] = FixedArray::makei(128, i => {
  base64_sextet(i, false)
})

///|
let base64_url_table : FixedArray[Int32] = FixedArray::makei(128, i => {
  base64_sextet(i, true)
})

///|
/// Sextet value of a Base64 (`url`: Base64Url) alphabet code unit, or -1.
fn base64_sextet(cu : Int32, url : Bool) -> Int32 {
  if cu >= 65 && cu <= 90 {
    cu - 65
  } else if cu >= 97 && cu <= 122 {
    cu - 71
  } else if cu >= 48 && cu <= 57 {
    cu + 4
  } else if cu == (if url { 45 } else { 43 }) {
    62
  } else if cu == (if url { 95 } else { 47 }) {
    63
  } else {
    -1
  }
}

///|
/// Single-pass decoder for valid input (CR/LF skipped, unused trailing bits
/// ignored as in Effect); `None` for anything the strict decoders reject, so
/// they can report the precise error. Avoids the intermediate stripped string
/// and `Array[Char]` copies (~20x faster on 1 MiB).
fn base64_fast_decode(
  input : StringView,
  url : Bool,
  padding_required : Bool,
) -> Bytes? {
  let n = input.length()
  let table = if url { base64_url_table } else { base64_std_table }
  let out = FixedArray::make(n / 4 * 3 + 3, b'\x00')
  let mut k = 0
  let mut acc = 0
  let mut bits = 0
  let mut data = 0
  let mut pad = 0
  for i in 0..<n {
    let cu = input.unsafe_get(i).to_int()
    if cu == 13 || cu == 10 {
      continue
    }
    if cu == 61 {
      pad += 1
      continue
    }
    if pad > 0 {
      return None
    }
    let v = if cu < 128 { table[cu] } else { -1 }
    if v < 0 {
      return None
    }
    acc = ((acc << 6) | v) & 0xFFFFFF
    bits += 6
    if bits >= 8 {
      bits -= 8
      out[k] = ((acc >> bits) & 0xFF).to_byte()
      k += 1
    }
    data += 1
  }
  let rem = data % 4
  let ok = match pad {
    0 => if padding_required { rem == 0 } else { rem != 1 }
    1 => rem == 3
    2 => rem == 2
    _ => false
  }
  if ok {
    Some(Bytes::makei(k, i => out[i]))
  } else {
    None
  }
}

///|
fn hex_nibble(cu : Int32) -> Int32 {
  if cu >= 48 && cu <= 57 {
    cu - 48
  } else if cu >= 97 && cu <= 102 {
    cu - 87
  } else if cu >= 65 && cu <= 70 {
    cu - 55
  } else {
    -1
  }
}

///|
/// Single-pass decoder for valid hex; `None` when `Hex::decode` must raise.
fn hex_fast_decode(input : StringView) -> Bytes? {
  let n = input.length()
  if n % 2 != 0 {
    return None
  }
  let out = FixedArray::make(n / 2, b'\x00')
  for i in 0..<(n / 2) {
    let hi = hex_nibble(input.unsafe_get(2 * i).to_int())
    let lo = hex_nibble(input.unsafe_get(2 * i + 1).to_int())
    if hi < 0 || lo < 0 {
      return None
    }
    out[i] = ((hi << 4) | lo).to_byte()
  }
  Some(Bytes::from_array(out))
}

///|
fn utf8_decode_or_encoding_err(
  bytes : BytesView,
  module_name : String,
) -> String raise EncodingError {
  @utf8.decode(bytes) catch {
    _ => raise EncodingError::decode(module_name~, "Invalid UTF-8 sequence")
  }
}

///|
/// Encode raw bytes as a padded RFC 4648 Base64 string.
pub fn Base64::encode(bytes : BytesView) -> String {
  @base64.encode(bytes, padding=true)
}

///|
/// Encode a UTF-8 string as a padded RFC 4648 Base64 string.
pub fn Base64::encode_string(text : StringView) -> String {
  @base64.encode(@utf8.encode(text), padding=true)
}

///|
/// Encode raw bytes as an unpadded RFC 4648 Base64 string.
pub fn Base64::encode_unpadded(bytes : BytesView) -> String {
  @base64.encode(bytes, padding=false)
}

///|
/// Encode a UTF-8 string as an unpadded RFC 4648 Base64 string.
pub fn Base64::encode_unpadded_string(text : StringView) -> String {
  @base64.encode(@utf8.encode(text), padding=false)
}

///|
/// Decode a standard padded RFC 4648 Base64 string (ignoring CR/LF) into bytes.
/// Like Effect, the unused low bits of the last character are ignored, so
/// `"QR=="` decodes like `"QQ=="`.
pub fn Base64::decode(input : StringView) -> Bytes raise EncodingError {
  if base64_fast_decode(input, false, true) is Some(bytes) {
    return bytes
  }
  // Invalid input: the slow path reports the precise error.
  let stripped = strip_crlf(input)
  let chars = stripped.to_array()
  let len = chars.length()
  if len % 4 != 0 {
    raise EncodingError::decode(
      module_name="Base64",
      "Length must be a multiple of 4, but is \{len}",
      offset=len,
    )
  }
  let mut pad_started = false
  for i in 0..<chars.length() {
    let ch = chars[i]
    if ch == '=' {
      if i < chars.length() - 2 ||
        (i == chars.length() - 2 && chars[chars.length() - 1] != '=') {
        raise EncodingError::decode(
          module_name="Base64",
          "Found a '=' character, but it is not at the end",
          offset=i,
        )
      }
      pad_started = true
    } else if pad_started || !is_std_base64_char(ch) {
      raise EncodingError::decode(
        module_name="Base64",
        "Invalid character '\{ch}'",
        offset=i,
      )
    }
  }
  @base64.decode(base64_clear_trailing_bits(stripped)) catch {
    _ =>
      raise EncodingError::decode(module_name="Base64", "Invalid Base64 input")
  }
}

///|
/// Decode a Base64 string leniently: accepts standard or URL-safe alphabets,
/// optional padding, and embedded ASCII whitespace. Unused low bits of the
/// last character are ignored, as in `Base64::decode`.
pub fn Base64::decode_lenient(input : StringView) -> Bytes raise EncodingError {
  let buf = StringBuilder()
  let mut count = 0
  let mut pad_count = 0
  let mut idx = 0
  for ch in input {
    if is_ascii_ws(ch) {
      idx += 1
      continue
    }
    if ch == '=' {
      pad_count += 1
      if pad_count > 2 {
        raise EncodingError::decode(
          module_name="Base64",
          "Too many '=' padding characters",
          offset=idx,
        )
      }
    } else {
      if pad_count > 0 {
        raise EncodingError::decode(
          module_name="Base64",
          "Unexpected character after '=' padding",
          offset=idx,
        )
      }
      if ch == '-' {
        buf.write_char('+')
        count += 1
      } else if ch == '_' {
        buf.write_char('/')
        count += 1
      } else if is_std_base64_char(ch) {
        buf.write_char(ch)
        count += 1
      } else {
        raise EncodingError::decode(
          module_name="Base64",
          "Invalid character '\{ch}'",
          offset=idx,
        )
      }
    }
    idx += 1
  }
  if pad_count > 0 && (count + pad_count) % 4 != 0 {
    raise EncodingError::decode(
      module_name="Base64",
      "Padded length must be a multiple of 4, but is \{count + pad_count}",
      offset=idx,
    )
  }
  let rem = count % 4
  if rem == 1 {
    raise EncodingError::decode(
      module_name="Base64",
      "Unpadded length cannot be 1 more than a multiple of 4",
      offset=idx,
    )
  }
  if rem == 2 {
    buf.write_string("==")
  } else if rem == 3 {
    buf.write_char('=')
  }
  let normalized = base64_clear_trailing_bits(buf.to_string())
  @base64.decode(normalized) catch {
    _ =>
      raise EncodingError::decode(module_name="Base64", "Invalid Base64 input")
  }
}

///|
/// Decode a standard padded RFC 4648 Base64 string into UTF-8 text.
pub fn Base64::decode_string(input : StringView) -> String raise EncodingError {
  let bytes = Base64::decode(input)
  utf8_decode_or_encoding_err(bytes, "Base64")
}

///|
fn std_to_url_base64(encoded : String) -> String {
  let buf = StringBuilder()
  for ch in encoded {
    if ch == '+' {
      buf.write_char('-')
    } else if ch == '/' {
      buf.write_char('_')
    } else {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
/// Encode raw bytes as an unpadded URL-safe Base64 string.
pub fn Base64Url::encode(bytes : BytesView) -> String {
  std_to_url_base64(@base64.encode(bytes, padding=false))
}

///|
/// Encode a UTF-8 string as an unpadded URL-safe Base64 string.
pub fn Base64Url::encode_string(text : StringView) -> String {
  std_to_url_base64(@base64.encode(@utf8.encode(text), padding=false))
}

///|
/// Encode raw bytes as a padded URL-safe Base64 string.
pub fn Base64Url::encode_padded(bytes : BytesView) -> String {
  std_to_url_base64(@base64.encode(bytes, padding=true))
}

///|
/// Encode a UTF-8 string as a padded URL-safe Base64 string.
pub fn Base64Url::encode_padded_string(text : StringView) -> String {
  std_to_url_base64(@base64.encode(@utf8.encode(text), padding=true))
}

///|
/// Decode a padded or unpadded URL-safe Base64 string into bytes. Unused low
/// bits of the last character are ignored, as in `Base64::decode`.
pub fn Base64Url::decode(input : StringView) -> Bytes raise EncodingError {
  if base64_fast_decode(input, true, false) is Some(bytes) {
    return bytes
  }
  // Invalid input: the slow path reports the precise error.
  let stripped = strip_crlf(input)
  let chars = stripped.to_array()
  let len = chars.length()
  let padded = len > 0 && chars[len - 1] == '='
  if padded {
    if len % 4 != 0 {
      raise EncodingError::decode(
        module_name="Base64Url",
        "Padded length should be a multiple of 4, but is \{len}",
        offset=len,
      )
    }
  } else if len % 4 == 1 {
    raise EncodingError::decode(
      module_name="Base64Url",
      "Unpadded length should not be 1 more than a multiple of 4, but is \{len}",
      offset=len,
    )
  }
  let buf = StringBuilder()
  let mut pad_count = 0
  let mut data_count = 0
  for i in 0..<len {
    let ch = chars[i]
    if ch == '=' {
      pad_count += 1
      if pad_count > 2 || i < len - 2 {
        raise EncodingError::decode(
          module_name="Base64Url",
          "Invalid '=' padding position",
          offset=i,
        )
      }
    } else {
      if pad_count > 0 {
        raise EncodingError::decode(
          module_name="Base64Url",
          "Unexpected character after '=' padding",
          offset=i,
        )
      }
      if !is_url_base64_char(ch) {
        raise EncodingError::decode(
          module_name="Base64Url",
          "Invalid Base64Url character '\{ch}'",
          offset=i,
        )
      }
      if ch == '-' {
        buf.write_char('+')
      } else if ch == '_' {
        buf.write_char('/')
      } else {
        buf.write_char(ch)
      }
      data_count += 1
    }
  }
  let rem = data_count % 4
  if rem == 1 {
    raise EncodingError::decode(
      module_name="Base64Url",
      "Invalid Base64Url length",
      offset=len,
    )
  }
  if pad_count > 0 &&
    (
      (data_count + pad_count) % 4 != 0 ||
      rem == 0 ||
      (rem == 2 && pad_count != 2) ||
      (rem == 3 && pad_count != 1)
    ) {
    raise EncodingError::decode(
      module_name="Base64Url",
      "Malformed Base64Url padding",
      offset=len,
    )
  }
  if rem == 2 {
    buf.write_string("==")
  } else if rem == 3 {
    buf.write_char('=')
  }
  @base64.decode(base64_clear_trailing_bits(buf.to_string())) catch {
    _ =>
      raise EncodingError::decode(
        module_name="Base64Url",
        "Invalid Base64Url input",
      )
  }
}

///|
/// Decode a padded or unpadded URL-safe Base64 string into UTF-8 text.
pub fn Base64Url::decode_string(
  input : StringView,
) -> String raise EncodingError {
  let bytes = Base64Url::decode(input)
  utf8_decode_or_encoding_err(bytes, "Base64Url")
}

///|
/// Encode raw bytes as a lowercase hexadecimal string.
pub fn Hex::encode(bytes : BytesView) -> String {
  @hex.encode(bytes)
}

///|
/// Encode a UTF-8 string as a lowercase hexadecimal string.
pub fn Hex::encode_string(text : StringView) -> String {
  @hex.encode(@utf8.encode(text))
}

///|
/// Decode a hexadecimal string (case-insensitive) into raw bytes.
pub fn Hex::decode(input : StringView) -> Bytes raise EncodingError {
  if hex_fast_decode(input) is Some(bytes) {
    return bytes
  }
  // Invalid input: the slow path reports the precise error.
  let chars = input.to_array()
  let len = chars.length()
  if len % 2 != 0 {
    raise EncodingError::decode(
      module_name="Hex",
      "Length must be a multiple of 2, but is \{len}",
      offset=len,
    )
  }
  for i in 0..<len {
    let ch = chars[i]
    let valid = (ch >= '0' && ch <= '9') ||
      (ch >= 'a' && ch <= 'f') ||
      (ch >= 'A' && ch <= 'F')
    if !valid {
      raise EncodingError::decode(
        module_name="Hex",
        "Invalid hex character '\{ch}'",
        offset=i,
      )
    }
  }
  @hex.decode(input) catch {
    _ => raise EncodingError::decode(module_name="Hex", "Invalid hex input")
  }
}

///|
/// Decode a hexadecimal string into UTF-8 text.
pub fn Hex::decode_string(input : StringView) -> String raise EncodingError {
  let bytes = Hex::decode(input)
  utf8_decode_or_encoding_err(bytes, "Hex")
}

///|
/// Generate a random lowercase hexadecimal string of `length` characters using
/// `@Concurrent.Random`.
pub fn Hex::random(length : Int32, rng? : @Concurrent.Random) -> String {
  if length <= 0 {
    return ""
  }
  let gen = match rng {
    Some(r) => r
    None => @Concurrent.Random::make()
  }
  let hex_digits : FixedArray[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let buf = StringBuilder()
  let mut remaining = length
  while remaining > 0 {
    let mut word = gen.next_u64()
    let take = if remaining >= 16 { 16 } else { remaining }
    for _ in 0..<take {
      let nibble = (word & 0xFUL).to_int()
      buf.write_char(hex_digits[nibble])
      word = word >> 4
    }
    remaining -= take
  }
  buf.to_string()
}
