/// - **Overlay**: sum-view — Effect-v4 `AiError` with tagged reasons, HTTP status mapping, and description helpers.

///|
/// HTTP status and headers attached to an AI provider failure (Effect
/// `AiError.HttpResponseDetails`).
#derive(Eq, @debug.Debug)
pub(all) struct HttpResponseDetails {
  status : Int
  headers : Map[String, String]
}

///|
/// Builds `HttpResponseDetails`.
pub fn HttpResponseDetails::make(
  status : Int,
  headers~ : Map[String, String] = Map([]),
) -> HttpResponseDetails {
  { status, headers, }
}

///|
/// Token usage attached to some output errors (Effect `AiError.UsageInfo`).
#derive(Eq, @debug.Debug)
pub(all) struct UsageInfo {
  prompt_tokens : Int?
  completion_tokens : Int?
  total_tokens : Int?
}

///|
/// Builds `UsageInfo`.
pub fn UsageInfo::make(
  prompt_tokens? : Int,
  completion_tokens? : Int,
  total_tokens? : Int,
) -> UsageInfo {
  { prompt_tokens, completion_tokens, total_tokens, }
}

///|
/// Optional HTTP body and response details (Effect `AiError.HttpContext`).
#derive(Eq, @debug.Debug)
pub(all) struct HttpContext {
  response : HttpResponseDetails?
  body : String?
}

///|
/// Builds `HttpContext`.
pub fn HttpContext::make(
  response? : HttpResponseDetails,
  body? : String,
) -> HttpContext {
  { response, body, }
}

///|
/// Provider-specific metadata (Effect `AiError.ProviderMetadata`).
pub type ProviderMetadata = Map[String, Json]

///|
/// Why a network request to a provider failed.
#derive(Eq, @debug.Debug)
pub(all) enum NetworkErrorKind {
  TransportError
  EncodeError
  InvalidUrlError
}

///|
/// Effect tag of this network-error kind.
pub fn NetworkErrorKind::tag(self : NetworkErrorKind) -> String {
  match self {
    TransportError => "TransportError"
    EncodeError => "EncodeError"
    InvalidUrlError => "InvalidUrlError"
  }
}

///|
/// Authentication failure kind (Effect `AuthenticationError.kind`).
#derive(Eq, @debug.Debug)
pub(all) enum AuthenticationKind {
  InvalidKey
  ExpiredKey
  MissingKey
  InsufficientPermissions
  Unknown
}

///|
/// Effect tag of this authentication kind.
pub fn AuthenticationKind::tag(self : AuthenticationKind) -> String {
  match self {
    InvalidKey => "InvalidKey"
    ExpiredKey => "ExpiredKey"
    MissingKey => "MissingKey"
    InsufficientPermissions => "InsufficientPermissions"
    Unknown => "Unknown"
  }
}

