///|
/// Differential oracle tests for Redis against live Effect 4.2.0 Redis stores.

///|
priv struct RecordedCall {
  cmd : String
  args : Array[String]
}

///|
fn redis_oracle_recode(value : @Redis.RedisValue) -> Bytes {
  match value {
    Simple(s) => @utf8.encode("+" + s + "\r\n")
    Error(s) => @utf8.encode("-" + s + "\r\n")
    Integer(n) => @utf8.encode(":" + n.to_string() + "\r\n")
    Null => @utf8.encode("$-1\r\n")
    Bulk(b) => {
      let buf = @buffer.Buffer()
      buf.write_string_utf8("$" + b.length().to_string() + "\r\n")
      buf.write_bytesview(b)
      buf.write_string_utf8("\r\n")
      buf.to_bytes()
    }
    Array(items) => {
      let buf = @buffer.Buffer()
      buf.write_string_utf8("*" + items.length().to_string() + "\r\n")
      for item in items {
        buf.write_bytesview(redis_oracle_recode(item))
      }
      buf.to_bytes()
    }
  }
}

///|
fn redis_oracle_parse_cmd(
  reader : @Redis.RespReader,
) -> Array[String]? raise @Redis.RedisError {
  match reader.next() {
    None => None
    Some(Array(items)) => {
      let out : Array[String] = []
      for item in items {
        match item {
          Bulk(b) => out.push(@utf8.decode(b) catch { _ => "" })
          Simple(s) => out.push(s)
          Integer(n) => out.push(n.to_string())
          _ => ()
        }
      }
      Some(out)
    }
    Some(_) => None
  }
}

///|
fn redis_oracle_json_to_val(j : Json) -> @Redis.RedisValue {
  match j {
    Null => Null
    String(s) => Bulk(@utf8.encode(s))
    Number(n, ..) => Integer(n.to_int64())
    True => Integer(1L)
    False => Integer(0L)
    Array(xs) => Array(xs.map(redis_oracle_json_to_val))
    Object(_) => Bulk(@utf8.encode(j.stringify()))
  }
}

///|
fn redis_oracle_norm_calls(calls : Array[RecordedCall]) -> Json {
  let sha_map : Map[String, String] = Map([])
  let out : Array[Json] = []
  for c in calls {
    if c.cmd == "SCRIPT" && c.args.length() >= 2 && c.args[0] == "LOAD" {
      let raw_sha = @Redis.lua_sha1(c.args[1])
      let trim_sha = @Redis.lua_sha1(c.args[1].trim().to_owned())
      sha_map[raw_sha] = trim_sha
      out.push({
        "cmd": "SCRIPT",
        "args": Json::array([Json::string("LOAD"), Json::string(trim_sha)]),
      })
    } else if c.cmd == "EVALSHA" && c.args.length() >= 1 {
      let mapped = sha_map.get(c.args[0]).unwrap_or(c.args[0])
      let args : Array[Json] = [Json::string(mapped)]
      for i in 1..<c.args.length() {
        args.push(Json::string(c.args[i]))
      }
      out.push({ "cmd": "EVALSHA", "args": Json::array(args) })
    } else {
      out.push({
        "cmd": Json::string(c.cmd),
        "args": Json::array(c.args.map(Json::string)),
      })
    }
  }
  Json::array(out)
}

