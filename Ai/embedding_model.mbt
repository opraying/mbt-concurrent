/// - **Overlay**: higher-order — Effect-v4 `EmbeddingModel` for embedding one or many texts.

///|
/// Token usage for an embedding call (Effect `EmbeddingModel.EmbeddingUsage`).
#derive(Eq, @debug.Debug)
pub(all) struct EmbeddingUsage {
  tokens : Int?
}

///|
/// Builds embedding usage.
pub fn EmbeddingUsage::make(tokens? : Int) -> EmbeddingUsage {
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
  dimensions : Int?
  embed_fn : (Array[String]) -> EmbedManyResponse raise AiError
}

///|
/// Build an embedding model from a batch embed function (Effect
/// `EmbeddingModel.make`).
pub fn EmbeddingModel::make(
  embed : (Array[String]) -> EmbedManyResponse raise AiError,
  dimensions? : Int,
) -> EmbeddingModel {
  { dimensions, embed_fn: embed, }
}

///|
/// Declared vector dimensions, if known (Effect `EmbeddingModel.Dimensions`).
pub fn EmbeddingModel::dimensions(self : EmbeddingModel) -> Int? {
  self.dimensions
}

///|
/// Embed many strings (Effect `EmbeddingModel` embed many).
pub fn EmbeddingModel::embed_many(
  self : EmbeddingModel,
  input : ArrayView[String],
) -> EmbedManyResponse raise AiError {
  (self.embed_fn)(input.to_owned())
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
