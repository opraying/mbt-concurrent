// Replays the Effect Testing oracle (scripts/oracle/suites/testing.mjs):
// TestClock sleep / adjust / setTime scripts and TestConsole *Lines capture.

///|
fn otest_str(j : Json, key : String) -> String raise {
  guard j is Object(m) && m.get(key) is Some(String(s)) else {
    fail("testing oracle: expected string \{key}")
  }
  s
}

///|
fn otest_i64(j : Json?) -> Int64 raise {
  guard j is Some(Number(n, ..)) else {
    fail("testing oracle: expected number")
  }
  n.to_int64()
}

///|
fn otest_json_bool(b : Bool) -> Json {
  Json::boolean(b)
}

///|
fn otest_json_i64(n : Int64) -> Json {
  Json::number(n.to_double())
}

///|
fn otest_json_strs(xs : Array[String]) -> Json {
  Json::array(xs.map(s => Json::string(s)))
}

///|
fn otest_poll(fiber : @Async.Fiber[String, String]) -> Json {
  match fiber.poll() {
    None => { "done": false }
    Some(ExitSuccess(v)) => { "done": true, "ok": Json::string(v) }
    Some(ExitFailure(cause)) =>
      {
        "done": true,
        "interrupted": otest_json_bool(cause.is_interrupted_only()),
        "fail": otest_json_bool(cause.find_fail() is Some(_)),
        "die": otest_json_bool(cause.find_die() is Some(_)),
      }
  }
}

///|
fn otest_status(fibers : Map[String, @Async.Fiber[String, String]]) -> Json {
  let out : Map[String, Json] = Map([])
  let keys : Array[String] = []
  for k, _ in fibers {
    keys.push(k)
  }
  keys.sort()
  for id in keys {
    out[id] = otest_poll(fibers[id])
  }
  Json::object(out)
}

