/// - **Overlay**: higher-order — Pure-sync `Getter[Out, In]` and `Transformation[To, From]` pipelines for `Schema`.

///|
/// A pure synchronous optional-value transformation step (Effect `SchemaGetter.Getter<T, E>`).
/// Receives `In?` (`None` = absent key/value, `Some(v)` = present) and yields `Out?`, or raises
/// `SchemaError`.
pub struct Getter[Out, In] {
  priv apply : (In?) -> Out? raise SchemaError
}

///|
/// Run this `Getter` on an optional input `In?` (Effect `SchemaGetter.run`).
pub fn[Out, In] Getter::run(
  self : Getter[Out, In],
  input : In?,
) -> Out? raise SchemaError {
  (self.apply)(input)
}

///|
/// Compose two getters sequentially: run `self` first, then pass its output into `next`
/// (Effect `SchemaGetter.compose`).
pub fn[Mid, Out, In] Getter::compose(
  self : Getter[Mid, In],
  next : Getter[Out, Mid],
) -> Getter[Out, In] {
  { apply: input => (next.apply)((self.apply)(input)), }
}

///|
/// Map a present output value produced by this getter (Effect `SchemaGetter.map`).
pub fn[Mid, Out, In] Getter::map(
  self : Getter[Mid, In],
  f : (Mid) -> Out,
) -> Getter[Out, In] {
  {
    apply: input => {
      match (self.apply)(input) {
        Some(v) => Some(f(v))
        None => None
      }
    },
  }
}

///|
/// Create a getter that transforms present inputs with `f` and leaves `None` unchanged
/// (Effect `SchemaGetter.transform`).
pub fn[Out, In] Getter::transform(f : (In) -> Out) -> Getter[Out, In] {
  {
    apply: input => {
      match input {
        Some(v) => Some(f(v))
        None => None
      }
    },
  }
}

///|
/// Create a getter that transforms present inputs with a fallible function `f` and leaves
/// `None` unchanged. Non-`SchemaError` errors become `Issue::InvalidValue`.
pub fn[Out, In] Getter::transform_or_fail(
  f : (In) -> Out raise,
) -> Getter[Out, In] {
  {
    apply: input => {
      match input {
        Some(v) =>
          Some(f(v) catch { e => raise SchemaError(error_to_issue(e, None)) })
        None => None
      }
    },
  }
}

///|
/// Create a getter that transforms the full `Option` — handling both present (`Some`) and
/// absent (`None`) inputs (Effect `SchemaGetter.transformOptional`).
pub fn[Out, In] Getter::transform_optional(
  f : (In?) -> Out?,
) -> Getter[Out, In] {
  { apply: input => f(input), }
}

///|
/// Create a getter that fallibly transforms the full `Option`.
pub fn[Out, In] Getter::transform_optional_or_fail(
  f : (In?) -> Out? raise,
) -> Getter[Out, In] {
  {
    apply: input => {
      f(input) catch {
        e => raise SchemaError(error_to_issue(e, None))
      }
    },
  }
}

///|
/// Create a getter that ignores its input and always produces `Some(value)`
/// (Effect `SchemaGetter.succeed`).
pub fn[Out, In] Getter::succeed(value : Out) -> Getter[Out, In] {
  Getter::transform_optional(_ => Some(value))
}

///|
/// Create a getter that always fails with the `Issue` returned by `f`
/// (Effect `SchemaGetter.fail`).
pub fn[Out, In] Getter::fail(f : (In?) -> Issue) -> Getter[Out, In] {
  { apply: input => raise SchemaError(f(input)), }
}

///|
/// Create a getter that always fails with `Issue::Forbidden` using `message`
/// (Effect `SchemaGetter.forbidden`).
pub fn[Out, In] Getter::forbidden(message : (In?) -> String) -> Getter[Out, In] {
  Getter::fail(input => Forbidden(message=message(input)))
}

///|
/// Create a getter that always fails with a `Forbidden` issue indicating that encoding
/// is not supported (Effect `SchemaGetter.forbiddenEncoding`).
pub fn[Out, In] Getter::forbidden_encoding() -> Getter[Out, In] {
  Getter::forbidden(_ => "Encoding is not supported")
}

///|
/// Identity getter that returns its optional input unchanged
/// (Effect `SchemaGetter.passthrough`).
pub fn[A] Getter::passthrough() -> Getter[A, A] {
  { apply: input => input, }
}

///|
/// Identity getter mirroring Effect `SchemaGetter.passthroughSupertype`.
pub fn[A] Getter::passthrough_supertype() -> Getter[A, A] {
  Getter::passthrough()
}

///|
/// Identity getter mirroring Effect `SchemaGetter.passthroughSubtype`.
pub fn[A] Getter::passthrough_subtype() -> Getter[A, A] {
  Getter::passthrough()
}

///|
/// Create a getter that always returns `None`, omitting the value from output
/// (Effect `SchemaGetter.omit`).
pub fn[Out, In] Getter::omit() -> Getter[Out, In] {
  Getter::transform_optional(_ => None)
}

// ---------------------------------------------------------------- String & key-value getters

///|
fn is_all_underscores(chars : Array[Char]) -> Bool {
  for c in chars {
    if c != '_' {
      return false
    }
  }
  true
}

///|
fn convert_snake_to_camel(s : String) -> String {
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 || (len % 2 == 0 && chars[0] == '_' && is_all_underscores(chars)) {
    return ""
  }
  let sb = StringBuilder()
  sb.write_char(chars[0])
  let mut i = 1
  while i < len {
    if chars[i] == '_' {
      i += 1
      if i < len {
        sb.write_char(upper_char(chars[i]))
      }
    } else {
      sb.write_char(chars[i])
    }
    i += 1
  }
  sb.to_string()
}

