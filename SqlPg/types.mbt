/// - **Overlay**: sum-view — PostgreSQL type OIDs and the text/binary codecs between wire values and `@Sql.SqlValue`.

///|
/// Well-known type OIDs (pg_type).
pub const OID_BOOL : Int32 = 16

///|
pub const OID_BYTEA : Int32 = 17

///|
pub const OID_NAME : Int32 = 19

///|
pub const OID_INT8 : Int32 = 20

///|
pub const OID_INT2 : Int32 = 21

///|
pub const OID_INT4 : Int32 = 23

///|
pub const OID_TEXT : Int32 = 25

///|
pub const OID_OID : Int32 = 26

///|
pub const OID_JSON : Int32 = 114

///|
pub const OID_FLOAT4 : Int32 = 700

///|
pub const OID_FLOAT8 : Int32 = 701

///|
pub const OID_BPCHAR : Int32 = 1042

///|
pub const OID_VARCHAR : Int32 = 1043

///|
pub const OID_DATE : Int32 = 1082

///|
pub const OID_TIME : Int32 = 1083

///|
pub const OID_TIMESTAMP : Int32 = 1114

///|
pub const OID_TIMESTAMPTZ : Int32 = 1184

///|
pub const OID_NUMERIC : Int32 = 1700

///|
pub const OID_UUID : Int32 = 2950

///|
pub const OID_JSONB : Int32 = 3802

///|
/// The element OID of a supported array type OID, if it is one.
pub fn array_element_oid(oid : Int32) -> Int32? {
  match oid {
    1000 => Some(OID_BOOL)
    1001 => Some(OID_BYTEA)
    1003 => Some(OID_NAME)
    1005 => Some(OID_INT2)
    1007 => Some(OID_INT4)
    1009 => Some(OID_TEXT)
    1014 => Some(OID_BPCHAR)
    1015 => Some(OID_VARCHAR)
    1016 => Some(OID_INT8)
    1021 => Some(OID_FLOAT4)
    1022 => Some(OID_FLOAT8)
    1028 => Some(OID_OID)
    199 => Some(OID_JSON)
    3807 => Some(OID_JSONB)
    1182 => Some(OID_DATE)
    1183 => Some(OID_TIME)
    1115 => Some(OID_TIMESTAMP)
    1185 => Some(OID_TIMESTAMPTZ)
    1231 => Some(OID_NUMERIC)
    2951 => Some(OID_UUID)
    _ => None
  }
}

///|
/// The result format requested for a column type: 1 (binary) for types with a binary
/// decoder whose text form carries no extra fidelity, else 0 (text). float4 stays
/// text, so values keep PostgreSQL's shortest decimal form.
pub fn preferred_format(oid : Int32) -> Int32 {
  match oid {
    OID_BOOL
    | OID_BYTEA
    | OID_INT8
    | OID_INT2
    | OID_INT4
    | OID_OID
    | OID_FLOAT8
    | OID_TEXT
    | OID_VARCHAR
    | OID_BPCHAR
    | OID_NAME
    | OID_UUID
    | OID_JSON
    | OID_JSONB
    | OID_DATE
    | OID_TIME
    | OID_TIMESTAMP
    | OID_TIMESTAMPTZ
    | OID_NUMERIC => 1
    _ =>
      match array_element_oid(oid) {
        Some(e) if e != OID_FLOAT4 => 1
        _ => 0
      }
  }
}

///|
fn decode_error(message : String) -> @Sql.SqlError {
  @Sql.SqlError::make(
    UnknownError(@Sql.SqlErrorInfo::make(message~, operation="decode")),
  )
}

///|
/// Days between 1970-01-01 and 2000-01-01 (the PostgreSQL epoch).
let pg_epoch_days : Int32 = 10957

///|
/// Microseconds between the Unix and PostgreSQL epochs.
let pg_epoch_micros : Int64 = 946684800000000L

///|
fn hex_digit(c : Int32) -> Int32 {
  if c >= '0' && c <= '9' {
    c - '0'
  } else if c >= 'a' && c <= 'f' {
    c - 'a' + 10
  } else if c >= 'A' && c <= 'F' {
    c - 'A' + 10
  } else {
    -1
  }
}