///|
async fn otest_clock(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("testing oracle: bad clock input")
  }
  let h = @Testing.TestHarness::make(start_ms=0L)
  let clock = h.clock()
  let fibers : Map[String, @Async.Fiber[String, String]] = Map([])
  let log : Array[Json] = []
  @async.with_task_group(group => {
    for step in steps {
      guard step is Object(o) && o.get("t") is Some(String(t)) else {
        fail("testing oracle: bad clock step")
      }
      match t {
        "forkSleep" => {
          let id = otest_str(step, "id")
          let ms = otest_i64(o.get("ms"))
          let task : @Async.Task[String, String] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms),
            clock~,
          ).as_(id)
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkSleepThenTime" => {
          let id = otest_str(step, "id")
          let ms = otest_i64(o.get("ms"))
          let task : @Async.Task[String, String] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms),
            clock~,
          ).flat_map(_ => @Async.Task::sync(() => clock.now_ms().to_string()))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkRepeatSpaced" | "forkRepeatRecurs" => {
          let id = otest_str(step, "id")
          let n = otest_i64(o.get("n")).to_int()
          let runs : Array[Int64] = []
          let schedule : @Schedule.StepSchedule[Int32, Int32] = if t ==
            "forkRepeatSpaced" {
            @Schedule.StepSchedule::spaced(
              @Concurrent.Duration::millis(otest_i64(o.get("ms"))),
            ).intersect_with(@Schedule.StepSchedule::recurs(n), (a, _) => a)
          } else {
            @Schedule.StepSchedule::recurs(n)
          }
          let task : @Async.Task[String, String] = @Schedule.repeat_task(
            otest_record_time(clock, runs),
            schedule,
            clock~,
          ).map(_ => otest_join_i64(runs))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "adjust" =>
          ignore(
            h.adjust_async(@Concurrent.Duration::millis(otest_i64(o.get("ms")))),
          )
        "setTime" => ignore(h.set_time_async(otest_i64(o.get("ms"))))
        "forkTimeout" => {
          let id = otest_str(step, "id")
          let sleep_ms = otest_i64(o.get("sleepMs"))
          let timeout_ms = otest_i64(o.get("timeoutMs"))
          let task : @Async.Task[String, String] = @Async.Task::sleep(
              @Concurrent.Duration::millis(sleep_ms),
              clock~,
            )
            .as_(id)
            .timeout_option(@Concurrent.Duration::millis(timeout_ms), clock~)
            .map(opt => {
              match opt {
                Some(v) => "some:\{v}"
                None => "none"
              }
            })
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkChained" => {
          let id = otest_str(step, "id")
          let ms1 = otest_i64(o.get("ms1"))
          let ms2 = otest_i64(o.get("ms2"))
          let task : @Async.Task[String, String] = @Async.Task::sleep(
              @Concurrent.Duration::millis(ms1),
              clock~,
            )
            .flat_map(_ => {
              @Async.Task::sleep(@Concurrent.Duration::millis(ms2), clock~)
            })
            .as_(id)
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "interrupt" => {
          let id = otest_str(step, "id")
          if fibers.get(id) is Some(f) {
            ignore(f.interrupt())
          }
          @async.pause()
          @async.pause()
        }
        "forkDelay" => {
          let id = otest_str(step, "id")
          let ms = otest_i64(o.get("ms"))
          let task : @Async.Task[String, String] = @Async.Task::sync(() => {
            "\{id}@\{clock.now_ms()}"
          }).delay(@Concurrent.Duration::millis(ms), clock~)
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkChained3" => {
          let id = otest_str(step, "id")
          let ms1 = otest_i64(o.get("ms1"))
          let ms2 = otest_i64(o.get("ms2"))
          let ms3 = otest_i64(o.get("ms3"))
          let task : @Async.Task[String, String] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms1),
            clock~,
          ).flat_map(_ => {
            let t1 = clock.now_ms()
            @Async.Task::sleep(@Concurrent.Duration::millis(ms2), clock~).flat_map(_ => {
                let t2 = clock.now_ms()
                @Async.Task::sleep(@Concurrent.Duration::millis(ms3), clock~).map(_ => {
                    let t3 = clock.now_ms()
                    "\{t1},\{t2},\{t3}"
                  },
                )
              },
            )
          })
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkRaceSleeps" => {
          let id = otest_str(step, "id")
          let ms1 = otest_i64(o.get("ms1"))
          let ms2 = otest_i64(o.get("ms2"))
          let left : @Async.Task[String, String] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms1),
            clock~,
          ).as_("left")
          let right : @Async.Task[String, String] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms2),
            clock~,
          ).as_("right")
          fibers[id] = @Async.Fiber::fork_task(group, left.race(right))
        }
        "forkAllSleeps" => {
          let id = otest_str(step, "id")
          guard o.get("msList") is Some(Array(ms_arr)) else {
            fail("testing oracle: expected msList")
          }
          let tasks : Array[@Async.Task[Int64, String]] = []
          for item in ms_arr {
            let ms = otest_i64(Some(item))
            tasks.push(
              @Async.Task::sleep(@Concurrent.Duration::millis(ms), clock~).map(_ => {
                clock.now_ms()
              }),
            )
          }
          let task : @Async.Task[String, String] = @Async.Task::all(
            tasks,
            concurrency=@Async.Concurrency::Unbounded,
          ).map(ts => otest_join_i64(ts))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkRetrySpaced" => {
          let id = otest_str(step, "id")
          let fail_count = otest_i64(o.get("failCount")).to_int()
          let ms = otest_i64(o.get("ms"))
          let n = otest_i64(o.get("n")).to_int()
          let runs : Array[Int64] = []
          let fails_left : Ref[Int32] = Ref(fail_count)
          let attempt : @Async.Task[String, String] = @Async.Task::suspend(() => {
            runs.push(clock.now_ms())
            if fails_left.val > 0 {
              fails_left.val = fails_left.val - 1
              @Async.Task::fail("err")
            } else {
              @Async.Task::succeed("\{otest_join_i64(runs)}:ok")
            }
          })
          let schedule = @Schedule.StepSchedule::spaced(
            @Concurrent.Duration::millis(ms),
          ).intersect_with(@Schedule.StepSchedule::recurs(n), (a, _) => a)
          let task : @Async.Task[String, String] = @Schedule.retry_task(
            attempt,
            schedule,
            clock~,
          ).catch_all(_ => @Async.Task::succeed("\{otest_join_i64(runs)}:fail"))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkRepeatExp" => {
          let id = otest_str(step, "id")
          let ms = otest_i64(o.get("ms"))
          let factor = match o.get("factor") {
            Some(Number(f, ..)) => f
            _ => 2.0
          }
          let n = otest_i64(o.get("n")).to_int()
          let runs : Array[Int64] = []
          let schedule = @Schedule.StepSchedule::exponential(
            @Concurrent.Duration::millis(ms),
            factor~,
          ).intersect_with(@Schedule.StepSchedule::recurs(n), (a, _) => a)
          let task : @Async.Task[String, String] = @Schedule.repeat_task(
            otest_record_time(clock, runs),
            schedule,
            clock~,
          ).map(_ => otest_join_i64(runs))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkRepeatFixed" => {
          let id = otest_str(step, "id")
          let ms = otest_i64(o.get("ms"))
          let n = otest_i64(o.get("n")).to_int()
          let runs : Array[Int64] = []
          let schedule = @Schedule.StepSchedule::fixed(
            @Concurrent.Duration::millis(ms),
          ).intersect_with(@Schedule.StepSchedule::recurs(n), (a, _) => a)
          let task : @Async.Task[String, String] = @Schedule.repeat_task(
            otest_record_time(clock, runs),
            schedule,
            clock~,
          ).map(_ => otest_join_i64(runs))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkRepeatFib" => {
          let id = otest_str(step, "id")
          let ms = otest_i64(o.get("ms"))
          let n = otest_i64(o.get("n")).to_int()
          let runs : Array[Int64] = []
          let schedule = @Schedule.StepSchedule::fibonacci(
            @Concurrent.Duration::millis(ms),
          ).intersect_with(@Schedule.StepSchedule::recurs(n), (a, _) => a)
          let task : @Async.Task[String, String] = @Schedule.repeat_task(
            otest_record_time(clock, runs),
            schedule,
            clock~,
          ).map(_ => otest_join_i64(runs))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkTimeoutOrElse" => {
          let id = otest_str(step, "id")
          let sleep_ms = otest_i64(o.get("sleepMs"))
          let timeout_ms = otest_i64(o.get("timeoutMs"))
          let task : @Async.Task[String, String] = @Async.Task::sleep(
              @Concurrent.Duration::millis(sleep_ms),
              clock~,
            )
            .as_("ok:\{id}")
            .timeout_or_else(
              @Concurrent.Duration::millis(timeout_ms),
              () => @Async.Task::succeed("fallback:\{id}"),
              clock~,
            )
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        _ => fail("testing oracle: unknown clock step \{t}")
      }
      let entry : Map[String, Json] = Map([("t", Json::string(t))])
      if o.get("id") is Some(String(id)) {
        entry["id"] = Json::string(id)
      }
      if o.get("ms") is Some(ms) {
        entry["ms"] = ms
      }
      entry["now"] = otest_json_i64(h.now_ms())
      entry["status"] = otest_status(fibers)
      log.push(Json::object(entry))
    }
    for _, f in fibers {
      if f.poll() is None {
        ignore(f.interrupt())
      }
    }
  })
  { "log": Json::array(log) }
}