///|
fn convert_camel_to_snake(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char('_')
      sb.write_char(lower_char(c))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Getter converting a `snake_case` string to `camelCase`
/// (Effect `SchemaGetter.snakeToCamel`).
pub fn Getter::snake_to_camel() -> Getter[String, String] {
  Getter::transform(convert_snake_to_camel)
}

///|
/// Getter converting a `camelCase` string to `snake_case`
/// (Effect `SchemaGetter.camelToSnake`).
pub fn Getter::camel_to_snake() -> Getter[String, String] {
  Getter::transform(convert_camel_to_snake)
}

///|
/// Getter splitting a delimited key-value string (e.g. `"a=1,b=2"`) into a `Map[String, String]`
/// (Effect `SchemaGetter.splitKeyValue`).
pub fn Getter::split_key_value(
  separator~ : String = ",",
  key_value_separator~ : String = "=",
  trim~ : Bool = false,
  keep_empty_values~ : Bool = false,
) -> Getter[Map[String, String], String] {
  Getter::transform(input => {
    let out : Map[String, String] = Map([])
    if input.length() == 0 {
      return out
    }
    let parts : Array[String] = if separator.length() == 0 {
      input.to_array().map(c => c.to_string())
    } else {
      input.split(separator).map(sv => sv.to_owned()).collect()
    }
    for pair in parts {
      let mut key = ""
      let mut value = ""
      if key_value_separator.length() == 0 {
        let chars = pair.to_array()
        if chars.length() >= 1 {
          key = chars[0].to_string()
        }
        if chars.length() >= 2 {
          value = chars[1].to_string()
        }
      } else {
        match pair.find(key_value_separator) {
          None => continue
          Some(idx) => {
            key = pair[:idx].to_owned()
            value = pair[idx + key_value_separator.length():].to_owned()
          }
        }
      }
      if trim {
        key = trim_string(key)
        value = trim_string(value)
      }
      if key.length() == 0 || (value.length() == 0 && !keep_empty_values) {
        continue
      }
      out[key] = value
    }
    out
  })
}

///|
/// Getter joining a `Map[String, String]` into a delimited key-value string
/// (Effect `SchemaGetter.joinKeyValue`).
pub fn Getter::join_key_value(
  separator~ : String = ",",
  key_value_separator~ : String = "=",
) -> Getter[String, Map[String, String]] {
  Getter::transform(input => {
    let parts : Array[String] = []
    for k, v in input {
      parts.push("\{k}\{key_value_separator}\{v}")
    }
    parts.join(separator)
  })
}

///|
/// Getter splitting a string by `separator` (default `","`), returning `[]` for `""`
/// (Effect `SchemaGetter.split`).
pub fn Getter::split(
  separator~ : String = ",",
) -> Getter[Array[String], String] {
  Getter::transform(input => {
    if input.length() == 0 {
      []
    } else if separator.length() == 0 {
      input.to_array().map(c => c.to_string())
    } else {
      input.split(separator).map(sv => sv.to_owned()).collect()
    }
  })
}

// ---------------------------------------------------------------- Bracket-path tree helpers

///|
priv enum BracketToken {
  Key(String)
  Idx(Int32)
  Append
}

///|
fn parse_non_neg_int(s : String) -> Int32? {
  if s.length() == 0 || s.length() > 6 {
    return None
  }
  let mut acc = 0
  for c in s {
    if c < '0' || c > '9' {
      return None
    }
    acc = acc * 10 + (c.to_int() - '0'.to_int())
  }
  if acc > 100_000 {
    return None
  }
  Some(acc)
}

///|
fn parse_bracket_path(path : String) -> Array[BracketToken] {
  let chars = path.to_array()
  let tokens : Array[BracketToken] = []
  let sb = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '[' {
      if sb.to_string().length() > 0 || tokens.length() == 0 {
        let head = sb.to_string()
        sb.reset()
        if head.length() > 0 {
          tokens.push(Key(head))
        }
      }
      let mut j = i + 1
      let inner = StringBuilder()
      while j < chars.length() && chars[j] != ']' {
        inner.write_char(chars[j])
        j += 1
      }
      if j < chars.length() && chars[j] == ']' {
        let seg = inner.to_string()
        if seg.length() == 0 {
          tokens.push(Append)
        } else {
          match parse_non_neg_int(seg) {
            Some(n) => tokens.push(Idx(n))
            None => tokens.push(Key(seg))
          }
        }
        i = j + 1
      } else {
        sb.write_char(chars[i])
        i += 1
      }
    } else {
      sb.write_char(chars[i])
      i += 1
    }
  }
  let rem = sb.to_string()
  if rem.length() > 0 {
    tokens.push(Key(rem))
  }
  if tokens.length() == 0 {
    tokens.push(Key(path))
  }
  tokens
}

///|
fn insert_bracket_tokens(
  target : Json,
  tokens : ArrayView[BracketToken],
  value : Json,
) -> Json {
  if tokens.length() == 0 {
    return value
  }
  let head = tokens[0]
  let tail = tokens[1:]
  match head {
    Key(k) => {
      let obj : Map[String, Json] = match target {
        Object(m) => m.copy()
        _ => Map([])
      }
      if tail.length() == 0 {
        match obj.get(k) {
          None => obj[k] = value
          Some(Array(existing)) => {
            let next = existing.copy()
            next.push(value)
            obj[k] = Json::array(next)
          }
          Some(prev) => obj[k] = Json::array([prev, value])
        }
      } else {
        let child_init : Json = match obj.get(k) {
          Some(existing) => existing
          None =>
            match tail[0] {
              Idx(_) | Append => Json::array([])
              Key(_) => Json::empty_object()
            }
        }
        obj[k] = insert_bracket_tokens(child_init, tail, value)
      }
      Json::object(obj)
    }
    Append => {
      let arr : Array[Json] = match target {
        Array(xs) => xs.copy()
        _ => []
      }
      if tail.length() == 0 {
        arr.push(value)
      } else {
        let child_init : Json = match tail[0] {
          Idx(_) | Append => Json::array([])
          Key(_) => Json::empty_object()
        }
        arr.push(insert_bracket_tokens(child_init, tail, value))
      }
      Json::array(arr)
    }
    Idx(idx) => {
      let arr : Array[Json] = match target {
        Array(xs) => xs.copy()
        _ => []
      }
      while arr.length() <= idx {
        arr.push(Json::null())
      }
      if tail.length() == 0 {
        arr[idx] = value
      } else {
        let child_init : Json = match arr[idx] {
          Null =>
            match tail[0] {
              Idx(_) | Append => Json::array([])
              Key(_) => Json::empty_object()
            }
          existing => existing
        }
        arr[idx] = insert_bracket_tokens(child_init, tail, value)
      }
      Json::array(arr)
    }
  }
}