///|
/// Decodes the bytea text forms: hex (`\x0102`) and the legacy escape format.
pub fn decode_bytea_text(s : String) -> Bytes raise @Sql.SqlError {
  let buf = @buffer.Buffer()
  if s.has_prefix("\\x") {
    let n = s.length()
    if (n - 2) % 2 != 0 {
      raise decode_error("invalid bytea hex")
    }
    let mut i = 2
    while i < n {
      let hi = hex_digit(s.code_unit_at(i).to_int())
      let lo = hex_digit(s.code_unit_at(i + 1).to_int())
      if hi < 0 || lo < 0 {
        raise decode_error("invalid bytea hex")
      }
      buf.write_byte((hi * 16 + lo).to_byte())
      i += 2
    }
  } else {
    let bytes = @utf8.encode(s)
    let n = bytes.length()
    let mut i = 0
    while i < n {
      let b = bytes[i]
      if b == b'\\' {
        if i + 1 < n && bytes[i + 1] == b'\\' {
          buf.write_byte(b'\\')
          i += 2
        } else if i + 3 < n {
          let v = (bytes[i + 1].to_int() - '0') * 64 +
            (bytes[i + 2].to_int() - '0') * 8 +
            (bytes[i + 3].to_int() - '0')
          buf.write_byte(v.to_byte())
          i += 4
        } else {
          raise decode_error("invalid bytea escape")
        }
      } else {
        buf.write_byte(b)
        i += 1
      }
    }
  }
  buf.to_bytes()
}

///|
fn parse_float_text(s : String) -> Double raise @Sql.SqlError {
  match s {
    "NaN" => @double.not_a_number
    "Infinity" => @double.infinity
    "-Infinity" => @double.neg_infinity
    _ =>
      @string.parse_double(s) catch {
        _ => raise decode_error("invalid float: " + s)
      }
  }
}

///|
fn parse_int_text(s : String) -> Int64 raise @Sql.SqlError {
  @string.parse_int64(s) catch {
    _ => raise decode_error("invalid integer: " + s)
  }
}

///|
/// Decodes a text-format value of type `oid`. Unknown types decode as `Text`.
pub fn decode_text(
  oid : Int32,
  s : String,
) -> @Sql.SqlValue raise @Sql.SqlError {
  match oid {
    OID_BOOL => Bool(s == "t")
    OID_INT2 | OID_INT4 | OID_INT8 | OID_OID => Int(parse_int_text(s))
    OID_FLOAT4 | OID_FLOAT8 => Double(parse_float_text(s))
    OID_NUMERIC => Numeric(s)
    OID_BYTEA => Bytes(decode_bytea_text(s))
    OID_UUID => Uuid(s)
    OID_JSON | OID_JSONB =>
      Json(@json.parse(s) catch { _ => raise decode_error("invalid json") })
    OID_DATE =>
      match s {
        "infinity" => Date(@int.MAX_VALUE)
        "-infinity" => Date(@int.MIN_VALUE)
        _ =>
          match @Sql.parse_date(s) {
            Some(d) => Date(d)
            None => raise decode_error("invalid date: " + s)
          }
      }
    OID_TIME =>
      match @Sql.parse_time(s) {
        Some(t) => Time(t)
        None => raise decode_error("invalid time: " + s)
      }
    OID_TIMESTAMP | OID_TIMESTAMPTZ => {
      let micros = match s {
        "infinity" => @int64.MAX_VALUE
        "-infinity" => @int64.MIN_VALUE
        _ =>
          match @Sql.parse_timestamp(s) {
            Some(t) => t
            None => raise decode_error("invalid timestamp: " + s)
          }
      }
      if oid == OID_TIMESTAMP {
        Timestamp(micros)
      } else {
        Timestamptz(micros)
      }
    }
    _ =>
      match array_element_oid(oid) {
        Some(elem) => Array(parse_text_array(elem, s))
        None => Text(s)
      }
  }
}