///|
/// Why an AI operation failed (Effect `AiErrorReason`).
#derive(Eq, @debug.Debug)
pub(all) enum AiErrorReason {
  NetworkError(
    reason~ : NetworkErrorKind,
    operation~ : String,
    url~ : String,
    description~ : String?,
    cause~ : String?,
  )
  RateLimitError(
    retry_after~ : @Concurrent.Duration?,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  QuotaExhaustedError(
    reset_at~ : String?,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  AuthenticationError(
    kind~ : AuthenticationKind,
    description~ : String?,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  ContentPolicyError(
    description~ : String,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  InvalidRequestError(
    parameter~ : String?,
    constraint~ : String?,
    description~ : String?,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  InternalProviderError(
    description~ : String,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  InvalidResponseError(
    description~ : String,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  InvalidOutputError(
    description~ : String,
    metadata~ : ProviderMetadata,
    usage~ : UsageInfo?,
  )
  StructuredOutputError(
    description~ : String,
    response_text~ : String,
    metadata~ : ProviderMetadata,
    usage~ : UsageInfo?,
  )
  UnsupportedSchemaError(description~ : String, metadata~ : ProviderMetadata)
  UnknownError(
    description~ : String?,
    metadata~ : ProviderMetadata,
    http~ : HttpContext?,
  )
  ToolNotFoundError(tool_name~ : String, available_tools~ : Array[String])
  ToolParameterValidationError(tool_name~ : String, description~ : String)
  InvalidToolResultError(tool_name~ : String, description~ : String)
  ToolResultEncodingError(
    tool_name~ : String,
    tool_result~ : Json,
    description~ : String,
  )
  ToolConfigurationError(tool_name~ : String, description~ : String)
  ToolkitRequiredError(
    pending_approvals~ : Array[String],
    description~ : String?,
  )
  InvalidUserInputError(description~ : String)
}

///|
/// Effect `_tag` of this reason (`"RateLimitError"`, ...).
pub fn AiErrorReason::tag(self : AiErrorReason) -> String {
  match self {
    NetworkError(..) => "NetworkError"
    RateLimitError(..) => "RateLimitError"
    QuotaExhaustedError(..) => "QuotaExhaustedError"
    AuthenticationError(..) => "AuthenticationError"
    ContentPolicyError(..) => "ContentPolicyError"
    InvalidRequestError(..) => "InvalidRequestError"
    InternalProviderError(..) => "InternalProviderError"
    InvalidResponseError(..) => "InvalidResponseError"
    InvalidOutputError(..) => "InvalidOutputError"
    StructuredOutputError(..) => "StructuredOutputError"
    UnsupportedSchemaError(..) => "UnsupportedSchemaError"
    UnknownError(..) => "UnknownError"
    ToolNotFoundError(..) => "ToolNotFoundError"
    ToolParameterValidationError(..) => "ToolParameterValidationError"
    InvalidToolResultError(..) => "InvalidToolResultError"
    ToolResultEncodingError(..) => "ToolResultEncodingError"
    ToolConfigurationError(..) => "ToolConfigurationError"
    ToolkitRequiredError(..) => "ToolkitRequiredError"
    InvalidUserInputError(..) => "InvalidUserInputError"
  }
}

///|
/// A short human-readable description of this reason, when one is present.
pub fn AiErrorReason::description(self : AiErrorReason) -> String? {
  match self {
    NetworkError(description~, ..) => description
    AuthenticationError(description~, ..) => description
    ContentPolicyError(description~, ..) => Some(description)
    InvalidRequestError(description~, ..) => description
    InternalProviderError(description~, ..) => Some(description)
    InvalidResponseError(description~, ..) => Some(description)
    InvalidOutputError(description~, ..) => Some(description)
    StructuredOutputError(description~, ..) => Some(description)
    UnsupportedSchemaError(description~, ..) => Some(description)
    UnknownError(description~, ..) => description
    ToolParameterValidationError(description~, ..) => Some(description)
    InvalidToolResultError(description~, ..) => Some(description)
    ToolResultEncodingError(description~, ..) => Some(description)
    ToolConfigurationError(description~, ..) => Some(description)
    ToolkitRequiredError(description~, ..) => description
    InvalidUserInputError(description~) => Some(description)
    RateLimitError(..) | QuotaExhaustedError(..) | ToolNotFoundError(..) => None
  }
}

///|
/// Map an HTTP status code to an `AiErrorReason` (Effect
/// `AiError.reasonFromHttpStatus`).
pub fn reason_from_http_status(
  status : Int,
  body? : Json,
  http? : HttpContext,
  metadata~ : ProviderMetadata = Map([]),
  description? : String,
) -> AiErrorReason {
  ignore(body)
  match status {
    400 =>
      InvalidRequestError(
        parameter=None,
        constraint=None,
        description~,
        metadata~,
        http~,
      )
    401 =>
      AuthenticationError(
        kind=InvalidKey,
        description~,
        metadata~,
        http~,
      )
    403 =>
      AuthenticationError(
        kind=InsufficientPermissions,
        description~,
        metadata~,
        http~,
      )
    429 => RateLimitError(retry_after=None, metadata~, http~)
    _ =>
      if status >= 500 {
        let desc = match description {
          Some(d) => d
          None => "Server error"
        }
        InternalProviderError(description=desc, metadata~, http~)
      } else {
        UnknownError(description~, metadata~, http~)
      }
  }
}

///|
/// Format an HTTP error description (Effect `AiError.buildErrorDescription`).
pub fn build_error_description(
  status : Int,
  message? : String,
  operation~ : String,
  url~ : String,
  error_code? : String,
  error_type? : String,
  request_id? : String,
  body? : String,
) -> String {
  let parts : Array[String] = []
  match message {
    Some(m) => parts.push(m)
    None => parts.push("HTTP \{status}")
  }
  parts.push("(\{operation} \{url})")
  match error_code {
    Some(code) => parts.push("[code: \{code}]")
    None =>
      match error_type {
        Some(t) => parts.push("[type: \{t}]")
        None => ()
      }
  }
  if request_id is Some(id) {
    parts.push("[requestId: \{id}]")
  }
  if message is None {
    if body is Some(b) {
      let truncated = if b.length() > 200 { b[:200].to_owned() + "..." } else { b }
      parts.push("Response: \{truncated}")
    }
  }
  parts.join(" ")
}

///|
/// An AI operation failure (Effect `AiError`): the module and method that
/// failed, plus a tagged reason.
#derive(Eq, @debug.Debug)
pub(all) suberror AiError {
  Failed(source~ : String, operation~ : String, reason~ : AiErrorReason)
}

///|
/// Builds an `AiError` (Effect `AiError.make`).
pub fn AiError::make(
  source~ : String,
  operation~ : String,
  reason~ : AiErrorReason,
) -> AiError {
  Failed(source~, operation~, reason~)
}

///|
/// The module that reported this error (Effect `AiError.module`).
pub fn AiError::source(self : AiError) -> String {
  match self {
    Failed(source~, ..) => source
  }
}

///|
/// The method that reported this error (Effect `AiError.method`).
pub fn AiError::operation(self : AiError) -> String {
  match self {
    Failed(operation~, ..) => operation
  }
}

///|
/// The tagged reason.
pub fn AiError::reason(self : AiError) -> AiErrorReason {
  match self {
    Failed(reason~, ..) => reason
  }
}

///|
pub impl Show for AiError with fn output(self, logger) {
  let desc = match self.reason().description() {
    Some(d) => ": \{d}"
    None => ""
  }
  logger.write_string(
    "AiError(\{self.source()}.\{self.operation()}: \{self.reason().tag()}\{desc})",
  )
}

///|
pub extend AiError with Show::{output, to_string}


///|
/// Invalid constructor argument for Skill or IdGenerator (Effect
/// `Cause.IllegalArgumentException`).
pub(all) suberror AiIllegalArgumentError {
  AiIllegalArgumentError(@Concurrent.IllegalArgumentError)
}

///|
/// Wrap a message as `AiIllegalArgumentError`.
pub fn ai_illegal(message : String) -> AiIllegalArgumentError {
  AiIllegalArgumentError(@Concurrent.IllegalArgumentError::make(message))
}
