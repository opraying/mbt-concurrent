///|
async test "Wave5 PersistedCircuitBreaker::layer_store_memory provides memory KeyValueStore" {
  let layer : @Layer.Layer[String] = @Resilience.PersistedCircuitBreaker::layer_store_memory()
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clk = tc.as_clock()
  let (out, _) = @Layer.with_layer(layer, ctx => {
    let store = ctx.get(@Persistence.KeyValueStore::tag()).unwrap()
    let cb1 = @Resilience.PersistedCircuitBreaker::make(
      store~,
      key="api/orders",
      max_failures=2,
      reset_timeout=1000L,
      clock=clk,
    )
    let cb2 = @Resilience.PersistedCircuitBreaker::make(
      store~,
      key="api/orders",
      max_failures=2,
      reset_timeout=1000L,
      clock=clk,
    )
    let r1 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb1.protect_async(
      () => @Concurrent.Outcome::Failure("upstream-503"),
      on_store_error=e => e.to_string(),
    )
    assert_true(r1 is Failure(Inner("upstream-503")))
    let r2 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb2.protect_async(
      () => @Concurrent.Outcome::Failure("upstream-503"),
      on_store_error=e => e.to_string(),
    )
    assert_true(r2 is Failure(Inner("upstream-503")))
    // Shared persisted store means cb1 observes Open immediately
    match cb1.state() {
      Success(Open(_)) => ()
      other => fail("expected Open state, got \{other}")
    }
    assert_true(
      cb1.protect_async(() => @Concurrent.Outcome::Success(1), on_store_error=e => {
        e.to_string()
      })
      is Failure(CircuitOpen(_)),
    )
    ignore(tc.adjust(1200L))
    assert_eq(
      cb2.protect_async(() => @Concurrent.Outcome::Success(42), on_store_error=e => {
        e.to_string()
      }),
      @Concurrent.Outcome::Success(42),
    )
    assert_eq(cb1.state(), @Concurrent.Outcome::Success(Closed))
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(out, @Concurrent.Outcome::Success(true))

  // Custom ServiceTag support
  let custom_tag : @Layer.ServiceTag[@Persistence.KeyValueStore] = @Layer.ServiceTag::new(
    "wave5/cb-store",
  )
  let custom_layer : @Layer.Layer[String] = @Resilience.PersistedCircuitBreaker::layer_store_memory(
    tag=custom_tag,
  )
  let (custom_out, _) = @Layer.with_layer(custom_layer, ctx => {
    assert_true(ctx.has(custom_tag))
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(custom_out, @Concurrent.Outcome::Success(true))
}
