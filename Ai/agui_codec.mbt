/// - **Overlay**: schema codec — strict JSON decode/encode of Effect-v4
///   AgUiSchema.Event and AgUiSchema.RunAgentInput, following Effect's
///   rules: unknown keys are dropped, recognised-but-malformed values are
///   rejected, and list elements of kinds this version does not recognise
///   (unknown message roles, content part types, part sources, tool call
///   types, resume statuses) are removed. Unlike AgUiEvent::from_json,
///   which keeps unmodelled event types as Other, these codecs reject
///   event types outside the AG-UI union, as Effect does.

///|
fn agui_is_int(j : Json) -> Bool {
  match j {
    Number(n, ..) => n == n && n == n.trunc() && n.abs() < 9007199254740992.0
    _ => false
  }
}

///|
fn agui_is_object(j : Json?) -> Bool {
  match j {
    Some(Object(_)) => true
    _ => false
  }
}

///|
fn agui_str_in(j : Json?, allowed : Array[String]) -> Bool {
  match j {
    Some(String(s)) => allowed.contains(s)
    _ => false
  }
}

///|
fn agui_opt_str_ok(m : Map[String, Json], key : String) -> Bool {
  match m.get(key) {
    None => true
    Some(String(_)) => true
    Some(_) => false
  }
}

///|
fn agui_req_str_ok(m : Map[String, Json], key : String) -> Bool {
  m.get(key) is Some(String(_))
}

///|
fn agui_metadata_ok(m : Map[String, Json]) -> Bool {
  !m.contains("metadata") || agui_is_object(m.get("metadata"))
}

///|
fn agui_base_ok(m : Map[String, Json], subagent~ : Bool) -> Bool {
  let ts_ok = match m.get("timestamp") {
    None => true
    Some(t) => agui_is_int(t)
  }
  ts_ok &&
  agui_metadata_ok(m) &&
  (!subagent || agui_opt_str_ok(m, "subagentRunId"))
}

///|
fn agui_copy(m : Map[String, Json], keys : Array[String]) -> Map[String, Json] {
  let out : Map[String, Json] = Map([])
  for k in keys {
    if m.get(k) is Some(v) {
      out[k] = v
    }
  }
  out
}

///|
let agui_base_keys : Array[String] = ["timestamp", "rawEvent", "metadata"]

///|
let agui_sub_keys : Array[String] = [
  "timestamp", "rawEvent", "metadata", "subagentRunId",
]

///|
fn agui_patch_ok(j : Json) -> Bool {
  match j {
    Object(m) =>
      match m.get("op") {
        Some(String("add")) | Some(String("replace")) | Some(String("test")) =>
          agui_req_str_ok(m, "path") && m.contains("value")
        Some(String("remove")) => agui_req_str_ok(m, "path")
        Some(String("move")) | Some(String("copy")) =>
          agui_req_str_ok(m, "from") && agui_req_str_ok(m, "path")
        _ => false
      }
    _ => false
  }
}

///|
fn agui_patch_norm(j : Json) -> Json {
  match j {
    Object(m) =>
      Json::object(
        agui_copy(
          m,
          match m.get("op") {
            Some(String("remove")) => ["op", "path"]
            Some(String("move")) | Some(String("copy")) =>
              ["op", "from", "path"]
            _ => ["op", "path", "value"]
          },
        ),
      )
    _ => j
  }
}

///|
fn agui_patches_ok(j : Json?) -> Bool {
  match j {
    Some(Array(xs)) => xs.iter().all(agui_patch_ok)
    _ => false
  }
}

///|
fn agui_patches_norm(j : Json) -> Json {
  match j {
    Array(xs) => Json::array(xs.map(agui_patch_norm))
    _ => j
  }
}

