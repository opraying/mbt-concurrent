// Replays the Effect LayerMap / ManagedRuntime oracle (scripts/oracle/suites/layer.mjs):
// scripted get / getOption / close / invalidate / clock steps on a LayerMap, and
// make / run / runSync / dispose steps on ManagedRuntime instances, recording the
// build and release log after every step.

///|
priv struct OlmEnv {
  log : Array[Json]
  tag_a : @Layer.ServiceTag[Json]
  tag_b : @Layer.ServiceTag[String]
  tag_d : @Layer.ServiceTag[String]
}

///|
fn OlmEnv::new() -> OlmEnv {
  {
    log: [],
    tag_a: @Layer.ServiceTag::new("A"),
    tag_b: @Layer.ServiceTag::new("B"),
    tag_d: @Layer.ServiceTag::new("D"),
  }
}

///|
fn olm_cause(cause : @Concurrent.Cause[String]) -> Json {
  Json::array(
    cause.reasons.map(r => {
      match r {
        Fail(e) => Json::array([Json::string("Fail"), Json::string(e)])
        Die(d) => Json::array([Json::string("Die"), Json::string(d.message)])
        Interrupt(_) =>
          Json::array([Json::string("Interrupt"), Json::string("")])
        Cleanup(_) => Json::array([Json::string("Cleanup"), Json::string("")])
      }
    }),
  )
}

///|
fn[A] olm_outcome_cause(o : @Concurrent.Outcome[A, String]) -> Json {
  match @Concurrent.Exit::from_outcome(o).cause_option() {
    Some(c) => olm_cause(c)
    None => Json::array([])
  }
}

///|
fn olm_lm_lookup(
  env : OlmEnv,
  dep_layer : @Layer.Layer[String]?,
  k : String,
) -> @Layer.Layer[String] {
  if k.has_prefix("fail") {
    return @Layer.Layer::sync_outcome(env.tag_a, _ => {
      env.log.push(Json::string("build:\{k}"))
      Failure("boom:\{k}")
    })
  }
  if k.has_prefix("die") {
    return @Layer.Layer::sync_outcome(env.tag_a, _ => {
      env.log.push(Json::string("build:\{k}"))
      Defect({ message: "kaput:\{k}", location: "oracle", })
    })
  }
  let base : @Layer.Layer[String] = @Layer.Layer::scoped(
    env.tag_a,
    _ => {
      env.log.push(Json::string("build:\{k}"))
      Success(Json::string("v:\{k}"))
    },
    (_, _) => {
      env.log.push(Json::string("release:\{k}"))
      Ok(())
    },
  )
  match dep_layer {
    Some(d) => base.provide(d)
    None => base
  }
}

///|
fn olm_str(j : Json, key : String) -> String {
  match j {
    Object(o) =>
      match o.get(key) {
        Some(String(s)) => s
        _ => ""
      }
    _ => ""
  }
}

