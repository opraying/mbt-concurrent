///|
/// Effect 4.1.7 `Config.Duration` (Schema.DurationFromString) results, from
/// node: every string Effect accepts, with the duration in nanoseconds.
let cdi_effect_vectors : Array[(String, Int64)] = [
  ("3 seconds", 3_000_000_000L),
  ("100 millis", 100_000_000L),
  ("1 minute", 60_000_000_000L),
  ("1.5 hours", 5_400_000_000_000L),
  ("3  seconds", 3_000_000_000L),
  ("1 nanos", 1L),
  ("2 micros", 2_000L),
  ("5 weeks", 3_024_000_000_000_000L),
  ("2 days", 172_800_000_000_000L),
  ("0 millis", 0L),
  ("1 second", 1_000_000_000L),
  ("1 hour", 3_600_000_000_000L),
  ("2 week", 1_209_600_000_000_000L),
]

///|
test "Config::duration accepts Effect's Duration.fromInput strings" {
  for v in cdi_effect_vectors {
    let (raw, nanos) = v
    let provider = @Config.ConfigProvider::from_entries([("T", raw)][:])
    assert_eq(
      provider.load(@Config.Config::duration("T")),
      Ok(@Concurrent.Duration::nanos(nanos)),
      msg=raw,
    )
  }
  let load = fn(raw : String) {
    @Config.ConfigProvider::from_entries([("T", raw)][:]).load(
      @Config.Config::duration("T"),
    )
  }
  assert_eq(load("Infinity"), Ok(@Concurrent.Duration::infinity()))
  assert_eq(load("-1 seconds"), Ok(@Concurrent.Duration::seconds(1L).negate()))
  assert_eq(load("-Infinity"), Ok(@Concurrent.Duration::negative_infinity()))
  assert_eq(load("1.5 seconds"), Ok(@Concurrent.Duration::millis(1500L)))
  // rejected by Effect: compact units, bare numbers, whitespace, case
  for
    raw in [
      "250ms", "2.5s", "500", " 1 second", "1 second ", "1second", "1 Second", "infinity",
      "+1 second", "1. second",
    ] {
    assert_true(load(raw) is Err(_), msg=raw)
  }
  assert_true(load("") is Err(_))
  assert_true(load("3 fortnights") is Err(_))
  assert_true(load("seconds") is Err(_))
}

///|
test "Config::log_level takes exactly Effect's LogLevel literals, case-sensitive" {
  let load = fn(raw : String) {
    @Config.ConfigProvider::from_entries([("L", raw)][:]).load(
      @Config.Config::log_level("L"),
    )
  }
  // Effect 4.1.7 Config.LogLevel = Schema.Literals(LogLevel.values)
  for
    name in ["All", "Fatal", "Error", "Warn", "Info", "Debug", "Trace", "None"] {
    assert_eq(load(name), Ok(name))
  }
  // rejected by Effect too (node: Config.LogLevel fails on each)
  for name in ["info", "INFO", "warn", "Warning", "none"] {
    assert_true(load(name) is Err(_), msg=name)
  }
}