///|
fn agui_token_usage_ok(j : Json) -> Bool {
  match j {
    Object(m) => {
      if !agui_opt_str_ok(m, "provider") || !agui_opt_str_ok(m, "model") {
        return false
      }
      for
        k in [
          "inputTokens", "outputTokens", "totalTokens", "reasoningTokens", "cachedInputTokens",
          "cacheWriteInputTokens",
        ] {
        match m.get(k) {
          None => ()
          Some(v) =>
            if !(agui_is_int(v) && v is Number(n, ..) && n >= 0.0) {
              return false
            }
        }
      }
      true
    }
    _ => false
  }
}

///|
fn agui_usage_ok(m : Map[String, Json]) -> Bool {
  match m.get("usage") {
    None => true
    Some(Array(xs)) => xs.iter().all(agui_token_usage_ok)
    Some(_) => false
  }
}

///|
let agui_usage_keys : Array[String] = [
  "provider", "model", "inputTokens", "outputTokens", "totalTokens", "reasoningTokens",
  "cachedInputTokens", "cacheWriteInputTokens",
]

///|
fn agui_usage_norm(j : Json) -> Json {
  match j {
    Array(xs) =>
      Json::array(
        xs.map(u => {
          match u {
            Object(m) => Json::object(agui_copy(m, agui_usage_keys))
            _ => u
          }
        }),
      )
    _ => j
  }
}

///|
fn agui_outcome_ok(j : Json) -> Bool {
  match j {
    Object(m) =>
      match m.get("type") {
        Some(String("success")) =>
          match m.get("pendingToolCallIds") {
            None => true
            Some(Array(xs)) => xs.iter().all(x => x is String(_))
            Some(_) => false
          }
        Some(String("interrupt")) =>
          match m.get("interrupts") {
            Some(Array(xs)) =>
              xs
              .iter()
              .all(i => {
                match i {
                  Object(im) =>
                    agui_req_str_ok(im, "id") &&
                    agui_req_str_ok(im, "reason") &&
                    agui_opt_str_ok(im, "subagentRunId") &&
                    agui_opt_str_ok(im, "message") &&
                    agui_opt_str_ok(im, "toolCallId") &&
                    agui_opt_str_ok(im, "expiresAt") &&
                    (
                      !im.contains("responseSchema") ||
                      agui_is_object(im.get("responseSchema"))
                    ) &&
                    agui_metadata_ok(im)
                  _ => false
                }
              })
            _ => false
          }
        _ => false
      }
    _ => false
  }
}

///|
fn agui_outcome_norm(j : Json) -> Json {
  match j {
    Object(m) =>
      if m.get("type") is Some(String("interrupt")) {
        let out = agui_copy(m, ["type"])
        if m.get("interrupts") is Some(Array(xs)) {
          out["interrupts"] = Json::array(
            xs.map(i => {
              match i {
                Object(im) =>
                  Json::object(
                    agui_copy(im, [
                      "subagentRunId", "id", "reason", "message", "toolCallId", "responseSchema",
                      "expiresAt", "metadata",
                    ]),
                  )
                _ => i
              }
            }),
          )
        }
        Json::object(out)
      } else {
        Json::object(agui_copy(m, ["type", "pendingToolCallIds"]))
      }
    _ => j
  }
}

///|
/// Media part source decode: Ok(None) = unrecognised source type (removed).
fn agui_source_decode(j : Json) -> Result[Json?, Unit] {
  match j {
    Object(sm) =>
      match sm.get("type") {
        Some(String("data")) =>
          if !agui_req_str_ok(sm, "value") || !agui_req_str_ok(sm, "mimeType") {
            Err(())
          } else {
            Ok(Some(Json::object(agui_copy(sm, ["type", "value", "mimeType"]))))
          }
        Some(String("url")) =>
          if !agui_req_str_ok(sm, "value") || !agui_opt_str_ok(sm, "mimeType") {
            Err(())
          } else {
            Ok(Some(Json::object(agui_copy(sm, ["type", "value", "mimeType"]))))
          }
        Some(String("file")) =>
          if !agui_req_str_ok(sm, "value") ||
            !agui_opt_str_ok(sm, "mimeType") ||
            !agui_opt_str_ok(sm, "provider") {
            Err(())
          } else {
            Ok(
              Some(
                Json::object(
                  agui_copy(sm, ["type", "value", "provider", "mimeType"]),
                ),
              ),
            )
          }
        Some(String(_)) => Ok(None)
        _ => Err(())
      }
    _ => Err(())
  }
}

