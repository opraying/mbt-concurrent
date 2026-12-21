///|
/// The outcome of validating one provider answer: the validated answer as
/// JSON, or an unanswered outcome with its reason.
pub(all) struct DecisionOutcome {
  answer : Json?
  reason : String?
  description : String?
}

///|
fn decision_unanswered(
  reason : String,
  description : String,
) -> DecisionOutcome {
  { answer: None, reason: Some(reason), description: Some(description), }
}

///|
fn decision_invalid(description : String) -> DecisionOutcome {
  decision_unanswered("Invalid", description)
}

///|
fn decision_finite(j : Json?) -> Double? {
  match j {
    Some(Number(n, ..)) =>
      if n == n && n != 1.0 / 0.0 && n != -1.0 / 0.0 {
        Some(n)
      } else {
        None
      }
    _ => None
  }
}

///|
fn decision_unit(j : Json?) -> Double? {
  match decision_finite(j) {
    Some(n) => if n >= 0.0 && n <= 1.0 { Some(n) } else { None }
    None => None
  }
}

///|
fn decision_labels(decision : Decision) -> Array[String] {
  let labels : Array[String] = []
  match decision {
    Classify(criteria~, ..) =>
      for kv in criteria {
        labels.push(kv.0)
      }
    Rate(criteria~, ..) =>
      for level in criteria {
        labels.push(level.label)
      }
    _ => ()
  }
  labels
}

///|
/// Validate a probability distribution over the labels (Effect
/// validateDistribution). On success the result holds the distribution,
/// rescaled to sum to 1 when rounding drift is within tolerance.
fn decision_distribution(
  key : String,
  labels : Array[String],
  answer : Map[String, Json],
  rounding_error : Double,
) -> Result[Map[String, Double], DecisionOutcome] {
  guard answer.get("probabilities") is Some(Object(raw)) else {
    return Err(
      decision_unanswered(
        "NoDistribution",
        "Provider returned no probabilities for decision \"" + key + "\"",
      ),
    )
  }
  let probabilities : Map[String, Double] = Map([])
  let mut total = 0.0
  for label in labels {
    match decision_unit(raw.get(label)) {
      Some(v) => {
        probabilities[label] = v
        total = total + v
      }
      None =>
        return Err(
          decision_invalid(
            "Provider returned no probability for label \"" +
            label +
            "\" of decision \"" +
            key +
            "\"",
          ),
        )
    }
  }
  let drift = (total - 1.0).abs()
  if total == 0.0 ||
    drift > labels.length().to_double() * rounding_error + 0.000001 {
    return Err(
      decision_invalid(
        "Provider returned probabilities that do not sum to 1 for decision \"" +
        key +
        "\"",
      ),
    )
  }
  if drift > 0.000001 {
    for label in labels {
      probabilities[label] = probabilities[label] / total
    }
  }
  Ok(probabilities)
}

///|
fn decision_confidence(
  key : String,
  answer : Map[String, Json],
) -> Result[Double?, DecisionOutcome] {
  match answer.get("confidence") {
    None => Ok(None)
    Some(c) =>
      match decision_unit(Some(c)) {
        Some(n) => Ok(Some(n))
        None =>
          Err(
            decision_invalid(
              "Provider returned confidence outside [0, 1] for decision \"" +
              key +
              "\"",
            ),
          )
      }
  }
}

///|
fn decision_probs_json(p : Map[String, Double]) -> Json {
  let m : Map[String, Json] = Map([])
  for k, v in p {
    m[k] = Json::number(v)
  }
  Json::object(m)
}