///|
fn otest_lines_at(
  tc : @Concurrent.TestConsole,
  level : @Concurrent.ConsoleLevel,
) -> Json {
  let out : Array[String] = []
  for entry in tc.entries() {
    if entry.0 == level {
      out.push(entry.1)
    }
  }
  otest_json_strs(out)
}

///|
fn otest_console(input : Json) -> Json raise {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("testing oracle: bad console input")
  }
  let tc = @Concurrent.TestConsole::make()
  let c = tc.as_console()
  for step in steps {
    guard step is Object(o) && o.get("t") is Some(String(t)) else {
      fail("testing oracle: bad console step")
    }
    let args : Array[String] = match o.get("args") {
      Some(Array(xs)) =>
        xs.map(x => {
          match x {
            String(s) => s
            Number(n, repr~) =>
              match repr {
                Some(r) => r
                None => n.to_string()
              }
            True => "true"
            False => "false"
            Null => "null"
            _ => x.stringify()
          }
        })
      _ => [otest_str(step, "msg")]
    }
    match t {
      "log" =>
        for msg in args {
          c.log_line(msg)
        }
      "error" =>
        for msg in args {
          c.error(msg)
        }
      "warn" =>
        for msg in args {
          c.warn(msg)
        }
      "info" =>
        for msg in args {
          c.info(msg)
        }
      "debug" =>
        for msg in args {
          c.debug(msg)
        }
      "trace" =>
        for msg in args {
          c.trace(msg)
        }
      _ => fail("testing oracle: unknown console step \{t}")
    }
  }
  {
    "log": otest_lines_at(tc, Log),
    "error": otest_json_strs(tc.error_lines()),
    "warn": otest_json_strs(tc.warn_lines()),
    "info": otest_json_strs(tc.info_lines()),
    "debug": otest_json_strs(tc.debug_lines()),
    "trace": otest_json_strs(tc.trace_lines()),
  }
}

