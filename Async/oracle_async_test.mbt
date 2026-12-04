// Replays the Effect Async oracle (scripts/oracle/suites/async.mjs): Task
// combinators, Deferred, Latch, Semaphore, Fiber, and TestClock-driven
// sleep / timeout_option / race scripts.

///|
fn oasync_str(j : Json, key : String) -> String raise {
  guard j is Object(m) && m.get(key) is Some(String(s)) else {
    fail("async oracle: expected string \{key}")
  }
  s
}

///|
fn oasync_i32(j : Json?) -> Int32 raise {
  guard j is Some(Number(n, ..)) else { fail("async oracle: expected number") }
  n.to_int()
}

///|
fn oasync_i64(j : Json?) -> Int64 raise {
  guard j is Some(Number(n, ..)) else { fail("async oracle: expected number") }
  n.to_int64()
}

///|
fn oasync_json_val(j : Json?) -> Json raise {
  guard j is Some(v) else { fail("async oracle: missing value") }
  v
}

///|
fn oasync_as_str(j : Json) -> String {
  match j {
    String(s) => s
    v => v.stringify()
  }
}

///|
fn oasync_enc_exit(exit : @Concurrent.Exit[Json, Json]) -> Json {
  match exit {
    ExitSuccess(v) => { "ok": v }
    ExitFailure(cause) =>
      match cause.find_fail() {
        Some(e) => { "err": e }
        None =>
          match cause.find_die() {
            Some(d) => { "die": Json::string(d.message) }
            None => { "interrupted": true }
          }
      }
  }
}

///|
fn oasync_task_of(spec : Json) -> @Async.Task[Json, Json] raise {
  guard spec is Object(m) && m.get("t") is Some(String(t)) else {
    fail("async oracle: bad task spec")
  }
  match t {
    "succeed" => @Async.Task::succeed(oasync_json_val(m.get("v")))
    "fail" => @Async.Task::fail(oasync_json_val(m.get("e")))
    "die" =>
      @Async.Task::die({
        message: match m.get("e") {
          Some(String(s)) => s
          Some(v) => v.stringify()
          None => "die"
        },
        location: "",
      })
    "sync" => {
      let v = oasync_json_val(m.get("v"))
      @Async.Task::sync(() => v)
    }
    "fromOption" =>
      match m.get("v") {
        Some(Null) =>
          @Async.Task::from_option(None).map_error(_ => {
            Json::string("NoSuchElementError")
          })
        Some(v) =>
          @Async.Task::from_option(Some(v)).map_error(_ => {
            Json::string("NoSuchElementError")
          })
        None => fail("async oracle: fromOption")
      }
    "fromResult" =>
      match m.get("ok") {
        Some(v) => @Async.Task::succeed(v)
        None => @Async.Task::fail(oasync_json_val(m.get("err")))
      }
    _ => fail("async oracle: unknown task \{t}")
  }
}

///|
fn oasync_items(j : Json?) -> Array[Json] raise {
  guard j is Some(Array(xs)) else { fail("async oracle: expected array") }
  xs
}