///|
/// Build a nested JSON object tree from flat bracket-path entries such as
/// `[("user[name]", "Alice"), ("user[tags][]", "a"), ("user[tags][]", "b")]`
/// (Effect `SchemaGetter.makeTreeRecord`).
pub fn Getter::make_tree_record(
  bracket_path_entries : ArrayView[(String, Json)],
) -> Map[String, Json] {
  let mut root : Json = Json::empty_object()
  for entry in bracket_path_entries {
    let (path, value) = entry
    let tokens = parse_bracket_path(path)
    root = insert_bracket_tokens(root, tokens, value)
  }
  match root {
    Object(m) => m
    _ => Map([])
  }
}

///|
fn is_json_leaf(j : Json) -> Bool {
  match j {
    Object(_) | Array(_) => false
    _ => true
  }
}

///|
fn collect_bracket_into(
  prefix : String,
  value : Json,
  out : Array[(String, Json)],
) -> Unit {
  if is_json_leaf(value) {
    out.push((prefix, value))
    return
  }
  match value {
    Array(xs) => {
      let mut all_leaves = true
      for x in xs {
        if !is_json_leaf(x) {
          all_leaves = false
          break
        }
      }
      if all_leaves {
        for x in xs {
          out.push((prefix, x))
        }
      } else {
        for i, x in xs {
          collect_bracket_into("\{prefix}[\{i}]", x, out)
        }
      }
    }
    Object(m) =>
      for k, v in m {
        collect_bracket_into("\{prefix}[\{k}]", v, out)
      }
    _ => ()
  }
}

///|
/// Flatten a nested JSON object into flat `(bracketPath, leaf)` entries matching
/// Effect `SchemaGetter.collectBracketPathEntries`.
pub fn Getter::collect_bracket_path_entries(
  input : Map[String, Json],
) -> Array[(String, Json)] {
  let out : Array[(String, Json)] = []
  for k, v in input {
    collect_bracket_into(k, v, out)
  }
  out
}

// ---------------------------------------------------------------- Transformation[To, From]

///|
/// A bidirectional pure-sync transformation composed of a `decode` `Getter[To, From]`
/// and an `encode` `Getter[From, To]` (Effect `SchemaTransformation.Transformation<T, E>`).
pub struct Transformation[To, From] {
  decode : Getter[To, From]
  encode : Getter[From, To]
}

///|
/// Construct a `Transformation[To, From]` from explicit `decode` and `encode` getters
/// (Effect `SchemaTransformation.makeTransformation`).
pub fn[To, From] Transformation::make_transformation(
  decode~ : Getter[To, From],
  encode~ : Getter[From, To],
) -> Transformation[To, From] {
  { decode, encode, }
}

///|
/// Compose two transformations sequentially (Effect `SchemaTransformation.composeTransformation`):
/// decoding runs `self.decode` then `next.decode`; encoding runs `next.encode` then `self.encode`.
pub fn[Mid, To, From] Transformation::compose_transformation(
  self : Transformation[Mid, From],
  next : Transformation[To, Mid],
) -> Transformation[To, From] {
  {
    decode: self.decode.compose(next.decode),
    encode: next.encode.compose(self.encode),
  }
}

///|
/// Swap the `decode` and `encode` directions of this transformation.
pub fn[To, From] Transformation::flip(
  self : Transformation[To, From],
) -> Transformation[From, To] {
  { decode: self.encode, encode: self.decode, }
}

///|
/// Construct a pure `Transformation[To, From]` from total `decode` and `encode` functions
/// (Effect `SchemaTransformation.transform`).
pub fn[To, From] Transformation::transform(
  decode~ : (From) -> To,
  encode~ : (To) -> From,
) -> Transformation[To, From] {
  { decode: Getter::transform(decode), encode: Getter::transform(encode), }
}

///|
/// Construct a pure `Transformation[To, From]` operating on `Option` in both directions
/// (Effect `SchemaTransformation.transformOptional`).
pub fn[To, From] Transformation::transform_optional(
  decode~ : (From?) -> To?,
  encode~ : (To?) -> From?,
) -> Transformation[To, From] {
  {
    decode: Getter::transform_optional(decode),
    encode: Getter::transform_optional(encode),
  }
}

///|
/// Bidirectional transformation converting `snake_case` to `camelCase` on decode and
/// `camelCase` back to `snake_case` on encode (Effect `SchemaTransformation.snakeToCamel`).
pub fn Transformation::snake_to_camel() -> Transformation[String, String] {
  { decode: Getter::snake_to_camel(), encode: Getter::camel_to_snake(), }
}

///|
/// Bidirectional transformation parsing delimited key-value strings into `Map[String, String]`
/// on decode and joining them back on encode (Effect `SchemaTransformation.splitKeyValue`).
pub fn Transformation::split_key_value(
  separator~ : String = ",",
  key_value_separator~ : String = "=",
  trim~ : Bool = false,
  keep_empty_values~ : Bool = false,
) -> Transformation[Map[String, String], String] {
  {
    decode: Getter::split_key_value(
      separator~,
      key_value_separator~,
      trim~,
      keep_empty_values~,
    ),
    encode: Getter::join_key_value(separator~, key_value_separator~),
  }
}

///|
/// Identity transformation leaving values unchanged in both directions
/// (Effect `SchemaTransformation.passthrough`).
pub fn[A] Transformation::passthrough() -> Transformation[A, A] {
  { decode: Getter::passthrough(), encode: Getter::passthrough(), }
}

///|
/// Identity transformation mirroring Effect `SchemaTransformation.passthroughSupertype`.
pub fn[A] Transformation::passthrough_supertype() -> Transformation[A, A] {
  Transformation::passthrough()
}

///|
/// Identity transformation mirroring Effect `SchemaTransformation.passthroughSubtype`.
pub fn[A] Transformation::passthrough_subtype() -> Transformation[A, A] {
  Transformation::passthrough()
}

// ---------------------------------------------------------------- Schema integration

///|
/// Apply a `Transformation[B, A]` to this `Schema[A]`, producing a `Schema[B]` whose decode
/// pipeline runs `self` followed by `transformation.decode` and whose encode pipeline runs
/// `transformation.encode` followed by `self`.
pub fn[A, B] Schema::with_transformation(
  self : Schema[A],
  transformation : Transformation[B, A],
) -> Schema[B] {
  self.transform_or_fail(
    decode=a => {
      match transformation.decode.run(Some(a)) {
        Some(b) => b
        None => raise SchemaError(MissingKey)
      }
    },
    encode=b => {
      match transformation.encode.run(Some(b)) {
        Some(a) => a
        None => raise SchemaError(MissingKey)
      }
    },
  )
}