///|
fn agui_content_decode(j : Json?) -> Json? {
  match j {
    Some(String(_)) as s => s
    Some(Array(parts)) => {
      let out : Array[Json] = []
      for p in parts {
        match p {
          Object(m) =>
            match m.get("type") {
              Some(String("text")) => {
                if !agui_req_str_ok(m, "text") || !agui_opt_str_ok(m, "id") {
                  return None
                }
                out.push(
                  Json::object(agui_copy(m, ["type", "id", "text", "metadata"])),
                )
              }
              Some(String(t)) =>
                if t == "image" ||
                  t == "audio" ||
                  t == "video" ||
                  t == "document" {
                  match m.get("source") {
                    Some(s) =>
                      match agui_source_decode(s) {
                        Ok(Some(src)) => {
                          let pm = agui_copy(m, ["type"])
                          pm["source"] = src
                          out.push(Json::object(pm))
                        }
                        Ok(None) => ()
                        Err(_) => return None
                      }
                    None => return None
                  }
                }
              _ => return None
            }
          _ => return None
        }
      }
      Some(Json::array(out))
    }
    _ => None
  }
}

///|
let agui_message_roles : Array[String] = [
  "developer", "system", "assistant", "user", "tool", "activity", "reasoning",
]

///|
fn agui_message_decode(j : Json) -> Result[Json?, Unit] {
  match j {
    Object(m) => {
      let role = m.get("role")
      if role is Some(String(r)) {
        if !agui_message_roles.contains(r) {
          return Ok(None)
        }
        if !agui_req_str_ok(m, "id") ||
          !agui_opt_str_ok(m, "subagentRunId") ||
          !agui_metadata_ok(m) {
          return Err(())
        }
        let out = agui_copy(m, ["subagentRunId", "id", "metadata", "role"])
        match r {
          "developer" | "system" | "user" => {
            if r == "user" {
              match agui_content_decode(m.get("content")) {
                Some(c) => out["content"] = c
                None => return Err(())
              }
            } else if !agui_req_str_ok(m, "content") {
              return Err(())
            }
            if !agui_opt_str_ok(m, "name") ||
              !agui_opt_str_ok(m, "encryptedValue") {
              return Err(())
            }
            let o2 = agui_copy(m, ["subagentRunId", "id", "metadata", "role"])
            for k in ["name", "encryptedValue"] {
              if m.get(k) is Some(v) {
                o2[k] = v
              }
            }
            if r == "user" {
              o2["content"] = out["content"]
            } else {
              o2["content"] = m["content"]
            }
            return Ok(Some(Json::object(o2)))
          }
          "tool" => {
            match agui_content_decode(m.get("content")) {
              Some(c) => out["content"] = c
              None => return Err(())
            }
            if !agui_req_str_ok(m, "toolCallId") ||
              !agui_opt_str_ok(m, "error") ||
              !agui_opt_str_ok(m, "encryptedValue") {
              return Err(())
            }
            for k in ["toolCallId", "error", "encryptedValue"] {
              if m.get(k) is Some(v) {
                out[k] = v
              }
            }
          }
          "assistant" => {
            if !agui_opt_str_ok(m, "content") ||
              !agui_opt_str_ok(m, "name") ||
              !agui_opt_str_ok(m, "encryptedValue") {
              return Err(())
            }
            for k in ["name", "encryptedValue", "content"] {
              if m.get(k) is Some(v) {
                out[k] = v
              }
            }
            match m.get("toolCalls") {
              None => ()
              Some(Array(calls)) => {
                let kept : Array[Json] = []
                for c in calls {
                  match c {
                    Object(cm) =>
                      match cm.get("type") {
                        Some(String("function")) => {
                          if !agui_req_str_ok(cm, "id") ||
                            !agui_opt_str_ok(cm, "encryptedValue") ||
                            !agui_metadata_ok(cm) {
                            return Err(())
                          }
                          match cm.get("function") {
                            Some(Object(fm)) =>
                              if !agui_req_str_ok(fm, "name") ||
                                !agui_req_str_ok(fm, "arguments") {
                                return Err(())
                              }
                            _ => return Err(())
                          }
                          let co = agui_copy(cm, ["id", "type"])
                          if cm.get("function") is Some(Object(fm)) {
                            co["function"] = Json::object(
                              agui_copy(fm, ["name", "arguments"]),
                            )
                          }
                          for k in ["encryptedValue", "metadata"] {
                            if cm.get(k) is Some(v) {
                              co[k] = v
                            }
                          }
                          kept.push(Json::object(co))
                        }
                        Some(String(_)) => ()
                        _ => return Err(())
                      }
                    _ => return Err(())
                  }
                }
                out["toolCalls"] = Json::array(kept)
              }
              Some(_) => return Err(())
            }
          }
          "activity" => {
            if !agui_req_str_ok(m, "activityType") ||
              !agui_is_object(m.get("content")) {
              return Err(())
            }
            out["activityType"] = m["activityType"]
            out["content"] = m["content"]
          }
          _ => {
            if !agui_req_str_ok(m, "content") ||
              !agui_opt_str_ok(m, "encryptedValue") {
              return Err(())
            }
            out["content"] = m["content"]
            if m.get("encryptedValue") is Some(v) {
              out["encryptedValue"] = v
            }
          }
        }
        Ok(Some(Json::object(out)))
      } else {
        Err(())
      }
    }
    _ => Err(())
  }
}

