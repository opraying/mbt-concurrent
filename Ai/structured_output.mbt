/// - **Overlay**: higher-order — Effect-v4 OpenAI and Anthropic structured-output JSON Schema transforms.

///|
let openai_formats : Map[String, Unit] = {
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
    Some(String(existing)) =>
      obj["description"] = Json::string("\{existing}\n\{extra}")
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
                (typ is None || typ is Some("string")) {
                out["format"] = kv.1
              } else {
                unsupported_format = Some(fmt)
              }
            _ => ()
          }
        } else if openai_keywords.contains(kv.0) {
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
/// level). Unsupported formats are moved into the description; only
/// `additionalProperties: false` is kept.
#alias(to_codec_open_ai)
pub fn to_codec_openai(schema : Json) -> Json {
  fn walk(j : Json) -> Json {
    filter_openai_keywords(hoist_all_of_descriptions(transform_object(j, walk)))
  }

  walk(schema)
}

///|
/// Transform a JSON Schema into the subset Anthropic structured outputs
/// accept (Effect `AnthropicStructuredOutput.toCodecAnthropic`). The
/// current Effect transform is the OpenAI filter plus hoisting `allOf`
/// descriptions; this port matches that surface.
pub fn to_codec_anthropic(schema : Json) -> Json {
  to_codec_openai(schema)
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