///|
/// Compose this source `Schema[A]` with a `target : Schema[B]` via `transformation`
/// (Effect `Schema.decodeTo(to, transformation)`): decodes through `self`, transforms with
/// `transformation.decode`, and validates with `target`; encodes by validating with `target`,
/// transforming with `transformation.encode`, and encoding with `self`.
pub fn[A, B] Schema::decode_to_with(
  self : Schema[A],
  target : Schema[B],
  transformation : Transformation[B, A],
) -> Schema[B] {
  {
    node: { ..self.node, transformed: true, },
    dec0: (j, ctx) => {
      let a = self.dec(j, ctx)
      let opt_b = transformation.decode.run(Some(a)) catch {
        SchemaError(issue) =>
          raise SchemaError(Encoding(actual=Some(j), issue~))
      }
      let b = match opt_b {
        Some(v) => v
        None => raise SchemaError(Encoding(actual=Some(j), issue=MissingKey))
      }
      target.val(b, ctx)
      b
    },
    enc0: (b, ctx) => {
      target.val(b, ctx)
      let opt_a = transformation.encode.run(Some(b)) catch {
        SchemaError(issue) => raise SchemaError(Encoding(actual=None, issue~))
      }
      let a = match opt_a {
        Some(v) => v
        None => raise SchemaError(Encoding(actual=None, issue=MissingKey))
      }
      self.enc(a, ctx)
    },
    val0: (b, ctx) => target.val(b, ctx),
    arb0: g => target.arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Compose this source `Schema[A]` with a target `to : Schema[B]`, optionally via
/// `transformation` (Effect `Schema.decodeTo`). When `transformation` is provided,
/// decodes `self -> transformation.decode -> to` and encodes `to -> transformation.encode -> self`;
/// when omitted, chains `self`'s intermediate JSON representation into `to`.
pub fn[A, B] Schema::decode_to(
  self : Schema[A],
  to : Schema[B],
  transformation? : Transformation[B, A],
) -> Schema[B] {
  match transformation {
    Some(t) => self.decode_to_with(to, t)
    None =>
      {
        node: { ..self.node, transformed: true, },
        dec0: (j, ctx) => {
          let a = self.dec(j, ctx)
          let mid = self.enc(a, ctx)
          to.dec(mid, ctx)
        },
        enc0: (b, ctx) => {
          let mid = to.enc(b, ctx)
          let a = self.dec(mid, ctx)
          self.enc(a, ctx)
        },
        val0: (b, ctx) => to.val(b, ctx),
        arb0: g => to.arb(g),
        checks: [],
        eq_override: None,
        fmt_override: None,
      }
  }
}

///|
/// Reverse composition naming the encoded schema `from : Schema[B]` after the target
/// decoded schema `self : Schema[A]` (Effect `Schema.encodeTo`): equivalent to
/// `from.decode_to(self, transformation?)`.
pub fn[A, B] Schema::encode_to(
  self : Schema[A],
  from : Schema[B],
  transformation? : Transformation[A, B],
) -> Schema[A] {
  from.decode_to(self, transformation?)
}

// ---------------------------------------------------------------- URLSearchParams, FormData, DateTime, BigDecimal, TimeZone, Defect & URL getters/transformations

///|
fn decode_url_component_lenient(raw : String) -> String {
  let plus_as_pct = raw.replace_all(old="+", new="%20")
  @percent.decode(plus_as_pct) catch {
    _ => raw.replace_all(old="+", new=" ")
  }
}

///|
fn parse_url_search_params_entries(query : String) -> Array[(String, Json)] {
  let trimmed = if query.has_prefix("?") {
    let chars = query.to_array()
    String::from_array(chars[1:].to_owned())
  } else {
    query
  }
  if trimmed.length() == 0 {
    return []
  }
  let out : Array[(String, Json)] = []
  for part_view in trimmed.split("&") {
    let part = part_view.to_owned()
    if part.length() == 0 {
      continue
    }
    let chars = part.to_array()
    let mut eq_idx = -1
    for i, c in chars {
      if c == '=' {
        eq_idx = i
        break
      }
    }
    let (raw_k, raw_v) = if eq_idx >= 0 {
      (
        String::from_array(chars[0:eq_idx].to_owned()),
        String::from_array(chars[eq_idx + 1:].to_owned()),
      )
    } else {
      (part, "")
    }
    out.push(
      (
        decode_url_component_lenient(raw_k),
        Json::string(decode_url_component_lenient(raw_v)),
      ),
    )
  }
  out
}

///|
fn json_leaf_to_param_string(value : Json) -> String? {
  match value {
    String(s) => Some(s)
    True => Some("true")
    False => Some("false")
    Number(d, ..) =>
      if d == d.floor() &&
        d >= -max_safe_integer.to_double() &&
        d <= max_safe_integer.to_double() {
        Some(d.to_int64().to_string())
      } else {
        Some(d.to_string())
      }
    Null | Array(_) | Object(_) => None
  }
}

///|
fn encode_url_search_params_entries(
  entries : ArrayView[(String, Json)],
) -> String {
  let parts : Array[String] = []
  for entry in entries {
    let (k, v) = entry
    if json_leaf_to_param_string(v) is Some(vs) {
      parts.push("\{@percent.encode(k)}=\{@percent.encode(vs)}")
    }
  }
  parts.join("&")
}

///|
/// Getter parsing a date-time string into a UTC `@Data.DateTime`
/// (Effect `SchemaGetter.dateTimeUtcFromInput`), failing with `InvalidValue`
/// when the input cannot be parsed.
pub fn Getter::date_time_utc_from_input() -> Getter[@Data.DateTime, String] {
  Getter::transform_or_fail(input => {
    let dt = @Data.DateTime::make(input) catch {
      _ =>
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(input)),
            message="Invalid DateTime input",
          ),
        )
    }
    dt.to_utc()
  })
}

///|
/// Getter decoding a URL query string into a nested bracket-path `Map[String, Json]`
/// tree (Effect `SchemaGetter.decodeURLSearchParams`).
pub fn Getter::decode_url_search_params() -> Getter[Map[String, Json], String] {
  Getter::transform(query => {
    Getter::make_tree_record(parse_url_search_params_entries(query)[:])
  })
}