///|
fn otest_join_i64(xs : Array[Int64]) -> String {
  let parts : Array[String] = []
  for x in xs {
    parts.push(x.to_string())
  }
  parts.join(",")
}

///|
fn otest_record_time(
  clock : @Async.AsyncClock,
  runs : Array[Int64],
) -> @Async.Task[Int32, String] {
  @Async.Task::sync(() => {
    runs.push(clock.now_ms())
    runs.length()
  })
}

///|
fn otest_console_read(tc : @Concurrent.TestConsole) -> Json {
  {
    "log": otest_lines_at(tc, Log),
    "error": otest_json_strs(tc.error_lines()),
    "warn": otest_json_strs(tc.warn_lines()),
    "info": otest_json_strs(tc.info_lines()),
    "debug": otest_json_strs(tc.debug_lines()),
    "trace": otest_json_strs(tc.trace_lines()),
  }
}

///|
fn otest_console2(input : Json) -> Json raise {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("testing oracle: bad console input")
  }
  let tc = @Concurrent.TestConsole::make()
  let c = tc.as_console()
  let reads : Array[Json] = []
  for step in steps {
    guard step is Object(o) && o.get("t") is Some(String(t)) else {
      fail("testing oracle: bad console step")
    }
    if t == "read" {
      reads.push(otest_console_read(tc))
      continue
    }
    if t == "clear" {
      c.clear()
      continue
    }
    let args : Array[String] = match o.get("args") {
      Some(Array(xs)) =>
        xs.map(x => {
          match x {
            String(s) => s
            Number(n, repr~) =>
              match repr {
                Some(r) => r
                None => n.to_string()
              }
            True => "true"
            False => "false"
            Null => "null"
            _ => x.stringify()
          }
        })
      _ => [otest_str(step, "msg")]
    }
    let write = match t {
      "log" => fn(msg) { c.log_line(msg) }
      "error" => fn(msg) { c.error(msg) }
      "warn" => fn(msg) { c.warn(msg) }
      "info" => fn(msg) { c.info(msg) }
      "debug" => fn(msg) { c.debug(msg) }
      "trace" => fn(msg) { c.trace(msg) }
      _ => fail("testing oracle: unknown console step \{t}")
    }
    for msg in args {
      write(msg)
    }
  }
  let out : Map[String, Json] = Map([])
  if otest_console_read(tc) is Object(m) {
    for k, v in m {
      out[k] = v
    }
  }
  out["reads"] = Json::array(reads)
  Json::object(out)
}

