/// - **Overlay**: higher-order — Effect-v4 `TranscriptionModel` for audio-to-text.

///|
/// Token or duration usage for a transcription (Effect
/// `TranscriptionModel.TranscriptionUsage`).
#derive(Eq, @debug.Debug)
pub(all) struct TranscriptionUsage {
  duration_seconds : Double?
  tokens : Int32?
  input_tokens : Int32?
  output_tokens : Int32?
}

///|
/// Builds transcription usage.
///
/// `duration_seconds` is the audio duration in seconds (Effect
/// `audioDuration`). `input_tokens` and `output_tokens` are Effect
/// `inputTokens` and `outputTokens`; `tokens` is kept for callers that report
/// a single token count.
pub fn TranscriptionUsage::make(
  duration_seconds? : Double,
  tokens? : Int32,
  input_tokens? : Int32,
  output_tokens? : Int32,
) -> TranscriptionUsage {
  { duration_seconds, tokens, input_tokens, output_tokens, }
}

///|
/// One timed segment of a transcription (Effect `TranscriptionModel.Segment`).
/// `start_seconds` and `end_seconds` are offsets from the start of the audio.
#derive(Eq, @debug.Debug)
pub(all) struct TranscriptionSegment {
  text : String
  start_seconds : Double
  end_seconds : Double
}

///|
/// A completed transcription.
#derive(Eq, @debug.Debug)
pub(all) struct Transcription {
  text : String
  language : String?
  usage : TranscriptionUsage
  duration_seconds : Double?
  segments : Array[TranscriptionSegment]?
  metadata : Map[String, Json]
}

///|
/// Builds a transcription result.
pub fn Transcription::make(
  text~ : String,
  language? : String,
  usage~ : TranscriptionUsage = TranscriptionUsage::make(),
  duration_seconds? : Double,
  segments? : ArrayView[TranscriptionSegment],
  metadata~ : Map[String, Json] = Map([]),
) -> Transcription {
  {
    text,
    language,
    usage,
    duration_seconds,
    segments: segments.map(fn(s) { s.to_owned() }),
    metadata,
  }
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
/// Stream a live transcription (Effect `TranscriptionModel.transcribeLive`).
///
/// This model transcribes complete buffers only, so the stream fails with
/// `InvalidUserInputError` "This transcription model does not support live
/// transcription", as Effect does for a model made without `transcribeLive`.
pub fn TranscriptionModel::transcribe_live(
  self : TranscriptionModel,
  audio : Bytes,
  media_type~ : String = "audio/wav",
) -> @Stream.Stream[String, AiError] {
  ignore(self)
  ignore(audio)
  ignore(media_type)
  @Stream.Stream::fail(
    AiError::make(
      source="TranscriptionModel",
      operation="transcribeLive",
      reason=InvalidUserInputError(
        description="This transcription model does not support live transcription",
      ),
    ),
  )
}