///|
/// Parses a text-format array literal (`{1,NULL,"a,b"}`, nested dimensions, and an
/// optional `[l:u]=` bounds prefix) with comma delimiters.
pub fn parse_text_array(
  elem : Int32,
  s : String,
) -> Array[@Sql.SqlValue] raise @Sql.SqlError {
  let chars = s.to_array()
  let n = chars.length()
  let mut i = 0
  if n > 0 && chars[0] == '[' {
    while i < n && chars[i] != '=' {
      i += 1
    }
    i += 1
  }
  fn parse_level(
    start : Int32,
  ) -> (Array[@Sql.SqlValue], Int32) raise @Sql.SqlError {
    if start >= n || chars[start] != '{' {
      raise decode_error("invalid array literal")
    }
    let out : Array[@Sql.SqlValue] = []
    let mut j = start + 1
    if j < n && chars[j] == '}' {
      return (out, j + 1)
    }
    while j < n {
      if chars[j] == '{' {
        let (sub, next) = parse_level(j)
        out.push(Array(sub))
        j = next
      } else if chars[j] == '"' {
        let sb = StringBuilder()
        j += 1
        while j < n && chars[j] != '"' {
          if chars[j] == '\\' && j + 1 < n {
            j += 1
          }
          sb.write_char(chars[j])
          j += 1
        }
        if j >= n {
          raise decode_error("unterminated array string")
        }
        j += 1
        out.push(decode_text(elem, sb.to_string()))
      } else {
        let sb = StringBuilder()
        while j < n && chars[j] != ',' && chars[j] != '}' {
          sb.write_char(chars[j])
          j += 1
        }
        let raw = sb.to_string().trim(chars=" ").to_owned()
        out.push(if raw == "NULL" { Null } else { decode_text(elem, raw) })
      }
      if j >= n {
        raise decode_error("unterminated array literal")
      }
      if chars[j] == ',' {
        j += 1
      } else if chars[j] == '}' {
        return (out, j + 1)
      } else {
        raise decode_error("invalid array literal")
      }
    }
    raise decode_error("unterminated array literal")
  }

  let (values, _) = parse_level(i)
  values
}

///|
fn be_int(b : BytesView, off : Int32, len : Int32) -> Int64 {
  let mut v = 0L
  for k in 0..<len {
    v = (v << 8) | b[off + k].to_int64()
  }
  // Sign-extend.
  if len < 8 && (b[off].to_int() & 0x80) != 0 {
    v - (1L << (len * 8))
  } else {
    v
  }
}

///|
fn need_len(
  b : BytesView,
  n : Int32,
  what : String,
) -> Unit raise @Sql.SqlError {
  if b.length() != n {
    raise decode_error("invalid binary " + what + " length \{b.length()}")
  }
}

///|
fn float4_from_bits(bits : Int64) -> Double {
  let sign = if ((bits >> 31) & 1L) == 1L { -1.0 } else { 1.0 }
  let exp = ((bits >> 23) & 0xFFL).to_int()
  let mant = bits & 0x7FFFFFL
  if exp == 255 {
    return if mant == 0L {
      sign * @double.infinity
    } else {
      @double.not_a_number
    }
  }
  // 2^-149 (exact) and the normalized value mant * 2^(exp-150).
  let scale = fn(e : Int32) -> Double {
    ((e + 1023).to_int64() << 52).reinterpret_as_double()
  }
  if exp == 0 {
    sign * mant.to_double() * scale(-149)
  } else {
    sign * (mant | 0x800000L).to_double() * scale(exp - 150)
  }
}

