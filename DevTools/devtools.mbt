/// - **Overlay**: builder-values — Layers installing the devtools tracer and client (Effect DevTools and DevToolsClient layers).

///|
/// Entry point of the DevTools layers (Effect `DevTools`).
pub(all) struct DevTools {}

///|
/// Layer that starts a `DevToolsClient` and provides it under
/// `DevToolsClient::tag()` (Effect `DevToolsClient.layer`). Arguments are as
/// in `DevToolsClient::make`; the layer scope's close shuts the client down
/// (draining its buffer). Building never fails, whether or not a server runs.
pub fn[E] DevToolsClient::layer(
  group : @async.TaskGroup,
  url~ : String = default_url,
  connect? : async () -> @Concurrent.Outcome[
    @Net.WebSocketConn,
    @Net.SocketError,
  ],
  registry? : @Observe.MetricRegistry,
  options~ : DevToolsClientOptions = DevToolsClientOptions::new(),
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((_input, scope) => {
    let client = DevToolsClient::make(
      group,
      url~,
      connect?,
      registry?,
      scope~,
      options~,
    )
    Success(@Layer.Context::make(devtools_client_tag, client))
  })
}

///|
/// Layer that mirrors the context's tracer to devtools (Effect
/// `DevToolsClient.layerTracer`): it uses the `DevToolsClient` from the input
/// context, or starts one like `DevToolsClient::layer`, attaches it to the
/// input's `@Layer.tracer_tag` tracer (or a new tracer), and provides that
/// tracer under `@Layer.tracer_tag` together with the client.
pub fn[E] DevToolsClient::layer_tracer(
  group : @async.TaskGroup,
  url~ : String = default_url,
  connect? : async () -> @Concurrent.Outcome[
    @Net.WebSocketConn,
    @Net.SocketError,
  ],
  registry? : @Observe.MetricRegistry,
  options~ : DevToolsClientOptions = DevToolsClientOptions::new(),
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((input, scope) => {
    let client = match input.get(devtools_client_tag) {
      Some(c) => c
      None =>
        DevToolsClient::make(group, url~, connect?, registry?, scope~, options~)
    }
    let tracer = client.make_tracer(tracer?=input.get(@Layer.tracer_tag))
    Success(
      @Layer.Context::make(@Layer.tracer_tag, tracer).add(
        devtools_client_tag, client,
      ),
    )
  })
}

///|
/// Layer that installs the devtools tracer over a custom transport (Effect
/// `DevTools.layerSocket`): `connect` opens one connection per attempt.
pub fn[E] DevTools::layer_socket(
  group : @async.TaskGroup,
  connect : async () -> @Concurrent.Outcome[
    @Net.WebSocketConn,
    @Net.SocketError,
  ],
  registry? : @Observe.MetricRegistry,
  options~ : DevToolsClientOptions = DevToolsClientOptions::new(),
) -> @Layer.Layer[E] {
  DevToolsClient::layer_tracer(group, connect~, registry?, options~)
}

///|
/// Layer that installs the devtools tracer over a WebSocket to `url`
/// (default `ws://localhost:34437`; Effect `DevTools.layerWebSocket`).
pub fn[E] DevTools::layer_web_socket(
  group : @async.TaskGroup,
  url~ : String = default_url,
  registry? : @Observe.MetricRegistry,
  options~ : DevToolsClientOptions = DevToolsClientOptions::new(),
) -> @Layer.Layer[E] {
  DevToolsClient::layer_tracer(group, url~, registry?, options~)
}

///|
/// Install devtools (Effect `DevTools.layer`): mirror the context's tracer
/// and the metrics of `registry` to the devtools server at `url` (default
/// `ws://localhost:34437`). The connection is retried every second while the
/// server is absent, without slowing the program; spans are buffered (bounded)
/// meanwhile. `group` hosts the background task.
pub fn[E] DevTools::layer(
  group : @async.TaskGroup,
  url~ : String = default_url,
  registry? : @Observe.MetricRegistry,
  options~ : DevToolsClientOptions = DevToolsClientOptions::new(),
) -> @Layer.Layer[E] {
  DevTools::layer_web_socket(group, url~, registry?, options~)
}
