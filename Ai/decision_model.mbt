/// - **Overlay**: higher-order — Effect-v4 `DecisionModel` that runs a `DecisionDefinition` through a `LanguageModel`.

///|
/// Token usage reported by a decision model (Effect `DecisionModel.DecisionUsage`).
pub type DecisionUsage = Usage

///|
/// A model that can answer a `DecisionDefinition` (Effect `DecisionModel`).
pub(all) struct DecisionModel {
  language_model : LanguageModel
}

///|
/// Build a decision model from a language model (Effect `DecisionModel.make`).
pub fn DecisionModel::make(language_model : LanguageModel) -> DecisionModel {
  { language_model, }
}

///|
/// Ask the language model to decide each named decision about `input`, which
/// is sent as JSON in the user prompt (Effect `DecisionModel.decide`).
/// The model is expected to return a JSON object keyed by decision name.
pub fn DecisionModel::decide(
  self : DecisionModel,
  definition : DecisionDefinition,
  input : Json,
) -> Json raise AiError {
  let names : Array[String] = []
  for kv in definition.decisions {
    names.push(kv.0)
  }
  let prompt = Prompt::make(
    "Decide the following about this input. Return a JSON object whose keys are \{names.join(", ")}. Input: \{input.stringify()}",
  )
  let schema = Json::object({
    "type": Json::string("object"),
    "title": Json::string("DecisionOutput"),
  })
  let response = self.language_model.generate_object(
    GenerateOptions::make(
      prompt~,
      object_name="DecisionOutput",
      schema=schema,
    ),
  )
  match response.value {
    Some(v) => v
    None =>
      raise AiError::make(
        source="DecisionModel",
        operation="decide",
        reason=StructuredOutputError(
          description="model returned empty decision output",
          response_text=response.text(),
          metadata=Map([]),
          usage=None,
        ),
      )
  }
}

///|
/// Like `decide`, but intended for callers who will treat the result as
/// settled (Effect `DecisionModel.decideSettled`).
pub fn DecisionModel::decide_settled(
  self : DecisionModel,
  definition : DecisionDefinition,
  input : Json,
) -> Json raise AiError {
  self.decide(definition, input)
}
