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
    "mapBoth" =>
      base.map_both(on_failure=e => Json::string("e:" + oasync_as_str(e)), on_success=v => {
        Json::string("v:" + oasync_as_str(v))
      })
    "orElseSucceed" => {
      let v = oasync_json_val(m.get("v"))
      base.or_else_succeed(() => v)
    }
    "ignore" => base.ignore().as_(Json::null())
    "catchSome" => {
      let match_val = oasync_json_val(m.get("match"))
      let v = oasync_json_val(m.get("v"))
      base.catch_some(e => {
        if e == match_val {
          Some(@Async.Task::succeed(v))
        } else {
          None
        }
      })
    }
    "when" => {
      let cond = match m.get("cond") {
        Some(True) => true
        _ => false
      }
      base
      .when(() => cond)
      .map(opt => {
        match opt {
          Some(v) => v
          None => Json::null()
        }
      })
    }
    "zipLeft" => {
      let other = oasync_task_of(oasync_json_val(m.get("other")))
      base.flat_map(a => other.as_(a))
    }
    "zipRight" => {
      let other = oasync_task_of(oasync_json_val(m.get("other")))
      base.flat_map(_ => other)
    }
    "result" =>
      base
      .result()
      .map(r => {
        let j : Json = match r {
          Ok(v) => { "ok": v }
          Err(e) => { "err": e }
        }
        j
      })
      .map_error(_ => Json::null())
    "forEach" => {
      let items = match m.get("items") {
        Some(Array(xs)) => xs
        _ => []
      }
      let fail_at = match m.get("failAt") {
        Some(Number(n, ..)) => n.to_int()
        _ => -1
      }
      @Async.Task::for_each(items, (x, i) => {
        if i == fail_at {
          @Async.Task::fail(Json::string("fail@\{i}"))
        } else {
          let n = match x {
            Number(d, ..) => d
            _ => 0.0
          }
          @Async.Task::succeed(Json::number(n * 10.0 + i.to_double()))
        }
      }).map(xs => Json::array(xs))
    }
    "partition" => {
      let items = match m.get("items") {
        Some(Array(xs)) => xs
        _ => []
      }
      let mod_n = match m.get("mod") {
        Some(Number(n, ..)) => n.to_int()
        _ => 2
      }
      @Async.Task::partition(items, (x, i) => {
        let n = match x {
          Number(d, ..) => d.to_int()
          _ => 0
        }
        if n % mod_n == 0 {
          @Async.Task::succeed(Json::number((n + i).to_double()))
        } else {
          @Async.Task::fail(Json::string("odd:\{n}"))
        }
      }).map(pair => Json::array([Json::array(pair.0), Json::array(pair.1)]))
    }
    "reduce" => {
      let items = match m.get("items") {
        Some(Array(xs)) => xs
        _ => []
      }
      let init = match m.get("init") {
        Some(Number(n, ..)) => n
        _ => 0.0
      }
      let fail_on = m.get("failOn")
      @Async.Task::reduce(items, Json::number(init), (acc, x, i) => {
        if fail_on is Some(f) && f == x {
          @Async.Task::fail(Json::string("stop:" + oasync_as_str(x)))
        } else {
          let a = match acc {
            Number(d, ..) => d
            _ => 0.0
          }
          let n = match x {
            Number(d, ..) => d
            _ => 0.0
          }
          @Async.Task::succeed(Json::number(a + n + i.to_double()))
        }
      })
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
      "die" => {
        let ok = d.die({
          message: oasync_as_str(oasync_json_val(o.get("e"))),
          location: "",
        })
        log.push({ "t": "die", "ok": Json::boolean(ok) })
      }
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
async fn oasync_sem(input : Json) -> Json {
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
      "withPermits" => {
        let n = oasync_i32(o.get("n"))
        let body = oasync_task_of(oasync_json_val(o.get("body")))
        let out = s.with_permits(n, () => body.run_exit().to_outcome())
        log.push({
          "t": "withPermits",
          "n": Json::number(n.to_double()),
          "exit": oasync_enc_exit(@Concurrent.Exit::from_outcome(out)),
          "available": Json::number(s.available_permits().to_double()),
        })
      }
      "withPermitsIfAvailable" => {
        let n = oasync_i32(o.get("n"))
        let body = oasync_task_of(oasync_json_val(o.get("body")))
        let out = s.with_permits_if_available(n, () => {
          body.run_exit().to_outcome()
        })
        let mapped_exit : @Concurrent.Exit[Json, Json] = match
          @Concurrent.Exit::from_outcome(out) {
          ExitSuccess(Some(v)) => ExitSuccess(v)
          ExitSuccess(None) => ExitSuccess(Json::null())
          ExitFailure(c) => ExitFailure(c)
        }
        log.push({
          "t": "withPermitsIfAvailable",
          "n": Json::number(n.to_double()),
          "exit": oasync_enc_exit(mapped_exit),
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
        }
        "forkSleepThenTime" => {
          let id = oasync_str(step, "id")
          let ms = oasync_i64(o.get("ms"))
          let task : @Async.Task[Json, Json] = @Async.Task::sleep(
            @Concurrent.Duration::millis(ms),
            clock~,
          ).flat_map(_ => {
            @Async.Task::sync(() => Json::number(clock.now_ms().to_double()))
          })
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkChained" => {
          let id = oasync_str(step, "id")
          let ms1 = oasync_i64(o.get("ms1"))
          let ms2 = oasync_i64(o.get("ms2"))
          let task : @Async.Task[Json, Json] = @Async.Task::sleep(
              @Concurrent.Duration::millis(ms1),
              clock~,
            )
            .flat_map(_ => {
              @Async.Task::sleep(@Concurrent.Duration::millis(ms2), clock~)
            })
            .as_(Json::string(id))
          fibers[id] = @Async.Fiber::fork_task(group, task)
        }
        "forkRaceSleeps" => {
          let id = oasync_str(step, "id")
          let left_ms = oasync_i64(o.get("left"))
          let right_ms = oasync_i64(o.get("right"))
          let left : @Async.Task[Json, Json] = @Async.Task::sleep(
            @Concurrent.Duration::millis(left_ms),
            clock~,
          ).as_(Json::string("left"))
          let right : @Async.Task[Json, Json] = @Async.Task::sleep(
            @Concurrent.Duration::millis(right_ms),
            clock~,
          ).as_(Json::string("right"))
          fibers[id] = @Async.Fiber::fork_task(group, left.race(right))
        }
        "adjust" =>
          ignore(
            clock.adjust(@Concurrent.Duration::millis(oasync_i64(o.get("ms")))),
          )
        "setTime" => ignore(clock.set_time(oasync_i64(o.get("ms"))))
        "interrupt" => {
          let id = oasync_str(step, "id")
          if fibers.get(id) is Some(f) {
            ignore(f.interrupt())
          }
          @async.pause()
          @async.pause()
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

//|
// Wave 20: FiberMap / FiberHandle / FiberSet supervision scripts.

///|
fn osup_enc_outcome(out : @Concurrent.Outcome[Json, Json]) -> Json {
  oasync_enc_exit(@Concurrent.Exit::from_outcome(out))
}

///|
fn osup_poll(task : @async.Task[@Concurrent.Outcome[Json, Json]]) -> Json {
  let r = Ok(task.try_wait()) catch { e => Err(e) }
  match r {
    Ok(None) => Json::string("pending")
    Ok(Some(out)) => osup_enc_outcome(out)
    Err(_) => { "interrupted": true }
  }
}

///|
fn osup_events_since(events : Array[Json], from : Int32) -> Json {
  let out : Array[Json] = []
  for i in from..<events.length() {
    out.push(events[i])
  }
  Json::array(out)
}

///|
async fn osup_settle() -> Unit noraise {
  for _ in 0..<30 {
    @async.pause()
  }
}

///|
async fn osup_body(
  b : Json,
  id : String,
  events : Array[Json],
  gates : Map[String, @Async.Deferred[Unit, String]],
) -> @Concurrent.Outcome[Json, Json] noraise {
  guard b is Array(items) && items.length() > 0 && items[0] is String(kind) else {
    return @Concurrent.Outcome::Defect({
      message: "bad body",
      location: "osup_body",
    })
  }
  events.push(Json::string(id + ":start"))
  match kind {
    "never" => {
      let never : @cond_var.Cond = @cond_var.Cond()
      ignore(@async.handle_cancellation(() => never.wait()) catch { _ => None })
      @Concurrent.Outcome::Interrupted(UserRequested("never"))
    }
    "ok" => @Concurrent.Outcome::Success(items[1])
    "fail" => @Concurrent.Outcome::Failure(items[1])
    "gate" => {
      let g = items[1].stringify()
      let name = match items[1] {
        String(s) => s
        _ => g
      }
      let d = match gates.get(name) {
        Some(d) => d
        None => {
          let d : @Async.Deferred[Unit, String] = @Async.Deferred::new()
          gates[name] = d
          d
        }
      }
      match d.wait() {
        ExitSuccess(_) => @Concurrent.Outcome::Success(items[1])
        ExitFailure(c) =>
          @Concurrent.Outcome::Interrupted(UserRequested("gate \{c.size()}"))
      }
    }
    "fin" => {
      let label = match items[1] {
        String(s) => s
        v => v.stringify()
      }
      defer {
        events.push(Json::string(label + ":fin-start"))
        ignore(
          @async.protect_from_cancel(() => @async.pause()) catch {
            _ => ()
          },
        )
        ignore(
          @async.protect_from_cancel(() => @async.pause()) catch {
            _ => ()
          },
        )
        events.push(Json::string(label + ":fin-end"))
      }
      let never : @cond_var.Cond = @cond_var.Cond()
      ignore(@async.handle_cancellation(() => never.wait()) catch { _ => None })
      @Concurrent.Outcome::Interrupted(UserRequested("fin"))
    }
    _ =>
      @Concurrent.Outcome::Defect({
        message: "unknown body",
        location: "osup_body",
      })
  }
}

///|
async fn oasync_supervision(input : Json) -> Json {
  guard input is Object(spec) &&
    spec.get("kind") is Some(String(kind)) &&
    spec.get("steps") is Some(Array(steps)) else {
    fail("async oracle: bad supervision input")
  }
  let events : Array[Json] = []
  let gates : Map[String, @Async.Deferred[Unit, String]] = Map([])
  let fibers : Map[String, @async.Task[@Concurrent.Outcome[Json, Json]]] = Map([])
  let order : Array[String] = []
  let awaited : Map[String, Ref[Json?]] = Map([])
  let log : Array[Json] = []
  let out : Ref[Json] = { val: Json::null(), }
  let scope = @Async.AsyncScope::new()
  let map : @Async.FiberMap[String, Json, Json] = @Async.FiberMap::new(scope~)
  let handle : @Async.FiberHandle[Json, Json] = @Async.FiberHandle::new(scope~)
  let set : @Async.FiberSet[Json, Json] = @Async.FiberSet::new(scope~)
  fn size() -> Int32 {
    match kind {
      "map" => map.size()
      "handle" => if handle.get() is Some(_) { 1 } else { 0 }
      _ => set.size()
    }
  }

  let mut closed = false
  @async.with_task_group(group => {
    for step in steps {
      guard step is Array(st) && st[0] is String(t) else {
        fail("async oracle: bad supervision step")
      }
      let ev_before = events.length()
      let entry : Map[String, Json] = Map([])
      entry["t"] = Json::string(t)
      fn str_at(i : Int32) -> String {
        match st[i] {
          String(s) => s
          v => v.stringify()
        }
      }

      if t == "run" || t == "runMissing" {
        let id = str_at(1)
        let missing = t == "runMissing"
        entry["id"] = Json::string(id)
        let is_closed = scope.is_closed()
        if is_closed && kind != "set" {
          // Effect: FiberMap.run / FiberHandle.run on a closed container
          // interrupt the calling fiber.
          entry["returned"] = { "interrupted": true }
        } else {
          let task = if kind == "map" {
            let key = str_at(2)
            let b = st[3]
            map.run(
              group,
              key,
              () => osup_body(b, id, events, gates),
              only_if_missing=missing,
            )
          } else if kind == "handle" {
            let b = st[2]
            handle.run(
              group,
              () => osup_body(b, id, events, gates),
              only_if_missing=missing,
            )
          } else {
            let b = st[2]
            set.run(group, () => osup_body(b, id, events, gates))
          }
          fibers[id] = task
          order.push(id)
          entry["returned"] = Json::string("fiber")
        }
      } else if t == "remove" {
        let key = str_at(1)
        entry["key"] = Json::string(key)
        ignore(map.remove_and_wait(key))
        entry["exit"] = { "ok": Json::null() }
      } else if t == "clear" {
        if kind == "map" {
          ignore(map.clear())
          ignore(map.await_empty())
        } else if kind == "handle" {
          ignore(handle.cancel_and_wait())
        } else {
          ignore(set.clear())
          ignore(set.await_empty())
        }
        entry["exit"] = { "ok": Json::null() }
      } else if t == "size" {
        entry["size"] = Json::number(size().to_double())
      } else if t == "awaitEmpty" {
        if kind == "map" {
          ignore(map.await_empty())
        } else if kind == "handle" {
          ignore(handle.await_idle())
        } else {
          ignore(set.await_empty())
        }
        entry["exit"] = { "ok": Json::null() }
      } else if t == "forkAwaitEmpty" {
        let id = str_at(1)
        let slot : Ref[Json?] = { val: None, }
        awaited[id] = slot
        group.spawn_bg(no_wait=true, () => {
          if kind == "map" {
            ignore(map.await_empty())
          } else if kind == "handle" {
            ignore(handle.await_idle())
          } else {
            ignore(set.await_empty())
          }
          slot.val = Some({ "ok": Json::null() })
        })
        entry["id"] = Json::string(id)
      } else if t == "pollAwaitEmpty" {
        let id = str_at(1)
        entry["id"] = Json::string(id)
        entry["state"] = match awaited.get(id) {
          Some(slot) =>
            match slot.val {
              Some(v) => v
              None => Json::string("pending")
            }
          None => Json::string("missing")
        }
      } else if t == "open" {
        let g = str_at(1)
        entry["gate"] = Json::string(g)
        match gates.get(g) {
          Some(d) => ignore(d.succeed(()))
          None => {
            let d : @Async.Deferred[Unit, String] = @Async.Deferred::new()
            ignore(d.succeed(()))
            gates[g] = d
          }
        }
      } else if t == "poll" {
        let id = str_at(1)
        entry["id"] = Json::string(id)
        entry["state"] = match fibers.get(id) {
          Some(f) => osup_poll(f)
          None => Json::string("missing")
        }
      } else if t == "close" {
        ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
        closed = true
        entry["exit"] = Json::string("closed")
      }
      osup_settle()
      entry["events"] = osup_events_since(events, ev_before)
      if t != "size" {
        entry["size"] = Json::number(size().to_double())
      }
      log.push(Json::object(entry))
    }
    if !closed {
      ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    }
    osup_settle()
  })
  let fin : Map[String, Json] = Map([])
  for id in order {
    if fibers.get(id) is Some(f) {
      fin[id] = osup_poll(f)
    }
  }
  let aw : Map[String, Json] = Map([])
  awaited.each((id, slot) => {
    aw[id] = match slot.val {
      Some(v) => v
      None => Json::string("pending")
    }
  })
  out.val = {
    "log": Json::array(log),
    "final": fin,
    "awaited": aw,
    "events": events,
  }
  out.val
}

///|
async fn oasync_deferred_async(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("async oracle: bad deferredAsync input")
  }
  let d : @Async.Deferred[Json, Json] = @Async.Deferred::new()
  let waiters : Map[String, @Async.Fiber[Json, Json]] = Map([])
  let log : Array[Json] = []
  fn poll_all() -> Json {
    let out : Map[String, Json] = Map([])
    let keys : Array[String] = []
    for k, _ in waiters {
      keys.push(k)
    }
    keys.sort()
    for k in keys {
      out[k] = match waiters[k].poll() {
        None => { "done": false }
        Some(ex) => { "done": true, "exit": oasync_enc_exit(ex) }
      }
    }
    Json::object(out)
  }
  @async.with_task_group(group => {
    for step in steps {
      guard step is Object(o) && o.get("t") is Some(String(t)) else {
        fail("async oracle: bad deferredAsync step")
      }
      match t {
        "forkAwait" => {
          let id = oasync_str(step, "id")
          waiters[id] = @Async.Fiber::fork_task(
            group,
            @Async.Task::make(() => d.wait()),
          )
          @async.pause()
          @async.pause()
          log.push({
            "t": "forkAwait",
            "id": Json::string(id),
            "waiters": poll_all(),
          })
        }
        "succeed" => {
          let ok = d.succeed(oasync_json_val(o.get("v")))
          @async.pause()
          @async.pause()
          log.push({
            "t": "succeed",
            "ok": Json::boolean(ok),
            "waiters": poll_all(),
          })
        }
        "fail" => {
          let ok = d.fail(oasync_json_val(o.get("e")))
          @async.pause()
          @async.pause()
          log.push({
            "t": "fail",
            "ok": Json::boolean(ok),
            "waiters": poll_all(),
          })
        }
        "die" => {
          let ok = d.die({
            message: oasync_as_str(oasync_json_val(o.get("e"))),
            location: "",
          })
          @async.pause()
          @async.pause()
          log.push({
            "t": "die",
            "ok": Json::boolean(ok),
            "waiters": poll_all(),
          })
        }
        "interrupt" => {
          let id = oasync_str(step, "id")
          if waiters.get(id) is Some(f) {
            ignore(f.interrupt())
          }
          @async.pause()
          @async.pause()
          log.push({
            "t": "interrupt",
            "id": Json::string(id),
            "waiters": poll_all(),
          })
        }
        _ => fail("async oracle: unknown deferredAsync step \{t}")
      }
    }
    for _, f in waiters {
      if f.poll() is None {
        ignore(f.interrupt())
      }
    }
  })
  { "log": Json::array(log) }
}

///|
async fn oasync_latch_async(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("async oracle: bad latchAsync input")
  }
  let initial_open = match spec.get("open") {
    Some(True) => true
    _ => false
  }
  let l = @Async.Latch::new(initial_open~)
  let waiters : Map[String, @Async.Fiber[Unit, Unit]] = Map([])
  let log : Array[Json] = []
  fn poll_all() -> Json {
    let out : Map[String, Json] = Map([])
    let keys : Array[String] = []
    for k, _ in waiters {
      keys.push(k)
    }
    keys.sort()
    for k in keys {
      out[k] = match waiters[k].poll() {
        None => { "done": false }
        Some(ex) => { "done": true, "ok": Json::boolean(ex.is_success()) }
      }
    }
    Json::object(out)
  }
  @async.with_task_group(group => {
    for step in steps {
      guard step is Object(o) && o.get("t") is Some(String(t)) else {
        fail("async oracle: bad latchAsync step")
      }
      match t {
        "forkAwait" => {
          let id = oasync_str(step, "id")
          let t_wait : @Async.Task[Unit, Unit] = @Async.Task::make(() => {
            if l.wait() {
              @Concurrent.Exit::ExitSuccess(())
            } else {
              @Concurrent.Exit::ExitFailure(
                @Concurrent.Cause::interrupt(
                  @Concurrent.CancelReason::UserRequested("oracle"),
                ),
              )
            }
          })
          waiters[id] = @Async.Fiber::fork_task(group, t_wait)
          @async.pause()
          @async.pause()
          log.push({
            "t": "forkAwait",
            "id": Json::string(id),
            "waiters": poll_all(),
          })
        }
        "open" => {
          let changed = l.open()
          @async.pause()
          @async.pause()
          log.push({
            "t": "open",
            "changed": Json::boolean(changed),
            "waiters": poll_all(),
          })
        }
        "close" => {
          let changed = l.close()
          @async.pause()
          log.push({
            "t": "close",
            "changed": Json::boolean(changed),
            "waiters": poll_all(),
          })
        }
        "release" => {
          l.release()
          @async.pause()
          @async.pause()
          log.push({ "t": "release", "waiters": poll_all() })
        }
        "interrupt" => {
          let id = oasync_str(step, "id")
          if waiters.get(id) is Some(f) {
            ignore(f.interrupt())
          }
          @async.pause()
          @async.pause()
          log.push({
            "t": "interrupt",
            "id": Json::string(id),
            "waiters": poll_all(),
          })
        }
        _ => fail("async oracle: unknown latchAsync step \{t}")
      }
    }
    for _, f in waiters {
      if f.poll() is None {
        ignore(f.interrupt())
      }
    }
  })
  { "log": Json::array(log) }
}

///|
async fn oasync_finalizer(input : Json) -> Json {
  guard input is Object(spec) && spec.get("hooks") is Some(Array(hooks)) else {
    fail("async oracle: bad finalizer input")
  }
  let kind = oasync_str(input, "kind")
  let do_int = match spec.get("interrupt") {
    Some(True) => true
    _ => false
  }
  let events : Array[Json] = []
  let mut body : @Async.Task[Json, Json] = match kind {
    "succeed" => {
      let v = oasync_json_val(spec.get("v"))
      @Async.Task::sync(() => {
        events.push(Json::string("body"))
        v
      })
    }
    "fail" => {
      let e = oasync_json_val(spec.get("e"))
      @Async.Task::suspend(() => {
        events.push(Json::string("body"))
        @Async.Task::fail(e)
      })
    }
    "die" => {
      let e = oasync_as_str(oasync_json_val(spec.get("e")))
      @Async.Task::suspend(() => {
        events.push(Json::string("body"))
        @Async.Task::die({ message: e, location: "", })
      })
    }
    "never" =>
      @Async.Task::suspend(() => {
        events.push(Json::string("body"))
        @Async.Task::never()
      })
    _ => fail("async oracle: unknown finalizer kind \{kind}")
  }
  for h in hooks {
    guard h is Object(ho) && ho.get("t") is Some(String(ht)) else {
      fail("async oracle: bad hook")
    }
    let label = oasync_str(h, "label")
    match ht {
      "ensuring" =>
        body = body.ensuring(_ => events.push(Json::string("ensuring:" + label)))
      "onInterrupt" =>
        body = body.on_interrupt(_ => {
          events.push(Json::string("onInterrupt:" + label))
        })
      "onExit" =>
        body = body.ensuring(ex => {
          let tag = match ex {
            ExitSuccess(_) => "ok"
            ExitFailure(c) =>
              if c.is_interrupted_only() {
                "int"
              } else if c.find_fail() is Some(_) {
                "fail"
              } else {
                "die"
              }
          }
          events.push(Json::string("onExit:" + label + ":" + tag))
        })
      _ => fail("async oracle: unknown hook \{ht}")
    }
  }
  let exit : @Concurrent.Exit[Json, Json] = if do_int {
    let mut out : @Concurrent.Exit[Json, Json] = ExitFailure(
      @Concurrent.Cause::interrupt(
        @Concurrent.CancelReason::UserRequested("oracle"),
      ),
    )
    @async.with_task_group(group => {
      let f = @Async.Fiber::fork_task(group, body)
      @async.pause()
      @async.pause()
      ignore(f.interrupt())
      out = f.await_exit()
    })
    out
  } else {
    body.run_exit()
  }
  { "exit": oasync_enc_exit(exit), "events": Json::array(events) }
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
        "supervision" => oasync_supervision(input)
        "deferredAsync" => oasync_deferred_async(input)
        "latchAsync" => oasync_latch_async(input)
        "finalizer" => oasync_finalizer(input)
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
      c.get("op") is Some(String(op)) &&
      c.get("in") is Some(input) {
      ids["\{op}:\{input.stringify()}"] = id
    }
  }
  oracle_check("async", oracle_async_fixture, oracle_async_allowlist, (
    op,
    input,
  ) => {
    results
    .get(ids.get("\{op}:\{input.stringify()}").unwrap_or(""))
    .unwrap_or(Json::null())
  })
}
