/// - **Overlay**: higher-order — Effect-v4 `Tokenizer` for token counting and newest-message prompt truncation.

///|
/// A tokenizer built from a prompt-to-token-ids function (Effect `Tokenizer`).
pub(all) struct Tokenizer {
  tokenize_prompt : (Prompt) -> Array[Int32] raise AiError
}

///|
/// Build a tokenizer from a function that maps a `Prompt` to token ids
/// (Effect `Tokenizer.make`). `truncate` keeps the newest messages that fit.
pub fn Tokenizer::make(
  tokenize : (Prompt) -> Array[Int32] raise AiError,
) -> Tokenizer {
  { tokenize_prompt: tokenize, }
}

///|
/// A word tokenizer that splits text parts (and system text) on spaces.
pub fn Tokenizer::words() -> Tokenizer {
  Tokenizer::make(fn(prompt) {
    let tokens : Array[Int32] = []
    let mut index = 0
    fn add_words(text : String) -> Unit {
      if text.length() == 0 {
        return
      }
      let words = text.split(" ")
      for w in words {
        ignore(w)
        tokens.push(index)
        index = index + 1
      }
    }

    for message in prompt.content {
      match message {
        System(content~, ..) => add_words(content)
        User(content~, ..) | Assistant(content~, ..) =>
          for part in content {
            match part {
              Text(text~, ..) => add_words(text)
              _ => ()
            }
          }
        Tool(..) => ()
      }
    }
    tokens
  })
}

///|
/// Tokenize a prompt (Effect `Tokenizer.tokenize`).
pub fn Tokenizer::tokenize(
  self : Tokenizer,
  prompt : Prompt,
) -> Array[Int32] raise AiError {
  (self.tokenize_prompt)(prompt)
}

///|
/// Tokenize a raw user-text prompt.
pub fn Tokenizer::tokenize_text(
  self : Tokenizer,
  text : String,
) -> Array[Int32] raise AiError {
  self.tokenize(Prompt::make(text))
}

///|
/// Keep the newest messages that fit in `max_tokens` (Effect `Tokenizer.truncate`).
/// Messages are added from the end of the prompt; the first candidate that
/// would exceed the limit is dropped, together with everything older.
pub fn Tokenizer::truncate(
  self : Tokenizer,
  prompt : Prompt,
  max_tokens : Int32,
) -> Prompt raise AiError {
  let input = prompt.content
  let mut output : Array[Message] = []
  let mut i = input.length()
  while i > 0 {
    i = i - 1
    let candidate : Array[Message] = [input[i]]
    for m in output {
      candidate.push(m)
    }
    let tokens = self.tokenize(Prompt::from_messages(candidate[:]))
    if tokens.length() > max_tokens {
      return Prompt::from_messages(output[:])
    } else {
      output = candidate
    }
  }
  Prompt::from_messages(output[:])
}
