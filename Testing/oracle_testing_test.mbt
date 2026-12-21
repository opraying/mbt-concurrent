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
async fn otest_settle(
  tc : @Concurrent.TestClock,
  unfinished : Int32,
) -> Unit noraise {
  let mut last = -1
  let mut stable = 0
  for _ in 0..<200 {
    let cur = tc.pending_count()
    if cur >= unfinished && cur == last {
      stable = stable + 1
      if stable >= 6 {
        break
      }
    } else {
      stable = 0
      last = cur
    }
    @async.pause()
  }
}

///|
fn otest_unfinished(
  fibers : Map[String, @Async.Fiber[String, String]],
) -> Int32 {
  let mut n = 0
  for _, f in fibers {
    if f.poll() is None {
      n = n + 1
    }
  }
  n
}

///|
async fn otest_clock(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("testing oracle: bad clock input")
  }
  let h = @Testing.TestHarness::make(start_ms=0L)
  let clock = h.clock()
  let tc = h.test_clock()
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
          otest_settle(tc, otest_unfinished(fibers))
        }
        "adjust" => {
          ignore(h.adjust(@Concurrent.Duration::millis(otest_i64(o.get("ms")))))
          @async.pause()
          @async.pause()
          otest_settle(tc, otest_unfinished(fibers))
        }
        "setTime" => {
          ignore(h.set_time(otest_i64(o.get("ms"))))
          @async.pause()
          @async.pause()
          otest_settle(tc, otest_unfinished(fibers))
        }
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
          otest_settle(tc, otest_unfinished(fibers))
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
          otest_settle(tc, otest_unfinished(fibers))
        }
        "interrupt" => {
          let id = otest_str(step, "id")
          if fibers.get(id) is Some(f) {
            ignore(f.interrupt())
          }
          @async.pause()
          @async.pause()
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
      c.get("in") is Some(input) {
      ids[input.stringify()] = id
    }
  }
  oracle_check("testing", oracle_testing_fixture, oracle_testing_allowlist, (
    _,
    input,
  ) => {
    results
    .get(ids.get(input.stringify()).unwrap_or(""))
    .unwrap_or(Json::null())
  })
}
