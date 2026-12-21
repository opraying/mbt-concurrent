/// - **Overlay**: higher-order — Effect-v4 `EmbeddingModel` for embedding one or many texts.

///|
/// Token usage for an embedding call (Effect `EmbeddingModel.EmbeddingUsage`).
#derive(Eq, @debug.Debug)
pub(all) struct EmbeddingUsage {
  tokens : Int32?
}

///|
/// Builds embedding usage.
pub fn EmbeddingUsage::make(tokens? : Int32) -> EmbeddingUsage {
  { tokens, }
}

///|
/// A single embedding request (Effect `EmbeddingModel.EmbeddingRequest`).
#derive(Eq, @debug.Debug)
pub(all) struct EmbeddingRequest {
  input : Array[String]
}

///|
/// Builds an embedding request.
pub fn EmbeddingRequest::make(input : ArrayView[String]) -> EmbeddingRequest {
  { input: input.to_owned(), }
}

///|
/// Result of embedding one string (Effect `EmbeddingModel.EmbedResponse`).
#derive(Eq, @debug.Debug)
pub(all) struct EmbedResponse {
  embedding : Array[Double]
  usage : EmbeddingUsage
}

///|
/// Result of embedding many strings (Effect `EmbeddingModel.EmbedManyResponse`).
#derive(Eq, @debug.Debug)
pub(all) struct EmbedManyResponse {
  embeddings : Array[Array[Double]]
  usage : EmbeddingUsage
}

///|
/// An embedding model (Effect `EmbeddingModel`).
pub(all) struct EmbeddingModel {
  dimensions : Int32?
  embed_fn : (Array[String]) -> EmbedManyResponse raise AiError
}

///|
/// Build an embedding model from a batch embed function (Effect
/// `EmbeddingModel.make`).
pub fn EmbeddingModel::make(
  embed : (Array[String]) -> EmbedManyResponse raise AiError,
  dimensions? : Int32,
) -> EmbeddingModel {
  { dimensions, embed_fn: embed, }
}

///|
/// Declared vector dimensions, if known (Effect `EmbeddingModel.Dimensions`).
pub fn EmbeddingModel::dimensions(self : EmbeddingModel) -> Int32? {
  self.dimensions
}

///|
/// Embed many strings (Effect `EmbeddingModel` embed many).
pub fn EmbeddingModel::embed_many(
  self : EmbeddingModel,
  input : ArrayView[String],
) -> EmbedManyResponse raise AiError {
  // Effect embedMany([]) resolves without calling the provider.
  if input.length() == 0 {
    return { embeddings: [], usage: EmbeddingUsage::make(), }
  }
  let response = (self.embed_fn)(input.to_owned())
  // Effect mapProviderResults: the provider must return one embedding per
  // input, otherwise the call fails with InvalidOutputError.
  if response.embeddings.length() != input.length() {
    raise AiError::make(
      source="EmbeddingModel",
      operation="embedMany",
      reason=InvalidOutputError(
        description="Provider returned \{response.embeddings.length()} embeddings but expected \{input.length()}",
        metadata=Map([]),
        usage=None,
      ),
    )
  }
  response
}

///|
/// Embed one string (Effect `EmbeddingModel` embed).
pub fn EmbeddingModel::embed(
  self : EmbeddingModel,
  input : String,
) -> EmbedResponse raise AiError {
  let many = self.embed_many([input])
  let embedding = if many.embeddings.length() > 0 {
    many.embeddings[0]
  } else {
    []
  }
  { embedding, usage: many.usage, }
}
