/// - **Overlay**: constructor-arg — Effect-v4 `Telemetry` span-attribute helpers for GenAI operations.

///|
/// The current span-attribute transformer, when one is installed (Effect
/// `Telemetry.CurrentSpanTransformer`). The transformer receives the response
/// parts and the provider request and returns attributes to merge onto the
/// current span.
pub let current_span_transformer_tag : @Layer.ServiceTag[
  (Array[ResponsePart], ProviderRequest) -> Map[String, String],
] = @Layer.ServiceTag::new("effect/ai/Telemetry/CurrentSpanTransformer")

///|
/// Merge `attributes` into `into` (Effect `Telemetry.addSpanAttributes`).
pub fn add_span_attributes(
  into : Map[String, String],
  attributes : Map[String, String],
) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for kv in into {
    out[kv.0] = kv.1
  }
  for kv in attributes {
    out[kv.0] = kv.1
  }
  out
}

///|
/// Apply string attributes to a span (companion to `add_span_attributes`).
pub fn apply_span_attributes(
  span : @Observe.Span,
  attributes : Map[String, String],
) -> Unit {
  for kv in attributes {
    span.set_attribute(kv.0, kv.1)
  }
}

///|
/// Standard GenAI span attributes (Effect `Telemetry.addGenAIAnnotations`).
/// Known keys include `gen_ai.system`, `gen_ai.request.model`,
/// `gen_ai.operation.name`, and token-usage counters.
pub fn add_gen_ai_annotations(
  into : Map[String, String],
  system? : String,
  model? : String,
  operation? : String,
  input_tokens? : Int32,
  output_tokens? : Int32,
  finish_reason? : String,
) -> Map[String, String] {
  let extra : Map[String, String] = Map([])
  if system is Some(s) {
    extra["gen_ai.system"] = s
  }
  if model is Some(s) {
    extra["gen_ai.request.model"] = s
  }
  if operation is Some(s) {
    extra["gen_ai.operation.name"] = s
  }
  if input_tokens is Some(n) {
    extra["gen_ai.usage.input_tokens"] = n.to_string()
  }
  if output_tokens is Some(n) {
    extra["gen_ai.usage.output_tokens"] = n.to_string()
  }
  if finish_reason is Some(s) {
    extra["gen_ai.response.finish_reasons"] = s
  }
  add_span_attributes(into, extra)
}