///|
async fn redis_oracle_with_fake(
  responder : (String, Array[String]) -> @Redis.RedisValue,
  body : async (@Redis.Redis, Array[RecordedCall]) -> Json,
) -> Json {
  let calls : Array[RecordedCall] = []
  let mut result : Json = Json::null()
  @async.with_task_group(group => {
    let transport : @Redis.RedisTransport = _cfg => {
      let (client_sock, server_sock) = @Net.Socket::pair()
      group.spawn_bg(no_wait=true, () => {
        let reader = @Redis.RespReader::new()
        while !server_sock.is_closed() {
          match server_sock.read() {
            Success(None) => break
            Success(Some(chunk)) => {
              reader.feed(chunk)
              while true {
                let parsed = redis_oracle_parse_cmd(reader) catch { _ => break }
                match parsed {
                  None => break
                  Some(parts) => {
                    if parts.is_empty() {
                      continue
                    }
                    let cmd = parts[0]
                    let args : Array[String] = []
                    for i in 1..<parts.length() {
                      args.push(parts[i])
                    }
                    calls.push({ cmd, args, })
                    let reply = if cmd == "SCRIPT" &&
                      args.length() >= 2 &&
                      args[0] == "LOAD" {
                      @Redis.RedisValue::Bulk(
                        @utf8.encode(@Redis.lua_sha1(args[1])),
                      )
                    } else {
                      responder(cmd, args)
                    }
                    ignore(server_sock.write(redis_oracle_recode(reply)))
                  }
                }
              }
            }
            _ => break
          }
        }
        server_sock.close()
      })
      Success(client_sock)
    }
    let redis = @Redis.Redis::make(
      @Redis.RedisConfig::make(min_connections=0, max_connections=2),
      transport~,
    )
    result = body(redis, calls)
    redis.close()
  })
  result
}

///|
fn redis_jstr(m : Map[String, Json], k : String) -> String raise {
  match m.get(k) {
    Some(String(s)) => s
    _ => fail("expected string " + k)
  }
}

///|
fn redis_jint(m : Map[String, Json], k : String) -> Int64 raise {
  match m.get(k) {
    Some(Number(n, ..)) => n.to_int64()
    _ => fail("expected int " + k)
  }
}

///|
fn redis_jnum(m : Map[String, Json], k : String) -> Double raise {
  match m.get(k) {
    Some(Number(n, ..)) => n
    _ => fail("expected number " + k)
  }
}

///|
fn redis_jbool(m : Map[String, Json], k : String) -> Bool raise {
  match m.get(k) {
    Some(True) => true
    Some(False) => false
    _ => fail("expected bool " + k)
  }
}

///|
fn redis_norm_val(v : @Redis.RedisValue) -> Json {
  match v {
    Simple(s) => { "kind": "Simple", "v": Json::string(s) }
    Error(s) => { "kind": "Error", "v": Json::string(s) }
    Integer(n) => { "kind": "Integer", "v": Json::string(n.to_string()) }
    Null => { "kind": "Null" }
    Bulk(b) =>
      { "kind": "Bulk", "v": Json::string(@utf8.decode(b) catch { _ => "" }) }
    Array(items) =>
      { "kind": "Array", "v": Json::array(items.map(redis_norm_val)) }
  }
}

///|
fn redis_raw_persistable() -> @Persistence.Persistable[String, Json, String] {
  @Persistence.Persistable::make(
    primary_key=k => k,
    encode_success=j => j.stringify(),
    decode_success=raw => {
      let j = @json.parse(raw) catch { e => return Err(@debug.to_string(e)) }
      Ok(j)
    },
    encode_error=e => e,
    decode_error=raw => Ok(raw),
  )
}

