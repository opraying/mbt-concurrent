// Replays the Effect LayerRef oracle (scripts/oracle/suites/layer.mjs): scripted
// make / get / context / close / adjust / invalidate / refresh / closeOwner steps on
// an idle-TTL LayerRef, recording the build and release log after every step.

///|
fn olr_layer(
  env : OlmEnv,
  kind : String,
  builds : Ref[Int32],
) -> @Layer.Layer[String] {
  @Layer.Layer::scoped(
    env.tag_a,
    _ => {
      builds.val = builds.val + 1
      let name = "A\{builds.val}"
      if kind == "fail" || (kind == "failOnce" && builds.val == 1) {
        env.log.push(Json::string("build:\{name}"))
        Failure("boom")
      } else if kind == "die" {
        env.log.push(Json::string("build:\{name}"))
        Defect({ message: "kaput", location: "oracle", })
      } else {
        env.log.push(Json::string("build:\{name}"))
        Success(Json::string(name))
      }
    },
    (v, _) => {
      env.log.push(
        Json::string(
          match v {
            String(name) => "release:\{name}"
            _ => "release:?"
          },
        ),
      )
      Ok(())
    },
  )
}

///|
async fn olr_layerref(input : Json) -> Json {
  let result : Ref[Json] = { val: Json::null(), }
  @async.with_task_group(_group => {
    guard input is Object(spec) && spec.get("steps") is Some(Array(steps)) else {
      fail("layer oracle: bad layerref case")
    }
    let env = OlmEnv::new()
    let builds : Ref[Int32] = { val: 0, }
    let kind = olm_str(input, "kind")
    let layer = olr_layer(env, kind, builds)
    let tc = @Concurrent.TestClock::new()
    let clk = @Async.AsyncClock::from_test_clock(tc)
    // Effect without idleTimeToLive releases on the last release, which is the
    // idle-TTL mode with a zero TTL.
    let ttl_ms : Int64 = match spec.get("ttl") {
      Some(Number(n, ..)) => n.to_int64()
      _ => 0L
    }
    let preload = spec.get("preload") is Some(True)
    let owner = @Async.AsyncScope::new()
    let out_steps : Array[Json] = []
    let rec = fn(t : String, r : Json?) {
      let entry : Map[String, Json] = Map([])
      entry["t"] = Json::string(t)
      if r is Some(v) {
        entry["r"] = v
      }
      entry["log"] = Json::array(env.log.copy())
      out_steps.push(Json::object(entry))
    }
    let made = @Layer.LayerRef::from_layer(
      owner,
      env.tag_a,
      layer,
      idle_ttl=@Concurrent.Duration::millis(ttl_ms),
      preload~,
      clock=clk,
    )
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
    match made {
      Success(lref) => {
        rec("make", Some({ "ok": true }))
        let mut owner_closed = false
        for st in steps {
          let t = olm_str(st, "t")
          let s = olm_str(st, "s")
          match t {
            "get" | "context" => {
              let o = lref.get(scope_of(s))
              let r : Json = match o {
                Success(v) => { "ok": true, "v": v }
                _ => { "ok": false, "cause": olm_outcome_cause(o) }
              }
              rec("\{t}:\{s}", Some(r))
            }
            "close" => {
              match scopes.get(s) {
                Some(sc) => {
                  ignore(sc.close_sequential(Succeeded, 5000))
                  scopes.remove(s)
                }
                None => ()
              }
              rec("close:\{s}", None)
            }
            "adjust" => {
              let ms = match st {
                Object(o) =>
                  match o.get("ms") {
                    Some(Number(n, ..)) => n.to_int64()
                    _ => 0L
                  }
                _ => 0L
              }
              @async.sleep(0)
              ignore(tc.adjust(ms))
              for _ in 0..<40 {
                @async.sleep(0)
              }
              // This LayerRef has no eviction task group, so idle expiry is lazy.
              ignore(lref.evict_expired())
              rec("adjust:\{ms}", None)
            }
            "invalidate" => {
              ignore(lref.invalidate())
              rec("invalidate", None)
            }
            "refresh" => {
              // Effect refresh = invalidate, then a scoped get that is released
              // right away.
              ignore(lref.invalidate())
              let tmp = @Async.AsyncScope::new()
              let o = lref.get(tmp)
              ignore(tmp.close_sequential(Succeeded, 5000))
              let r : Json = match o {
                Success(_) => { "ok": true }
                _ => { "ok": false, "cause": olm_outcome_cause(o) }
              }
              rec("refresh", Some(r))
            }
            "closeOwner" => {
              ignore(owner.close_sequential(Succeeded, 5000))
              owner_closed = true
              rec("closeOwner", None)
            }
            _ => fail("layer oracle: unknown layerref step \{t}")
          }
        }
        for _, sc in scopes {
          ignore(sc.close_sequential(Succeeded, 5000))
        }
        if !owner_closed {
          ignore(owner.close_sequential(Succeeded, 5000))
        }
      }
      _ => {
        rec("make", Some({ "ok": false, "cause": olm_outcome_cause(made) }))
        ignore(owner.close_sequential(Succeeded, 5000))
        rec("closeOwner", None)
      }
    }
    result.val = {
      "steps": Json::array(out_steps),
      "end": Json::array(env.log.copy()),
      "outer": "ok",
    }
  })
  result.val
}
