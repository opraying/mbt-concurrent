///|
test "Gen parity combinators: array, filter_map, all, non_empty_array_of, string_of, frequency, option_of, result_of, sized" {
  // Gen::array alias
  let arr_gen = @Testing.Gen::array(@Testing.Gen::int_between(1, 10), max_len=5)
  for xs in arr_gen.sample(seed=11UL, count=10) {
    assert_true(xs.length() <= 5)
    for x in xs {
      assert_true(x >= 1 && x <= 10)
    }
  }

  // Gen::filter_map transforms and preserves mapped predicate during shrinking
  let even_halves = @Testing.Gen::int_between(0, 200).filter_map(n => {
    if n % 2 == 0 {
      Some(n / 2)
    } else {
      None
    }
  })
  let fm_rep = @Testing.check(even_halves, h => h < 25, runs=100, seed=5UL)
  assert_false(fm_rep.is_passed())
  assert_eq(fm_rep.shrunk_counterexample(), Some(25))

  // Gen::all preserves exact array length while shrinking elements jointly
  let fixed_gen = @Testing.Gen::all(
    [
      @Testing.Gen::int_between(0, 50),
      @Testing.Gen::int_between(0, 50),
      @Testing.Gen::int_between(0, 50),
    ][:],
  )
  let all_rep = @Testing.check(
    fixed_gen,
    xs => xs.length() == 3 && xs[0] + xs[1] + xs[2] < 30,
    runs=100,
    seed=9UL,
  )
  assert_false(all_rep.is_passed())
  match all_rep.shrunk_counterexample() {
    Some(xs) => {
      assert_eq(xs.length(), 3)
      assert_eq(xs[0] + xs[1] + xs[2], 30)
    }
    None => abort("expected shrunk counterexample")
  }

  // Gen::non_empty_array_of never produces or shrinks to an empty array
  let ne_gen = @Testing.Gen::non_empty_array_of(
    @Testing.Gen::int_between(0, 100),
    max_len=10,
  )
  let ne_pass = @Testing.check(ne_gen, xs => !xs.is_empty(), runs=60, seed=13UL)
  assert_true(ne_pass.is_passed())
  let ne_fail = @Testing.check(
    ne_gen,
    xs => xs.length() > 0 && xs[0] < 40,
    runs=100,
    seed=13UL,
  )
  assert_eq(ne_fail.shrunk_counterexample(), Some([40]))

  // Gen::string_of with digit range
  let digits = @Testing.Gen::string_of(
    @Testing.Gen::char_range(48, 57),
    max_len=6,
  )
  for s in digits.sample(seed=21UL, count=10) {
    assert_true(s.length() <= 6)
    for ch in s {
      assert_true(ch >= '0' && ch <= '9')
    }
  }

  // Gen::frequency, choice_gen, option_of, result_of, sized, int64_between, double_unit, bool, zip3
  let freq = @Testing.Gen::frequency(
    [(1, @Testing.Gen::constant("rare")), (9, @Testing.Gen::constant("common"))][:],
  )
  let samples = freq.sample(seed=7UL, count=30)
  assert_true(samples.contains("common"))

  let choice = @Testing.Gen::choice_gen(
    [@Testing.Gen::constant(1), @Testing.Gen::constant(2)][:],
  )
  for v in choice.sample(seed=3UL, count=10) {
    assert_true(v == 1 || v == 2)
  }

  let opt_samples = @Testing.Gen::option_of(@Testing.Gen::bool()).sample(
    seed=4UL,
    count=30,
  )
  assert_true(opt_samples.contains(None))

  let res_samples = @Testing.Gen::result_of(
    @Testing.Gen::int_between(1, 5),
    @Testing.Gen::constant("err"),
  ).sample(seed=8UL, count=20)
  assert_true(res_samples.contains(Err("err")))

  let sized_gen = @Testing.Gen::sized(sz => @Testing.Gen::int_between(0, sz))
  assert_true(
    @Testing.check(sized_gen, x => x >= 0, runs=40, seed=2UL).is_passed(),
  )

  let i64_gen = @Testing.Gen::int64_between(-10L, 10L)
  assert_true(
    @Testing.check(i64_gen, v => v >= -10L && v <= 10L, runs=50, seed=6UL).is_passed(),
  )

  let dbl_gen = @Testing.Gen::double_unit()
  assert_true(
    @Testing.check(dbl_gen, d => d >= 0.0 && d < 1.0, runs=50, seed=6UL).is_passed(),
  )

  let z3 = @Testing.Gen::int_between(1, 3).zip3(
    @Testing.Gen::bool(),
    @Testing.Gen::constant("ok"),
  )
  for t in z3.sample(seed=1UL, count=5) {
    assert_true(t.0 >= 1 && t.0 <= 3)
    assert_eq(t.2, "ok")
  }
}