///|
async fn redis_run_case(op : String, input : Json) -> Json {
  guard input is Object(m) else { fail("expected object input") }
  match op {
    "eval_cached" => {
      let lua = redis_jstr(m, "lua")
      let k1 = redis_jstr(m, "k1")
      let a1 = redis_jstr(m, "a1")
      let k2 = redis_jstr(m, "k2")
      let a2 = redis_jstr(m, "a2")
      let script = @Redis.redis_script(lua, number_of_keys=1)
      redis_oracle_with_fake((_cmd, _args) => Bulk(@utf8.encode("val1")), (
        redis,
        calls,
      ) => {
        let r1 = match redis.eval(script, keys=[k1], args=[a1]) {
          Success(v) => v.as_string().unwrap_or("")
          _ => ""
        }
        let r2 = match redis.eval(script, keys=[k2], args=[a2]) {
          Success(v) => v.as_string().unwrap_or("")
          _ => ""
        }
        {
          "r1": Json::string(r1),
          "r2": Json::string(r2),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "eval_noscript" => {
      let lua = redis_jstr(m, "lua")
      let k1 = redis_jstr(m, "k1")
      let script = @Redis.redis_script(lua, number_of_keys=1)
      let mut eval_count = 0
      redis_oracle_with_fake(
        (cmd, _args) => {
          if cmd == "EVALSHA" {
            eval_count += 1
            if eval_count == 1 {
              Error("NOSCRIPT No matching script. Please use EVAL.")
            } else {
              Integer(42L)
            }
          } else {
            Simple("OK")
          }
        },
        (redis, calls) => {
          let r = match redis.eval(script, keys=[k1]) {
            Success(v) => v.as_integer().unwrap_or(0L)
            _ => 0L
          }
          {
            "result": Json::number(r.to_double()),
            "calls": redis_oracle_norm_calls(calls),
          }
        },
      )
    }
    "persistence_escaping" => {
      let store_id = redis_jstr(m, "storeId")
      let key = redis_jstr(m, "key")
      let clock : @Concurrent.Clock = {
        now_ms: () => 1000L,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake(
        (cmd, _args) => {
          if cmd == "GET" {
            Bulk(@utf8.encode("{\"ok\":1}"))
          } else if cmd == "KEYS" {
            Array([])
          } else {
            Simple("OK")
          }
        },
        (redis, calls) => {
          let rp = @Redis.ResultPersistenceRedis::from_redis(
            redis,
            clock=Some(clock),
          )
          let store = rp.make_store(
            store_id~,
            persistable=redis_raw_persistable(),
          )
          ignore(store.get(key))
          ignore(store.clear())
          { "calls": redis_oracle_norm_calls(calls) }
        },
      )
    }
    "persistence_lifecycle" => {
      let store_id = redis_jstr(m, "storeId")
      let clock : @Concurrent.Clock = {
        now_ms: () => 10000L,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake(
        (cmd, _args) => {
          if cmd == "GET" {
            Bulk(@utf8.encode("{\"hello\":\"world\"}"))
          } else if cmd == "mget" {
            Array([Bulk(@utf8.encode("1")), Null])
          } else if cmd == "KEYS" {
            Array([Bulk(@utf8.encode("s1:a")), Bulk(@utf8.encode("s1:b"))])
          } else if cmd == "DEL" {
            Integer(1L)
          } else {
            Simple("OK")
          }
        },
        (redis, calls) => {
          let rp = @Redis.ResultPersistenceRedis::from_redis(
            redis,
            clock=Some(clock),
          )
          let store = rp.make_store(
            store_id~,
            persistable=redis_raw_persistable(),
            time_to_live=(_ex, k) => {
              if k == "b" {
                @Concurrent.Duration::millis(1500L)
              } else {
                @Concurrent.Duration::Infinity
              }
            },
          )
          ignore(store.get("k1"))
          ignore(store.get_many(["k1", "k2"]))
          ignore(
            store.set(
              "k1",
              @Concurrent.Exit::succeed({ "a": 1 }),
              ttl=@Concurrent.Duration::Infinity,
            ),
          )
          ignore(
            store.set(
              "k2",
              @Concurrent.Exit::succeed({ "b": 2 }),
              ttl=@Concurrent.Duration::seconds(5L),
            ),
          )
          ignore(
            store.set_many([
              ("a", @Concurrent.Exit::succeed(Json::number(1.0))),
              ("b", @Concurrent.Exit::succeed(Json::number(2.0))),
              ("a", @Concurrent.Exit::succeed(Json::number(3.0))),
            ]),
          )
          ignore(store.remove("k1"))
          ignore(store.clear())
          { "calls": redis_oracle_norm_calls(calls) }
        },
      )
    }
    "rl_fixed_window" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let refill_ms = redis_jint(m, "refillMs")
      let limit = redis_jnum(m, "limit")
      redis_oracle_with_fake(
        (_cmd, _args) => Array([Integer(3L), Integer(9500L)]),
        (redis, calls) => {
          let store = @Redis.RateLimiterRedis::make_store_redis(redis, prefix~)
          let (count, ttl_ms) = match
            store.fixed_window(
              key~,
              tokens~,
              refill_rate=@Concurrent.Duration::millis(refill_ms),
              limit~,
            ) {
            Success(p) => p
            _ => (0.0, 0L)
          }
          {
            "count": Json::number(count),
            "ttlMs": Json::number(ttl_ms.to_double()),
            "calls": redis_oracle_norm_calls(calls),
          }
        },
      )
    }
    "rl_token_bucket" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let refill_ms = redis_jint(m, "refillMs")
      let limit = redis_jnum(m, "limit")
      let now_ms = redis_jint(m, "nowMs")
      let allow_overflow = redis_jbool(m, "allowOverflow")
      let clock : @Concurrent.Clock = {
        now_ms: () => now_ms,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake(
        (_cmd, _args) => Array([Integer(7L), Integer(250L)]),
        (redis, calls) => {
          let store = @Redis.RateLimiterRedis::make_store_redis(
            redis,
            prefix~,
            clock=Some(clock),
          )
          let (remaining, elapsed) = match
            store.token_bucket(
              key~,
              tokens~,
              limit~,
              refill_rate=@Concurrent.Duration::millis(refill_ms),
              allow_overflow~,
            ) {
            Success(p) => p
            _ => (0.0, 0.0)
          }
          {
            "remaining": Json::number(remaining),
            "elapsed": Json::number(elapsed),
            "calls": redis_oracle_norm_calls(calls),
          }
        },
      )
    }
    "rl_adaptive_consume" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let fallback_ms = redis_jint(m, "fallbackMs")
      redis_oracle_with_fake(
        (_cmd, _args) => {
          Array([Integer(120L), Integer(4L), Bulk(@utf8.encode("learning"))])
        },
        (redis, calls) => {
          let store = @Redis.RateLimiterRedis::make_store_redis(redis, prefix~)
          let res = match
            store.adaptive_consume(
              key~,
              tokens~,
              fallback_window=@Concurrent.Duration::millis(fallback_ms),
            ) {
            Success(r) => r
            _ => fail("adaptive_consume failed")
          }
          let phase = match res.phase {
            Cooldown => "cooldown"
            Learning => "learning"
            Learned => "learned"
            Inactive => "inactive"
          }
          {
            "delayMs": Json::number(res.delay.to_millis_f64()),
            "epoch": Json::number(res.epoch.to_double()),
            "phase": Json::string(phase),
            "calls": redis_oracle_norm_calls(calls),
          }
        },
      )
    }
    "rl_adaptive_feedback" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let epoch = redis_jint(m, "epoch").to_int()
      let tokens = redis_jnum(m, "tokens")
      let retry_after_ms = redis_jint(m, "retryAfterMs")
      redis_oracle_with_fake((_cmd, _args) => Simple("OK"), (redis, calls) => {
        let store = @Redis.RateLimiterRedis::make_store_redis(redis, prefix~)
        ignore(
          store.adaptive_feedback(
            key~,
            epoch~,
            tokens~,
            status=429,
            retry_after=@Concurrent.Duration::millis(retry_after_ms),
          ),
        )
        ignore(
          store.adaptive_feedback(
            key~,
            epoch~,
            tokens~,
            status=200,
            retry_after=@Concurrent.Duration::millis(retry_after_ms),
          ),
        )
        { "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "cb_state" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let reply = redis_oracle_json_to_val(
        m.get("reply").unwrap_or(Json::null()),
      )
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.CircuitBreakerRedis::make_store_redis(redis, prefix~)
        let st = match store.state(key) {
          Success(s) => s
          _ => fail("cb state failed")
        }
        let norm : Json = match st {
          Closed => { "tag": "Closed" }
          Open(retry_after_ms~, consecutive_openings~) =>
            {
              "tag": "Open",
              "retryAfterMs": Json::number(retry_after_ms.to_double()),
              "openings": Json::number(consecutive_openings.to_double()),
            }
          HalfOpen(probing~, consecutive_openings~) =>
            {
              "tag": "HalfOpen",
              "probing": Json::boolean(probing),
              "openings": Json::number(consecutive_openings.to_double()),
            }
        }
        { "state": norm, "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "cb_admit" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let reply = redis_oracle_json_to_val(
        m.get("reply").unwrap_or(Json::null()),
      )
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.CircuitBreakerRedis::make_store_redis(
          redis,
          prefix~,
          probe_lease=@Concurrent.Duration::seconds(10L),
          idle_time_to_live=@Concurrent.Duration::seconds(3600L),
        )
        let result : Json = match store.admit(key) {
          Success(adm) =>
            {
              "ok": true,
              "generation": Json::string(adm.generation),
              "probe": Json::boolean(adm.probe),
              "openings": Json::number(adm.consecutive_openings.to_double()),
              "moved": Json::boolean(adm.moved_to_half_open),
            }
          Failure(e) => {
            let msg = e.message()
            let reason = if msg.contains("CircuitOpen") {
              "CircuitOpen"
            } else if msg.contains("CircuitHalfOpen") {
              "CircuitHalfOpen"
            } else {
              "err"
            }
            { "ok": false, "reason": Json::string(reason) }
          }
          _ => { "ok": false, "reason": "err" }
        }
        { "result": result, "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "cb_record" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let generation = redis_jstr(m, "generation")
      let outcome_str = redis_jstr(m, "outcome")
      let open_for_ms = redis_jint(m, "openForMs")
      let reply = redis_oracle_json_to_val(
        m.get("reply").unwrap_or(Json::null()),
      )
      let outcome : @Resilience.BreakerOutcome = match outcome_str {
        "Success" => RecordSuccess
        "Ignored" => RecordIgnored
        _ => RecordFailure(retry_after_ms=None)
      }
      let policy : @Resilience.BreakerTripPolicy = match m.get("tripPolicy") {
        Some(Object(pm)) =>
          match pm.get("_tag") {
            Some(String("Consecutive")) =>
              Consecutive(redis_jint(pm, "failures").to_int())
            _ =>
              FailureRate(
                threshold=redis_jnum(pm, "threshold"),
                size=redis_jint(pm, "size").to_int(),
                minimum_calls=redis_jint(pm, "minimumCalls").to_int(),
              )
          }
        _ => Consecutive(1)
      }
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.CircuitBreakerRedis::make_store_redis(redis, prefix~)
        let tr = match
          store.record(
            key~,
            generation~,
            outcome~,
            trip_policy=policy,
            open_for=@Concurrent.Duration::millis(open_for_ms),
          ) {
          Success(t) => t
          _ => fail("cb record failed")
        }
        let norm_tr = match tr {
          None => "None"
          ClosedToOpen(consecutive_openings~) =>
            "ClosedToOpen:" + consecutive_openings.to_string()
          HalfOpenToOpen(consecutive_openings~) =>
            "HalfOpenToOpen:" + consecutive_openings.to_string()
          HalfOpenToClosed => "HalfOpenToClosed"
        }
        {
          "transition": Json::string(norm_tr),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "pq_offer" => {
      let prefix = redis_jstr(m, "prefix")
      let name = redis_jstr(m, "name")
      let id1 = redis_jstr(m, "id1")
      let id2 = redis_jstr(m, "id2")
      let delay_ms = redis_jint(m, "delayMs")
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      redis_oracle_with_fake((_cmd, _args) => Integer(1L), (redis, calls) => {
        let store = @Redis.PersistedQueueRedis::make_store_redis(
          redis,
          prefix~,
          clock=Some(clock),
        )
        ignore(
          store.offer({
            name,
            id: id1,
            element: "{\"task\":\"send\"}",
            is_custom_id: true,
            delay: None,
            deduplicate: @Persistence.PersistedQueueDeduplicate::UntilRemoved,
          }),
        )
        ignore(
          store.offer({
            name,
            id: id2,
            element: "{\"task\":\"later\"}",
            is_custom_id: true,
            delay: Some(@Concurrent.Duration::millis(delay_ms)),
            deduplicate: @Persistence.PersistedQueueDeduplicate::UntilRemoved,
          }),
        )
        { "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "cb_renew" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let generation = redis_jstr(m, "generation")
      let lease_ms = redis_jint(m, "leaseMs")
      let idle_ms = redis_jint(m, "idleMs")
      let reply = redis_oracle_json_to_val(
        m.get("reply").unwrap_or(Json::null()),
      )
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.CircuitBreakerRedis::make_store_redis(
          redis,
          prefix~,
          probe_lease=@Concurrent.Duration::millis(lease_ms),
          idle_time_to_live=@Concurrent.Duration::millis(idle_ms),
        )
        let renewed = match store.renew(key~, generation~) {
          Success(b) => b
          _ => false
        }
        {
          "renewed": Json::boolean(renewed),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "pq_offer_until_executed" => {
      let prefix = redis_jstr(m, "prefix")
      let name = redis_jstr(m, "name")
      let id = redis_jstr(m, "id")
      let element = redis_jstr(m, "element")
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      redis_oracle_with_fake((_cmd, _args) => Integer(1L), (redis, calls) => {
        let store = @Redis.PersistedQueueRedis::make_store_redis(
          redis,
          prefix~,
          clock=Some(clock),
        )
        ignore(
          store.offer({
            name,
            id,
            element,
            is_custom_id: true,
            delay: None,
            deduplicate: @Persistence.PersistedQueueDeduplicate::UntilExecuted,
          }),
        )
        { "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "resp_encode" => {
      guard m.get("args") is Some(Array(xs)) else { fail("missing args") }
      let parts : Array[String] = []
      for x in xs {
        guard x is String(s) else { fail("bad arg") }
        parts.push(s)
      }
      let wire = @utf8.decode(@Redis.encode_command(parts[:])) catch { _ => "" }
      { "wire": Json::string(wire) }
    }
    "resp_decode" => {
      guard m.get("chunks") is Some(Array(chunks)) else {
        fail("missing chunks")
      }
      let reader = @Redis.RespReader::new()
      let mut got : @Redis.RedisValue? = None
      for c in chunks {
        guard c is String(s) else { fail("bad chunk") }
        reader.feed(@utf8.encode(s))
        match reader.next() {
          Some(v) => got = Some(v)
          None => ()
        }
      }
      match got {
        Some(v) => redis_norm_val(v)
        None => { "kind": "Missing" }
      }
    }
    _ =>
      if op.has_prefix("w27_") {
        redis_wave27_case(op, m)
      } else if op.has_prefix("w22_") {
        redis_wave22_case(op, m)
      } else {
        redis_wave20_case(op, m)
      }
  }
}

///|
async test "oracle: redis" {
  let doc = @json.parse(oracle_redis_fixture)
  guard doc is Object(top) && top.get("cases") is Some(Array(cases)) else {
    fail("oracle redis: malformed fixture")
  }
  let recorded : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(cm) && cm.get("op") is Some(String(op)) else {
      fail("oracle redis: malformed case")
    }
    let inp = cm.get("in").unwrap_or(Json::null())
    let key = op + ":" + inp.stringify()
    recorded[key] = redis_run_case(op, inp)
  }
  oracle_check("redis", oracle_redis_fixture, oracle_redis_allowlist, (op, inp) => {
    let key = op + ":" + inp.stringify()
    recorded.get(key).unwrap_or(Json::string("missing " + key))
  })
}
