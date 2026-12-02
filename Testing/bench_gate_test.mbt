///|
/// Benchmarks (`bench_native_test.mbt`) only run when asked for with
/// `MBT_BENCH=1`, so the regular test suite does not spend seconds on them in
/// debug builds. Shared by every target so the `env` import is always used.
fn bench_enabled() -> Bool {
  @env.get_env_var("MBT_BENCH") is Some(_)
}

///|
test "bench gate reads MBT_BENCH" {
  assert_eq(bench_enabled(), @env.get_env_var("MBT_BENCH") is Some(_))
}
