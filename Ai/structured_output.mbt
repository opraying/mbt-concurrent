/// - **Overlay**: higher-order — Effect-v4 OpenAI and Anthropic structured-output JSON Schema transforms.

///|
let openai_formats : Map[String, Unit] = {
  "date-time": (),
  "time": (),
  "date": (),
  "duration": (),
  "email": (),
  "hostname": (),
  "ipv4": (),
  "ipv6": (),
  "uuid": (),
}

///|
let anthropic_formats : Map[String, Unit] = {
  "date-time": (),
  "time": (),
  "date": (),
  "duration": (),
  "email": (),
  "hostname": (),
  "uri": (),
  "ipv4": (),
  "ipv6": (),
  "uuid": (),
}

///|
let openai_keywords : Map[String, Unit] = {
  "$ref": (),
  "type": (),
  "title": (),
  "description": (),
  "enum": (),
  "anyOf": (),
  "properties": (),
  "required": (),
  "additionalProperties": (),
  "items": (),
  "pattern": (),
  "multipleOf": (),
  "minimum": (),
  "exclusiveMinimum": (),
  "maximum": (),
  "exclusiveMaximum": (),
  "minItems": (),
  "maxItems": (),
}

///|
let openai_normalizable_all_of_keywords : Map[String, Unit] = {
  "$ref": (),
  "title": (),
  "enum": (),
  "anyOf": (),
  "format": (),
  "multipleOf": (),
}

///|
let anthropic_keywords : Map[String, Unit] = {
  "$ref": (),
  "type": (),
  "title": (),
  "description": (),
  "enum": (),
  "const": (),
  "anyOf": (),
  "allOf": (),
  "properties": (),
  "required": (),
  "additionalProperties": (),
  "items": (),
  "pattern": (),
}

///|
fn append_description(obj : Map[String, Json], extra : String) -> Unit {
  match obj.get("description") {
    Some(String(existing)) => {
      let parts = existing.split(" and ").collect()
      let mut dup = false
      for part in parts {
        if part == extra {
          dup = true
          break
        }
      }
      if !dup {
        obj["description"] = Json::string("\{existing} and \{extra}")
      }
    }
    _ => obj["description"] = Json::string(extra)
  }
}

///|
fn transform_object(schema : Json, transform : (Json) -> Json) -> Json {
  match schema {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for kv in m {
        if kv.0 == "properties" {
          match kv.1 {
            Object(props) => {
              let next : Map[String, Json] = Map([])
              for p in props {
                next[p.0] = transform(p.1)
              }
              out[kv.0] = Json::object(next)
            }
            other => out[kv.0] = transform(other)
          }
        } else if kv.0 == "items" || kv.0 == "additionalProperties" {
          out[kv.0] = transform(kv.1)
        } else if kv.0 == "anyOf" || kv.0 == "allOf" || kv.0 == "oneOf" {
          match kv.1 {
            Array(arr) => out[kv.0] = Json::array(arr.map(v => transform(v)))
            other => out[kv.0] = transform(other)
          }
        } else if kv.0 == "$defs" || kv.0 == "definitions" {
          match kv.1 {
            Object(defs) => {
              let next : Map[String, Json] = Map([])
              for d in defs {
                next[d.0] = transform(d.1)
              }
              out[kv.0] = Json::object(next)
            }
            other => out[kv.0] = other
          }
        } else {
          out[kv.0] = kv.1
        }
      }
      Json::object(out)
    }
    Array(arr) => Json::array(arr.map(v => transform(v)))
    other => other
  }
}

///|
fn openai_supports_type(key : String, typ : String?) -> Bool {
  match typ {
    None => true
    Some(t) =>
      match key {
        "pattern" | "format" => t == "string"
        "multipleOf"
        | "minimum"
        | "exclusiveMinimum"
        | "maximum"
        | "exclusiveMaximum" => t == "number" || t == "integer"
        "items" | "minItems" | "maxItems" => t == "array"
        "properties"
        | "patternProperties"
        | "required"
        | "additionalProperties" => t == "object"
        _ => true
      }
  }
}

///|
fn merge_min_bound(
  schema : Map[String, Json],
  key : String,
  value : Json,
) -> Unit {
  guard value is Number(v, ..) else { return }
  match schema.get(key) {
    Some(Number(curr, ..)) => if v > curr { schema[key] = value }
    _ => schema[key] = value
  }
}

