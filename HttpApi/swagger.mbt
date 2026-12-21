/// - **Overlay**: builder-values — Swagger UI HTML documentation page and /openapi.json router/layer for HttpApi.

///|
/// Swagger UI documentation helper for declarative `HttpApi` contracts
/// (Effect `HttpApiSwagger`).
pub(all) struct HttpApiSwagger {}

///|
/// Render a self-contained Swagger UI HTML page embedding the generated
/// OpenAPI 3.1.0 specification and pointing at `openapi_path`.
pub fn HttpApiSwagger::html(
  api : HttpApi,
  openapi_path~ : String = "/openapi.json",
  title? : String,
) -> String {
  let spec = OpenApi::from_api(api)
  let page_title = match title {
    Some(t) => t
    None => api.annotations().title.unwrap_or(api.identifier())
  }
  let escaped_title = escape_html(page_title)
  let escaped_spec = escape_html_json(spec.to_json())
  let escaped_url = escape_html_attribute(openapi_path)
  "<!DOCTYPE html>\n" +
  "<html lang=\"en\">\n" +
  "<head>\n" +
  "  <meta charset=\"utf-8\" />\n" +
  "  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\" />\n" +
  "  <title>\{escaped_title} Documentation</title>\n" +
  "  <link rel=\"stylesheet\" href=\"https://unpkg.com/swagger-ui-dist@5/swagger-ui.css\" />\n" +
  "</head>\n" +
  "<body>\n" +
  "  <div id=\"swagger-ui\"></div>\n" +
  "  <script id=\"swagger-spec\" type=\"application/json\" data-url=\"\{escaped_url}\">\n" +
  "    \{escaped_spec}\n" +
  "  </script>\n" +
  "  <script src=\"https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js\" crossorigin></script>\n" +
  "  <script>\n" +
  "    window.onload = () => {\n" +
  "      window.ui = SwaggerUIBundle({\n" +
  "        spec: JSON.parse(document.getElementById(\"swagger-spec\").textContent),\n" +
  "        dom_id: \"#swagger-ui\",\n" +
  "      });\n" +
  "    };\n" +
  "  </script>\n" +
  "</body>\n" +
  "</html>"
}

///|
/// Build an `@Http.HttpRouter` serving Swagger UI HTML at `path` (default
/// `"/docs"`) and OpenAPI 3.1.0 JSON at `openapi_path` (default `"/openapi.json"`).
pub fn HttpApiSwagger::make_router(
  api : HttpApi,
  path~ : String = "/docs",
  openapi_path~ : String = "/openapi.json",
) -> @Http.HttpRouter {
  let spec_json = OpenApi::from_api(api).to_json()
  let html_doc = HttpApiSwagger::html(api, openapi_path~)
  @Http.HttpRouter::empty()
  .get(normalize_api_path(path), _req => {
    Success(@Http.HttpServerResponse::html(html_doc))
  })
  .get(normalize_api_path(openapi_path), _req => {
    Success(@Http.HttpServerResponse::json(spec_json))
  })
}

///|
/// Build a `@Layer.Layer` that provides (or merges into an existing)
/// `@Http.HttpRouter` with Swagger UI + OpenAPI JSON routes
/// (Effect `HttpApiSwagger.layer`).
pub fn[E] HttpApiSwagger::layer(
  api : HttpApi,
  path~ : String = "/docs",
  openapi_path~ : String = "/openapi.json",
) -> @Layer.Layer[E] {
  @Layer.Layer::sync_outcome(@Http.HttpRouter::tag(), fn(ctx) {
    let docs = HttpApiSwagger::make_router(api, path~, openapi_path~)
    match ctx.get(@Http.HttpRouter::tag()) {
      Some(existing) => Success(existing.concat(docs))
      None => Success(docs)
    }
  })
}
