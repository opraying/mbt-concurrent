/// - **Overlay**: higher-order — Effect-v4 `TranscriptionModel` for audio-to-text.

///|
/// Token or duration usage for a transcription (Effect
/// `TranscriptionModel.TranscriptionUsage`).
#derive(Eq, @debug.Debug)
pub(all) struct TranscriptionUsage {
  duration_seconds : Double?
  tokens : Int32?
}

///|
/// Builds transcription usage.
pub fn TranscriptionUsage::make(
  duration_seconds? : Double,
  tokens? : Int32,
) -> TranscriptionUsage {
  { duration_seconds, tokens, }
}

///|
/// A completed transcription.
#derive(Eq, @debug.Debug)
pub(all) struct Transcription {
  text : String
  language : String?
  usage : TranscriptionUsage
}

///|
/// Builds a transcription result.
pub fn Transcription::make(
  text~ : String,
  language? : String,
  usage~ : TranscriptionUsage = TranscriptionUsage::make(),
) -> Transcription {
  { text, language, usage, }
}

///|
/// An audio transcription model (Effect `TranscriptionModel`).
pub(all) struct TranscriptionModel {
  transcribe_fn : (Bytes, String) -> Transcription raise AiError
}

///|
/// Build a transcription model from a function of audio bytes and media type
/// (Effect `TranscriptionModel.make`).
pub fn TranscriptionModel::make(
  transcribe : (Bytes, String) -> Transcription raise AiError,
) -> TranscriptionModel {
  { transcribe_fn: transcribe, }
}

///|
/// Transcribe a complete audio buffer (Effect `TranscriptionModel.transcribe`).
pub fn TranscriptionModel::transcribe(
  self : TranscriptionModel,
  audio : Bytes,
  media_type~ : String = "audio/wav",
) -> Transcription raise AiError {
  (self.transcribe_fn)(audio, media_type)
}

///|
/// Transcribe a complete audio buffer, alias of `transcribe` for the
/// non-streaming "live" path (Effect `TranscriptionModel.transcribeLiveBuffered`).
pub fn TranscriptionModel::transcribe_live_buffered(
  self : TranscriptionModel,
  audio : Bytes,
  media_type~ : String = "audio/wav",
) -> Transcription raise AiError {
  self.transcribe(audio, media_type~)
}

///|
/// Stream a transcription of a complete audio buffer as a single text part
/// (Effect `TranscriptionModel.transcribeLive` without a live socket).
pub fn TranscriptionModel::transcribe_live(
  self : TranscriptionModel,
  audio : Bytes,
  media_type~ : String = "audio/wav",
) -> @Stream.Stream[String, AiError] {
  let t = self.transcribe(audio, media_type~) catch {
    e => return @Stream.Stream::fail(e)
  }
  @Stream.Stream::succeed(t.text)
}