///|
fn agui_messages_decode(j : Json?) -> Json? {
  match j {
    Some(Array(xs)) => {
      let out : Array[Json] = []
      for x in xs {
        match agui_message_decode(x) {
          Ok(Some(msg)) => out.push(msg)
          Ok(None) => ()
          Err(_) => return None
        }
      }
      Some(Json::array(out))
    }
    _ => None
  }
}

///|
let agui_text_roles : Array[String] = [
  "developer", "system", "assistant", "user",
]

///|
/// Decode and re-encode an AG-UI event (Effect decode/encode of
/// AgUiSchema.Event). None when Effect rejects the value.
pub fn agui_event_codec(j : Json) -> Json? {
  match j {
    Object(m) => {
      guard m.get("type") is Some(String(typ)) else { return None }
      let sub = typ != "MESSAGES_SNAPSHOT" &&
        typ != "RUN_STARTED" &&
        typ != "RUN_FINISHED" &&
        typ != "RUN_ERROR" &&
        typ != "SUBAGENT_STARTED" &&
        typ != "SUBAGENT_FINISHED" &&
        typ != "SUBAGENT_ERROR"
      if !agui_base_ok(m, subagent=sub) {
        return None
      }
      let req : Array[String] = []
      let opt_str : Array[String] = []
      let mut extra_ok = true
      let keys : Array[String] = ["type"]
      for k in (if sub { agui_sub_keys } else { agui_base_keys }) {
        keys.push(k)
      }
      match typ {
        "TEXT_MESSAGE_START" => {
          req.push("messageId")
          opt_str.push("name")
          match m.get("role") {
            None => ()
            Some(r) =>
              if !agui_str_in(Some(r), agui_text_roles) {
                extra_ok = false
              }
          }
          keys.push("messageId")
          keys.push("role")
          keys.push("name")
        }
        "TEXT_MESSAGE_CONTENT" => {
          req.push("messageId")
          req.push("delta")
          keys.push("messageId")
          keys.push("delta")
        }
        "TEXT_MESSAGE_END" => {
          req.push("messageId")
          keys.push("messageId")
        }
        "TEXT_MESSAGE_CHUNK" => {
          opt_str.push("messageId")
          opt_str.push("delta")
          opt_str.push("name")
          match m.get("role") {
            None => ()
            Some(r) =>
              if !agui_str_in(Some(r), agui_text_roles) {
                extra_ok = false
              }
          }
          keys.push("messageId")
          keys.push("role")
          keys.push("delta")
          keys.push("name")
        }
        "TOOL_CALL_START" => {
          req.push("toolCallId")
          req.push("toolCallName")
          opt_str.push("parentMessageId")
          keys.push("toolCallId")
          keys.push("toolCallName")
          keys.push("parentMessageId")
        }
        "TOOL_CALL_ARGS" => {
          req.push("toolCallId")
          req.push("delta")
          keys.push("toolCallId")
          keys.push("delta")
        }
        "TOOL_CALL_END" => {
          req.push("toolCallId")
          keys.push("toolCallId")
        }
        "TOOL_CALL_CHUNK" => {
          opt_str.push("toolCallId")
          opt_str.push("toolCallName")
          opt_str.push("parentMessageId")
          opt_str.push("delta")
          keys.push("toolCallId")
          keys.push("toolCallName")
          keys.push("parentMessageId")
          keys.push("delta")
        }
        "TOOL_CALL_RESULT" => {
          req.push("messageId")
          req.push("toolCallId")
          match m.get("role") {
            None => ()
            Some(String("tool")) => ()
            Some(_) => extra_ok = false
          }
          if agui_content_decode(m.get("content")) is None {
            extra_ok = false
          }
          keys.push("messageId")
          keys.push("toolCallId")
          keys.push("content")
          keys.push("role")
        }
        "STATE_SNAPSHOT" => {
          if !m.contains("snapshot") {
            extra_ok = false
          }
          keys.push("snapshot")
        }
        "STATE_DELTA" => {
          if !agui_patches_ok(m.get("delta")) {
            extra_ok = false
          }
          keys.push("delta")
        }
        "MESSAGES_SNAPSHOT" => {
          if agui_messages_decode(m.get("messages")) is None {
            extra_ok = false
          }
          keys.push("messages")
        }
        "ACTIVITY_SNAPSHOT" => {
          req.push("messageId")
          req.push("activityType")
          if !agui_is_object(m.get("content")) {
            extra_ok = false
          }
          match m.get("replace") {
            None | Some(True) | Some(False) => ()
            Some(_) => extra_ok = false
          }
          keys.push("messageId")
          keys.push("activityType")
          keys.push("content")
          keys.push("replace")
        }
        "ACTIVITY_DELTA" => {
          req.push("messageId")
          req.push("activityType")
          if !agui_patches_ok(m.get("patch")) {
            extra_ok = false
          }
          keys.push("messageId")
          keys.push("activityType")
          keys.push("patch")
        }
        "RAW" => {
          if !m.contains("event") {
            extra_ok = false
          }
          opt_str.push("source")
          keys.push("event")
          keys.push("source")
        }
        "CUSTOM" => {
          req.push("name")
          if !m.contains("value") {
            extra_ok = false
          }
          keys.push("name")
          keys.push("value")
        }
        "RUN_STARTED" => {
          req.push("threadId")
          req.push("runId")
          opt_str.push("protocolVersion")
          opt_str.push("parentRunId")
          if m.get("input") is Some(inp) {
            if agui_run_input_codec(inp) is None {
              extra_ok = false
            }
          }
          keys.push("threadId")
          keys.push("runId")
          keys.push("protocolVersion")
          keys.push("parentRunId")
          keys.push("input")
        }
        "RUN_FINISHED" => {
          req.push("threadId")
          req.push("runId")
          if m.get("outcome") is Some(o) {
            if !agui_outcome_ok(o) {
              extra_ok = false
            }
          }
          if !agui_usage_ok(m) {
            extra_ok = false
          }
          keys.push("threadId")
          keys.push("runId")
          keys.push("result")
          keys.push("outcome")
          keys.push("usage")
        }
        "RUN_ERROR" => {
          req.push("message")
          opt_str.push("code")
          if !agui_usage_ok(m) {
            extra_ok = false
          }
          keys.push("message")
          keys.push("code")
          keys.push("usage")
        }
        "STEP_STARTED" | "STEP_FINISHED" => {
          req.push("stepName")
          keys.push("stepName")
        }
        "REASONING_START" | "REASONING_MESSAGE_END" | "REASONING_END" => {
          req.push("messageId")
          keys.push("messageId")
        }
        "REASONING_MESSAGE_START" => {
          req.push("messageId")
          if !(m.get("role") is Some(String("reasoning"))) {
            extra_ok = false
          }
          keys.push("messageId")
          keys.push("role")
        }
        "REASONING_MESSAGE_CONTENT" => {
          req.push("messageId")
          req.push("delta")
          keys.push("messageId")
          keys.push("delta")
        }
        "REASONING_MESSAGE_CHUNK" => {
          opt_str.push("messageId")
          opt_str.push("delta")
          keys.push("messageId")
          keys.push("delta")
        }
        "REASONING_ENCRYPTED_VALUE" => {
          if !agui_str_in(m.get("subtype"), ["tool-call", "message"]) {
            extra_ok = false
          }
          req.push("entityId")
          req.push("encryptedValue")
          keys.push("subtype")
          keys.push("entityId")
          keys.push("encryptedValue")
        }
        "SUBAGENT_STARTED" => {
          req.push("subagentRunId")
          req.push("name")
          opt_str.push("description")
          opt_str.push("parentSubagentRunId")
          opt_str.push("parentToolCallId")
          opt_str.push("parentMessageId")
          keys.push("subagentRunId")
          keys.push("name")
          keys.push("description")
          keys.push("parentSubagentRunId")
          keys.push("parentToolCallId")
          keys.push("parentMessageId")
        }
        "SUBAGENT_FINISHED" => {
          req.push("subagentRunId")
          match m.get("outcome") {
            None => ()
            Some(Object(om)) =>
              match om.get("type") {
                Some(String("success")) => ()
                Some(String("suspended")) =>
                  match om.get("interruptIds") {
                    None => ()
                    Some(Array(xs)) =>
                      if !xs.iter().all(x => x is String(_)) {
                        extra_ok = false
                      }
                    Some(_) => extra_ok = false
                  }
                _ => extra_ok = false
              }
            Some(_) => extra_ok = false
          }
          keys.push("subagentRunId")
          keys.push("result")
          keys.push("outcome")
        }
        "SUBAGENT_ERROR" => {
          req.push("subagentRunId")
          req.push("message")
          opt_str.push("code")
          keys.push("subagentRunId")
          keys.push("message")
          keys.push("code")
        }
        _ => return None
      }
      if !extra_ok {
        return None
      }
      for k in req {
        if !agui_req_str_ok(m, k) {
          return None
        }
      }
      for k in opt_str {
        if !agui_opt_str_ok(m, k) {
          return None
        }
      }
      let out = agui_copy(m, keys)
      match typ {
        "TOOL_CALL_RESULT" =>
          if agui_content_decode(m.get("content")) is Some(c) {
            out["content"] = c
          }
        "STATE_DELTA" =>
          if m.get("delta") is Some(d) {
            out["delta"] = agui_patches_norm(d)
          }
        "ACTIVITY_DELTA" =>
          if m.get("patch") is Some(d) {
            out["patch"] = agui_patches_norm(d)
          }
        "MESSAGES_SNAPSHOT" =>
          if agui_messages_decode(m.get("messages")) is Some(ms) {
            out["messages"] = ms
          }
        "RUN_STARTED" =>
          if m.get("input") is Some(inp) {
            if agui_run_input_codec(inp) is Some(ni) {
              out["input"] = ni
            }
          }
        "RUN_FINISHED" => {
          if m.get("outcome") is Some(o) {
            out["outcome"] = agui_outcome_norm(o)
          }
          if m.get("usage") is Some(u) {
            out["usage"] = agui_usage_norm(u)
          }
        }
        "RUN_ERROR" =>
          if m.get("usage") is Some(u) {
            out["usage"] = agui_usage_norm(u)
          }
        "SUBAGENT_FINISHED" =>
          if m.get("outcome") is Some(Object(om)) {
            out["outcome"] = Json::object(
              agui_copy(
                om,
                if om.get("type") is Some(String("suspended")) {
                  ["type", "interruptIds"]
                } else {
                  ["type"]
                },
              ),
            )
          }
        _ => ()
      }
      Some(Json::object(out))
    }
    _ => None
  }
}

