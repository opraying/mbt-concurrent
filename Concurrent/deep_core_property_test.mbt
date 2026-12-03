///|
/// Property-based algebra laws for `Cause`, `Outcome`, `Exit` and `Duration` (via `@Testing`).
fn[A : @debug.Debug] expect_pass(
  report : @Testing.CheckReport[A],
) -> Unit raise {
  if !report.is_passed() {
    fail(@debug.to_string(report))
  }
}

///|
fn gen_cause() -> @Testing.Gen[@Concurrent.Cause[Int32]] {
  @Testing.Gen::cause(@Testing.Gen::int_between(-50, 50))
}

///|
fn gen_cleanup() -> @Testing.Gen[@Concurrent.CleanupFailure] {
  @Testing.Gen::zip(
    @Testing.Gen::one_of(["db", "socket", "file"][:]),
    @Testing.Gen::bool(),
  ).map(p => { resource: p.0, message: "boom-\{p.0}", timed_out: p.1, })
}

///|
fn gen_reason() -> @Testing.Gen[@Concurrent.CancelReason] {
  @Testing.Gen::one_of(
    [
      @Concurrent.CancelReason::UserRequested("user"),
      SiblingFailed("sib"),
      TimedOut(5L),
      Superseded("new"),
      Shutdown("bye"),
    ][:],
  )
}

///|
fn gen_outcome() -> @Testing.Gen[@Concurrent.Outcome[Int32, Int32]] {
  let ints = @Testing.Gen::int_between(-100, 100)
  let cleanups = @Testing.Gen::non_empty_array_of(gen_cleanup(), max_len=3)
  @Testing.Gen::frequency(
    [
      (3, ints.map(v => @Concurrent.Outcome::Success(v))),
      (3, ints.map(e => @Concurrent.Outcome::Failure(e))),
      (2, gen_reason().map(r => @Concurrent.Outcome::Interrupted(r))),
      (
        1,
        @Testing.Gen::zip(gen_reason(), cleanups).map(p => {
          @Concurrent.Outcome::InterruptedWithCleanup(p.0, p.1)
        }),
      ),
      (
        1,
        @Testing.Gen::one_of(["a", "b"][:]).map(m => {
          @Concurrent.Outcome::Defect({ message: m, location: "gen", })
        }),
      ),
      (
        1,
        @Testing.Gen::zip(ints, cleanups).map(p => {
          @Concurrent.Outcome::FailureWithCleanup(p.0, p.1)
        }),
      ),
    ][:],
  )
}

///|
fn gen_duration() -> @Testing.Gen[@Concurrent.Duration] {
  @Testing.Gen::frequency(
    [
      (1, @Testing.Gen::constant(@Concurrent.Duration::infinity())),
      (1, @Testing.Gen::constant(@Concurrent.Duration::negative_infinity())),
      (1, @Testing.Gen::constant(@Concurrent.Duration::zero())),
      (
        5,
        @Testing.Gen::int64_between(-1_000_000_000_000L, 1_000_000_000_000L).map(n => {
            @Concurrent.Duration::Finite(n)
          },
        ),
      ),
      (
        2,
        @Testing.Gen::int64_between(
          9_000_000_000_000_000_000L, 9_223_372_036_854_775_807L,
        ).map(n => @Concurrent.Duration::Finite(n)),
      ),
      (
        2,
        @Testing.Gen::int64_between(
          -9_223_372_036_854_775_807L, -9_000_000_000_000_000_000L,
        ).map(n => @Concurrent.Duration::Finite(n)),
      ),
    ][:],
  )
}

///|
test "property: Cause::combine is associative with Cause::empty as identity" {
  expect_pass(
    @Testing.check(@Testing.Gen::zip3(gen_cause(), gen_cause(), gen_cause()), t => {
      let (a, b, c) = t
      a.combine(b).combine(c) == a.combine(b.combine(c)) &&
      a.combine(@Concurrent.Cause::empty()) == a &&
      @Concurrent.Cause::empty().combine(a) == a
    }),
  )
}

