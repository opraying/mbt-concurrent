/// - **Overlay**: constructor-arg — Effect-v4 `Model` wrapper that tags a language-model layer with provider and model names.

///|
/// Service tag for the current provider name (Effect `Model.ProviderName`).
pub let provider_name_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
  "effect/ai/Model/ProviderName",
)

///|
/// Service tag for the current model name (Effect `Model.ModelName`).
pub let model_name_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
  "effect/ai/Model/ModelName",
)

///|
/// A provider-specific model plus the layer that constructs it (Effect `Model`).
pub(all) struct Model {
  provider : String
  model_name : String
  layer : @Layer.Layer[AiError]
}

///|
/// Create a model from a provider name, model name, and a layer that provides
/// AI services (Effect `Model.make`). The layer is merged with succeed
/// services for `ProviderName` and `ModelName`.
pub fn Model::make(
  provider : String,
  model_name : String,
  layer~ : @Layer.Layer[AiError] = @Layer.Layer::empty(),
) -> Model {
  let named = layer.merge(
    @Layer.Layer::succeed(provider_name_tag, provider).merge(
      @Layer.Layer::succeed(model_name_tag, model_name),
    ),
  )
  { provider, model_name, layer: named, }
}

///|
/// Context containing only this model's provider and model name, useful when
/// the caller has already satisfied the model's requirements (Effect
/// `Model.captureRequirements` at the context level).
pub fn Model::context(self : Model) -> @Layer.Context {
  @Layer.Context::make(provider_name_tag, self.provider).add(
    model_name_tag,
    self.model_name,
  )
}