///|
/// Decode and re-encode a run input (Effect AgUiSchema.RunAgentInput).
/// None when Effect rejects the value.
pub fn agui_run_input_codec(j : Json) -> Json? {
  match j {
    Object(m) => {
      if !agui_req_str_ok(m, "threadId") ||
        !agui_req_str_ok(m, "runId") ||
        !agui_opt_str_ok(m, "protocolVersion") ||
        !agui_opt_str_ok(m, "parentRunId") {
        return None
      }
      guard agui_messages_decode(m.get("messages")) is Some(messages) else {
        return None
      }
      let out = agui_copy(m, [
        "threadId", "runId", "protocolVersion", "parentRunId", "state",
      ])
      out["messages"] = messages
      let tools : Array[Json] = []
      match m.get("tools") {
        None => ()
        Some(Array(ts)) =>
          for t in ts {
            match t {
              Object(tm) => {
                if !agui_req_str_ok(tm, "name") ||
                  !agui_req_str_ok(tm, "description") ||
                  !agui_metadata_ok(tm) {
                  return None
                }
                tools.push(
                  Json::object(
                    agui_copy(tm, [
                      "name", "description", "parameters", "metadata",
                    ]),
                  ),
                )
              }
              _ => return None
            }
          }
        Some(_) => return None
      }
      out["tools"] = Json::array(tools)
      let context : Array[Json] = []
      match m.get("context") {
        None => ()
        Some(Array(cs)) =>
          for c in cs {
            match c {
              Object(cm) => {
                if !agui_req_str_ok(cm, "description") ||
                  !agui_req_str_ok(cm, "value") {
                  return None
                }
                context.push(
                  Json::object(agui_copy(cm, ["description", "value"])),
                )
              }
              _ => return None
            }
          }
        Some(_) => return None
      }
      out["context"] = Json::array(context)
      if m.get("forwardedProps") is Some(fp) {
        out["forwardedProps"] = fp
      }
      match m.get("resume") {
        None => ()
        Some(Array(rs)) => {
          let kept : Array[Json] = []
          for r in rs {
            match r {
              Object(rm) =>
                match rm.get("status") {
                  Some(String("resolved")) | Some(String("cancelled")) => {
                    if !agui_req_str_ok(rm, "interruptId") ||
                      !agui_metadata_ok(rm) {
                      return None
                    }
                    kept.push(
                      Json::object(
                        agui_copy(rm, [
                          "interruptId", "status", "payload", "metadata",
                        ]),
                      ),
                    )
                  }
                  Some(String(_)) => ()
                  _ => return None
                }
              _ => return None
            }
          }
          out["resume"] = Json::array(kept)
        }
        Some(_) => return None
      }
      Some(Json::object(out))
    }
    _ => None
  }
}
