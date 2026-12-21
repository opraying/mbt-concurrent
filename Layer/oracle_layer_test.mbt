// Replays the Effect Layer / Context oracle (scripts/oracle/suites/layer.mjs):
// layer graphs whose leaves log their build and release, and Context
// operations, compared with what Effect 4.2.0 recorded.

///|
priv struct OlyEnv {
  tags : Map[String, @Layer.ServiceTag[Json]]
  log : Array[Json]
  shared : Map[String, @Layer.Layer[String]]
}

///|
fn oly_tag(env : OlyEnv, name : String) -> @Layer.ServiceTag[Json] {
  match env.tags.get(name) {
    Some(t) => t
    None => {
      let t : @Layer.ServiceTag[Json] = @Layer.ServiceTag::new(name)
      env.tags[name] = t
      t
    }
  }
}

///|
fn oly_str(j : Json, key : String) -> String raise {
  guard j is Object(o) && o.get(key) is Some(String(s)) else {
    fail("layer oracle: missing \{key} in \{j.stringify()}")
  }
  s
}

///|
fn oly_strs(j : Json?) -> Array[String] {
  match j {
    Some(Array(xs)) =>
      xs.filter_map(x => if x is String(s) { Some(s) } else { None })
    _ => []
  }
}

///|
fn oly_layer(
  env : OlyEnv,
  shared_specs : Map[String, Json],
  node : Json,
) -> @Layer.Layer[String] raise {
  guard node is Object(o) else { fail("layer oracle: bad node") }
  match oly_str(node, "t") {
    "leaf" => {
      let name = oly_str(node, "name")
      let needs = oly_strs(o.get("needs"))
      let fails = o.get("fail") is Some(True)
      let fail_times : Int32 = match o.get("failTimes") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      let attempts : Ref[Int32] = { val: 0, }
      let tag = oly_tag(env, name)
      let need_tags = needs.map(n => oly_tag(env, n))
      @Layer.Layer::scoped(
        tag,
        ctx => {
          let deps = need_tags.map(t => {
            match ctx.get(t) {
              Some(String(s)) => s
              _ => "?"
            }
          })
          attempts.val = attempts.val + 1
          if fails || (fail_times > 0 && attempts.val <= fail_times) {
            env.log.push(Json::string("fail:\{name}"))
            return Failure("err:\{name}")
          }
          env.log.push(Json::string("build:\{name}"))
          Success(Json::string("\{name}(\{deps.join(",")})"))
        },
        (_, _) => {
          env.log.push(Json::string("release:\{name}"))
          Ok(())
        },
      )
    }
    "ref" => {
      let id = oly_str(node, "id")
      match env.shared.get(id) {
        Some(l) => l
        None => {
          guard shared_specs.get(id) is Some(spec) else {
            fail("layer oracle: unknown shared \{id}")
          }
          let l = oly_layer(env, shared_specs, spec)
          env.shared[id] = l
          l
        }
      }
    }
    "merge" => {
      guard o.get("a") is Some(a) && o.get("b") is Some(b) else {
        fail("layer oracle: bad merge")
      }
      oly_layer(env, shared_specs, a).merge(oly_layer(env, shared_specs, b))
    }
    "mergeAll" => {
      guard o.get("xs") is Some(Array(xs)) else {
        fail("layer oracle: bad mergeAll")
      }
      let layers : Array[@Layer.Layer[String]] = []
      for x in xs {
        layers.push(oly_layer(env, shared_specs, x))
      }
      @Layer.Layer::merge_all(layers[:])
    }
    "provide" | "provideMerge" as t => {
      guard o.get("self") is Some(s) && o.get("that") is Some(th) else {
        fail("layer oracle: bad provide")
      }
      let self_layer = oly_layer(env, shared_specs, s)
      let that_layer = oly_layer(env, shared_specs, th)
      if t == "provide" {
        self_layer.provide(that_layer)
      } else {
        self_layer.provide_merge(that_layer)
      }
    }
    "fresh" => {
      guard o.get("l") is Some(l) else { fail("layer oracle: bad fresh") }
      oly_layer(env, shared_specs, l).fresh()
    }
    "orElse" => {
      let self_l = oly_layer(
        env,
        shared_specs,
        o.get("self").unwrap_or(Json::null()),
      )
      let fb_l = oly_layer(
        env,
        shared_specs,
        o.get("fallback").unwrap_or(Json::null()),
      )
      self_l.or_else(() => fb_l)
    }
    "catchAll" => {
      let self_l = oly_layer(
        env,
        shared_specs,
        o.get("self").unwrap_or(Json::null()),
      )
      let fb_l = oly_layer(
        env,
        shared_specs,
        o.get("fallback").unwrap_or(Json::null()),
      )
      self_l.catch_all(e => {
        env.log.push(Json::string("caught:\{e}"))
        fb_l
      })
    }
    "retry" => {
      let inner = oly_layer(
        env,
        shared_specs,
        o.get("l").unwrap_or(Json::null()),
      )
      let times = match o.get("times") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      inner.retry(@Schedule.StepSchedule::recurs(times))
    }
    "updateService" => {
      let inner = oly_layer(
        env,
        shared_specs,
        o.get("l").unwrap_or(Json::null()),
      )
      let name = oly_str(node, "name")
      let suffix = oly_str(node, "suffix")
      let tag = oly_tag(env, name)
      inner.update_service(tag, v => {
        match v {
          String(s) => Json::string(s + suffix)
          _ => v
        }
      })
    }
    t => fail("layer oracle: unknown node \{t}")
  }
}