///|
fn merge_max_bound(
  schema : Map[String, Json],
  key : String,
  value : Json,
) -> Unit {
  guard value is Number(v, ..) else { return }
  match schema.get(key) {
    Some(Number(curr, ..)) => if v < curr { schema[key] = value }
    _ => schema[key] = value
  }
}

///|
fn merge_lower_bound(
  schema : Map[String, Json],
  key : String,
  value : Json,
) -> Unit {
  guard value is Number(v, ..) else {
    if !schema.contains(key) {
      schema[key] = value
    }
    return
  }
  let mut cur_val : Double? = None
  let mut cur_excl = false
  match schema.get("minimum") {
    Some(Number(m, ..)) => {
      cur_val = Some(m)
      cur_excl = false
    }
    _ => ()
  }
  match schema.get("exclusiveMinimum") {
    Some(Number(em, ..)) =>
      match cur_val {
        None => {
          cur_val = Some(em)
          cur_excl = true
        }
        Some(cv) =>
          if em >= cv {
            cur_val = Some(em)
            cur_excl = true
          }
      }
    _ => ()
  }
  let cand_excl = key == "exclusiveMinimum"
  let take_cand = match cur_val {
    None => true
    Some(cv) => v > cv || (v == cv && cand_excl)
  }
  if take_cand {
    cur_val = Some(v)
    cur_excl = cand_excl
  }
  schema.remove("minimum")
  schema.remove("exclusiveMinimum")
  if cur_val is Some(best) {
    schema[if cur_excl { "exclusiveMinimum" } else { "minimum" }] = Json::number(
      best,
    )
  }
}

///|
fn merge_upper_bound(
  schema : Map[String, Json],
  key : String,
  value : Json,
) -> Unit {
  guard value is Number(v, ..) else {
    if !schema.contains(key) {
      schema[key] = value
    }
    return
  }
  let mut cur_val : Double? = None
  let mut cur_excl = false
  match schema.get("maximum") {
    Some(Number(m, ..)) => {
      cur_val = Some(m)
      cur_excl = false
    }
    _ => ()
  }
  match schema.get("exclusiveMaximum") {
    Some(Number(em, ..)) =>
      match cur_val {
        None => {
          cur_val = Some(em)
          cur_excl = true
        }
        Some(cv) =>
          if em <= cv {
            cur_val = Some(em)
            cur_excl = true
          }
      }
    _ => ()
  }
  let cand_excl = key == "exclusiveMaximum"
  let take_cand = match cur_val {
    None => true
    Some(cv) => v < cv || (v == cv && cand_excl)
  }
  if take_cand {
    cur_val = Some(v)
    cur_excl = cand_excl
  }
  schema.remove("maximum")
  schema.remove("exclusiveMaximum")
  if cur_val is Some(best) {
    schema[if cur_excl { "exclusiveMaximum" } else { "maximum" }] = Json::number(
      best,
    )
  }
}

///|
fn normalize_openai_all_of(schema : Json) -> Json {
  match schema {
    Object(m) =>
      match m.get("allOf") {
        Some(Array(members)) => {
          let out : Map[String, Json] = Map([])
          let patterns : Array[String] = []
          let base_keys : Map[String, Unit] = Map([])
          let member_keys : Map[String, Unit] = Map([])
          let ambiguous_keys : Map[String, Unit] = Map([])
          for kv in m {
            if kv.0 == "allOf" {
              continue
            }
            base_keys[kv.0] = ()
            if kv.0 == "pattern" {
              match kv.1 {
                String(p) => patterns.push(p)
                _ => out[kv.0] = kv.1
              }
            } else {
              out[kv.0] = kv.1
            }
          }
          for item in members {
            match item {
              Object(mm) =>
                for kv in mm {
                  match kv.0 {
                    "description" =>
                      if kv.1 is String(d) {
                        append_description(out, d)
                      }
                    "pattern" => if kv.1 is String(p) { patterns.push(p) }
                    "minimum" | "exclusiveMinimum" =>
                      merge_lower_bound(out, kv.0, kv.1)
                    "maximum" | "exclusiveMaximum" =>
                      merge_upper_bound(out, kv.0, kv.1)
                    "minItems" => merge_min_bound(out, kv.0, kv.1)
                    "maxItems" => merge_max_bound(out, kv.0, kv.1)
                    _ =>
                      if openai_normalizable_all_of_keywords.contains(kv.0) &&
                        !base_keys.contains(kv.0) &&
                        !ambiguous_keys.contains(kv.0) {
                        if !member_keys.contains(kv.0) {
                          out[kv.0] = kv.1
                          member_keys[kv.0] = ()
                        } else if out.get(kv.0) != Some(kv.1) {
                          out.remove(kv.0)
                          member_keys.remove(kv.0)
                          ambiguous_keys[kv.0] = ()
                        }
                      }
                  }
                }
              _ => ()
            }
          }
          let unique_patterns : Array[String] = []
          for p in patterns {
            if !unique_patterns.contains(p) {
              unique_patterns.push(p)
            }
          }
          if unique_patterns.length() == 1 {
            out["pattern"] = Json::string(unique_patterns[0])
          } else if unique_patterns.length() > 1 {
            let sb = StringBuilder()
            sb.write_char('^')
            for src in unique_patterns {
              sb.write_string("(?=[\\s\\S]*?(?:")
              sb.write_string(src)
              sb.write_string("))")
            }
            out["pattern"] = Json::string(sb.to_string())
          }
          Json::object(out)
        }
        _ => schema
      }
    _ => schema
  }
}