///|
test "property: Cause::combine preserves sizes and per-kind reason order" {
  expect_pass(
    @Testing.check(@Testing.Gen::zip(gen_cause(), gen_cause()), p => {
      let (a, b) = p
      let c = a.combine(b)
      let fails = a.all_failures()
      for e in b.all_failures() {
        fails.push(e)
      }
      let interrupts = a.all_interrupts()
      for r in b.all_interrupts() {
        interrupts.push(r)
      }
      c.size() == a.size() + b.size() &&
      c.all_failures() == fails &&
      c.all_interrupts() == interrupts &&
      c.is_empty() == (a.is_empty() && b.is_empty())
    }),
  )
}

///|
test "property: Cause::map is a functor (identity and composition)" {
  let f = (x : Int32) => x * 3 + 1
  let g = (x : Int32) => x - 7
  expect_pass(
    @Testing.check(gen_cause(), c => {
      c.map(x => x) == c && c.map(x => g(f(x))) == c.map(f).map(g)
    }),
  )
}

///|
test "property: Cause::flat_map satisfies the monad laws with Cause::fail as unit" {
  let f = (x : Int32) => {
    if x % 2 == 0 {
      @Concurrent.Cause::fail(x + 1).combine(@Concurrent.Cause::fail(x + 2))
    } else {
      @Concurrent.Cause::die({ message: "odd \{x}", location: "f", })
    }
  }
  let g = (x : Int32) => @Concurrent.Cause::fail(x * 10)
  expect_pass(
    @Testing.check(
      @Testing.Gen::zip(@Testing.Gen::int_between(-20, 20), gen_cause()),
      p => {
        let (x, c) = p
        @Concurrent.Cause::fail(x).flat_map(f) == f(x) &&
        c.flat_map(e => @Concurrent.Cause::fail(e)) == c &&
        c.flat_map(f).flat_map(g) == c.flat_map(e => f(e).flat_map(g))
      },
    ),
  )
}

///|
test "property: Cause filters partition the reasons" {
  expect_pass(
    @Testing.check(gen_cause(), c => {
      c.strip_failures().size() + c.all_failures().length() == c.size() &&
      c.strip_interrupts().size() + c.all_interrupts().length() == c.size() &&
      c.keep_defects().size() == c.all_defects().length() &&
      c.has_fails() == !c.all_failures().is_empty() &&
      c.has_interrupt() == !c.all_interrupts().is_empty() &&
      c.contains(c) &&
      c.combine(c).contains(c)
    }),
  )
}

///|
test "property: Outcome round-trips through to_cause / from_cause and Exit" {
  expect_pass(
    @Testing.check(gen_outcome(), o => {
      let via_exit = @Concurrent.Exit::from_outcome(o).to_outcome()
      let roundtrip = match o {
        Success(_) => o.to_cause().is_empty()
        _ => @Concurrent.Outcome::from_cause(o.to_cause()) == o
      }
      roundtrip && via_exit == o
    }),
  )
}

///|
test "property: Outcome map/flat_map obey functor and monad laws" {
  let f = (x : Int32) => {
    if x > 0 {
      @Concurrent.Outcome::Success(x * 2)
    } else {
      @Concurrent.Outcome::Failure(x)
    }
  }
  let g = (x : Int32) => @Concurrent.Outcome::Success(x + 1)
  expect_pass(
    @Testing.check(
      @Testing.Gen::zip(@Testing.Gen::int_between(-10, 10), gen_outcome()),
      p => {
        let (x, o) = p
        o.map(v => v) == o &&
        o.map(v => v + 1).map(v => v * 2) == o.map(v => (v + 1) * 2) &&
        @Concurrent.Outcome::succeed(x).flat_map(f) == f(x) &&
        o.flat_map(v => @Concurrent.Outcome::Success(v)) == o &&
        o.flat_map(f).flat_map(g) == o.flat_map(v => f(v).flat_map(g)) &&
        o.map_error(e => e) == o
      },
    ),
  )
}

