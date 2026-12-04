/// - **Overlay**: sum-view — Effect-v4 `Decision` classify / rate / probability / locate definitions.

///|
/// Free-form decision instructions: plain text or a JSON value (Effect
/// `Decision.Description`).
#derive(Eq, @debug.Debug)
pub(all) enum DecisionDescription {
  Text(String)
  Json(Json)
}

///|
/// One level of a rating scale.
#derive(Eq, @debug.Debug)
pub(all) struct RateLevel {
  label : String
  description : DecisionDescription
}

///|
/// A decision the model should take about an input (Effect `Decision`).
#derive(Eq, @debug.Debug)
pub(all) enum Decision {
  Classify(
    instructions~ : DecisionDescription,
    criteria~ : Map[String, DecisionDescription?],
  )
  Rate(instructions~ : DecisionDescription, criteria~ : Array[RateLevel])
  Probability(
    instructions~ : DecisionDescription,
    criteria_false~ : DecisionDescription?,
    criteria_true~ : DecisionDescription?,
  )
  Locate(image~ : String, instructions~ : String)
}

///|
/// Effect `_tag` of this decision.
pub fn Decision::tag(self : Decision) -> String {
  match self {
    Classify(..) => "Classify"
    Rate(..) => "Rate"
    Probability(..) => "Probability"
    Locate(..) => "Locate"
  }
}

///|
/// A classify decision with at least two labels (Effect `Decision.classify`).
pub fn Decision::classify(
  instructions : DecisionDescription,
  criteria : Map[String, DecisionDescription?],
) -> Decision {
  if criteria.length() < 2 {
    abort("Decision.classify: criteria must contain at least two labels")
  }
  Classify(instructions~, criteria~)
}

///|
/// A rate decision with at least two distinct levels (Effect `Decision.rate`).
pub fn Decision::rate(
  instructions : DecisionDescription,
  criteria : ArrayView[RateLevel],
) -> Decision {
  if criteria.length() < 2 {
    abort("Decision.rate: criteria must contain at least two levels")
  }
  let seen : Map[String, Unit] = Map([])
  let levels : Array[RateLevel] = []
  for level in criteria {
    if seen.contains(level.label) {
      abort("Decision.rate: criteria must contain distinct levels")
    }
    seen[level.label] = ()
    levels.push(level)
  }
  Rate(instructions~, criteria=levels)
}

///|
/// A rate decision whose levels are labels reused as descriptions.
pub fn Decision::rate_labels(
  instructions : DecisionDescription,
  labels : ArrayView[String],
) -> Decision {
  let levels : Array[RateLevel] = []
  for label in labels {
    levels.push({ label, description: Text(label), })
  }
  Decision::rate(instructions, levels[:])
}

///|
/// A probability decision (Effect `Decision.probability`).
pub fn Decision::probability(
  instructions : DecisionDescription,
  criteria_false? : DecisionDescription,
  criteria_true? : DecisionDescription,
) -> Decision {
  Probability(instructions~, criteria_false~, criteria_true~)
}

///|
/// A locate decision that points at an image field (Effect `Decision.locate`).
pub fn Decision::locate(image~ : String, instructions~ : String) -> Decision {
  Locate(image~, instructions~)
}

///|
/// A bundle of named decisions over an input schema (Effect `Decision.make`).
#derive(Eq, @debug.Debug)
pub(all) struct DecisionDefinition {
  decisions : Map[String, Decision]
}

///|
/// Build a definition; `decisions` must not be empty (Effect `Decision.make`).
pub fn DecisionDefinition::make(
  decisions : Map[String, Decision],
) -> DecisionDefinition {
  if decisions.length() == 0 {
    abort("Decision.make: decisions must not be empty")
  }
  { decisions, }
}

///|
/// A classify answer (Effect `Decision.ClassifyAnswer`).
#derive(Eq, @debug.Debug)
pub(all) struct ClassifyAnswer {
  label : String
  probabilities : Map[String, Double]
  confidence : Double?
}

///|
/// A rate answer (Effect `Decision.RateAnswer`).
#derive(Eq, @debug.Debug)
pub(all) struct RateAnswer {
  rating : Double
  label : String
  probabilities : Map[String, Double]
  confidence : Double?
}

///|
/// A probability answer (Effect `Decision.ProbabilityAnswer`).
#derive(Eq, @debug.Debug)
pub(all) struct ProbabilityAnswer {
  probability : Double
}

///|
/// A bounding box for locate answers (Effect `Decision.BoundingBox`).
#derive(Eq, @debug.Debug)
pub(all) struct BoundingBox {
  left : Double
  top : Double
  right : Double
  bottom : Double
}

///|
/// A locate answer (Effect `Decision.LocateAnswer`).
#derive(Eq, @debug.Debug)
pub(all) struct LocateAnswer {
  boxes : Array[BoundingBox]
}

///|
/// An image payload referenced by a locate decision (Effect `Decision.Image`).
#derive(Eq, @debug.Debug)
pub(all) struct DecisionImage {
  media_type : String
  data : FileData
}

///|
/// JSON encoding of a decision image (Effect `Decision.Image` encoded form).
pub fn DecisionImage::to_json(self : DecisionImage) -> Json {
  let inner : Map[String, Json] = { "mediaType": Json::string(self.media_type) }
  match self.data {
    Url(u) => inner["url"] = Json::string(u)
    Base64(s) => inner["base64"] = Json::string(s)
    Bytes(b) => inner["base64"] = Json::string(@base64.encode(b[:]))
  }
  Json::object({ "~effect/ai/Decision/Image": Json::object(inner) })
}
