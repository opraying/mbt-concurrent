/// - **Overlay**: builder-values — Scalar API Reference HTML documentation page and /openapi.json router/layer for HttpApi.

///|
/// Color theme preset supported by the Scalar API reference UI
/// (Effect `HttpApiScalar.ScalarThemeId`).
#derive(Eq, @debug.Debug)
pub(all) enum ScalarTheme {
  Default
  Alternate
  Moon
  Purple
  Solarized
  BluePlanet
  Saturn
  Kepler
  Mars
  DeepSpace
  Laserwave
  None_
}

///|
/// Wire string identifier for a `ScalarTheme`.
pub fn ScalarTheme::to_string(self : ScalarTheme) -> String {
  match self {
    Default => "default"
    Alternate => "alternate"
    Moon => "moon"
    Purple => "purple"
    Solarized => "solarized"
    BluePlanet => "bluePlanet"
    Saturn => "saturn"
    Kepler => "kepler"
    Mars => "mars"
    DeepSpace => "deepSpace"
    Laserwave => "laserwave"
    None_ => "none"
  }
}

///|
pub impl Show for ScalarTheme with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Configuration options for the embedded Scalar API Reference UI
/// (Effect `HttpApiScalar.ScalarConfig`).
#derive(Eq, @debug.Debug)
pub(all) struct ScalarConfig {
  theme : ScalarTheme?
  layout : String?
  dark_mode : Bool?
  show_sidebar : Bool?
  hide_models : Bool?
  hide_search : Bool?
  default_open_all_tags : Bool?
  show_operation_id : Bool?
  custom_css : String?
  // Keys in the order they were supplied (Effect spreads the caller's object,
  // so its key order is preserved). Empty means the declaration order.
  key_order : Array[String]
}

///|
/// Construct a `ScalarConfig` with optional UI customizations.
pub fn ScalarConfig::new(
  theme? : ScalarTheme,
  layout? : String,
  dark_mode? : Bool,
  show_sidebar? : Bool,
  hide_models? : Bool,
  hide_search? : Bool,
  default_open_all_tags? : Bool,
  show_operation_id? : Bool,
  custom_css? : String,
  key_order~ : ArrayView[String] = [],
) -> ScalarConfig {
  let key_order = key_order.iter().collect()
  {
    theme,
    layout,
    dark_mode,
    show_sidebar,
    hide_models,
    hide_search,
    default_open_all_tags,
    show_operation_id,
    custom_css,
    key_order,
  }
}

///|
/// Serialize a `ScalarConfig` into the JSON configuration object consumed by
/// `window.Scalar.createApiReference`.
pub fn ScalarConfig::to_json(self : ScalarConfig) -> @json.Json {
  let entries : Map[String, @json.Json] = Map([])
  if self.theme is Some(t) {
    entries["theme"] = @json.Json::string(t.to_string())
  }
  if self.layout is Some(l) {
    entries["layout"] = @json.Json::string(l)
  }
  if self.dark_mode is Some(b) {
    entries["darkMode"] = @json.Json::boolean(b)
  }
  if self.show_sidebar is Some(b) {
    entries["showSidebar"] = @json.Json::boolean(b)
  }
  if self.hide_models is Some(b) {
    entries["hideModels"] = @json.Json::boolean(b)
  }
  if self.hide_search is Some(b) {
    entries["hideSearch"] = @json.Json::boolean(b)
  }
  if self.default_open_all_tags is Some(b) {
    entries["defaultOpenAllTags"] = @json.Json::boolean(b)
  }
  if self.show_operation_id is Some(b) {
    entries["showOperationId"] = @json.Json::boolean(b)
  }
  if self.custom_css is Some(css) {
    entries["customCss"] = @json.Json::string(css)
  }
  let obj : Map[String, @json.Json] = Map([
    ("_integration", @json.Json::string("html")),
  ])
  for k in self.key_order {
    if entries.get(k) is Some(v) && !obj.contains(k) {
      obj[k] = v
    }
  }
  for k, v in entries {
    if !obj.contains(k) {
      obj[k] = v
    }
  }
  @json.Json::object(obj)
}

///|
/// Scalar API Reference documentation helper for declarative `HttpApi`
/// contracts (Effect `HttpApiScalar`).
pub(all) struct HttpApiScalar {}

