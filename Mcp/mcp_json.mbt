/// - **Overlay**: builder-values — Internal JSON object readers and writers shared by the MCP codecs.

///|
fn decode_error(what : String, key : String, expected : String) -> McpError {
  McpError::invalid_params("Invalid \{what}: '\{key}' must be \{expected}")
}

///|
fn expect_object(
  json : Json,
  what : String,
) -> Map[String, Json] raise McpError {
  match json {
    Object(m) => m
    _ =>
      raise McpError::invalid_params("Invalid \{what}: expected a JSON object")
  }
}

///|
fn req_field(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Json raise McpError {
  match m.get(key) {
    Some(v) => v
    None => raise McpError::invalid_params("Invalid \{what}: missing '\{key}'")
  }
}

///|
fn as_string(v : Json, key : String, what : String) -> String raise McpError {
  match v {
    String(s) => s
    _ => raise decode_error(what, key, "a string")
  }
}

///|
fn req_string(
  m : Map[String, Json],
  key : String,
  what : String,
) -> String raise McpError {
  as_string(req_field(m, key, what), key, what)
}

///|
fn opt_string(
  m : Map[String, Json],
  key : String,
  what : String,
) -> String? raise McpError {
  match m.get(key) {
    None => None
    Some(v) => Some(as_string(v, key, what))
  }
}

///|
fn as_double(v : Json, key : String, what : String) -> Double raise McpError {
  match v {
    Number(n, ..) if !n.is_nan() && !n.is_inf() => n
    _ => raise decode_error(what, key, "a finite number")
  }
}

///|
fn req_double(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Double raise McpError {
  as_double(req_field(m, key, what), key, what)
}

///|
fn opt_double(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Double? raise McpError {
  match m.get(key) {
    None => None
    Some(v) => Some(as_double(v, key, what))
  }
}

///|
fn as_int64(v : Json, key : String, what : String) -> Int64 raise McpError {
  let n = as_double(v, key, what)
  guard n == n.floor() && n >= -9007199254740991.0 && n <= 9007199254740991.0 else {
    raise decode_error(what, key, "an integer")
  }
  n.to_int64()
}

///|
fn as_int(v : Json, key : String, what : String) -> Int32 raise McpError {
  let n = as_int64(v, key, what)
  guard n >= -2147483648L && n <= 2147483647L else {
    raise decode_error(what, key, "a 32-bit integer")
  }
  n.to_int()
}

///|
fn req_int(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Int32 raise McpError {
  as_int(req_field(m, key, what), key, what)
}

///|
fn opt_int(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Int32? raise McpError {
  match m.get(key) {
    None => None
    Some(v) => Some(as_int(v, key, what))
  }
}

///|
fn opt_int64(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Int64? raise McpError {
  match m.get(key) {
    None => None
    Some(v) => Some(as_int64(v, key, what))
  }
}

///|
fn opt_bool(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Bool? raise McpError {
  match m.get(key) {
    None => None
    Some(True) => Some(true)
    Some(False) => Some(false)
    Some(_) => raise decode_error(what, key, "a boolean")
  }
}

///|
fn opt_object(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Map[String, Json]? raise McpError {
  match m.get(key) {
    None => None
    Some(Object(o)) => Some(o)
    Some(_) => raise decode_error(what, key, "an object")
  }
}

///|
/// An optional object-valued member kept as raw JSON (`_meta`, `metadata`, ...).
fn opt_object_json(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Json? raise McpError {
  match m.get(key) {
    None => None
    Some(Object(_) as o) => Some(o)
    Some(_) => raise decode_error(what, key, "an object")
  }
}

///|
fn req_array(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Array[Json] raise McpError {
  match req_field(m, key, what) {
    Array(a) => a
    _ => raise decode_error(what, key, "an array")
  }
}

///|
fn opt_array(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Array[Json]? raise McpError {
  match m.get(key) {
    None => None
    Some(Array(a)) => Some(a)
    Some(_) => raise decode_error(what, key, "an array")
  }
}

///|
fn opt_string_array(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Array[String]? raise McpError {
  match opt_array(m, key, what) {
    None => None
    Some(a) => Some(a.map(v => as_string(v, key, what)))
  }
}

///|
fn opt_string_map(
  m : Map[String, Json],
  key : String,
  what : String,
) -> Map[String, String]? raise McpError {
  match opt_object(m, key, what) {
    None => None
    Some(o) => {
      let out : Map[String, String] = Map([])
      for k, v in o {
        out[k] = as_string(v, key, what)
      }
      Some(out)
    }
  }
}

///|
fn empty_object() -> Json {
  Json::object(Map([]))
}

///|
fn json_int(n : Int32) -> Json {
  Json::number(n.to_double())
}

///|
fn json_int64(n : Int64) -> Json {
  Json::number(n.to_double())
}

///|
fn json_strings(xs : ArrayView[String]) -> Json {
  Json::array(xs.iter().map(Json::string).to_array())
}

///|
fn set_string(m : Map[String, Json], key : String, v : String?) -> Unit {
  if v is Some(s) {
    m[key] = Json::string(s)
  }
}

///|
fn set_bool(m : Map[String, Json], key : String, v : Bool?) -> Unit {
  if v is Some(b) {
    m[key] = Json::boolean(b)
  }
}

///|
fn set_double(m : Map[String, Json], key : String, v : Double?) -> Unit {
  if v is Some(d) {
    m[key] = Json::number(d)
  }
}

///|
fn set_int(m : Map[String, Json], key : String, v : Int32?) -> Unit {
  if v is Some(i) {
    m[key] = json_int(i)
  }
}

///|
fn set_json(m : Map[String, Json], key : String, v : Json?) -> Unit {
  if v is Some(j) {
    m[key] = j
  }
}

///|
fn[A] map_array(
  xs : Array[Json],
  f : (Json) -> A raise McpError,
) -> Array[A] raise McpError {
  let out = []
  for x in xs {
    out.push(f(x))
  }
  out
}

///|
fn[A] opt_map_array(
  xs : Array[Json]?,
  f : (Json) -> A raise McpError,
) -> Array[A]? raise McpError {
  match xs {
    None => None
    Some(a) => Some(map_array(a, f))
  }
}

///|
fn[A] to_json_array(xs : ArrayView[A], f : (A) -> Json) -> Json {
  Json::array(xs.iter().map(f).to_array())
}