///|
/// Getter encoding a nested `Map[String, Json]` tree into a percent-encoded
/// bracket-path query string (Effect `SchemaGetter.encodeURLSearchParams`).
pub fn Getter::encode_url_search_params() -> Getter[String, Map[String, Json]] {
  Getter::transform(tree => {
    encode_url_search_params_entries(
      Getter::collect_bracket_path_entries(tree)[:],
    )
  })
}

///|
/// Getter decoding flat `FormData` `(key, value)` entries into a nested bracket-path
/// `Map[String, Json]` tree (Effect `SchemaGetter.decodeFormData`).
pub fn Getter::decode_form_data() -> Getter[
  Map[String, Json],
  Array[(String, Json)],
] {
  Getter::transform(entries => Getter::make_tree_record(entries[:]))
}

///|
/// Getter encoding a nested `Map[String, Json]` tree into flat bracket-path `FormData`
/// `(key, value)` entries (Effect `SchemaGetter.encodeFormData`).
pub fn Getter::encode_form_data() -> Getter[
  Array[(String, Json)],
  Map[String, Json],
] {
  Getter::transform(tree => Getter::collect_bracket_path_entries(tree))
}

///|
/// A validated absolute URL parsed by `Transformation::url_from_string`
/// (pure-sync counterpart to JS `URL`).
#derive(Eq, Hash, @debug.Debug)
pub(all) struct ParsedUrl {
  protocol : String
  host : String
  port : String
  pathname : String
  search : String
  hash : String
  href : String
}

///|
/// Format a `ParsedUrl` as its normalized `href` string.
pub fn ParsedUrl::output(self : ParsedUrl, logger : &Logger) -> Unit {
  logger.write_string(self.href)
}

///|
pub impl Show for ParsedUrl with fn output(self, logger) {
  self.output(logger)
}

///|
fn is_url_scheme_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '+' ||
  c == '-' ||
  c == '.'
}

///|
fn ascii_lower_string(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn parse_port_digits(s : String) -> String? {
  if s.length() == 0 || s.length() > 5 {
    return None
  }
  let mut acc = 0
  for c in s {
    if c < '0' || c > '9' {
      return None
    }
    acc = acc * 10 + (c.to_int() - '0'.to_int())
  }
  if acc > 65535 {
    return None
  }
  Some(acc.to_string())
}

///|
/// Parse an absolute RFC 3986 / WHATWG URL string into a `ParsedUrl`, returning
/// `None` if the input is malformed.
pub fn ParsedUrl::parse(input : String) -> ParsedUrl? {
  if input.length() == 0 {
    return None
  }
  let chars = input.to_array()
  for c in chars {
    let code = c.to_int()
    if code <= 0x20 || code == 0x7F {
      return None
    }
  }
  let first = chars[0]
  if !((first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z')) {
    return None
  }
  let mut colon_idx = -1
  for i in 1..<chars.length() {
    let c = chars[i]
    if c == ':' {
      colon_idx = i
      break
    }
    if !is_url_scheme_char(c) {
      return None
    }
  }
  if colon_idx < 1 {
    return None
  }
  let protocol = ascii_lower_string(
      String::from_array(chars[0:colon_idx].to_owned()),
    ) +
    ":"
  let rest_chars = chars[colon_idx + 1:]
  let mut hash_idx = -1
  for i in 0..<rest_chars.length() {
    if rest_chars[i] == '#' {
      hash_idx = i
      break
    }
  }
  let (before_hash, hash) = if hash_idx >= 0 {
    (
      rest_chars[0:hash_idx],
      String::from_array(rest_chars[hash_idx:].to_owned()),
    )
  } else {
    (rest_chars, "")
  }
  let mut query_idx = -1
  for i in 0..<before_hash.length() {
    if before_hash[i] == '?' {
      query_idx = i
      break
    }
  }
  let (before_query, search) = if query_idx >= 0 {
    (
      before_hash[0:query_idx],
      String::from_array(before_hash[query_idx:].to_owned()),
    )
  } else {
    (before_hash, "")
  }
  let is_special = protocol == "http:" ||
    protocol == "https:" ||
    protocol == "ws:" ||
    protocol == "wss:" ||
    protocol == "ftp:"
  if before_query.length() >= 2 &&
    before_query[0] == '/' &&
    before_query[1] == '/' {
    let after_slashes = before_query[2:]
    let mut slash_idx = -1
    for i in 0..<after_slashes.length() {
      if after_slashes[i] == '/' {
        slash_idx = i
        break
      }
    }
    let (auth_view, raw_path) = if slash_idx >= 0 {
      (
        after_slashes[0:slash_idx],
        String::from_array(after_slashes[slash_idx:].to_owned()),
      )
    } else {
      (after_slashes, "")
    }
    let mut at_idx = -1
    for i in 0..<auth_view.length() {
      if auth_view[i] == '@' {
        at_idx = i
      }
    }
    let (userinfo_prefix, hostport_view) = if at_idx >= 0 {
      (
        String::from_array(auth_view[0:at_idx + 1].to_owned()),
        auth_view[at_idx + 1:],
      )
    } else {
      ("", auth_view)
    }
    let mut host = ""
    let mut port = ""
    if hostport_view.length() > 0 && hostport_view[0] == '[' {
      let mut close_idx = -1
      for i in 1..<hostport_view.length() {
        if hostport_view[i] == ']' {
          close_idx = i
          break
        }
      }
      if close_idx < 2 {
        return None
      }
      host = ascii_lower_string(
        String::from_array(hostport_view[0:close_idx + 1].to_owned()),
      )
      if close_idx + 1 < hostport_view.length() {
        if hostport_view[close_idx + 1] != ':' {
          return None
        }
        let port_str = String::from_array(
          hostport_view[close_idx + 2:].to_owned(),
        )
        match parse_port_digits(port_str) {
          Some(p) => port = p
          None => return None
        }
      }
    } else {
      let mut port_colon = -1
      for i in 0..<hostport_view.length() {
        if hostport_view[i] == ':' {
          if port_colon >= 0 {
            return None
          }
          port_colon = i
        }
      }
      if port_colon >= 0 {
        host = ascii_lower_string(
          String::from_array(hostport_view[0:port_colon].to_owned()),
        )
        let port_str = String::from_array(
          hostport_view[port_colon + 1:].to_owned(),
        )
        if port_str.length() > 0 {
          match parse_port_digits(port_str) {
            Some(p) => port = p
            None => return None
          }
        }
      } else {
        host = ascii_lower_string(String::from_array(hostport_view.to_owned()))
      }
    }
    if is_special && host.length() == 0 {
      return None
    }
    let pathname = if raw_path.length() == 0 && is_special {
      "/"
    } else {
      raw_path
    }
    let port_suffix = if port.length() > 0 { ":\{port}" } else { "" }
    let href = "\{protocol}//\{userinfo_prefix}\{host}\{port_suffix}\{pathname}\{search}\{hash}"
    Some({ protocol, host, port, pathname, search, hash, href, })
  } else {
    if is_special || before_query.length() == 0 {
      return None
    }
    let pathname = String::from_array(before_query.to_owned())
    let href = "\{protocol}\{pathname}\{search}\{hash}"
    Some({ protocol, host: "", port: "", pathname, search, hash, href, })
  }
}

///|
/// Bidirectional transformation decoding a decimal string into `@Data.BigDecimal`
/// and encoding it back with `BigDecimal::format` (Effect `SchemaTransformation.bigDecimalFromString`).
pub fn Transformation::big_decimal_from_string() -> Transformation[
  @Data.BigDecimal,
  String,
] {
  {
    decode: Getter::transform_or_fail(s => {
      match @Data.BigDecimal::from_string(s) {
        Some(bd) => bd
        None =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Expected a valid BigDecimal string",
            ),
          )
      }
    }),
    encode: Getter::transform(bd => bd.format()),
  }
}