///|
fn oly_services(env : OlyEnv, ctx : @Layer.Context) -> Json {
  Json::array(
    ctx
    .service_names()
    .map(name => {
      Json::array([
        Json::string(name),
        ctx.get(oly_tag(env, name)).unwrap_or(Json::null()),
      ])
    }),
  )
}

///|
async fn oly_graph(input : Json) -> Json {
  guard input is Object(spec) && spec.get("layer") is Some(root) else {
    fail("layer oracle: bad graph")
  }
  let shared_specs : Map[String, Json] = match spec.get("shared") {
    Some(Object(m)) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        out[k] = v
      }
      out
    }
    _ => Map([])
  }
  let env : OlyEnv = { tags: Map([]), log: [], shared: Map([]), }
  let layer = oly_layer(env, shared_specs, root)
  let scope = @Async.AsyncScope::new()
  let exit = layer.build_scoped(scope)
  env.log.push(Json::string("closing"))
  ignore(scope.close_sequential(Succeeded, 5000))
  match exit {
    ExitSuccess(ctx) =>
      { "log": Json::array(env.log), "services": oly_services(env, ctx) }
    ExitFailure(cause) =>
      {
        "log": Json::array(env.log),
        "err": match cause.find_fail() {
          Some(e) => Json::string(e)
          None => Json::null()
        },
      }
  }
}

///|
fn oly_context(input : Json) -> Json raise {
  guard input is Object(spec) else { fail("layer oracle: bad context case") }
  let env : OlyEnv = { tags: Map([]), log: [], shared: Map([]), }
  let build = fn(pairs : Json?) -> @Layer.Context raise {
    let mut ctx = @Layer.Context::empty()
    guard pairs is Some(Array(ps)) else { return ctx }
    for p in ps {
      guard p is Array([String(k), v]) else { fail("layer oracle: bad pair") }
      ctx = ctx.add(oly_tag(env, k), v)
    }
    ctx
  }
  let mut ctx = build(spec.get("base"))
  let ids = fn(keys : Json?) { oly_strs(keys).map(k => oly_tag(env, k).id()) }
  guard spec.get("ops") is Some(Array(ops)) else { fail("layer oracle: ops") }
  for op in ops {
    guard op is Object(o) else { fail("layer oracle: bad op") }
    match oly_str(op, "t") {
      "add" =>
        ctx = ctx.add(oly_tag(env, oly_str(op, "k")), o.get("v").unwrap())
      "merge" => ctx = ctx.merge(build(o.get("with")))
      "mergeLeft" => ctx = build(o.get("with")).merge(ctx)
      "mergeAll" => {
        let all = [ctx]
        guard o.get("with") is Some(Array(ws)) else { fail("layer oracle") }
        for w in ws {
          all.push(build(Some(w)))
        }
        ctx = @Layer.Context::merge_all(all[:])
      }
      "pick" => ctx = ctx.pick(ids(o.get("keys"))[:])
      "omit" => ctx = ctx.omit(ids(o.get("keys"))[:])
      t => fail("layer oracle: unknown op \{t}")
    }
  }
  let got = oly_strs(spec.get("get")).map(k => {
    ctx.get(oly_tag(env, k)).unwrap_or(Json::null())
  })
  { "services": oly_services(env, ctx), "get": Json::array(got) }
}

///|
async test "oracle: Layer and Context match Effect" {
  let results : Map[String, Json] = Map([])
  guard @json.parse(oracle_layer_fixture) is Object(top) &&
    top.get("cases") is Some(Array(cases)) else {
    fail("layer oracle: malformed fixture")
  }
  for case in cases {
    guard case is Object(c) &&
      c.get("id") is Some(String(id)) &&
      c.get("op") is Some(String(op)) &&
      c.get("in") is Some(input) else {
      fail("layer oracle: malformed case")
    }
    results[id] = try {
      if op == "graph" {
        oly_graph(input)
      } else if op == "layermap" {
        olm_layermap(input)
      } else if op == "layerref" {
        olr_layerref(input)
      } else if op == "runtime" {
        olm_runtime(input)
      } else {
        oly_context(input)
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
  oracle_check("layer", oracle_layer_fixture, oracle_layer_allowlist, (_, input) => {
    results
    .get(ids.get(input.stringify()).unwrap_or(""))
    .unwrap_or(Json::null())
  })
}