///|
fn otest_int(j : Json) -> Int32 raise {
  guard j is Number(n, ..) else { fail("testing oracle: expected number") }
  n.to_int()
}

///|
fn otest_random(input : Json) -> Json raise {
  guard input is Object(spec) &&
    spec.get("seed") is Some(seed_j) &&
    spec.get("otherSeed") is Some(other_j) &&
    spec.get("count") is Some(count_j) &&
    spec.get("ranges") is Some(Array(ranges)) &&
    spec.get("equals") is Some(Array(equals)) &&
    spec.get("items") is Some(Array(items_j)) else {
    fail("testing oracle: bad random input")
  }
  let seed = otest_i64(Some(seed_j)).reinterpret_as_uint64()
  let other = otest_i64(Some(other_j)).reinterpret_as_uint64()
  let count = otest_int(count_j)
  let draws = (s : UInt64) => {
    let r = @Concurrent.Random::seeded(s)
    let xs : Array[Double] = []
    for _ in 0..<count {
      xs.push(r.next_double())
    }
    xs
  }
  let seq_a = draws(seed)
  let seq_b = draws(seed)
  let seq_c = draws(other)
  let mut unit = true
  for x in seq_a {
    if !(x >= 0.0 && x < 1.0) {
      unit = false
    }
  }
  for x in seq_c {
    if !(x >= 0.0 && x < 1.0) {
      unit = false
    }
  }
  let range_out : Array[Json] = []
  for rg in ranges {
    guard rg is Array(pair) && pair.length() == 2 else {
      fail("testing oracle: bad random range")
    }
    let lo = otest_int(pair[0])
    let hi = otest_int(pair[1])
    let r = @Concurrent.Random::seeded(seed)
    let mut ok = true
    for _ in 0..<count {
      let x = r.next_int_between(lo, hi, half_open=true)
      if !(x >= lo && x < hi) {
        ok = false
      }
    }
    range_out.push({ "lo": lo, "hi": hi, "allInRange": ok })
  }
  let equal_out : Array[Json] = []
  for e in equals {
    let x = otest_int(e)
    let r = @Concurrent.Random::seeded(seed)
    let mut ok = true
    for _ in 0..<4 {
      if r.next_int_between(x, x) != x {
        ok = false
      }
    }
    equal_out.push(Json::boolean(ok))
  }
  let items : Array[Int32] = items_j.map(x => otest_int(x))
  let shuffled = @Concurrent.Random::seeded(seed).shuffle(items)
  let shuffled_again = @Concurrent.Random::seeded(seed).shuffle(items)
  let shuffled_other = @Concurrent.Random::seeded(other).shuffle(items)
  let sorted_a = shuffled.copy()
  sorted_a.sort()
  let sorted_in = items.copy()
  sorted_in.sort()
  {
    "sameSeedIdentical": seq_a == seq_b,
    "differentSeedDiffers": seq_a != seq_c,
    "nextInUnitInterval": unit,
    "ranges": Json::array(range_out),
    "equalBounds": Json::array(equal_out),
    "shuffleSameSorted": sorted_a == sorted_in,
    "shuffleLength": shuffled.length() == items.length(),
    "shuffleSameSeedIdentical": shuffled == shuffled_again,
    "shuffleOtherSeedLength": shuffled_other.length() == items.length(),
  }
}