///|
/// Render a Scalar API Reference HTML page embedding the generated OpenAPI
/// 3.1.0 specification and loading Scalar from jsDelivr.
pub fn HttpApiScalar::html(
  api : HttpApi,
  config~ : ScalarConfig = ScalarConfig::new(),
  cdn_version~ : String = "latest",
  openapi_path~ : String = "/openapi.json",
) -> String {
  let spec = OpenApi::from_api(api)
  let info = spec.to_json()
  let title = match ohttp_info_string(info, "title") {
    Some(t) => escape_html(t)
    None => ""
  }
  let desc_meta = match ohttp_info_string(info, "description") {
    Some(d) if d != "" => {
      let ed = escape_html_attribute(d)
      "    <meta name=\"description\" content=\"\{ed}\"/>\n" +
      "    <meta name=\"og:description\" content=\"\{ed}\"/>\n"
    }
    _ => "    \n    \n"
  }
  let escaped_config = escape_html_json(config.to_json())
  let escaped_spec = escape_html_json(spec.to_json())
  let escaped_version = encode_uri_segment(cdn_version)
  // The CDN page embeds the specification, so `openapi_path` (served by
  // `make_router`) does not appear in the HTML, as in Effect `layerCdn`.
  ignore(openapi_path)
  let script_src = escape_html_attribute(
    "https://cdn.jsdelivr.net/npm/@scalar/api-reference@\{escaped_version}/dist/browser/standalone.min.js",
  )
  "<!doctype html>\n" +
  "<html>\n" +
  "  <head>\n" +
  "    <meta charset=\"utf-8\" />\n" +
  "    <title>\{title}</title>\n" +
  desc_meta +
  "    <meta\n" +
  "      name=\"viewport\"\n" +
  "      content=\"width=device-width, initial-scale=1\" />\n" +
  "  </head>\n" +
  "  <body>\n" +
  "    <div id=\"api-reference-container\"></div>\n" +
  "    <script src=\"\{script_src}\" crossorigin><\/script>\n" +
  "    <script>\n" +
  "      window.Scalar.createApiReference(document.getElementById('api-reference-container'), {\n" +
  "        ...\{escaped_config},\n" +
  "        content: \{escaped_spec}\n" +
  "      })\n" +
  "    <\/script>\n" +
  "  </body>\n" +
  "</html>"
}

///|
/// Read a string field of the generated document's `info` object.
fn ohttp_info_string(doc : @json.Json, key : String) -> String? {
  match doc {
    Object(m) =>
      match m.get("info") {
        Some(Object(info)) =>
          match info.get(key) {
            Some(String(v)) => Some(v)
            _ => None
          }
        _ => None
      }
    _ => None
  }
}

///|
/// Build an `@Http.HttpRouter` serving Scalar API Reference HTML at `path`
/// (default `"/docs"`) and OpenAPI 3.1.0 JSON at `openapi_path` (default
/// `"/openapi.json"`).
pub fn HttpApiScalar::make_router(
  api : HttpApi,
  path~ : String = "/docs",
  openapi_path~ : String = "/openapi.json",
  config? : ScalarConfig,
  cdn_version~ : String = "latest",
) -> @Http.HttpRouter {
  let spec_json = OpenApi::from_api(api).to_json()
  let html_doc = HttpApiScalar::html(api, config?, cdn_version~, openapi_path~)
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
/// `@Http.HttpRouter` with Scalar API Reference + OpenAPI JSON routes
/// (Effect `HttpApiScalar.layer`).
pub fn[E] HttpApiScalar::layer(
  api : HttpApi,
  path~ : String = "/docs",
  openapi_path~ : String = "/openapi.json",
  config? : ScalarConfig,
) -> @Layer.Layer[E] {
  HttpApiScalar::layer_cdn(api, path~, openapi_path~, config?)
}

///|
/// Build a `@Layer.Layer` serving Scalar API Reference loaded from a pinned
/// jsDelivr CDN version (Effect `HttpApiScalar.layerCdn`).
pub fn[E] HttpApiScalar::layer_cdn(
  api : HttpApi,
  path~ : String = "/docs",
  openapi_path~ : String = "/openapi.json",
  config? : ScalarConfig,
  version~ : String = "latest",
) -> @Layer.Layer[E] {
  @Layer.Layer::sync_outcome(@Http.HttpRouter::tag(), fn(ctx) {
    let docs = HttpApiScalar::make_router(
      api,
      path~,
      openapi_path~,
      config?,
      cdn_version=version,
    )
    match ctx.get(@Http.HttpRouter::tag()) {
      Some(existing) => Success(existing.concat(docs))
      None => Success(docs)
    }
  })
}