///|
fn oasync_apply(
  base : @Async.Task[Json, Json],
  op : Json,
) -> @Async.Task[Json, Json] raise {
  guard op is Object(m) && m.get("t") is Some(String(t)) else {
    fail("async oracle: bad combinator")
  }
  match t {
    "map" => {
      let n = oasync_i32(m.get("n"))
      base.map(x => {
        guard x is Number(v, ..) else { abort("async oracle: map") }
        Json::number((v.to_int() + n).to_double())
      })
    }
    "as" => base.as_(oasync_json_val(m.get("v")))
    "mapError" => base.map_error(e => Json::string("m:" + oasync_as_str(e)))
    "flip" => base.flip()
    "option" =>
      base
      .option()
      .map(o => {
        match o {
          Some(v) => v
          None => Json::null()
        }
      })
    "isSuccess" => base.is_success().map(b => Json::boolean(b))
    "isFailure" => base.is_failure().map(b => Json::boolean(b))
    "catchAll" =>
      base.catch_all(e => {
        @Async.Task::succeed(Json::string("caught:" + oasync_as_str(e)))
      })
    "orElse" => {
      let alt = oasync_task_of(oasync_json_val(m.get("alt")))
      base.or_else(() => alt)
    }
    "flatMap" => {
      let n = oasync_i32(m.get("n"))
      base.flat_map(x => {
        guard x is Number(v, ..) else { abort("async oracle: flatMap") }
        @Async.Task::succeed(Json::number((v.to_int() + n).to_double()))
      })
    }
    "filterOrFail" => {
      let min = oasync_i32(m.get("min"))
      base.filter_or_fail(
        x => {
          match x {
            Number(v, ..) => v.to_int() >= min
            _ => false
          }
        },
        x => {
          Json::string(
            "small:" +
            (match x {
              Number(v, ..) => v.to_int().to_string()
              v => oasync_as_str(v)
            }),
          )
        },
      )
    }
    "zip" =>
      base
      .zip(oasync_task_of(oasync_json_val(m.get("other"))))
      .map(pair => {
        let (a, b) = pair
        Json::array([a, b])
      })
    "all" => {
      let tasks = oasync_items(m.get("items")).map(fn(s) raise {
        oasync_task_of(s)
      })
      @Async.Task::all(tasks[:]).map(xs => Json::array(xs))
    }
    "firstSuccessOf" => {
      let tasks = oasync_items(m.get("items")).map(fn(s) raise {
        oasync_task_of(s)
      })
      @Async.Task::first_success_of(tasks[:])
    }
    _ => fail("async oracle: unknown combinator \{t}")
  }
}

///|
async fn oasync_task(input : Json) -> Json {
  guard input is Object(m) else { fail("async oracle: bad task input") }
  let mut task = oasync_task_of(oasync_json_val(m.get("base")))
  if m.get("ops") is Some(Array(ops)) {
    for op in ops {
      task = oasync_apply(task, op)
    }
  }
  oasync_enc_exit(task.run())
}

///|
async fn oasync_deferred(input : Json) -> Json {
  guard input is Object(spec) && spec.get("ops") is Some(Array(ops)) else {
    fail("async oracle: bad deferred input")
  }
  let d : @Async.Deferred[Json, Json] = @Async.Deferred::new()
  let log : Array[Json] = []
  for op in ops {
    guard op is Object(o) && o.get("t") is Some(String(t)) else {
      fail("async oracle: bad deferred op")
    }
    match t {
      "succeed" => {
        let wrote = d.succeed(oasync_json_val(o.get("v")))
        log.push({ "t": "succeed", "wrote": Json::boolean(wrote) })
      }
      "fail" => {
        let wrote = d.fail(oasync_json_val(o.get("e")))
        log.push({ "t": "fail", "wrote": Json::boolean(wrote) })
      }
      "isDone" =>
        log.push({ "t": "isDone", "done": Json::boolean(d.is_done()) })
      "poll" => {
        let exit = match d.poll() {
          None => Json::null()
          Some(ex) => oasync_enc_exit(ex)
        }
        log.push({ "t": "poll", "exit": exit })
      }
      "await" => log.push({ "t": "await", "exit": oasync_enc_exit(d.wait()) })
      _ => fail("async oracle: unknown deferred op \{t}")
    }
  }
  { "log": Json::array(log) }
}