///|
/// Validate one provider answer against its decision (Effect
/// validateAnswer).
pub fn validate_decision_answer(
  key : String,
  decision : Decision,
  answer : Json?,
  probability_precision? : Int32,
) -> DecisionOutcome {
  let rounding_error = match probability_precision {
    Some(p) => {
      let mut e = 1.0
      for _ in 0..<p {
        e = e / 10.0
      }
      for _ in 0..<-p {
        e = e * 10.0
      }
      0.5 * e
    }
    None => 0.0
  }
  guard answer is Some(Object(a)) else {
    return decision_unanswered(
      "Missing",
      "Provider returned no answer for decision \"" + key + "\"",
    )
  }
  if a.get("_tag") is Some(String("Refusal")) {
    return decision_unanswered(
      "Refused",
      "Provider refused to answer decision \"" + key + "\"",
    )
  }
  let tag_text = match a.get("_tag") {
    Some(String(s)) => s
    Some(other) => other.stringify()
    None => "undefined"
  }
  if !(a.get("_tag") is Some(String(t)) && t == decision.tag()) {
    return decision_invalid(
      "Provider returned a \"" +
      tag_text +
      "\" answer for decision \"" +
      key +
      "\", expected \"" +
      decision.tag() +
      "\"",
    )
  }
  match decision {
    Classify(..) | Rate(..) => {
      let labels = decision_labels(decision)
      let out : Map[String, Json] = Map([])
      let is_rate = decision is Rate(..)
      if decision is Rate(criteria~, ..) {
        let n = criteria.length()
        let range_error = "Provider returned a rating outside [0, " +
          (n - 1).to_string() +
          "] for decision \"" +
          key +
          "\""
        match decision_finite(a.get("rating")) {
          Some(r) =>
            if r < 0.0 || r > (n - 1).to_double() {
              return decision_invalid(range_error)
            } else {
              out["rating"] = Json::number(r)
            }
          None => return decision_invalid(range_error)
        }
      } else {
        match a.get("label") {
          Some(String(l)) if labels.contains(l) =>
            out["label"] = Json::string(l)
          _ =>
            return decision_invalid(
              "Provider returned an unknown label for decision \"" + key + "\"",
            )
        }
      }
      let confidence = match decision_confidence(key, a) {
        Ok(c) => c
        Err(o) => return o
      }
      let probabilities = match
        decision_distribution(key, labels, a, rounding_error) {
        Ok(p) => p
        Err(o) => return o
      }
      if is_rate {
        let mut best = labels[0]
        for i = 1; i < labels.length(); i = i + 1 {
          if probabilities[labels[i]] > probabilities[best] {
            best = labels[i]
          }
        }
        out["label"] = Json::string(best)
      }
      out["probabilities"] = decision_probs_json(probabilities)
      if confidence is Some(c) {
        out["confidence"] = Json::number(c)
      }
      let ordered : Map[String, Json] = Map([])
      for
        k in (if is_rate {
          ["rating", "label", "probabilities", "confidence"]
        } else {
          ["label", "probabilities", "confidence"]
        }) {
        if out.get(k) is Some(v) {
          ordered[k] = v
        }
      }
      { answer: Some(Json::object(ordered)), reason: None, description: None, }
    }
    Probability(..) =>
      match decision_unit(a.get("probability")) {
        Some(p) =>
          {
            answer: Some(Json::object({ "probability": Json::number(p) })),
            reason: None,
            description: None,
          }
        None =>
          decision_invalid(
            "Provider returned a probability outside [0, 1] for decision \"" +
            key +
            "\"",
          )
      }
    Locate(..) => {
      let edges : Array[Double] = []
      let edge_error = "Provider returned a box with edges outside [0, 1] for decision \"" +
        key +
        "\""
      match a.get("box") {
        Some(Object(b)) =>
          for k in ["left", "top", "right", "bottom"] {
            match decision_unit(b.get(k)) {
              Some(v) => edges.push(v)
              None => return decision_invalid(edge_error)
            }
          }
        _ => return decision_invalid(edge_error)
      }
      if edges[0] > edges[2] || edges[1] > edges[3] {
        return decision_invalid(
          "Provider returned a box with crossed edges for decision \"" +
          key +
          "\"",
        )
      }
      let confidence = match decision_confidence(key, a) {
        Ok(c) => c
        Err(o) => return o
      }
      let out : Map[String, Json] = {
        "box": Json::object({
          "left": Json::number(edges[0]),
          "top": Json::number(edges[1]),
          "right": Json::number(edges[2]),
          "bottom": Json::number(edges[3]),
        }),
      }
      if confidence is Some(c) {
        out["confidence"] = Json::number(c)
      }
      { answer: Some(Json::object(out)), reason: None, description: None, }
    }
  }
}

