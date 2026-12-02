/// - **Overlay**: builder-values — Unified `EncodingError` suberror and shared error helpers for `opraying/concurrent/Encoding`.

///|
/// Default nesting bound for the recursive-descent document parsers
/// (`Json5`, `Jsonc`, `Toml`, `Yaml`) and their `max_depth` parameter.
/// Input nested deeper fails with an `EncodingError` instead of exhausting the
/// stack. It is lower than Effect's 1000 because these parsers recurse once
/// per level and must stay within the default stack of every target (a cold,
/// unoptimised wasm stack overflows on block YAML at about 500 levels).
pub const ENCODING_DEFAULT_MAX_DEPTH : Int32 = 256

///|
/// Phase in which an encoding or decoding failure occurred.
#derive(Eq, @debug.Debug)
pub(all) enum EncodingErrorKind {
  Decode
  Encode
}

///|
pub impl Show for EncodingErrorKind with fn output(self, logger) {
  match self {
    Decode => logger.write_string("Decode")
    Encode => logger.write_string("Encode")
  }
}

///|
pub extend EncodingErrorKind with Show::{output}

///|
/// Shared error raised when an encoding or decoding operation fails.
#derive(Eq, @debug.Debug)
pub(all) suberror EncodingError {
  EncodingError(
    kind~ : EncodingErrorKind,
    module_name~ : String,
    message~ : String,
    offset~ : Int32?,
  )
}

///|
/// Construct a decode-phase `EncodingError`.
pub fn EncodingError::decode(
  module_name~ : String,
  message : String,
  offset? : Int32,
) -> EncodingError {
  EncodingError(kind=Decode, module_name~, message~, offset~)
}

///|
/// Construct an encode-phase `EncodingError`.
pub fn EncodingError::encode(
  module_name~ : String,
  message : String,
  offset? : Int32,
) -> EncodingError {
  EncodingError(kind=Encode, module_name~, message~, offset~)
}

///|
/// Return the `EncodingErrorKind` (`Decode` or `Encode`) of `self`.
pub fn EncodingError::kind(self : EncodingError) -> EncodingErrorKind {
  match self {
    EncodingError(kind~, ..) => kind
  }
}

///|
/// Return the originating module name of `self`.
pub fn EncodingError::module_name(self : EncodingError) -> String {
  match self {
    EncodingError(module_name~, ..) => module_name
  }
}

///|
/// Return the human-readable failure message of `self`.
pub fn EncodingError::message(self : EncodingError) -> String {
  match self {
    EncodingError(message~, ..) => message
  }
}

///|
/// Return the optional byte/character offset associated with `self`.
pub fn EncodingError::offset(self : EncodingError) -> Int32? {
  match self {
    EncodingError(offset~, ..) => offset
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn EncodingError::to_string(self : EncodingError) -> String {
  match self {
    EncodingError(kind~, module_name~, message~, offset~) =>
      match offset {
        Some(pos) =>
          "EncodingError(\{module_name}.\{kind} at \{pos}): \{message}"
        None => "EncodingError(\{module_name}.\{kind}): \{message}"
      }
  }
}

///|
pub impl Show for EncodingError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend EncodingError with Show::{output}