///|
async fn oasync_latch(input : Json) -> Json {
  guard input is Object(spec) && spec.get("ops") is Some(Array(ops)) else {
    fail("async oracle: bad latch input")
  }
  let open0 = spec.get("open") is Some(True)
  let l = @Async.Latch::new(initial_open=open0)
  let log : Array[Json] = []
  for op in ops {
    guard op is Object(o) && o.get("t") is Some(String(t)) else {
      fail("async oracle: bad latch op")
    }
    match t {
      "open" => {
        ignore(l.open())
        log.push({ "t": "open", "open": Json::boolean(l.is_open()) })
      }
      "close" => {
        ignore(l.close())
        log.push({ "t": "close", "open": Json::boolean(l.is_open()) })
      }
      "release" => {
        l.release()
        log.push({ "t": "release", "open": Json::boolean(l.is_open()) })
      }
      "isOpen" =>
        log.push({ "t": "isOpen", "open": Json::boolean(l.is_open()) })
      "awaitIfOpen" =>
        if l.is_open() {
          ignore(l.wait())
          log.push({ "t": "awaitIfOpen", "waited": true, "open": true })
        } else {
          log.push({ "t": "awaitIfOpen", "waited": false, "open": false })
        }
      _ => fail("async oracle: unknown latch op \{t}")
    }
  }
  { "log": Json::array(log) }
}

///|
fn oasync_sem(input : Json) -> Json raise {
  guard input is Object(spec) && spec.get("ops") is Some(Array(ops)) else {
    fail("async oracle: bad semaphore input")
  }
  let s = @Async.MultiSemaphore::new(oasync_i32(spec.get("permits")))
  let log : Array[Json] = []
  for op in ops {
    guard op is Object(o) && o.get("t") is Some(String(t)) else {
      fail("async oracle: bad semaphore op")
    }
    match t {
      "tryAcquire" => {
        let n = oasync_i32(o.get("n"))
        let got = s.try_acquire(n)
        log.push({
          "t": "tryAcquire",
          "n": Json::number(n.to_double()),
          "got": Json::boolean(got),
          "available": Json::number(s.available_permits().to_double()),
        })
      }
      "release" => {
        let n = oasync_i32(o.get("n"))
        s.release(n)
        log.push({
          "t": "release",
          "n": Json::number(n.to_double()),
          "available": Json::number(s.available_permits().to_double()),
        })
      }
      "releaseAll" => {
        ignore(s.release_all())
        log.push({
          "t": "releaseAll",
          "available": Json::number(s.available_permits().to_double()),
        })
      }
      "available" =>
        log.push({
          "t": "available",
          "available": Json::number(s.available_permits().to_double()),
        })
      "resize" => {
        let n = oasync_i32(o.get("n"))
        s.resize(n)
        log.push({
          "t": "resize",
          "n": Json::number(n.to_double()),
          "available": Json::number(s.available_permits().to_double()),
        })
      }
      _ => fail("async oracle: unknown semaphore op \{t}")
    }
  }
  { "log": Json::array(log) }
}

///|
async fn oasync_fiber(input : Json) -> Json {
  guard input is Object(spec) else { fail("async oracle: bad fiber input") }
  let task = oasync_task_of(oasync_json_val(spec.get("task")))
  let out : Ref[Json] = { val: Json::null(), }
  @async.with_task_group(group => {
    let fiber = @Async.Fiber::fork_task(group, task)
    @async.pause()
    @async.pause()
    let poll = match fiber.poll() {
      None => Json::null()
      Some(ex) => oasync_enc_exit(ex)
    }
    let joined = oasync_enc_exit(fiber.wait())
    out.val = {
      "poll": poll,
      "join": joined,
      "isDone": Json::boolean(!(poll is Null)),
    }
  })
  out.val
}

///|
async fn oasync_settle(
  tc : @Concurrent.TestClock,
  unfinished : Int32,
) -> Unit noraise {
  let mut last = -1
  let mut stable = 0
  for _ in 0..<400 {
    let p = tc.pending_count()
    if p >= unfinished && p == last {
      stable = stable + 1
      if stable >= 3 {
        break
      }
    } else {
      stable = 0
      last = p
    }
    @async.pause()
  }
}

///|
fn oasync_fiber_poll(fiber : @Async.Fiber[Json, Json]) -> Json {
  match fiber.poll() {
    None => { "done": false }
    Some(ex) => { "done": true, "exit": oasync_enc_exit(ex) }
  }
}