///|
/// Bidirectional transformation decoding a date-time string into a UTC `@Data.DateTime`
/// and encoding it back as an ISO-8601 UTC string (Effect `SchemaTransformation.dateTimeUtcFromString`).
pub fn Transformation::date_time_utc_from_string() -> Transformation[
  @Data.DateTime,
  String,
] {
  {
    decode: Getter::transform_or_fail(s => {
      let dt = @Data.DateTime::make(s) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Expected a valid UTC DateTime string, got \{Json::string(s).stringify()}",
            ),
          )
      }
      dt.to_utc()
    }),
    encode: Getter::transform(dt => dt.to_utc().format_iso()),
  }
}

///|
/// Bidirectional transformation decoding a zoned ISO date-time string into a zoned
/// `@Data.DateTime` and encoding it back with `DateTime::format_iso_zoned`
/// (Effect `SchemaTransformation.dateTimeZonedFromString`).
pub fn Transformation::date_time_zoned_from_string(
  database? : @Data.TimeZoneDatabase,
) -> Transformation[@Data.DateTime, String] {
  {
    decode: Getter::transform_or_fail(s => {
      @Data.DateTime::make_zoned_from_string(s, database?) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Expected a valid Zoned DateTime string",
            ),
          )
      }
    }),
    encode: Getter::transform(dt => dt.format_iso_zoned()),
  }
}

///|
/// Bidirectional transformation decoding a millisecond offset `Int64` into a fixed-offset
/// `@Data.TimeZone` and encoding it back to its millisecond offset
/// (Effect `SchemaTransformation.timeZoneOffsetFromNumber`).
pub fn Transformation::time_zone_offset_from_number() -> Transformation[
  @Data.TimeZone,
  Int64,
] {
  Transformation::transform(decode=ms => @Data.TimeZone::make_offset(ms), encode=tz => {
    match tz {
      @Data.TimeZone::Offset(ms) => ms
      @Data.TimeZone::Named(..) => tz.offset_at(0L)
    }
  })
}

///|
/// Bidirectional transformation decoding an IANA time-zone identifier string into a named
/// `@Data.TimeZone` and encoding it back to its identifier
/// (Effect `SchemaTransformation.timeZoneNamedFromString`).
pub fn Transformation::time_zone_named_from_string(
  database? : @Data.TimeZoneDatabase,
) -> Transformation[@Data.TimeZone, String] {
  {
    decode: Getter::transform_or_fail(s => {
      match @Data.TimeZone::make_named(s, database?) {
        Some(tz) => tz
        None =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Expected a valid IANA time zone",
            ),
          )
      }
    }),
    encode: Getter::transform_or_fail(tz => {
      match tz {
        @Data.TimeZone::Named(id~, ..) => id
        @Data.TimeZone::Offset(_) =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(tz.to_string())),
              message="Expected a named time zone",
            ),
          )
      }
    }),
  }
}

///|
/// Bidirectional transformation decoding either an IANA identifier or an offset string
/// into a `@Data.TimeZone` and encoding it back with `TimeZone::to_string`
/// (Effect `SchemaTransformation.timeZoneFromString`).
pub fn Transformation::time_zone_from_string(
  database? : @Data.TimeZoneDatabase,
) -> Transformation[@Data.TimeZone, String] {
  {
    decode: Getter::transform_or_fail(s => {
      match @Data.TimeZone::from_string(s, database?) {
        Some(tz) => tz
        None =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Expected a valid time zone",
            ),
          )
      }
    }),
    encode: Getter::transform(tz => tz.to_string()),
  }
}

///|
/// Bidirectional transformation decoding an ISO date string into `@Data.DateTime`
/// and encoding it back as an ISO string (Effect `SchemaTransformation.dateFromString`).
pub fn Transformation::date_from_string() -> Transformation[
  @Data.DateTime,
  String,
] {
  {
    decode: Getter::transform_or_fail(s => {
      let dt = @Data.DateTime::make(s) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Expected a valid date string",
            ),
          )
      }
      dt.to_utc()
    }),
    encode: Getter::transform(dt => dt.format_iso()),
  }
}

///|
/// Bidirectional transformation decoding epoch milliseconds `Int64` into `@Data.DateTime`
/// and encoding it back to epoch milliseconds (Effect `SchemaTransformation.dateFromMillis`).
pub fn Transformation::date_from_millis() -> Transformation[
  @Data.DateTime,
  Int64,
] {
  Transformation::transform(
    decode=ms => @Data.DateTime::from_epoch_millis(ms),
    encode=dt => dt.to_epoch_millis(),
  )
}

///|
/// Bidirectional transformation decoding JSON error/defect payloads into `@Concurrent.Defect`
/// and encoding `@Concurrent.Defect` back to JSON (Effect `SchemaTransformation.defectFromJson`).
pub fn Transformation::defect_from_json() -> Transformation[
  @Concurrent.Defect,
  Json,
] {
  Transformation::transform(
    decode=j => {
      match j {
        Object(m) =>
          match m.get("message") {
            Some(String(message)) => {
              let location = match m.get("location") {
                Some(String(loc)) => loc
                _ => ""
              }
              { message, location, }
            }
            _ => { message: j.stringify(), location: "", }
          }
        String(message) => { message, location: "", }
        _ => { message: j.stringify(), location: "", }
      }
    },
    encode=d => {
      let m : Map[String, Json] = Map([
        ("name", Json::string("Defect")),
        ("message", Json::string(d.message)),
      ])
      if d.location != "" {
        m["location"] = Json::string(d.location)
      }
      Json::object(m)
    },
  )
}