///|
test "property: Outcome::zip keeps both failures and succeeds only when both succeed" {
  expect_pass(
    @Testing.check(@Testing.Gen::zip(gen_outcome(), gen_outcome()), p => {
      let (a, b) = p
      let z = a.zip(b)
      let ok = match (a, b) {
        (Success(x), Success(y)) => z == Success((x, y))
        (Success(_), _) => z.to_cause() == b.to_cause()
        (_, Success(_)) => z.to_cause() == a.to_cause()
        _ => {
          // An `Outcome` carries one primary error: the left one wins, and every
          // cleanup failure from both sides survives.
          let cleanups = a.cleanup_failures().length() +
            b.cleanup_failures().length()
          let primary_ok = match a.primary_error() {
            Some(e) => z.primary_error() == Some(e)
            None => true
          }
          primary_ok &&
          (z.cleanup_failures().length() == cleanups || z.is_defect())
        }
      }
      ok && z.is_success() == (a.is_success() && b.is_success())
    }),
  )
}

///|
test "property: Exit::map / flat_map agree with Outcome" {
  expect_pass(
    @Testing.check(gen_outcome(), o => {
      let e = @Concurrent.Exit::from_outcome(o)
      e.map(v => v + 1).to_outcome() == o.map(v => v + 1) &&
      e.is_success() == o.is_success() &&
      e.flat_map(v => @Concurrent.Exit::succeed(v * 3)).to_outcome() ==
      o.map(v => v * 3)
    }),
  )
}

///|
test "property: Duration::add is commutative, saturating and never wraps" {
  expect_pass(
    @Testing.check(@Testing.Gen::zip(gen_duration(), gen_duration()), p => {
      let (a, b) = p
      let s = a.add(b)
      let commutative = s == b.add(a)
      // Adding a non-negative duration never moves backwards (no wrap-around).
      let monotone = if b.is_negative() { s <= a } else { s >= a }
      let zero_identity = a.add(@Concurrent.Duration::zero()) == a
      commutative && monotone && zero_identity
    }),
  )
}

///|
test "property: Duration::add is exact for small finite values of any sign" {
  let small = @Testing.Gen::int64_between(
    -4_000_000_000_000_000_000L, 4_000_000_000_000_000_000L,
  )
  expect_pass(
    @Testing.check(@Testing.Gen::zip(small, small), p => {
      let (x, y) = p
      // `Finite` directly: the `nanos` constructor clamps negative inputs to zero.
      @Concurrent.Duration::Finite(x).add(@Concurrent.Duration::Finite(y)) ==
      @Concurrent.Duration::Finite(x + y)
    }),
  )
}

///|
test "property: Duration::sub is anti-symmetric and abs_diff is symmetric and non-negative" {
  expect_pass(
    @Testing.check(@Testing.Gen::zip(gen_duration(), gen_duration()), p => {
      let (a, b) = p
      a.sub(b) == b.sub(a).negate() &&
      a.sub(a).is_zero() &&
      a.abs_diff(b) == b.abs_diff(a) &&
      !a.abs_diff(b).is_negative() &&
      a.abs_diff(a).is_zero()
    }),
  )
}

///|
test "property: Duration negate is an involution and scale/divide by 1 are identities" {
  expect_pass(
    @Testing.check(gen_duration(), d => {
      d.negate().negate() == d &&
      d.scale(1.0) == d &&
      d.divided_by(1.0) == Some(d) &&
      d.times(1L) == d &&
      d.negate().is_negative() == d.is_positive()
    }),
  )
}

///|
test "property: Duration::times and scale agree in sign and saturate" {
  let factors = @Testing.Gen::int64_between(1L, 1_000_000L)
  expect_pass(
    @Testing.check(@Testing.Gen::zip(gen_duration(), factors), p => {
      let (d, k) = p
      let t = d.times(k)
      let s = d.scale(k.to_double())
      t.is_negative() == d.is_negative() &&
      s.is_negative() == d.is_negative() &&
      (if d.is_negative() { t <= d } else { t >= d })
    }),
  )
}