///|
async fn otest_clock_state(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("testing oracle: bad clockState input")
  }
  let h = @Testing.TestHarness::make(start_ms=0L)
  let clock = h.clock()
  let fibers : Map[String, @Async.Fiber[String, String]] = Map([])
  let log : Array[Json] = []
  @async.with_task_group(group => {
    for step in steps {
      guard step is Object(o) && o.get("t") is Some(String(t)) else {
        fail("testing oracle: bad clockState step")
      }
      match t {
        "forkSleep" => {
          let id = otest_str(step, "id")
          let ms = otest_i64(o.get("ms"))
          let task : @Async.Task[String, String] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms),
            clock~,
          ).as_(id)
          fibers[id] = @Async.Fiber::fork_task(group, task)
          @async.pause()
          @async.pause()
        }
        "adjust" =>
          ignore(
            h.adjust_async(@Concurrent.Duration::millis(otest_i64(o.get("ms")))),
          )
        "setTime" => ignore(h.set_time_async(otest_i64(o.get("ms"))))
        "interrupt" => {
          let id = otest_str(step, "id")
          if fibers.get(id) is Some(f) {
            ignore(f.interrupt())
          }
          @async.pause()
          @async.pause()
        }
        _ => fail("testing oracle: unknown clockState step \{t}")
      }
      log.push({
        "t": Json::string(t),
        "now": otest_json_i64(h.now_ms()),
        "pending": Json::number(h.test_clock().pending_count().to_double()),
      })
    }
    for _, f in fibers {
      if f.poll() is None {
        ignore(f.interrupt())
      }
    }
  })
  { "log": Json::array(log) }
}

///|
fn otest_random2(input : Json) -> Json raise {
  guard input is Object(spec) else { fail("testing oracle: bad random2 input") }
  let seed = otest_i64(spec.get("seed")).reinterpret_as_uint64()
  let other = otest_i64(spec.get("otherSeed")).reinterpret_as_uint64()
  let bool_count = otest_i64(spec.get("boolCount")).to_int()
  let rng_a = @Concurrent.Random::seeded(seed)
  let rng_b = @Concurrent.Random::seeded(seed)
  let rng_c = @Concurrent.Random::seeded(other)
  let bools_a : Array[Bool] = []
  let bools_b : Array[Bool] = []
  let bools_c : Array[Bool] = []
  let mut has_true = false
  let mut has_false = false
  for _ in 0..<bool_count {
    let v = rng_a.next_bool()
    if v {
      has_true = true
    } else {
      has_false = true
    }
    bools_a.push(v)
    bools_b.push(rng_b.next_bool())
    bools_c.push(rng_c.next_bool())
  }
  let doubles_out : Array[Json] = []
  if spec.get("doubleRanges") is Some(Array(dr)) {
    for pair in dr {
      guard pair is Array([Number(lo, ..), Number(hi, ..)]) else {
        fail("testing oracle: bad double range")
      }
      let mut ok = true
      for _ in 0..<16 {
        let x = rng_a.next_between(lo, hi)
        let _ = rng_b.next_between(lo, hi)
        let in_r = if lo == hi { x == lo } else { x >= lo && x < hi }
        if !in_r {
          ok = false
        }
      }
      doubles_out.push({
        "lo": Json::number(lo),
        "hi": Json::number(hi),
        "inRange": Json::boolean(ok),
      })
    }
  }
  let half_open_out : Array[Json] = []
  if spec.get("halfOpenRanges") is Some(Array(hr)) {
    for pair in hr {
      guard pair is Array([Number(lo_n, ..), Number(hi_n, ..)]) else {
        fail("testing oracle: bad halfOpen range")
      }
      let lo = lo_n.to_int()
      let hi = hi_n.to_int()
      let mut ok = true
      for _ in 0..<24 {
        let x = rng_a.next_int_between(lo, hi, half_open=true)
        let _ = rng_b.next_int_between(lo, hi, half_open=true)
        if x < lo || x >= hi {
          ok = false
        }
      }
      half_open_out.push({
        "lo": Json::number(lo.to_double()),
        "hi": Json::number(hi.to_double()),
        "inRange": Json::boolean(ok),
      })
    }
  }
  let inclusive_out : Array[Json] = []
  if spec.get("inclusiveRanges") is Some(Array(ir)) {
    for pair in ir {
      guard pair is Array([Number(lo_n, ..), Number(hi_n, ..)]) else {
        fail("testing oracle: bad inclusive range")
      }
      let lo = lo_n.to_int()
      let hi = hi_n.to_int()
      let mut ok = true
      for _ in 0..<24 {
        let x = rng_a.next_int_between(lo, hi, half_open=false)
        let _ = rng_b.next_int_between(lo, hi, half_open=false)
        if x < lo || x > hi {
          ok = false
        }
      }
      inclusive_out.push({
        "lo": Json::number(lo.to_double()),
        "hi": Json::number(hi.to_double()),
        "inRange": Json::boolean(ok),
      })
    }
  }
  let choices_out : Array[Json] = []
  if spec.get("choiceSets") is Some(Array(cs)) {
    for arr_j in cs {
      guard arr_j is Array(elems) else {
        fail("testing oracle: bad choice set")
      }
      let items : Array[Int32] = []
      for e in elems {
        items.push(otest_i64(Some(e)).to_int())
      }
      if items.is_empty() {
        let res = rng_a.choice(items)
        let _ = rng_b.choice(items)
        choices_out.push({ "emptyFailed": Json::boolean(res is None) })
      } else {
        let picked_a : Array[Int32] = []
        let picked_b : Array[Int32] = []
        let mut all_in = true
        for _ in 0..<12 {
          match rng_a.choice(items) {
            Some(v) => {
              picked_a.push(v)
              if !items.contains(v) {
                all_in = false
              }
            }
            None => all_in = false
          }
          match rng_b.choice(items) {
            Some(v) => picked_b.push(v)
            None => ()
          }
        }
        choices_out.push({
          "allInSet": Json::boolean(all_in),
          "sameSeedIdentical": Json::boolean(picked_a == picked_b),
        })
      }
    }
  }
  {
    "boolsSameSeedIdentical": Json::boolean(bools_a == bools_b),
    "boolsDifferentSeedDiffers": Json::boolean(bools_a != bools_c),
    "boolsHasBoth": Json::boolean(has_true && has_false),
    "doubles": Json::array(doubles_out),
    "halfOpen": Json::array(half_open_out),
    "inclusive": Json::array(inclusive_out),
    "choices": Json::array(choices_out),
  }
}