///|
/// Bidirectional transformation decoding an absolute URL string into `ParsedUrl`
/// and encoding it back to its `href` string (Effect `SchemaTransformation.urlFromString`).
pub fn Transformation::url_from_string() -> Transformation[ParsedUrl, String] {
  {
    decode: Getter::transform_or_fail(s => {
      match ParsedUrl::parse(s) {
        Some(url) => url
        None =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Expected a valid URL string",
            ),
          )
      }
    }),
    encode: Getter::transform(u => u.href),
  }
}

///|
/// Bidirectional transformation decoding a URL query string into a nested bracket-path
/// `Map[String, Json]` tree and encoding back (Effect `SchemaTransformation.fromURLSearchParams`).
pub fn Transformation::from_url_search_params() -> Transformation[
  Map[String, Json],
  String,
] {
  {
    decode: Getter::decode_url_search_params(),
    encode: Getter::encode_url_search_params(),
  }
}

///|
/// Bidirectional transformation decoding flat `FormData` `(key, value)` entries into a
/// nested bracket-path `Map[String, Json]` tree and encoding back
/// (Effect `SchemaTransformation.fromFormData`).
pub fn Transformation::from_form_data() -> Transformation[
  Map[String, Json],
  Array[(String, Json)],
] {
  { decode: Getter::decode_form_data(), encode: Getter::encode_form_data(), }
}

// ---------------------------------------------------------------- Wave 5 directional getters & transformations

///|
/// Getter encoding `Bytes` into standard padded Base64 text
/// (Effect `SchemaGetter.encodeBase64`).
pub fn Getter::encode_base64() -> Getter[String, Bytes] {
  Getter::transform(bytes => @base64.encode(bytes))
}

///|
/// Getter decoding standard padded Base64 text into `Bytes`
/// (Effect `SchemaGetter.decodeBase64`).
pub fn Getter::decode_base64() -> Getter[Bytes, String] {
  Getter::transform_or_fail(text => {
    if !check_base64(text, false) {
      raise SchemaError(
        InvalidValue(
          actual=Some(Json::string(text)),
          message="Invalid base64 string",
        ),
      )
    }
    @base64.decode(text) catch {
      _ =>
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(text)),
            message="Invalid base64 string",
          ),
        )
    }
  })
}

///|
/// Getter decoding standard padded Base64 text into a UTF-8 `String`
/// (Effect `SchemaGetter.decodeBase64String`).
pub fn Getter::decode_base64_string() -> Getter[String, String] {
  Getter::decode_base64().compose(
    Getter::transform_or_fail(bytes => {
      @utf8.decode(bytes) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Invalid UTF-8 sequence in base64 payload",
            ),
          )
      }
    }),
  )
}

///|
/// Getter encoding `Bytes` into URL-safe Base64 text; `padding` defaults to `false`
/// (Effect `SchemaGetter.encodeBase64Url`).
pub fn Getter::encode_base64_url(
  padding~ : Bool = false,
) -> Getter[String, Bytes] {
  Getter::transform(bytes => {
    let encoded = @base64.encode(bytes)
      .replace_all(old="+", new="-")
      .replace_all(old="/", new="_")
    if padding {
      encoded
    } else {
      encoded.replace_all(old="=", new="")
    }
  })
}

///|
/// Getter decoding URL-safe Base64 text (padded or unpadded) into `Bytes`
/// (Effect `SchemaGetter.decodeBase64Url`).
pub fn Getter::decode_base64_url() -> Getter[Bytes, String] {
  Getter::transform_or_fail(text => {
    if !check_base64(text, true) {
      raise SchemaError(
        InvalidValue(
          actual=Some(Json::string(text)),
          message="Invalid base64url string",
        ),
      )
    }
    @base64.decode(base64url_to_std(text)) catch {
      _ =>
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(text)),
            message="Invalid base64url string",
          ),
        )
    }
  })
}

///|
/// Getter decoding URL-safe Base64 text into a UTF-8 `String`
/// (Effect `SchemaGetter.decodeBase64UrlString`).
pub fn Getter::decode_base64_url_string() -> Getter[String, String] {
  Getter::decode_base64_url().compose(
    Getter::transform_or_fail(bytes => {
      @utf8.decode(bytes) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Invalid UTF-8 sequence in base64url payload",
            ),
          )
      }
    }),
  )
}

///|
/// Getter encoding `Bytes` into lowercase hexadecimal text
/// (Effect `SchemaGetter.encodeHex`).
pub fn Getter::encode_hex() -> Getter[String, Bytes] {
  Getter::transform(bytes => @hex.encode(bytes))
}

///|
/// Getter decoding even-length hexadecimal text into `Bytes`
/// (Effect `SchemaGetter.decodeHex`).
pub fn Getter::decode_hex() -> Getter[Bytes, String] {
  Getter::transform_or_fail(text => {
    let chars = text.to_array()
    if chars.length() % 2 != 0 {
      raise SchemaError(
        InvalidValue(
          actual=Some(Json::string(text)),
          message="Invalid hexadecimal string",
        ),
      )
    }
    for c in chars {
      if !is_hex_char(c) {
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(text)),
            message="Invalid hexadecimal string",
          ),
        )
      }
    }
    @hex.decode(text) catch {
      _ =>
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(text)),
            message="Invalid hexadecimal string",
          ),
        )
    }
  })
}

///|
/// Getter decoding hexadecimal text into a UTF-8 `String`
/// (Effect `SchemaGetter.decodeHexString`).
pub fn Getter::decode_hex_string() -> Getter[String, String] {
  Getter::decode_hex().compose(
    Getter::transform_or_fail(bytes => {
      @utf8.decode(bytes) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Invalid UTF-8 sequence in hex payload",
            ),
          )
      }
    }),
  )
}

///|
/// Getter percent-encoding a URI component string
/// (Effect `SchemaGetter.encodeUriComponent`).
pub fn Getter::encode_uri_component() -> Getter[String, String] {
  Getter::transform(s => @percent.encode(s))
}

