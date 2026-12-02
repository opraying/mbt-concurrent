/// - **Overlay**: builder-values — the header parameters a caller may protect when signing or encrypting, and their encoding with fixed and key-management parameters.

///|
/// Header parameters to protect when signing (`Jws`) or encrypting (`Jwe`):
/// Effect `Jws.Header` / `Jwe.Header`. `alg` (and `enc`) come from the key and the
/// call, and `kid` defaults to the key's.
///
/// `crit` lists extension parameters the recipient must understand (RFC 7515
/// section 4.1.11): each must be one of `extra`, and none can be a registered
/// parameter. `extra` holds additional JSON-valued parameters; it cannot repeat a
/// name or set a parameter the operation controls (`alg`, `b64`, `enc`, `zip`,
/// `iv`, `tag`, `p2s`, `p2c`, `epk`, `apu`, `apv`).
pub struct JoseHeader {
  priv kid : String?
  priv typ : String?
  priv cty : String?
  priv crit : Array[String]
  priv extra : Array[(String, Json)]
}

///|
/// Build a header. See `JoseHeader` for the rules checked when it is used.
pub fn JoseHeader::make(
  kid? : String,
  typ? : String,
  cty? : String,
  crit? : ArrayView[String],
  extra? : ArrayView[(String, Json)],
) -> JoseHeader {
  {
    kid,
    typ,
    cty,
    crit: match crit {
      Some(c) => c.to_owned()
      None => []
    },
    extra: match extra {
      Some(e) => e.to_owned()
      None => []
    },
  }
}

///|
/// Parameters only the operations set.
let jws_reserved : Array[String] = ["alg", "b64", "crit", "kid", "typ", "cty"]

///|
let jwe_reserved : Array[String] = [
  "alg", "enc", "zip", "iv", "tag", "p2s", "p2c", "epk", "apu", "apv", "crit", "kid",
  "typ", "cty",
]

///|
/// Encodes a protected header: `fixed` first, then `kid` (the header's, else the
/// key's), `typ`, `cty`, `crit`, the extra parameters, and `trailing`
/// key-management parameters. Returns the base64url segment and the members.
fn encode_header(
  fixed : ArrayView[(String, Json)],
  key_kid : String?,
  header : JoseHeader?,
  reserved : ArrayView[String],
  trailing : ArrayView[(String, Json)],
) -> (String, Map[String, Json]) raise JoseError {
  let members : Map[String, Json] = Map([])
  for f in fixed {
    members[f.0] = f.1
  }
  let header = match header {
    Some(h) => h
    None => JoseHeader::make()
  }
  match (header.kid, key_kid) {
    (Some(kid), _) | (None, Some(kid)) => members["kid"] = Json::string(kid)
    (None, None) => ()
  }
  match header.typ {
    Some(typ) => members["typ"] = Json::string(typ)
    None => ()
  }
  match header.cty {
    Some(cty) => members["cty"] = Json::string(cty)
    None => ()
  }
  let extra_names : Array[String] = []
  for e in header.extra {
    if reserved.contains(e.0) {
      invalid_argument(
        "The \{e.0} header parameter cannot be set as an extra parameter",
      )
    }
    if extra_names.contains(e.0) {
      invalid_argument("The \{e.0} header parameter is set twice")
    }
    extra_names.push(e.0)
  }
  if header.crit.length() > 0 {
    let seen : Array[String] = []
    for name in header.crit {
      if registered_header_names.contains(name) {
        invalid_argument("crit cannot list the registered parameter \{name}")
      }
      if seen.contains(name) || !extra_names.contains(name) {
        invalid_argument(
          "crit must list distinct extra parameters of the header",
        )
      }
      seen.push(name)
    }
    members["crit"] = Json::array(header.crit.map(name => Json::string(name)))
  }
  for e in header.extra {
    members[e.0] = e.1
  }
  for t in trailing {
    members[t.0] = t.1
  }
  (b64u(utf8(Json::object(members).stringify())), members)
}

///|
/// Decodes a protected header segment into a JSON object.
fn decode_header_object(
  segment : StringView,
) -> Map[String, Json] raise JoseError {
  if decode_segment(segment) is Some(bytes) &&
    parse_json_object(bytes) is Some(map) {
    return map
  }
  invalid_token("The protected header is not a base64url JSON object")
}

///|
/// Reads `kid`, `typ` and `cty`, which must be strings when present.
fn header_strings(
  map : Map[String, Json],
) -> (String?, String?, String?) raise JoseError {
  match
    (
      optional_string(map, "kid"),
      optional_string(map, "typ"),
      optional_string(map, "cty"),
    ) {
    (Ok(kid), Ok(typ), Ok(cty)) => (kid, typ, cty)
    _ =>
      invalid_token(
        "The protected header has unsupported or malformed parameters",
      )
  }
}
