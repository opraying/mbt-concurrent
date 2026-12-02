# Errors: Outcome, Cause and Exit

opraying/concurrent separates three kinds of trouble, as Effect does:

| kind | meaning | constructor |
|---|---|---|
| failure | an expected, typed error the caller can handle | `Failure(e)` |
| defect | a bug or broken invariant; not part of the type | `Defect({ message, location })` |
| interruption | the work was cancelled (timeout, lost race, shutdown) | `Interrupted(reason)` |

`@Concurrent.Outcome[A, E]` carries one of them (plus `FailureWithCleanup` and
`InterruptedWithCleanup` when finalizers also failed). `@Concurrent.Cause[E]`
is the full story: every failure, defect and interruption that happened,
combined. `@Concurrent.Exit[A, E]` is `ExitSuccess(a)` or `ExitFailure(cause)`.

## Typed failures

```moonbit check
///|
#derive(Eq, Debug)
enum PaymentError {
  CardDeclined(String)
  InsufficientFunds(Int32)
}

///|
fn PaymentError::message(self : PaymentError) -> String {
  match self {
    CardDeclined(reason) => "card declined: \{reason}"
    InsufficientFunds(missing) => "insufficient funds: missing \{missing}"
  }
}

///|
fn charge(
  amount : Int32,
  balance : Int32,
) -> @Concurrent.Outcome[Int32, PaymentError] {
  if amount <= 0 {
    // a caller bug, not a business outcome
    Defect({ message: "charge: amount must be positive", location: "charge", })
  } else if amount > balance {
    Failure(InsufficientFunds(amount - balance))
  } else {
    Success(balance - amount)
  }
}

///|
test "handle expected failures, keep defects" {
  assert_eq(charge(30, 100), Success(70))
  // catch_all handles typed failures only
  let recovered = charge(130, 100).catch_all(e => {
    match e {
      InsufficientFunds(_) => Success(100)
      other => Failure(other)
    }
  })
  assert_eq(recovered, Success(100))
  // a defect is not a typed failure: catch_all leaves it alone
  let still : @Concurrent.Outcome[Int32, PaymentError] = charge(0, 100).catch_all(_ => {
      Success(0)
    },
  )
  assert_true(still is Defect(_))
  // map_error converts at a boundary (here: to a message for a response)
  assert_eq(
    charge(130, 100).map_error(e => e.message()),
    Failure("insufficient funds: missing 30"),
  )
}
```

The reference service converts its domain error to an HTTP error in one
place (`TodoError::to_api_error` in `examples/todo/domain.mbt`) and handlers
only call `.map_error(api_error)`.

## Cause: nothing is lost

When several things go wrong (two fibers fail, a finalizer fails after an
interruption), `Cause` keeps them all.

```moonbit check
///|
test "Cause keeps every reason" {
  let declined : @Concurrent.Cause[PaymentError] = @Concurrent.Cause::fail(
    CardDeclined("expired"),
  )
  let both = declined.combine(@Concurrent.Cause::interrupt(TimedOut(5000L)))
  assert_eq(both.size(), 2)
  assert_eq(both.first_failure(), Some(CardDeclined("expired")))
  assert_true(both.has_interrupt())
  assert_false(both.is_fail_only())
  assert_true(both.pretty_with(e => e.message()).contains("card declined"))
}
```

## Exit

`Exit` folds an `Outcome` into success or a `Cause`; it is what fibers,
`Deferred` and `Runtime::run_main` produce.

```moonbit check
///|
test "Exit is an Outcome folded into success or a Cause" {
  let out : @Concurrent.Outcome[Int32, PaymentError] = Failure(
    CardDeclined("stolen"),
  )
  let exit = @Concurrent.Exit::from_outcome(out)
  match exit {
    ExitSuccess(_) => fail("unexpected success")
    ExitFailure(cause) =>
      assert_eq(cause.first_failure(), Some(CardDeclined("stolen")))
  }
  assert_eq(exit.to_outcome(), out)
}
```

## Collecting every failure

`@Async.all`-style combinators stop at the first failure. To validate many
inputs and report every problem, use `all_validate`:

```moonbit check
///|
async test "all_validate reports every failure" {
  let checks : Array[async () -> @Concurrent.Outcome[Int32, String]] = [
    () => Success(1),
    () => Failure("title is empty"),
    () => Failure("due date is in the past"),
  ]
  match @Async.all_validate(checks[:]) {
    ExitFailure(cause) => {
      let errors = cause.all_failures()
      assert_eq(errors.length(), 2)
      assert_true(errors.contains("title is empty"))
      assert_true(errors.contains("due date is in the past"))
    }
    ExitSuccess(_) => fail("expected failures")
  }
}
```

## Code that raises

MoonBit functions that `raise` are bridged at the boundary with `try`/`catch`;
keep raising code inside a function and return an `Outcome` from it.

```moonbit check
///|
fn parse_amount(raw : String) -> Int32 raise {
  let mut n = 0
  for c in raw {
    guard c >= '0' && c <= '9' else { fail("bad amount \{raw}") }
    n = n * 10 + (c.to_int() - '0'.to_int())
  }
  n
}

///|
fn amount(raw : String) -> @Concurrent.Outcome[Int32, String] {
  Success(parse_amount(raw)) catch {
    err => Failure(err.to_string())
  }
}

///|
test "raising code becomes a typed failure" {
  assert_eq(amount("42"), Success(42))
  assert_true(amount("4x2") is Failure(_))
}
```

## Exit codes

`@Platform.Runtime::run_main` follows Effect's teardown rules: 0 on success,
`error_exit_code(e)` (default 1) for a typed failure, 130 for an
interrupt-only exit (SIGINT/SIGTERM).

```moonbit check
///|
test "default exit codes" {
  let ok : @Concurrent.Exit[Unit, String] = ExitSuccess(())
  let failed : @Concurrent.Exit[Unit, String] = @Concurrent.Exit::fail("boom")
  let interrupted : @Concurrent.Exit[Unit, String] = @Concurrent.Exit::interrupt(
    Shutdown("SIGTERM"),
  )
  assert_eq(@Platform.Runtime::default_exit_code(ok), 0)
  assert_eq(@Platform.Runtime::default_exit_code(failed), 1)
  assert_eq(
    @Platform.Runtime::default_exit_code(failed, error_exit_code=_ => 3),
    3,
  )
  assert_eq(@Platform.Runtime::default_exit_code(interrupted), 130)
}
```