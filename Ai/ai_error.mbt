/// - **Overlay**: sum-view — Effect-v4 `AiError` with tagged reasons, HTTP status mapping, and description helpers.

///|
/// HTTP status and headers attached to an AI provider failure (Effect
/// `AiError.HttpResponseDetails`).
#derive(Eq, @debug.Debug)
pub(all) struct HttpResponseDetails {
  status : Int32
  headers : Map[String, String]
}

///|
/// Builds `HttpResponseDetails`.
pub fn HttpResponseDetails::make(
  status : Int32,
  headers~ : Map[String, String] = Map([]),
) -> HttpResponseDetails {
  { status, headers, }
}

///|
/// Token usage attached to some output errors (Effect `AiError.UsageInfo`).
#derive(Eq, @debug.Debug)
pub(all) struct UsageInfo {
  prompt_tokens : Int32?
  completion_tokens : Int32?
  total_tokens : Int32?
}

///|
/// Builds `UsageInfo`.
pub fn UsageInfo::make(
  prompt_tokens? : Int32,
  completion_tokens? : Int32,
  total_tokens? : Int32,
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
/// Whether retrying an operation that failed with this reason may succeed
/// (Effect `AiErrorReason.isRetryable`).
pub fn AiErrorReason::is_retryable(self : AiErrorReason) -> Bool {
  match self {
    NetworkError(reason~, ..) => reason == TransportError
    RateLimitError(..)
    | InternalProviderError(..)
    | InvalidOutputError(..)
    | StructuredOutputError(..)
    | ToolNotFoundError(..)
    | ToolParameterValidationError(..) => true
    QuotaExhaustedError(..)
    | AuthenticationError(..)
    | ContentPolicyError(..)
    | InvalidRequestError(..)
    | InvalidResponseError(..)
    | UnsupportedSchemaError(..)
    | UnknownError(..)
    | InvalidToolResultError(..)
    | ToolResultEncodingError(..)
    | ToolConfigurationError(..)
    | ToolkitRequiredError(..)
    | InvalidUserInputError(..) => false
  }
}

///|
/// Human-readable error message matching Effect `AiErrorReason.message`.
pub fn AiErrorReason::message(self : AiErrorReason) -> String {
  match self {
    NetworkError(reason~, operation~, url~, description~, ..) => {
      let tag = reason.tag()
      let base = match description {
        Some(d) if d.length() > 0 => "\{tag}: \{d}"
        _ => "\{tag}: A network error occurred."
      }
      let suggestion = match reason {
        EncodeError =>
          "Check that the request body data is properly formatted and matches the expected content type."
        InvalidUrlError =>
          "Verify that the URL format is correct and that all required parameters have been provided. Check for any special characters that may need encoding."
        TransportError =>
          "Check your network connection and verify that the requested URL is accessible."
      }
      "\{base} (\{operation} \{url})\n\n\{suggestion}"
    }
    RateLimitError(retry_after~, ..) =>
      match retry_after {
        Some(d) => "Rate limit exceeded. Retry after \{d.format()}"
        None => "Rate limit exceeded"
      }
    QuotaExhaustedError(reset_at~, ..) => {
      let base = match reset_at {
        Some(ts) if ts.length() > 0 => {
          let formatted = if ts.has_prefix("DateTime.") {
            ts
          } else {
            "DateTime.Utc(\{ts})"
          }
          "Quota exhausted. Resets at \{formatted}"
        }
        _ => "Quota exhausted"
      }
      "\{base}. Check your account billing and usage limits."
    }
    AuthenticationError(kind~, description~, ..) => {
      let suggestion = match kind {
        InvalidKey => "Verify your API key is correct"
        ExpiredKey => "Your API key has expired. Generate a new one"
        MissingKey =>
          "No API key provided. Set the appropriate environment variable"
        InsufficientPermissions => "Your API key lacks required permissions"
        Unknown => "Authentication failed. Check your credentials"
      }
      let base = "\{kind.tag()}: \{suggestion}"
      match description {
        Some(d) if d.length() > 0 => "\{base}. \{d}"
        _ => base
      }
    }
    ContentPolicyError(description~, ..) =>
      "Content policy violation: \{description}"
    InvalidRequestError(parameter~, constraint~, description~, ..) => {
      let mut msg = "Invalid request"
      match parameter {
        Some(p) if p.length() > 0 => msg = "\{msg}: parameter '\{p}'"
        _ => ()
      }
      match constraint {
        Some(c) if c.length() > 0 => msg = "\{msg} \{c}"
        _ => ()
      }
      match description {
        Some(d) if d.length() > 0 => msg = "\{msg}. \{d}"
        _ => ()
      }
      msg
    }
    InternalProviderError(description~, ..) =>
      "Internal provider error: \{description}"
    InvalidResponseError(description~, ..) => "Invalid response: \{description}"
    InvalidOutputError(description~, ..) => "Invalid output: \{description}"
    StructuredOutputError(description~, ..) =>
      "Structured output validation failed: \{description}"
    UnsupportedSchemaError(description~, ..) =>
      "Unsupported schema: \{description}"
    UnknownError(description~, ..) => description.unwrap_or("Unknown error")
    ToolNotFoundError(tool_name~, available_tools~) => {
      let available = if available_tools.is_empty() {
        "none"
      } else {
        available_tools.join(", ")
      }
      "Tool '\{tool_name}' not found. Available tools: \{available}"
    }
    ToolParameterValidationError(tool_name~, description~) =>
      "Invalid parameters for tool '\{tool_name}': \{description}"
    InvalidToolResultError(tool_name~, description~) =>
      "Tool '\{tool_name}' returned invalid result: \{description}"
    ToolResultEncodingError(tool_name~, description~, ..) =>
      "Failed to encode result for tool '\{tool_name}': \{description}"
    ToolConfigurationError(tool_name~, description~) =>
      "Invalid configuration for tool '\{tool_name}': \{description}"
    ToolkitRequiredError(pending_approvals~, ..) => {
      let tools = pending_approvals.join(", ")
      "Toolkit required to resolve pending tool approvals: \{tools}"
    }
    InvalidUserInputError(description~) => "Invalid user input: \{description}"
  }
}

///|
/// Map an HTTP status code to an `AiErrorReason` (Effect
/// `AiError.reasonFromHttpStatus`).
pub fn reason_from_http_status(
  status : Int32,
  body? : Json,
  http? : HttpContext,
  metadata~ : ProviderMetadata = Map([]),
  description? : String,
) -> AiErrorReason {
  ignore(body)
  let description = match description {
    Some("") => None
    other => other
  }
  match status {
    400 =>
      InvalidRequestError(
        parameter=None,
        constraint=None,
        description~,
        metadata~,
        http~,
      )
    401 => AuthenticationError(kind=InvalidKey, description~, metadata~, http~)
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
  status : Int32,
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
      let truncated = if b.length() > 200 {
        b[:200].to_owned() + "..."
      } else {
        b
      }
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
/// Delegates to `self.reason().is_retryable()` (Effect `AiError.isRetryable`).
pub fn AiError::is_retryable(self : AiError) -> Bool {
  self.reason().is_retryable()
}

///|
/// Delegates to `RateLimitError.retry_after` if present (Effect `AiError.retryAfter`).
pub fn AiError::retry_after(self : AiError) -> @Concurrent.Duration? {
  match self.reason() {
    RateLimitError(retry_after~, ..) => retry_after
    _ => None
  }
}

///|
/// Formatted error message matching Effect `AiError.message`.
pub fn AiError::message(self : AiError) -> String {
  "\{self.source()}.\{self.operation()}: \{self.reason().message()}"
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