///|
/// Getter decoding a percent-encoded URI component string
/// (Effect `SchemaGetter.decodeUriComponent`).
pub fn Getter::decode_uri_component() -> Getter[String, String] {
  Getter::transform_or_fail(text => {
    @percent.decode(text) catch {
      _ =>
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(text)),
            message="Invalid percent-encoded URI component",
          ),
        )
    }
  })
}

///|
/// Getter parsing a JSON text string into `@json.Json`
/// (Effect `SchemaGetter.parseJson`).
pub fn Getter::parse_json() -> Getter[@json.Json, String] {
  Getter::transform_or_fail(text => {
    if json_nesting_exceeds(text, SCHEMA_JSON_MAX_DEPTH) {
      raise SchemaError(
        InvalidValue(
          actual=Some(Json::string(text)),
          message="JSON nested deeper than the maximum depth",
        ),
      )
    }
    @json.parse(text) catch {
      e =>
        raise SchemaError(
          InvalidValue(actual=Some(Json::string(text)), message=e.to_string()),
        )
    }
  })
}

///|
/// Getter serializing a `@json.Json` value into a JSON string with optional `indent`
/// (Effect `SchemaGetter.stringifyJson`).
pub fn Getter::stringify_json(indent? : Int32) -> Getter[String, @json.Json] {
  Getter::transform(j => {
    match indent {
      Some(n) => j.stringify(indent=n)
      None => j.stringify()
    }
  })
}

///|
/// Getter substituting `default_value()` whenever the input is `None`
/// (Effect `SchemaGetter.withDefault`).
pub fn[A] Getter::with_default(default_value : () -> A) -> Getter[A, A] {
  Getter::transform_optional(opt => {
    match opt {
      Some(v) => Some(v)
      None => Some(default_value())
    }
  })
}

///|
/// Getter requiring the input to be `Some`, failing with `MissingKey` (or `InvalidType`
/// when `expected` is provided) when the input is `None` (Effect `SchemaGetter.required`).
pub fn[A] Getter::required(expected? : String) -> Getter[A, A] {
  Getter::transform_optional_or_fail(opt => {
    match opt {
      Some(v) => Some(v)
      None =>
        match expected {
          Some(exp) => raise SchemaError(InvalidType(expected=exp, actual=None))
          None => raise SchemaError(MissingKey)
        }
    }
  })
}

///|
/// Bidirectional transformation decoding a JSON error object `{ message, location? }` into
/// `@Concurrent.Defect` and encoding it back to a JSON error object
/// (Effect `SchemaTransformation.errorFromJsonError`).
pub fn Transformation::error_from_json_error() -> Transformation[
  @Concurrent.Defect,
  @json.Json,
] {
  {
    decode: Getter::transform_or_fail(j => {
      match j {
        Object(m) =>
          match m.get("message") {
            Some(String(message)) => {
              let location = match m.get("location") {
                Some(String(loc)) => loc
                _ =>
                  match m.get("stack") {
                    Some(String(stk)) => stk
                    _ => ""
                  }
              }
              { message, location, }
            }
            _ =>
              raise SchemaError(
                InvalidValue(
                  actual=Some(j),
                  message="Expected a JSON error object with a string 'message' field",
                ),
              )
          }
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=Some(j),
              message="Expected a JSON error object with a string 'message' field",
            ),
          )
      }
    }),
    encode: Getter::transform(d => {
      let m : Map[String, Json] = Map([
        ("name", Json::string("Error")),
        ("message", Json::string(d.message)),
      ])
      if d.location != "" {
        m["location"] = Json::string(d.location)
      }
      Json::object(m)
    }),
  }
}

///|
/// Bidirectional transformation decoding a non-negative `@bigint.BigInt` byte count into
/// `@Data.ByteSize` and encoding it back to `@bigint.BigInt`
/// (Effect `SchemaTransformation.byteSizeFromBigInt`).
pub fn Transformation::byte_size_from_big_int() -> Transformation[
  @Data.ByteSize,
  @bigint.BigInt,
] {
  let max_bytes = @bigint.BigInt::from_int64(9223372036854775807L)
  {
    decode: Getter::transform_or_fail(n => {
      if n < 0N || n > max_bytes {
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(n.to_string())),
            message="Expected a non-negative bigint byte count",
          ),
        )
      }
      @Data.ByteSize::bytes(n.to_int64())
    }),
    encode: Getter::transform(bs => @bigint.BigInt::from_int64(bs.to_bytes())),
  }
}

///|
/// Bidirectional transformation decoding a non-negative safe-integer `Double` byte count
/// into `@Data.ByteSize` and encoding it back to `Double`
/// (Effect `SchemaTransformation.byteSizeFromNumber`).
pub fn Transformation::byte_size_from_number() -> Transformation[
  @Data.ByteSize,
  Double,
] {
  let max_safe_d = max_safe_integer.to_double()
  {
    decode: Getter::transform_or_fail(d => {
      if !is_finite_double(d) || d < 0.0 || d != d.floor() || d > max_safe_d {
        raise SchemaError(
          InvalidValue(
            actual=Some(double_to_json(d)),
            message="Expected a non-negative safe-integer byte count",
          ),
        )
      }
      @Data.ByteSize::bytes(d.to_int64())
    }),
    encode: Getter::transform_or_fail(bs => {
      let n = bs.to_bytes()
      if n > max_safe_integer {
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::string(n.to_string())),
            message="Expected a ByteSize representable as a safe integer",
          ),
        )
      }
      n.to_double()
    }),
  }
}

///|
/// Getter wrapping an optional input `A?` into `Some(A?)` so absent inputs become `Some(None)`
/// and present inputs become `Some(Some(a))` (Effect `SchemaTransformation.optionFromOptional`).
pub fn[A] Transformation::option_from_optional() -> Getter[A?, A] {
  Getter::transform_optional(opt => Some(opt))
}

///|
/// Bidirectional transformation mapping an optional key `A?` to `Some(A?)` on decode
/// and flattening `Some(None)` back to an omitted key `None` on encode
/// (Effect `SchemaTransformation.optionFromOptionalKey`).
pub fn[A] Transformation::option_from_optional_key() -> Transformation[A?, A] {
  Transformation::transform_optional(decode=opt => Some(opt), encode=opt => {
    match opt {
      Some(Some(a)) => Some(a)
      _ => None
    }
  })
}