///|
fn hoist_all_of_descriptions(schema : Json) -> Json {
  match schema {
    Object(m) =>
      match m.get("allOf") {
        Some(Array(members)) => {
          let out : Map[String, Json] = Map([])
          for kv in m {
            if kv.0 != "allOf" {
              out[kv.0] = kv.1
            }
          }
          let kept : Array[Json] = []
          let schema_type = match m.get("type") {
            Some(String(t)) => Some(t)
            _ => None
          }
          for item in members {
            match item {
              Object(mm) => {
                let rest : Map[String, Json] = Map([])
                for kv in mm {
                  match kv.0 {
                    "description" =>
                      match kv.1 {
                        String(d) => append_description(out, d)
                        _ => ()
                      }
                    "format" =>
                      if !out.contains("format") {
                        out["format"] = kv.1
                      }
                    "title" => if !out.contains("title") { out["title"] = kv.1 }
                    "pattern" =>
                      if schema_type is Some(t) && t != "string" {
                        ()
                      } else {
                        rest[kv.0] = kv.1
                      }
                    _ => rest[kv.0] = kv.1
                  }
                }
                if !rest.is_empty() {
                  kept.push(Json::object(rest))
                }
              }
              _ => ()
            }
          }
          if !kept.is_empty() {
            out["allOf"] = Json::array(kept)
          }
          Json::object(out)
        }
        _ => schema
      }
    _ => schema
  }
}

///|
fn filter_openai_keywords(schema : Json) -> Json {
  match schema {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      let typ = match m.get("type") {
        Some(String(t)) => Some(t)
        _ => None
      }
      let mut unsupported_format : String? = None
      for kv in m {
        if kv.0 == "format" {
          match kv.1 {
            String(fmt) =>
              if openai_formats.contains(fmt) &&
                openai_supports_type("format", typ) {
                out["format"] = kv.1
              } else {
                unsupported_format = Some(fmt)
              }
            _ => ()
          }
        } else if openai_keywords.contains(kv.0) &&
          openai_supports_type(kv.0, typ) {
          if kv.0 != "additionalProperties" || kv.1 is False {
            out[kv.0] = kv.1
          }
        }
      }
      if unsupported_format is Some(fmt) {
        append_description(out, "a value with a format of \{fmt}")
      }
      if out.get("type") == Some(Json::string("object")) &&
        !out.contains("properties") &&
        out.get("additionalProperties") == Some(Json::boolean(false)) {
        out["properties"] = Json::object(Map([]))
      }
      Json::object(out)
    }
    other => other
  }
}

///|
fn filter_anthropic_keywords(schema : Json) -> Json {
  match schema {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      let typ = match m.get("type") {
        Some(String(t)) => Some(t)
        _ => None
      }
      let mut unsupported_format : String? = None
      for kv in m {
        if kv.0 == "format" {
          match kv.1 {
            String(fmt) =>
              if anthropic_formats.contains(fmt) &&
                (typ is None || typ is Some("string")) {
                out["format"] = kv.1
              } else {
                unsupported_format = Some(fmt)
              }
            _ => ()
          }
        } else if anthropic_keywords.contains(kv.0) {
          if kv.0 != "additionalProperties" || kv.1 is False {
            out[kv.0] = kv.1
          }
        }
      }
      if unsupported_format is Some(fmt) {
        append_description(out, "a value with a format of \{fmt}")
      }
      Json::object(out)
    }
    other => other
  }
}

