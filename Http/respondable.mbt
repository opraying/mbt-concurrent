/// - **Overlay**: stdlib-traits — Respondable trait and response conversion helpers (Effect HttpServerRespondable).

///|
/// Trait for values that can convert themselves into an `HttpServerResponse`
/// (Effect HttpServerRespondable.Respondable).
pub(open) trait Respondable {
  async fn to_http_response(Self) -> HttpServerResponse
}

///|
pub impl Respondable for HttpServerResponse with fn to_http_response(self) {
  self
}

///|
pub impl Respondable for HttpServerError with fn to_http_response(self) {
  self.to_response()
}

///|
pub impl Respondable for ProblemDetails with fn to_http_response(self) {
  self.to_response()
}

///|
/// Namespace for converting `Respondable` values and errors into
/// `HttpServerResponse` (Effect HttpServerRespondable).
pub(all) struct HttpServerRespondable {}

///|
/// Convert a `Respondable` value into an `HttpServerResponse`
/// (Effect HttpServerRespondable.toResponse). If conversion raises an error,
/// falls back to a 500 Internal Server Error response.
pub async fn[A : Respondable] HttpServerRespondable::to_response(
  value : A,
) -> HttpServerResponse noraise {
  value.to_http_response() catch {
    _ => HttpServerResponse::empty(status=500)
  }
}

///|
/// Convert a `Respondable` value into an `HttpServerResponse`, falling back to
/// `or_else` if conversion raises an error
/// (Effect HttpServerRespondable.toResponseOrElse).
pub async fn[A : Respondable] HttpServerRespondable::to_response_or_else(
  value : A,
  or_else : HttpServerResponse,
) -> HttpServerResponse noraise {
  value.to_http_response() catch {
    _ => or_else
  }
}

///|
/// Convert a defect-originated `Respondable` value into an `HttpServerResponse`,
/// falling back to `or_else` if conversion fails
/// (Effect HttpServerRespondable.toResponseOrElseDefect).
pub async fn[A : Respondable] HttpServerRespondable::to_response_or_else_defect(
  value : A,
  or_else : HttpServerResponse,
) -> HttpServerResponse noraise {
  value.to_http_response() catch {
    _ => or_else
  }
}

///|
/// Map a typed error (including `HttpServerError`, `MultipartError`,
/// `@Schema.SchemaError`, and `@Concurrent.NoSuchElementError`) into an
/// `HttpServerResponse`, falling back to `or_else`.
pub fn HttpServerRespondable::error_to_response(
  err : Error,
  or_else : HttpServerResponse,
) -> HttpServerResponse {
  match err {
    HttpServerError::RequestParseError(..)
    | HttpServerError::RouteNotFound(..)
    | HttpServerError::InternalError(..)
    | HttpServerError::ResponseError(..)
    | HttpServerError::ServeError(_) => {
      let se : HttpServerError = match err {
        RequestParseError(..) as e => e
        RouteNotFound(..) as e => e
        InternalError(..) as e => e
        ResponseError(..) as e => e
        ServeError(_) as e => e
        _ => ServeError("internal error")
      }
      se.to_response()
    }
    MultipartError::MultipartError(reason~, ..) =>
      HttpServerResponse::empty(status=multipart_reason_status(reason))
    @Schema.SchemaError::SchemaError(_) => HttpServerResponse::empty(status=400)
    _ => or_else
  }
}