///|
async fn olm_layermap(input : Json) -> Json {
  let result : Ref[Json] = { val: Json::null(), }
  @async.with_task_group(group => {
    guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
      fail("layer oracle: bad layermap case")
    }
    let env = OlmEnv::new()
    // Effect's suite builds one shared dependency layer object, so every key that
    // provides it hits the same memoized build in the LayerMap's shared MemoMap.
    let dep_layer : @Layer.Layer[String]? = if spec.get("dep") is Some(True) {
      Some(
        @Layer.Layer::scoped(
          env.tag_d,
          _ => {
            env.log.push(Json::string("build:D"))
            Success("d")
          },
          (_, _) => {
            env.log.push(Json::string("release:D"))
            Ok(())
          },
        ),
      )
    } else {
      None
    }
    let tc = @Concurrent.TestClock::new()
    let clk = @Async.AsyncClock::from_test_clock(tc)
    let lookup = (k : String) => olm_lm_lookup(env, dep_layer, k)
    let ttl : @Concurrent.Duration? = match spec.get("ttl") {
      Some(Number(n, ..)) => Some(@Concurrent.Duration::millis(n.to_int64()))
      _ => None
    }
    let ttl_fn : ((String) -> @Concurrent.Duration)? = match spec.get("ttlFn") {
      Some(Object(m)) =>
        Some(k => {
          let v = match m.get(k) {
            Some(x) => Some(x)
            None => m.get("*")
          }
          match v {
            Some(Number(n, ..)) => @Concurrent.Duration::millis(n.to_int64())
            _ => @Concurrent.Duration::zero()
          }
        })
      _ => None
    }
    let map : @Layer.LayerMap[String, String] = match spec.get("record") {
      Some(Array(keys)) => {
        let record : Map[String, @Layer.Layer[String]] = Map([])
        for k in keys {
          if k is String(s) {
            record[s] = lookup(s)
          }
        }
        @Layer.LayerMap::from_record(
          record,
          idle_ttl?=ttl,
          idle_ttl_fn?=ttl_fn,
          clock=clk,
          group~,
        )
      }
      _ =>
        @Layer.LayerMap::make(
          lookup,
          idle_ttl?=ttl,
          idle_ttl_fn?=ttl_fn,
          clock=clk,
          group~,
        )
    }
    let scopes : Map[String, @Async.AsyncScope] = Map([])
    let scope_of = (name : String) => {
      match scopes.get(name) {
        Some(s) => s
        None => {
          let s = @Async.AsyncScope::new()
          scopes[name] = s
          s
        }
      }
    }
    let out_steps : Array[Json] = []
    for st in steps {
      let t = olm_str(st, "t")
      let entry : Map[String, Json] = Map([])
      entry["t"] = Json::string(t)
      match t {
        "get" => {
          let scope = scope_of(olm_str(st, "s"))
          let o = map.get_scoped(scope, olm_str(st, "k"))
          entry["r"] = match o {
            Success(ctx) =>
              { "ok": true, "v": ctx.get(env.tag_a).unwrap_or(Json::null()) }
            _ => { "ok": false, "cause": olm_outcome_cause(o) }
          }
        }
        "getOption" => {
          let scope = scope_of(olm_str(st, "s"))
          let o = map.get_option(scope, olm_str(st, "k"))
          entry["r"] = match o {
            Success(c) =>
              {
                "ok": true,
                "v": match c {
                  Some(ctx) => ctx.get(env.tag_a).unwrap_or(Json::null())
                  None => Json::null()
                },
              }
            _ => { "ok": false, "cause": olm_outcome_cause(o) }
          }
        }
        "close" =>
          match scopes.get(olm_str(st, "s")) {
            Some(s) => {
              ignore(s.close_sequential(Succeeded, 5000))
              scopes.remove(olm_str(st, "s"))
            }
            None => ()
          }
        "invalidate" => ignore(map.invalidate(olm_str(st, "k")))
        "adjust" => {
          // Let idle-eviction timers spawned by the preceding release register on
          // the test clock before virtual time moves.
          @async.sleep(0)
          let ms = match st {
            Object(o) =>
              match o.get("ms") {
                Some(Number(n, ..)) => n.to_int64()
                _ => 0L
              }
            _ => 0L
          }
          ignore(tc.adjust(ms))
          // Let idle-eviction timers scheduled on the test clock run, including
          // the scheduler hops of the spawned release finalizers.
          for _ in 0..<40 {
            @async.sleep(0)
          }
        }
        _ => fail("layer oracle: unknown layermap step \{t}")
      }
      entry["log"] = Json::array(env.log.copy())
      out_steps.push(Json::object(entry))
    }
    // Effect closes the LayerMap's scope at the end of the program.
    ignore(map.invalidate_all())
    for _, s in scopes {
      ignore(s.close_sequential(Succeeded, 5000))
    }
    result.val = {
      "steps": Json::array(out_steps),
      "end": Json::array(env.log.copy()),
      "outer": "ok",
    }
  })
  result.val
}

