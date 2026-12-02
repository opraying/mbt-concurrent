/// - **Overlay**: higher-order — OTLP HTTP request body serialization service and JSON layer.

///|
/// Service for serializing OTLP traces, metrics, and logs JSON payloads into
/// `@Http.HttpBody` request bodies (Effect `OtlpSerialization`).
pub struct OtlpSerialization {
  priv content_type_ : String
  priv traces_fn : (@json.Json) -> @Http.HttpBody
  priv metrics_fn : (@json.Json) -> @Http.HttpBody
  priv logs_fn : (@json.Json) -> @Http.HttpBody
}

///|
let otlp_serialization_tag : @Layer.ServiceTag[OtlpSerialization] = @Layer.ServiceTag::new(
  "opraying/concurrent/Otlp/OtlpSerialization",
)

///|
/// Service tag under which `OtlpSerialization` is registered in a `@Layer.Context`.
pub fn OtlpSerialization::tag() -> @Layer.ServiceTag[OtlpSerialization] {
  otlp_serialization_tag
}

///|
/// Construct a custom `OtlpSerialization` service with explicit encoders for
/// traces, metrics, and logs.
pub fn OtlpSerialization::make(
  content_type~ : String,
  traces~ : (@json.Json) -> @Http.HttpBody,
  metrics~ : (@json.Json) -> @Http.HttpBody,
  logs~ : (@json.Json) -> @Http.HttpBody,
) -> OtlpSerialization {
  {
    content_type_: content_type,
    traces_fn: traces,
    metrics_fn: metrics,
    logs_fn: logs,
  }
}

///|
fn otlp_json_http_body(payload : @json.Json) -> @Http.HttpBody {
  @Http.HttpBody::text(payload.stringify(), content_type="application/json")
}

///|
/// Construct the default OTLP/HTTP JSON serializer (`application/json`).
pub fn OtlpSerialization::json() -> OtlpSerialization {
  OtlpSerialization::make(
    content_type="application/json",
    traces=otlp_json_http_body,
    metrics=otlp_json_http_body,
    logs=otlp_json_http_body,
  )
}

///|
/// Return the HTTP `Content-Type` produced by this `OtlpSerialization` instance.
pub fn OtlpSerialization::content_type(self : OtlpSerialization) -> String {
  self.content_type_
}

///|
/// Serialize an OTLP traces (`resourceSpans`) JSON payload into an `@Http.HttpBody`.
pub fn OtlpSerialization::traces(
  self : OtlpSerialization,
  data : @json.Json,
) -> @Http.HttpBody {
  (self.traces_fn)(data)
}

///|
/// Serialize an OTLP metrics (`resourceMetrics`) JSON payload into an `@Http.HttpBody`.
pub fn OtlpSerialization::metrics(
  self : OtlpSerialization,
  data : @json.Json,
) -> @Http.HttpBody {
  (self.metrics_fn)(data)
}

///|
/// Serialize an OTLP logs (`resourceLogs`) JSON payload into an `@Http.HttpBody`.
pub fn OtlpSerialization::logs(
  self : OtlpSerialization,
  data : @json.Json,
) -> @Http.HttpBody {
  (self.logs_fn)(data)
}

///|
/// Layer providing this `OtlpSerialization` instance under `OtlpSerialization::tag()`.
pub fn[E] OtlpSerialization::layer(self : OtlpSerialization) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(otlp_serialization_tag, self)
}

///|
/// Construct the OTLP/HTTP Protobuf serializer (`application/x-protobuf`,
/// Effect `OtlpSerialization.protobuf`).
pub fn OtlpSerialization::protobuf() -> OtlpSerialization {
  OtlpSerialization::make(
    content_type="application/x-protobuf",
    traces=payload => {
      @Http.HttpBody::uint8_array(
        otlp_pb_encode_traces(payload),
        content_type="application/x-protobuf",
      )
    },
    metrics=payload => {
      @Http.HttpBody::uint8_array(
        otlp_pb_encode_metrics(payload),
        content_type="application/x-protobuf",
      )
    },
    logs=payload => {
      @Http.HttpBody::uint8_array(
        otlp_pb_encode_logs(payload),
        content_type="application/x-protobuf",
      )
    },
  )
}

///|
/// Layer providing OTLP/HTTP JSON serialization (`application/json`,
/// Effect `OtlpSerialization.layerJson`).
pub fn[E] OtlpSerialization::layer_json() -> @Layer.Layer[E] {
  @Layer.Layer::succeed(otlp_serialization_tag, OtlpSerialization::json())
}

///|
/// Layer providing OTLP/HTTP Protobuf serialization (`application/x-protobuf`,
/// Effect `OtlpSerialization.layerProtobuf`).
pub fn[E] OtlpSerialization::layer_protobuf() -> @Layer.Layer[E] {
  @Layer.Layer::succeed(otlp_serialization_tag, OtlpSerialization::protobuf())
}