///|
/// Settle every answer of a definition (Effect settleAnswers).
pub fn settle_decision_answers(
  definition : DecisionDefinition,
  answers : Json,
  probability_precision? : Int32,
) -> Map[String, DecisionOutcome] {
  let out : Map[String, DecisionOutcome] = Map([])
  let am = match answers {
    Object(m) => m
    _ => Map([])
  }
  for kv in definition.decisions {
    out[kv.0] = validate_decision_answer(
      kv.0,
      kv.1,
      am.get(kv.0),
      probability_precision?,
    )
  }
  out
}

///|
/// Turn settled outcomes into the answers decide returns, failing with
/// ContentPolicyError when any decision was refused and with
/// InvalidOutputError for the first other unanswered decision (Effect
/// requireAnswers).
pub fn require_decision_answers(
  outcomes : Map[String, DecisionOutcome],
) -> Json raise AiError {
  let answers : Map[String, Json] = Map([])
  let refused : Array[String] = []
  let mut first : String? = None
  for k, o in outcomes {
    match o.answer {
      Some(a) => answers[k] = a
      None =>
        if o.reason is Some("Refused") {
          refused.push("\"" + k + "\"")
        } else if first is None {
          first = o.description
        }
    }
  }
  if refused.length() > 0 {
    raise AiError::make(
      source="DecisionModel",
      operation="decide",
      reason=ContentPolicyError(
        description="Provider refused to answer decisions " + refused.join(", "),
        metadata=Map([]),
        http=None,
      ),
    )
  }
  if first is Some(d) {
    raise AiError::make(
      source="DecisionModel",
      operation="decide",
      reason=InvalidOutputError(description=d, metadata=Map([]), usage=None),
    )
  }
  Json::object(answers)
}

///|
/// JSON form of a settled outcome (Effect Result of an answer or
/// Decision.Unanswered).
pub fn DecisionOutcome::to_json(self : DecisionOutcome) -> Json {
  match self.answer {
    Some(a) =>
      Json::object({
        "_id": Json::string("Result"),
        "_tag": Json::string("Success"),
        "success": a,
      })
    None =>
      Json::object({
        "_id": Json::string("Result"),
        "_tag": Json::string("Failure"),
        "failure": Json::object({
          "_tag": Json::string("Unanswered"),
          "reason": Json::string(self.reason.unwrap_or("Invalid")),
          "description": Json::string(self.description.unwrap_or("")),
        }),
      })
  }
}

///|
/// A decision image found in an encoded input, with the reference that
/// replaces it in the state sent to the provider.
pub(all) struct DecisionImageRef {
  reference : String
  path : Array[Json]
  media_type : String
  data : Json
}

///|
fn decision_format_path(path : Array[Json]) -> String {
  let parts : Array[String] = []
  for i, seg in path {
    match seg {
      Number(n, ..) => parts.push("[" + n.to_int().to_string() + "]")
      String(s) => parts.push(if i == 0 { s } else { "." + s })
      _ => ()
    }
  }
  parts.join("")
}

///|
/// Recognise an encoded Decision.Image (Effect toProviderImage). The data is
/// the base64 string, or the normalised URL string.
fn decision_provider_image(value : Json) -> (String, Json)? {
  guard value is Object(m) && m.length() == 1 else { return None }
  guard m.get("~effect/ai/Decision/Image") is Some(Object(img)) &&
    img.length() == 2 &&
    img.get("mediaType") is Some(String(mt)) else {
    return None
  }
  match (img.get("base64"), img.get("url")) {
    (Some(String(b)), _) => Some((mt, Json::string(b)))
    (_, Some(String(u))) =>
      match wi_parse_url(u) {
        Some(_) => Some((mt, Json::string(u)))
        None => None
      }
    _ => None
  }
}