///|
async fn olm_runtime(input : Json) -> Json {
  guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
    fail("layer oracle: bad runtime case")
  }
  let env = OlmEnv::new()
  let mk = fn(name : String, release_fail : Bool) -> @Layer.Layer[String] {
    @Layer.Layer::scoped(
      env.tag_a,
      _ => {
        env.log.push(Json::string("build:\{name}"))
        Success(Json::string(name))
      },
      (_, _) => {
        env.log.push(Json::string("release:\{name}"))
        if release_fail {
          Err("fin-boom")
        } else {
          Ok(())
        }
      },
    )
  }
  let b_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    env.tag_b,
    _ => Success("B"),
    (_, _) => {
      env.log.push(Json::string("release:B"))
      Ok(())
    },
  )
  // Effect's suite reuses one layer object for every "a" step, so runtimes that share
  // a memo map share its memoized build.
  let layer_a = mk("A", false)
  let layer_a2 = mk("A", false)
  let layer_bad = @Layer.Layer::sync_outcome(env.tag_a, _ => {
    env.log.push(Json::string("build:bad"))
    Failure("layer-bad")
  })
  let layer_die = @Layer.Layer::sync_outcome(env.tag_a, _ => {
    env.log.push(Json::string("build:die"))
    Defect({ message: "layer-kaput", location: "oracle", })
  })
  let layer_merged = mk("A", false).merge(b_layer)
  let layer_finfail = mk("F", true)
  let layer_of = fn(name : String) -> @Layer.Layer[String] raise {
    match name {
      "a" => layer_a
      "a2" => layer_a2
      "bad" => layer_bad
      "die" => layer_die
      "merged" => layer_merged
      "finfail" => layer_finfail
      _ => fail("layer oracle: unknown layer \{name}")
    }
  }
  let memo = @Layer.MemoMap::new()
  let rts : Map[String, Result[@Layer.ManagedRuntime[String], Json]] = Map([])
  let out_steps : Array[Json] = []
  for st in steps {
    let t = olm_str(st, "t")
    let entry : Map[String, Json] = Map([])
    entry["t"] = Json::string(t)
    let rt_name = olm_str(st, "rt")
    if t == "make" {
      let shared = st is Object(o) && o.get("memo") is Some(True)
      let layer = layer_of(olm_str(st, "layer"))
      let made = if shared {
        @Layer.ManagedRuntime::make(layer, memo~)
      } else {
        @Layer.ManagedRuntime::make(layer)
      }
      rts[rt_name] = match made {
        ExitSuccess(rt) => Ok(rt)
        ExitFailure(c) => Err({ "ok": false, "cause": olm_cause(c) })
      }
    } else {
      guard rts.get(rt_name) is Some(slot) else {
        fail("layer oracle: unknown runtime \{rt_name}")
      }
      match (t, slot) {
        ("run" | "runSync", Err(e)) => entry["r"] = e
        ("dispose", Err(_)) => entry["r"] = { "ok": true }
        ("run" | "runSync", Ok(rt)) => {
          let effect = olm_str(st, "effect")
          let o : @Concurrent.Outcome[Json, String] = rt.run((_, _) => {
            if effect == "fail" {
              Failure("app-fail")
            } else if effect == "die" {
              Defect({ message: "app-die", location: "oracle", })
            } else if effect == "b" {
              match rt.service(env.tag_b) {
                Some(v) => Success(Json::string(v))
                None => Failure("missing B")
              }
            } else {
              match rt.service(env.tag_a) {
                Some(String(v)) =>
                  Success(Json::string(if t == "run" { v + "!" } else { v }))
                _ => Failure("missing A")
              }
            }
          })
          entry["r"] = match o {
            Success(v) => { "ok": true, "v": v }
            _ => { "ok": false, "cause": olm_outcome_cause(o) }
          }
        }
        ("dispose", Ok(rt)) => {
          let cfs = rt.dispose()
          entry["r"] = if cfs.is_empty() {
            { "ok": true }
          } else {
            { "ok": false, "thrown": Json::string(cfs[0].message) }
          }
        }
        _ => fail("layer oracle: unknown runtime step \{t}")
      }
    }
    entry["log"] = Json::array(env.log.copy())
    out_steps.push(Json::object(entry))
  }
  { "steps": Json::array(out_steps) }
}