///|
async test "oracle: Testing TestClock and TestConsole match Effect" {
  let results : Map[String, Json] = Map([])
  guard @json.parse(oracle_testing_fixture) is Object(top) &&
    top.get("cases") is Some(Array(cases)) else {
    fail("testing oracle: malformed fixture")
  }
  for case in cases {
    guard case is Object(c) &&
      c.get("id") is Some(String(id)) &&
      c.get("op") is Some(String(op)) &&
      c.get("in") is Some(input) else {
      fail("testing oracle: malformed case")
    }
    results[id] = try {
      match op {
        "clock" => otest_clock(input)
        "console" => otest_console(input)
        "console2" => otest_console2(input)
        "random" => otest_random(input)
        "clockState" => otest_clock_state(input)
        "random2" => otest_random2(input)
        _ => fail("testing oracle: unknown op \{op}")
      }
    } catch {
      _ => { "raised": true }
    }
  }
  let ids : Map[String, String] = Map([])
  for case in cases {
    if case is Object(c) &&
      c.get("id") is Some(String(id)) &&
      c.get("op") is Some(String(op)) &&
      c.get("in") is Some(input) {
      ids["\{op}:\{input.stringify()}"] = id
    }
  }
  oracle_check("testing", oracle_testing_fixture, oracle_testing_allowlist, (
    op,
    input,
  ) => {
    results
    .get(ids.get("\{op}:\{input.stringify()}").unwrap_or(""))
    .unwrap_or(Json::null())
  })
}
