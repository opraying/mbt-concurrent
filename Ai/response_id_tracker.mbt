/// - **Overlay**: raii — Effect-v4 `ResponseIdTracker` for incremental `previousResponseId` reuse.

///|
/// Result of a successful incremental prepare (Effect
/// `ResponseIdTracker.PrepareResult`).
#derive(Eq, @debug.Debug)
pub(all) struct PrepareResult {
  previous_response_id : String
  prompt : Prompt
}

///|
/// In-memory tracker that maps prompt message identities to provider response
/// IDs (Effect `ResponseIdTracker`).
pub(all) struct ResponseIdTracker {
  sent : Map[UInt64, String]
}

///|
/// Create an empty tracker (Effect `ResponseIdTracker.make`).
pub fn ResponseIdTracker::make() -> ResponseIdTracker {
  { sent: Map([]), }
}

///|
/// Drop all tracked state (Effect `clearUnsafe`).
pub fn ResponseIdTracker::clear_unsafe(self : ResponseIdTracker) -> Unit {
  self.sent.clear()
}

///|
/// Record that `messages` were included in the provider response `response_id`
/// (Effect `markParts`).
pub fn ResponseIdTracker::mark_parts(
  self : ResponseIdTracker,
  messages : ArrayView[Message],
  response_id : String,
) -> Unit {
  for message in messages {
    self.sent[message.identity()] = response_id
  }
}

///|
/// Record every message in `prompt` against `response_id`.
pub fn ResponseIdTracker::mark_prompt(
  self : ResponseIdTracker,
  prompt : Prompt,
  response_id : String,
) -> Unit {
  self.mark_parts(prompt.content[:], response_id)
}

///|
/// If the prompt prefix is fully tracked through the last assistant message,
/// return the previous response ID and the untracked suffix; otherwise clear
/// and return `None` (Effect `prepareUnsafe`).
pub fn ResponseIdTracker::prepare_unsafe(
  self : ResponseIdTracker,
  prompt : Prompt,
) -> PrepareResult? {
  fn none() -> PrepareResult? {
    self.clear_unsafe()
    None
  }

  let messages = prompt.content
  let mut any_tracked = false
  for message in messages {
    if self.sent.contains(message.identity()) {
      any_tracked = true
      break
    }
  }
  if !any_tracked {
    return none()
  }
  let mut last_assistant_index = -1
  let mut i = messages.length() - 1
  while i >= 0 {
    if messages[i].role() == "assistant" {
      last_assistant_index = i
      break
    }
    i = i - 1
  }
  if last_assistant_index == -1 {
    return none()
  }
  let mut response_id : String? = None
  let mut j = 0
  while j < last_assistant_index {
    match self.sent.get(messages[j].identity()) {
      None => return none()
      Some(id) => response_id = Some(id)
    }
    j = j + 1
  }
  match response_id {
    None => none()
    Some(id) => {
      let suffix : Array[Message] = []
      let mut k = last_assistant_index + 1
      while k < messages.length() {
        suffix.push(messages[k])
        k = k + 1
      }
      if suffix.is_empty() {
        return none()
      }
      Some({
        previous_response_id: id,
        prompt: Prompt::from_messages(suffix[:]),
      })
    }
  }
}