///|
test "CheckReport::format_failure formats falsification diagnostics and returns None on pass" {
  let pass_rep = @Testing.check(
    @Testing.Gen::int_between(0, 10),
    n => n <= 10,
    runs=20,
    seed=1UL,
  )
  assert_eq(pass_rep.format_failure(), None)
  assert_eq(pass_rep.shrunk_counterexample(), None)

  let fail_rep = @Testing.check_result(
    @Testing.Gen::int_between(0, 100),
    n => if n < 15 { Ok(()) } else { Err("too large") },
    runs=100,
    seed=42UL,
  )
  match fail_rep.format_failure() {
    Some(msg) => {
      assert_true(msg.contains("seed=42"))
      assert_true(msg.contains("too large"))
      assert_true(msg.contains("shrunk: 15"))
    }
    None => abort("expected formatted failure message")
  }
}

///|
async test "TestHarness virtual time (adjust, set_time, run), console/logs/metrics/tracer, and deterministic Random" {
  let seq1 : Array[UInt64] = []
  let seq2 : Array[UInt64] = []

  @Testing.TestHarness::run(start_ms=500L, seed=77UL, h => {
    assert_eq(h.now_ms(), 500L)
    h.console().as_console().log(Info, "hello-test")
    assert_eq(h.console().lines(), ["hello-test"])

    h.env().log_info("started")
    assert_eq(h.logs().len(), 1)

    let counter = h.metrics().counter("jobs")
    counter.inc()
    assert_eq(counter.value(), 1.0)

    let span = h.tracer().start_span("work")
    span.end()
    assert_eq(h.tracer().completed_spans().length(), 1)

    for _ in 0..<4 {
      seq1.push(h.random().next_u64())
    }

    // Virtual clock set_time and adjust fire scheduled sleepers deterministically
    let woke : Array[Int64] = []
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        ignore(h.clock().sleep_ms(100L))
        woke.push(h.now_ms())
        ignore(h.clock().sleep_ms(400L))
        woke.push(h.now_ms())
      })
      @async.pause()
      @async.pause()
      assert_eq(h.adjust(@Concurrent.Duration::millis(100L)), 1)
      @async.pause()
      @async.pause()
      assert_eq(h.now_ms(), 600L)
      assert_eq(h.set_time(1_000L), 1)
      @async.pause()
      @async.pause()
      assert_eq(h.now_ms(), 1_000L)
    })
    assert_eq(woke, [600L, 1_000L])
  })

  // Identical seed produces bit-for-bit identical Random sequence
  let h2 = @Testing.TestHarness::make(seed=77UL)
  for _ in 0..<4 {
    seq2.push(h2.random().next_u64())
  }
  assert_eq(seq1, seq2)
}

///|
async test "check_async shrinks failing async property driven by TestClock" {
  let gen = @Testing.Gen::int_between(0, 100)
  let rep : @Testing.CheckReport[Int32] = @Testing.check_async(
    gen,
    (delay, h) => {
      let elapsed : Ref[Int64] = { val: 0L, }
      @async.with_task_group(group => {
        group.spawn_bg(() => {
          ignore(h.clock().sleep_ms(delay.to_int64()))
          elapsed.val = h.now_ms()
        })
        ignore(
          h.advance_until_idle(@Concurrent.Duration::millis(1L), max_steps=120),
        )
      })
      let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Success(
        elapsed.val < 10L,
      )
      out
    },
    runs=50,
    seed=3UL,
  )
  assert_false(rep.is_passed())
  assert_eq(rep.shrunk_counterexample(), Some(10))
}
