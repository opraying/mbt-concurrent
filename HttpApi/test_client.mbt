/// - **Overlay**: higher-order — Zero-socket in-process HttpApiTest client wrapping HttpApiBuilder::to_router().to_client().

///|
/// Namespace for creating in-memory `HttpApiClient` instances that dispatch
/// directly through an `HttpApiBuilder` router without opening network sockets
/// (Effect `HttpApiTest`).
pub(all) struct HttpApiTest {}

///|
/// Build an in-process `HttpApiClient` backed by `builder.to_router().to_client()`.
pub fn HttpApiTest::make(
  builder : HttpApiBuilder,
  base_url~ : String = "http://localhost:3000",
) -> HttpApiClient {
  HttpApiClient::make(builder.api(), builder.to_router().to_client(), base_url~)
}

///|
/// Build an in-process `HttpApiClient` wrapping an arbitrary `@Http.HttpRouter`
/// for the given `HttpApi` contract.
pub fn HttpApiTest::from_router(
  api : HttpApi,
  router : @Http.HttpRouter,
  base_url~ : String = "http://localhost:3000",
) -> HttpApiClient {
  HttpApiClient::make(api, router.to_client(), base_url~)
}

///|
/// Build an in-process `HttpApiClient` testing the selected `group_builders`
/// against `api` (Effect `HttpApiTest.groups`).
pub fn HttpApiTest::groups(
  api : HttpApi,
  group_builders : ArrayView[HttpApiGroupBuilder],
  context~ : @Layer.Context = @Layer.Context::empty(),
  base_url~ : String = "http://localhost:3000",
) -> HttpApiClient {
  let mut builder = HttpApiBuilder::make(api, context~)
  for gb in group_builders {
    builder = builder.add_group(gb)
  }
  HttpApiTest::make(builder, base_url~)
}
