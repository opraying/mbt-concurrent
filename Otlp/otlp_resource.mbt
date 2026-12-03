/// - **Overlay**: builder-values — OpenTelemetry OTLP resource metadata, attribute values, and configuration loader.

///|
/// OTLP `AnyValue` representation for scalar, array, key/value-list, and byte attributes.
#derive(Eq, @debug.Debug)
pub(all) enum OtlpAttributeValue {
  StringValue(String)
  BoolValue(Bool)
  IntValue(Int64)
  DoubleValue(Double)
  ArrayValue(Array[OtlpAttributeValue])
  KvListValue(Array[OtlpKeyValue])
  BytesValue(Bytes)
}

///|
/// Format an `OtlpAttributeValue` for debugging/display.
pub fn OtlpAttributeValue::output(
  self : OtlpAttributeValue,
  logger : &Logger,
) -> Unit {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl Show for OtlpAttributeValue with fn output(self, logger) {
  OtlpAttributeValue::output(self, logger)
}

///|
/// Encode this `OtlpAttributeValue` to OTLP/JSON (`stringValue`, `boolValue`,
/// `intValue`, `doubleValue`, `arrayValue`, `kvlistValue`, or base64 `bytesValue`).
pub fn OtlpAttributeValue::to_json(self : OtlpAttributeValue) -> @json.Json {
  match self {
    StringValue(s) =>
      @json.Json::object(Map([("stringValue", @json.Json::string(s))]))
    BoolValue(b) =>
      @json.Json::object(Map([("boolValue", @json.Json::boolean(b))]))
    // Like Effect for a JS number: a safe integer is a JSON number, a larger
    // one a decimal string (exact beyond 2^53).
    IntValue(n) => @json.Json::object(Map([("intValue", otlp_count_json(n))]))
    DoubleValue(d) =>
      @json.Json::object(Map([("doubleValue", otlp_double_json(d))]))
    ArrayValue(items) => {
      let encoded : Array[@json.Json] = []
      for item in items {
        encoded.push(item.to_json())
      }
      @json.Json::object(
        Map([
          (
            "arrayValue",
            @json.Json::object(Map([("values", @json.Json::array(encoded))])),
          ),
        ]),
      )
    }
    KvListValue(entries) => {
      let encoded : Array[@json.Json] = []
      for entry in entries {
        encoded.push(entry.to_json())
      }
      @json.Json::object(
        Map([
          (
            "kvlistValue",
            @json.Json::object(Map([("values", @json.Json::array(encoded))])),
          ),
        ]),
      )
    }
    BytesValue(bs) =>
      @json.Json::object(
        Map([("bytesValue", @json.Json::string(@base64.encode(bs)))]),
      )
  }
}

///|
/// An OTLP attribute represented as a string key and typed `OtlpAttributeValue`.
#derive(Eq, @debug.Debug)
pub(all) struct OtlpKeyValue {
  key : String
  value : OtlpAttributeValue
}

///|
/// Format an `OtlpKeyValue` for debugging/display.
pub fn OtlpKeyValue::output(self : OtlpKeyValue, logger : &Logger) -> Unit {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl Show for OtlpKeyValue with fn output(self, logger) {
  OtlpKeyValue::output(self, logger)
}

///|
/// Encode this `OtlpKeyValue` as an OTLP/JSON `{ "key": ..., "value": ... }` object.
pub fn OtlpKeyValue::to_json(self : OtlpKeyValue) -> @json.Json {
  @json.Json::object(
    Map([("key", @json.Json::string(self.key)), ("value", self.value.to_json())]),
  )
}

///|
/// OTLP resource metadata attached to exported logs, metrics, and traces
/// (Effect `OtlpResource.Resource`).
#derive(Eq, @debug.Debug)
pub(all) struct OtlpResource {
  attributes : Array[OtlpKeyValue]
  dropped_attributes_count : Int32
}

///|
/// Format an `OtlpResource` for debugging/display.
pub fn OtlpResource::output(self : OtlpResource, logger : &Logger) -> Unit {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl Show for OtlpResource with fn output(self, logger) {
  OtlpResource::output(self, logger)
}

///|
let otlp_resource_tag : @Layer.ServiceTag[OtlpResource] = @Layer.ServiceTag::new(
  "opraying/concurrent/Otlp/OtlpResource",
)

///|
/// Service tag under which an `OtlpResource` can be registered in a `@Layer.Context`.
pub fn OtlpResource::tag() -> @Layer.ServiceTag[OtlpResource] {
  otlp_resource_tag
}

///|
/// Create an OTLP resource from service metadata and additional attributes.
/// Adds `telemetry.sdk.*` defaults (`telemetry.sdk.name`, `telemetry.sdk.language`,
/// `telemetry.sdk.version`); custom attributes override SDK defaults, and explicit
/// `service_name` / `service_version` override matching attributes.
pub fn OtlpResource::make(
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
) -> OtlpResource {
  let order : Array[String] = []
  let table : Map[String, OtlpAttributeValue] = Map([])
  let put = (k : String, v : OtlpAttributeValue) => {
    if !table.contains(k) {
      order.push(k)
    }
    table[k] = v
  }
  put("telemetry.sdk.name", StringValue("opraying/concurrent"))
  put("telemetry.sdk.language", StringValue("moonbit"))
  put("telemetry.sdk.version", StringValue(@Concurrent.version()))
  for pair in attributes {
    let (k, v) = pair
    put(k, v)
  }
  if service_name is Some(sn) && !sn.is_empty() {
    put("service.name", StringValue(sn))
  }
  if service_version is Some(sv) && !sv.is_empty() {
    put("service.version", StringValue(sv))
  }
  let attrs : Array[OtlpKeyValue] = []
  for k in order {
    if table.get(k) is Some(v) {
      attrs.push({ key: k, value: v, })
    }
  }
  { attributes: attrs, dropped_attributes_count: 0, }
}

///|
/// Create an OTLP resource from explicit options and OpenTelemetry configuration
/// (`OTEL_SERVICE_NAME`, `OTEL_SERVICE_VERSION`, `OTEL_RESOURCE_ATTRIBUTES`) read
/// through `provider` (defaults to `@Config.ConfigProvider::from_env()`).
///
/// Precedence: explicit `service_name` / `service_version` > explicit matching
/// attributes > `OTEL_SERVICE_NAME` / `OTEL_SERVICE_VERSION` > matching keys in
/// `OTEL_RESOURCE_ATTRIBUTES`. Returns `Err(ConfigError::Missing)` if no service
/// name is supplied anywhere, or `Err(ConfigError::InvalidData)` on malformed
/// percent-encoding in `OTEL_RESOURCE_ATTRIBUTES`.
pub fn OtlpResource::from_config(
  service_name? : String,
  service_version? : String,
  attributes~ : ArrayView[(String, OtlpAttributeValue)] = [],
  provider? : @Config.ConfigProvider,
) -> Result[OtlpResource, @Config.ConfigError] {
  let cfg_provider = match provider {
    Some(p) => p
    None => @Config.ConfigProvider::from_env()
  }
  let env_attrs : Array[(String, String)] = match
    otlp_cfg_string_opt(cfg_provider, "OTEL_RESOURCE_ATTRIBUTES") {
    Err(err) => return Err(err)
    Ok(None) => []
    Ok(Some(raw)) =>
      match otlp_parse_kv_pairs(raw, decode_key=true, keep_empty_values=true) {
        Ok(pairs) => pairs
        Err(msg) =>
          return Err(
            @Config.ConfigError::InvalidData(["OTEL_RESOURCE_ATTRIBUTES"], msg),
          )
      }
  }
  let env_map : Map[String, String] = Map([])
  for pair in env_attrs {
    let (k, v) = pair
    env_map[k] = v
  }
  let explicit_attr_string = (target : String) => {
    let mut found : String? = None
    for pair in attributes {
      let (k, v) = pair
      if k == target {
        if v is StringValue(s) && !s.is_empty() {
          found = Some(s)
        }
      }
    }
    found
  }
  let env_service_name = match
    otlp_cfg_string_opt(cfg_provider, "OTEL_SERVICE_NAME") {
    Err(err) => return Err(err)
    Ok(v) => v
  }
  let resolved_service_name : String? = match service_name {
    Some(s) if !s.is_empty() => Some(s)
    _ =>
      match explicit_attr_string("service.name") {
        Some(s) => Some(s)
        None =>
          match env_service_name {
            Some(s) if !s.is_empty() => Some(s)
            _ =>
              match env_map.get("service.name") {
                Some(s) if !s.is_empty() => Some(s)
                _ => None
              }
          }
      }
  }
  guard resolved_service_name is Some(sn) else {
    return Err(
      @Config.ConfigError::Missing(
        ["OTEL_SERVICE_NAME"],
        "Missing OTEL_SERVICE_NAME (or service_name / service.name attribute)",
      ),
    )
  }
  let env_service_version = match
    otlp_cfg_string_opt(cfg_provider, "OTEL_SERVICE_VERSION") {
    Err(err) => return Err(err)
    Ok(v) => v
  }
  let resolved_service_version : String? = match service_version {
    Some(s) if !s.is_empty() => Some(s)
    _ =>
      match explicit_attr_string("service.version") {
        Some(s) => Some(s)
        None =>
          match env_service_version {
            Some(s) if !s.is_empty() => Some(s)
            _ =>
              match env_map.get("service.version") {
                Some(s) if !s.is_empty() => Some(s)
                _ => None
              }
          }
      }
  }
  let merged : Array[(String, OtlpAttributeValue)] = []
  for pair in env_attrs {
    let (k, v) = pair
    if k != "service.name" && k != "service.version" {
      merged.push((k, StringValue(v)))
    }
  }
  for pair in attributes {
    let (k, v) = pair
    if k != "service.name" && k != "service.version" {
      merged.push((k, v))
    }
  }
  Ok(
    OtlpResource::make(
      service_name=sn,
      service_version?=resolved_service_version,
      attributes=merged[:],
    ),
  )
}

///|
/// Return the `service.name` string attribute from this `OtlpResource`, if present.
pub fn OtlpResource::service_name(self : OtlpResource) -> String? {
  for attr in self.attributes {
    if attr.key == "service.name" {
      if attr.value is StringValue(s) && !s.is_empty() {
        return Some(s)
      }
    }
  }
  None
}

///|
/// Return the `service.name` attribute from this `OtlpResource`, aborting if missing
/// or not a non-empty string (Effect `OtlpResource.serviceNameUnsafe`).
pub fn OtlpResource::service_name_unsafe(self : OtlpResource) -> String {
  match self.service_name() {
    Some(name) => name
    None => abort("OtlpResource does not contain a service.name attribute")
  }
}

///|
/// Convert a dynamic `@json.Json` value into an `OtlpAttributeValue`
/// (Effect `OtlpResource.unknownToAttributeValue`).
pub fn OtlpResource::unknown_to_attribute_value(
  value : @json.Json,
) -> OtlpAttributeValue {
  match value {
    String(s) => StringValue(s)
    True => BoolValue(true)
    False => BoolValue(false)
    Null => StringValue("null")
    Number(n, ..) =>
      if !n.is_nan() &&
        !n.is_inf() &&
        n.floor() == n &&
        n >= -9223372036854775808.0 &&
        n < 9223372036854775808.0 {
        IntValue(n.to_int64())
      } else {
        DoubleValue(n)
      }
    Array(items) => {
      let out : Array[OtlpAttributeValue] = []
      for item in items {
        out.push(OtlpResource::unknown_to_attribute_value(item))
      }
      ArrayValue(out)
    }
    Object(map) => {
      let kvs : Array[OtlpKeyValue] = []
      map.each((k, v) => {
        kvs.push({ key: k, value: OtlpResource::unknown_to_attribute_value(v), })
      })
      KvListValue(kvs)
    }
  }
}

///|
/// Convert key/`@json.Json` pairs into OTLP `OtlpKeyValue` attributes
/// (Effect `OtlpResource.entriesToAttributes`).
pub fn OtlpResource::entries_to_attributes(
  entries : ArrayView[(String, @json.Json)],
) -> Array[OtlpKeyValue] {
  let out : Array[OtlpKeyValue] = []
  for pair in entries {
    let (key, value) = pair
    out.push({ key, value: OtlpResource::unknown_to_attribute_value(value), })
  }
  out
}

///|
/// Encode this `OtlpResource` as an OTLP/JSON `{ "attributes": [...], "droppedAttributesCount": ... }` object.
pub fn OtlpResource::to_otlp_json(self : OtlpResource) -> @json.Json {
  let attrs : Array[@json.Json] = []
  for attr in self.attributes {
    attrs.push(attr.to_json())
  }
  @json.Json::object(
    Map([
      ("attributes", @json.Json::array(attrs)),
      (
        "droppedAttributesCount",
        @json.Json::number(self.dropped_attributes_count.to_double()),
      ),
    ]),
  )
}

///|
fn string_entries_to_otlp_json_array(
  entries : ArrayView[(String, String)],
) -> @json.Json {
  let attrs : Array[@json.Json] = []
  for pair in entries {
    let (k, v) = pair
    let kv : OtlpKeyValue = { key: k, value: StringValue(v), }
    attrs.push(kv.to_json())
  }
  @json.Json::array(attrs)
}

///|
fn otlp_resolve_resource(
  resource : OtlpResource?,
  service_name : String?,
  service_version : String?,
  attributes : ArrayView[(String, OtlpAttributeValue)],
  provider : @Config.ConfigProvider?,
) -> Result[OtlpResource, @Config.ConfigError] {
  match resource {
    Some(r) => Ok(r)
    None =>
      OtlpResource::from_config(
        service_name?,
        service_version?,
        attributes~,
        provider?,
      )
  }
}