///|
/// Transform a JSON Schema into the subset OpenAI structured outputs accept
/// (Effect `OpenAiStructuredOutput.toCodecOpenAI` at the schema-document
/// level). Flattens `allOf`, enforces type-appropriate keywords, keeps OpenAI
/// numeric/array bounds, moves unsupported formats into `description`, and
/// ensures empty strict objects carry `"properties": {}`.
#alias(to_codec_open_ai)
pub fn to_codec_openai(schema : Json) -> Json {
  fn walk(j : Json) -> Json {
    filter_openai_keywords(normalize_openai_all_of(transform_object(j, walk)))
  }

  walk(schema)
}

///|
/// Transform a JSON Schema into the subset Anthropic structured outputs
/// accept (Effect `AnthropicStructuredOutput.toCodecAnthropic`). Hoists
/// `allOf` descriptions/format/title while preserving Anthropic's supported
/// keyword set (`const`, `allOf`, `uri` format).
pub fn to_codec_anthropic(schema : Json) -> Json {
  fn walk(j : Json) -> Json {
    filter_anthropic_keywords(
      hoist_all_of_descriptions(transform_object(j, walk)),
    )
  }

  walk(schema)
}

///|
/// Structured-output JSON Schema transformer function (Effect
/// `LanguageModel.CodecTransformer`).
pub type CodecTransformer = (Json) -> Json

///|
fn resolve_ref_key(ref_str : String) -> String? {
  let defs_prefix = "#/$defs/"
  if ref_str.has_prefix(defs_prefix) {
    return Some(ref_str[defs_prefix.length():].to_owned())
  }
  let legacy_prefix = "#/definitions/"
  if ref_str.has_prefix(legacy_prefix) {
    return Some(ref_str[legacy_prefix.length():].to_owned())
  }
  None
}

///|
/// The default structured-output codec transformer (Effect
/// `LanguageModel.defaultCodecTransformer`): passes the schema through
/// without provider-specific rewrites, resolves a top-level `$ref` against
/// `$defs` / `definitions`, and copies non-empty definitions into `$defs`.
pub fn default_codec_transformer(schema : Json) -> Json {
  match schema {
    Object(m) => {
      let defs : Map[String, Json] = Map([])
      match m.get("definitions") {
        Some(Object(d)) =>
          for kv in d {
            defs[kv.0] = kv.1
          }
        _ => ()
      }
      match m.get("$defs") {
        Some(Object(d)) =>
          for kv in d {
            defs[kv.0] = kv.1
          }
        _ => ()
      }
      let out : Map[String, Json] = Map([])
      let mut resolved = false
      match m.get("$ref") {
        Some(String(ref_str)) =>
          match resolve_ref_key(ref_str) {
            Some(key) =>
              match defs.get(key) {
                Some(Object(target)) => {
                  resolved = true
                  for kv in target {
                    out[kv.0] = kv.1
                  }
                  for kv in m {
                    if kv.0 != "$ref" &&
                      kv.0 != "$defs" &&
                      kv.0 != "definitions" &&
                      !out.contains(kv.0) {
                      out[kv.0] = kv.1
                    }
                  }
                }
                _ => ()
              }
            None => ()
          }
        _ => ()
      }
      if !resolved {
        for kv in m {
          if kv.0 != "$defs" && kv.0 != "definitions" {
            out[kv.0] = kv.1
          }
        }
      }
      if !defs.is_empty() {
        out["$defs"] = Json::object(defs)
      }
      Json::object(out)
    }
    other => other
  }
}

///|
/// Default codec transformer for a typed `@Schema.Schema[A]` (Effect
/// `LanguageModel.defaultCodecTransformer`): returns the original codec
/// alongside its transformed JSON Schema.
pub fn[A] default_codec_transformer_schema(
  schema : @Schema.Schema[A],
) -> (@Schema.Schema[A], Json) {
  (schema, default_codec_transformer(schema.to_json_schema()))
}