///|
fn format_uuid(b : BytesView) -> String {
  let hex = "0123456789abcdef"
  let sb = StringBuilder()
  for i in 0..<16 {
    if i == 4 || i == 6 || i == 8 || i == 10 {
      sb.write_char('-')
    }
    let v = b[i].to_int()
    sb.write_char(hex.code_unit_at(v >> 4).to_int().unsafe_to_char())
    sb.write_char(hex.code_unit_at(v & 15).to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
/// Formats a binary NUMERIC (base-10000 digits) as its exact decimal string.
pub fn decode_numeric_binary(b : BytesView) -> String raise @Sql.SqlError {
  if b.length() < 8 {
    raise decode_error("invalid binary numeric")
  }
  let ndigits = be_int(b, 0, 2).to_int()
  let weight = be_int(b, 2, 2).to_int()
  let sign = (be_int(b, 4, 2) & 0xFFFFL).to_int()
  let dscale = be_int(b, 6, 2).to_int()
  match sign {
    0xC000 => return "NaN"
    0xD000 => return "Infinity"
    0xF000 => return "-Infinity"
    0x0000 | 0x4000 => ()
    _ => raise decode_error("invalid numeric sign")
  }
  if ndigits < 0 || b.length() != 8 + ndigits * 2 || dscale < 0 {
    raise decode_error("invalid binary numeric")
  }
  let digit = fn(i : Int32) -> Int32 {
    if i >= 0 && i < ndigits {
      be_int(b, 8 + i * 2, 2).to_int()
    } else {
      0
    }
  }
  let sb = StringBuilder()
  if sign == 0x4000 {
    sb.write_string("-")
  }
  if weight < 0 {
    sb.write_string("0")
  } else {
    for i in 0..<=weight {
      let d = digit(i)
      if i == 0 {
        sb.write_string(d.to_string())
      } else {
        let s = d.to_string()
        for _ in s.length()..<4 {
          sb.write_char('0')
        }
        sb.write_string(s)
      }
    }
  }
  if dscale > 0 {
    sb.write_char('.')
    let frac = StringBuilder()
    let mut i = weight + 1
    while frac.to_string().length() < dscale {
      let s = digit(i).to_string()
      for _ in s.length()..<4 {
        frac.write_char('0')
      }
      frac.write_string(s)
      i += 1
    }
    sb.write_string(frac.to_string().clamped_view(end=dscale).to_owned())
  }
  sb.to_string()
}

///|
/// Decodes a binary-format value of type `oid` (unknown types decode as UTF-8
/// `Text`).
pub fn decode_binary(
  oid : Int32,
  b : BytesView,
) -> @Sql.SqlValue raise @Sql.SqlError {
  match oid {
    OID_BOOL => {
      need_len(b, 1, "bool")
      Bool(b[0] != 0)
    }
    OID_INT2 => {
      need_len(b, 2, "int2")
      Int(be_int(b, 0, 2))
    }
    OID_INT4 => {
      need_len(b, 4, "int4")
      Int(be_int(b, 0, 4))
    }
    OID_OID => {
      need_len(b, 4, "oid")
      Int(be_int(b, 0, 4) & 0xFFFFFFFFL)
    }
    OID_INT8 => {
      need_len(b, 8, "int8")
      Int(be_int(b, 0, 8))
    }
    OID_FLOAT4 => {
      need_len(b, 4, "float4")
      Double(float4_from_bits(be_int(b, 0, 4) & 0xFFFFFFFFL))
    }
    OID_FLOAT8 => {
      need_len(b, 8, "float8")
      Double(be_int(b, 0, 8).reinterpret_as_double())
    }
    OID_NUMERIC => Numeric(decode_numeric_binary(b))
    OID_BYTEA => Bytes(b.to_owned())
    OID_UUID => {
      need_len(b, 16, "uuid")
      Uuid(format_uuid(b))
    }
    OID_JSON => decode_text(OID_JSON, @utf8.decode_lossy(b))
    OID_JSONB => {
      if b.length() < 1 || b[0] != 1 {
        raise decode_error("unsupported jsonb version")
      }
      decode_text(OID_JSON, @utf8.decode_lossy(b[1:]))
    }
    OID_DATE => {
      need_len(b, 4, "date")
      let d = be_int(b, 0, 4).to_int()
      Date(
        if d == @int.MAX_VALUE || d == @int.MIN_VALUE {
          d
        } else {
          d + pg_epoch_days
        },
      )
    }
    OID_TIME => {
      need_len(b, 8, "time")
      Time(be_int(b, 0, 8))
    }
    OID_TIMESTAMP | OID_TIMESTAMPTZ => {
      need_len(b, 8, "timestamp")
      let raw = be_int(b, 0, 8)
      let micros = if raw == @int64.MAX_VALUE || raw == @int64.MIN_VALUE {
        raw
      } else {
        raw + pg_epoch_micros
      }
      if oid == OID_TIMESTAMP {
        Timestamp(micros)
      } else {
        Timestamptz(micros)
      }
    }
    _ =>
      match array_element_oid(oid) {
        Some(_) => Array(decode_binary_array(b))
        None => Text(@utf8.decode_lossy(b))
      }
  }
}

///|
/// Decodes a binary-format array (any dimensionality; NULL elements become `Null`).
pub fn decode_binary_array(
  b : BytesView,
) -> Array[@Sql.SqlValue] raise @Sql.SqlError {
  if b.length() < 12 {
    raise decode_error("invalid binary array")
  }
  let ndim = be_int(b, 0, 4).to_int()
  let elem = be_int(b, 8, 4).to_int()
  if ndim == 0 {
    return []
  }
  if ndim < 0 || ndim > 6 || b.length() < 12 + ndim * 8 {
    raise decode_error("invalid binary array")
  }
  let dims : Array[Int32] = []
  for d in 0..<ndim {
    let len = be_int(b, 12 + d * 8, 4).to_int()
    if len < 0 {
      raise decode_error("invalid binary array")
    }
    dims.push(len)
  }
  let mut pos = 12 + ndim * 8
  fn read_level(level : Int32) -> Array[@Sql.SqlValue] raise @Sql.SqlError {
    let out : Array[@Sql.SqlValue] = []
    for _ in 0..<dims[level] {
      if level + 1 < ndim {
        out.push(Array(read_level(level + 1)))
      } else {
        if pos + 4 > b.length() {
          raise decode_error("truncated binary array")
        }
        let len = be_int(b, pos, 4).to_int()
        pos += 4
        if len == -1 {
          out.push(Null)
        } else {
          if len < 0 || pos + len > b.length() {
            raise decode_error("truncated binary array")
          }
          out.push(decode_binary(elem, b[pos:pos + len]))
          pos += len
        }
      }
    }
    out
  }

  read_level(0)
}

///|
fn hex_bytes(b : Bytes) -> String {
  let hex = "0123456789abcdef"
  let sb = StringBuilder()
  sb.write_string("\\x")
  for byte in b {
    let v = byte.to_int()
    sb.write_char(hex.code_unit_at(v >> 4).to_int().unsafe_to_char())
    sb.write_char(hex.code_unit_at(v & 15).to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
fn format_double(d : Double) -> String {
  if d.is_nan() {
    "NaN"
  } else if d == @double.infinity {
    "Infinity"
  } else if d == @double.neg_infinity {
    "-Infinity"
  } else {
    d.to_string()
  }
}

///|
/// The text-format parameter form of `v` (None for NULL): arrays become array literals,
/// bytes hex, temporal values ISO 8601 (timestamptz in UTC), JSON its serialization.
pub fn encode_param_text(v : @Sql.SqlValue) -> String? {
  match v {
    Null => None
    Bool(b) => Some(if b { "t" } else { "f" })
    Int(i) => Some(i.to_string())
    Double(d) => Some(format_double(d))
    Numeric(s) | Text(s) | Uuid(s) => Some(s)
    Bytes(b) => Some(hex_bytes(b))
    Json(j) => Some(j.stringify())
    Date(d) =>
      Some(
        if d == @int.MAX_VALUE {
          "infinity"
        } else if d == @int.MIN_VALUE {
          "-infinity"
        } else {
          @Sql.format_date(d)
        },
      )
    Time(t) => Some(@Sql.format_time(t))
    Timestamp(t) | Timestamptz(t) =>
      Some(
        if t == @int64.MAX_VALUE {
          "infinity"
        } else if t == @int64.MIN_VALUE {
          "-infinity"
        } else {
          @Sql.format_timestamp(t, v is Timestamptz(_))
        },
      )
    Array(xs) => Some(array_literal(xs))
  }
}

///|
fn array_literal(xs : Array[@Sql.SqlValue]) -> String {
  let sb = StringBuilder()
  sb.write_char('{')
  for i, x in xs {
    if i > 0 {
      sb.write_char(',')
    }
    match x {
      Array(inner) => sb.write_string(array_literal(inner))
      _ =>
        match encode_param_text(x) {
          None => sb.write_string("NULL")
          Some(s) => {
            sb.write_char('"')
            for c in s {
              if c == '"' || c == '\\' {
                sb.write_char('\\')
              }
              sb.write_char(c)
            }
            sb.write_char('"')
          }
        }
    }
  }
  sb.write_char('}')
  sb.to_string()
}