///|
/// Replace each encoded Decision.Image in state with a reference string
/// (Effect extractImages). Equal images share one reference, numbered img-1,
/// img-2, ... in order of first appearance. Returns the state, the images and
/// the formatted paths where images were found.
pub fn decision_extract_images(
  state : Json,
) -> (Json, Array[DecisionImageRef], Array[String]) {
  let images : Array[DecisionImageRef] = []
  let keys : Map[String, String] = Map([])
  let paths : Array[String] = []
  fn walk(value : Json, path : Array[Json]) -> Json {
    match decision_provider_image(value) {
      Some((mt, data)) => {
        paths.push(decision_format_path(path))
        let key = mt + "\n" + data.stringify()
        match keys.get(key) {
          Some(r) => Json::string(r)
          None => {
            let r = "img-" + (images.length() + 1).to_string()
            keys[key] = r
            images.push({ reference: r, path, media_type: mt, data, })
            Json::string(r)
          }
        }
      }
      None =>
        match value {
          Array(xs) =>
            Json::array(
              xs.mapi(fn(i, x) {
                let p = path.copy()
                p.push(Json::number(i.to_double()))
                walk(x, p)
              }),
            )
          Object(m) => {
            let out : Map[String, Json] = Map([])
            for k, v in m {
              let p = path.copy()
              p.push(Json::string(k))
              out[k] = walk(v, p)
            }
            Json::object(out)
          }
          _ => value
        }
    }
  }
  let s = walk(state, [])
  (s, images, paths)
}

///|
/// Prepare the provider request for a definition and encoded input (Effect
/// DecisionModel.make before calling the provider). Fails with
/// InvalidUserInputError when images or locate decisions are not supported,
/// or a locate decision targets a path that holds no image.
pub fn decision_provider_request(
  definition : DecisionDefinition,
  input : Json,
  supports_images~ : Bool = false,
  supports_locate~ : Bool = false,
  operation~ : String = "decide",
) -> Json raise AiError {
  let (state, images, paths) = decision_extract_images(input)
  fn invalid(description : String) -> AiError {
    AiError::make(
      source="DecisionModel",
      operation~,
      reason=InvalidUserInputError(description~),
    )
  }
  if images.length() > 0 && !supports_images {
    raise invalid("This decision model does not accept images")
  }
  for kv in definition.decisions {
    if kv.1 is Locate(image~, ..) {
      if !supports_locate {
        raise invalid("This decision model does not support locate decisions")
      }
      if !paths.contains(image) {
        raise invalid(
          "Locate decision \"" +
          kv.0 +
          "\" targets \"" +
          image +
          "\", which holds no image",
        )
      }
    }
  }
  let req : Map[String, Json] = {
    "state": state,
    "decisions": decision_definition_json(definition),
  }
  if images.length() > 0 {
    req["images"] = Json::array(
      images.map(i => {
        Json::object({
          "reference": Json::string(i.reference),
          "path": Json::array(i.path),
          "image": Json::object({
            "mediaType": Json::string(i.media_type),
            "data": i.data,
          }),
        })
      }),
    )
  }
  Json::object(req)
}

///|
fn decision_description_json(d : DecisionDescription) -> Json {
  match d {
    Text(s) => Json::string(s)
    Json(j) => j
  }
}

///|
/// JSON form of a definition's decisions as the provider receives them.
pub fn decision_definition_json(
  definition : DecisionDefinition,
  null_criteria~ : Bool = false,
) -> Json {
  let out : Map[String, Json] = Map([])
  for kv in definition.decisions {
    let d : Map[String, Json] = { "_tag": Json::string(kv.1.tag()) }
    match kv.1 {
      Classify(instructions~, criteria~) => {
        d["instructions"] = decision_description_json(instructions)
        let c : Map[String, Json] = Map([])
        for k, v in criteria {
          c[k] = match v {
            Some(x) => decision_description_json(x)
            None => Json::null()
          }
        }
        d["criteria"] = Json::object(c)
      }
      Rate(instructions~, criteria~) => {
        d["instructions"] = decision_description_json(instructions)
        d["criteria"] = Json::array(
          criteria.map(l => {
            Json::object({
              "label": Json::string(l.label),
              "description": decision_description_json(l.description),
            })
          }),
        )
      }
      Probability(instructions~, criteria_false~, criteria_true~) => {
        d["instructions"] = decision_description_json(instructions)
        if criteria_false is Some(_) || criteria_true is Some(_) {
          let c : Map[String, Json] = Map([])
          if criteria_false is Some(x) {
            c["false"] = decision_description_json(x)
          }
          if criteria_true is Some(x) {
            c["true"] = decision_description_json(x)
          }
          d["criteria"] = Json::object(c)
        } else if null_criteria {
          d["criteria"] = Json::null()
        }
      }
      Locate(image~, instructions~) => {
        d["image"] = Json::string(image)
        d["instructions"] = Json::string(instructions)
      }
    }
    out[kv.0] = Json::object(d)
  }
  Json::object(out)
}