///|
fn oasync_clock_status(fibers : Map[String, @Async.Fiber[Json, Json]]) -> Json {
  let out : Map[String, Json] = Map([])
  let keys : Array[String] = []
  for k, _ in fibers {
    keys.push(k)
  }
  keys.sort()
  for id in keys {
    out[id] = oasync_fiber_poll(fibers[id])
  }
  Json::object(out)
}

///|
fn oasync_unfinished(fibers : Map[String, @Async.Fiber[Json, Json]]) -> Int32 {
  let mut n = 0
  for _, f in fibers {
    if f.poll() is None {
      n = n + 1
    }
  }
  n
}

///|
async fn oasync_clock(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("async oracle: bad clock input")
  }
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let (env, _, _) = @Async.Env::test_env(tc)
  let clock = env.clock()
  let fibers : Map[String, @Async.Fiber[Json, Json]] = Map([])
  let log : Array[Json] = []
  @async.with_task_group(group => {
    for step in steps {
      guard step is Object(o) && o.get("t") is Some(String(t)) else {
        fail("async oracle: bad clock step")
      }
      match t {
        "forkSleep" => {
          let id = oasync_str(step, "id")
          let ms = oasync_i64(o.get("ms"))
          let task : @Async.Task[Json, Json] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms),
            clock~,
          ).as_(Json::string(id))
          fibers[id] = @Async.Fiber::fork_task(group, task)
          oasync_settle(tc, oasync_unfinished(fibers))
        }
        "forkTimeoutOption" => {
          let id = oasync_str(step, "id")
          let sleep = oasync_i64(o.get("sleep"))
          let ms = oasync_i64(o.get("ms"))
          let task : @Async.Task[Json, Json] = @Async.Task::sleep(
              @Concurrent.Duration::millis(sleep),
              clock~,
            )
            .timeout_option(@Concurrent.Duration::millis(ms), clock~)
            .map(o => {
              match o {
                None => Json::string("none")
                Some(_) => Json::string("some")
              }
            })
          fibers[id] = @Async.Fiber::fork_task(group, task)
          oasync_settle(tc, 2)
        }
        "forkRace" => {
          let id = oasync_str(step, "id")
          let sleep = oasync_i64(o.get("sleep"))
          let slept : @Async.Task[Json, Json] = @Async.Task::sleep(
            @Concurrent.Duration::millis(sleep),
            clock~,
          ).as_(Json::string("slept"))
          let ready = @Async.Task::succeed(Json::string("ready"))
          fibers[id] = @Async.Fiber::fork_task(group, slept.race(ready))
          @async.pause()
          @async.pause()
          oasync_settle(tc, oasync_unfinished(fibers))
        }
        "adjust" => {
          ignore(tc.adjust(oasync_i64(o.get("ms"))))
          @async.pause()
          @async.pause()
          oasync_settle(tc, oasync_unfinished(fibers))
        }
        _ => fail("async oracle: unknown clock step \{t}")
      }
      log.push({ "t": Json::string(t), "status": oasync_clock_status(fibers) })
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
async test "oracle: Async Task, primitives and TestClock match Effect" {
  let results : Map[String, Json] = Map([])
  guard @json.parse(oracle_async_fixture) is Object(top) &&
    top.get("cases") is Some(Array(cases)) else {
    fail("async oracle: malformed fixture")
  }
  for case in cases {
    guard case is Object(c) &&
      c.get("id") is Some(String(id)) &&
      c.get("op") is Some(String(op)) &&
      c.get("in") is Some(input) else {
      fail("async oracle: malformed case")
    }
    results[id] = try {
      match op {
        "task" => oasync_task(input)
        "deferred" => oasync_deferred(input)
        "latch" => oasync_latch(input)
        "semaphore" => oasync_sem(input)
        "fiber" => oasync_fiber(input)
        "clock" => oasync_clock(input)
        _ => fail("async oracle: unknown op \{op}")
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
  oracle_check("async", oracle_async_fixture, oracle_async_allowlist, (_, input) => {
    results
    .get(ids.get(input.stringify()).unwrap_or(""))
    .unwrap_or(Json::null())
  })
}
