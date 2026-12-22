///|
// Wave 22 deep differential oracle replay for Redis.eval, Persistence,
// RateLimiter, CircuitBreaker, PersistedQueue, and RESP2 codec errors.

///|
fn w22_parse_i64(s : String) -> Int64 {
  match (@json.parse(s) catch { _ => Json::null() }) {
    Number(n, ..) => n.to_int64()
    _ => 0L
  }
}

///|
fn w22_decode_typed_reply(j : Json) -> @Redis.RedisValue {
  match j {
    Object(m) =>
      match m.get("kind") {
        Some(String("Null")) => Null
        Some(String("Simple")) =>
          Simple(
            match m.get("v") {
              Some(String(s)) => s
              _ => ""
            },
          )
        Some(String("Error")) =>
          Error(
            match m.get("v") {
              Some(String(s)) => s
              _ => ""
            },
          )
        Some(String("Integer")) =>
          Integer(
            match m.get("v") {
              Some(String(s)) => w22_parse_i64(s)
              _ => 0L
            },
          )
        Some(String("Bulk")) =>
          Bulk(
            @utf8.encode(
              match m.get("v") {
                Some(String(s)) => s
                _ => ""
              },
            ),
          )
        Some(String("Array")) =>
          match m.get("v") {
            Some(Array(xs)) => Array(xs.map(w22_decode_typed_reply))
            _ => Array([])
          }
        _ => Null
      }
    _ => redis_oracle_json_to_val(j)
  }
}

///|
fn w22_str_array(m : Map[String, Json], k : String) -> Array[String] {
  match m.get(k) {
    Some(Array(xs)) => {
      let out : Array[String] = []
      for x in xs {
        if x is String(s) {
          out.push(s)
        }
      }
      out
    }
    _ => []
  }
}

///|
async fn redis_wave22_case(op : String, m : Map[String, Json]) -> Json {
  match op {
    "w22_eval" => {
      let variant = redis_jstr(m, "variant")
      match variant {
        "zero_keys" => {
          let lua = redis_jstr(m, "lua")
          let args = w22_str_array(m, "args")
          let reply = w22_decode_typed_reply(
            m.get("reply").unwrap_or(Json::null()),
          )
          let script = @Redis.redis_script(lua, number_of_keys=0)
          redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
            let (ok, value) = match redis.eval(script, args=args[:]) {
              Success(v) => (true, v.as_string().unwrap_or(""))
              _ => (false, "")
            }
            {
              "ok": Json::boolean(ok),
              "value": Json::string(value),
              "calls": redis_oracle_norm_calls(calls),
            }
          })
        }
        "multi_keys" => {
          let lua = redis_jstr(m, "lua")
          let keys = w22_str_array(m, "keys")
          let args = w22_str_array(m, "args")
          let reply = w22_decode_typed_reply(
            m.get("reply").unwrap_or(Json::null()),
          )
          let script = @Redis.redis_script(lua, number_of_keys=keys.length())
          redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
            let (ok, value) = match
              redis.eval(script, keys=keys[:], args=args[:]) {
              Success(Integer(n)) => (true, n.to_string())
              Success(v) => (true, v.as_string().unwrap_or(""))
              _ => (false, "")
            }
            {
              "ok": Json::boolean(ok),
              "value": Json::string(value),
              "calls": redis_oracle_norm_calls(calls),
            }
          })
        }
        "dynamic_keys" => {
          let lua = redis_jstr(m, "lua")
          let script = @Redis.redis_script_with(lua, (ks, _as) => ks.length())
          redis_oracle_with_fake((_cmd, _args) => Integer(2L), (redis, calls) => {
            let r1 = match redis.eval(script, keys=["ka", "kb"], args=["v1"]) {
              Success(Integer(n)) => n.to_string()
              _ => ""
            }
            let r2 = match redis.eval(script, keys=["kc"], args=["v2", "v3"]) {
              Success(Integer(n)) => n.to_string()
              _ => ""
            }
            {
              "r1": Json::string(r1),
              "r2": Json::string(r2),
              "calls": redis_oracle_norm_calls(calls),
            }
          })
        }
        "non_noscript_error" => {
          let lua = redis_jstr(m, "lua")
          let key = redis_jstr(m, "key")
          let err = redis_jstr(m, "err")
          let script = @Redis.redis_script(lua, number_of_keys=1)
          redis_oracle_with_fake(
            (cmd, _args) => {
              if cmd == "EVALSHA" {
                Error(err)
              } else {
                Simple("OK")
              }
            },
            (redis, calls) => {
              let ok = match redis.eval(script, keys=[key]) {
                Success(_) => true
                _ => false
              }
              {
                "ok": Json::boolean(ok),
                "calls": redis_oracle_norm_calls(calls),
              }
            },
          )
        }
        "two_scripts_cached" => {
          let lua1 = redis_jstr(m, "lua1")
          let lua2 = redis_jstr(m, "lua2")
          let s1 = @Redis.redis_script(lua1, number_of_keys=1)
          let s2 = @Redis.redis_script(lua2, number_of_keys=1)
          redis_oracle_with_fake(
            (cmd, args) => {
              if cmd == "EVALSHA" && args.length() >= 3 {
                Bulk(@utf8.encode("ok:" + args[2]))
              } else {
                Simple("OK")
              }
            },
            (redis, calls) => {
              let r1 = match redis.eval(s1, keys=["a"]) {
                Success(v) => v.as_string().unwrap_or("")
                _ => ""
              }
              let r2 = match redis.eval(s2, keys=["b"]) {
                Success(v) => v.as_string().unwrap_or("")
                _ => ""
              }
              let r3 = match redis.eval(s1, keys=["c"]) {
                Success(v) => v.as_string().unwrap_or("")
                _ => ""
              }
              let r4 = match redis.eval(s2, keys=["d"]) {
                Success(v) => v.as_string().unwrap_or("")
                _ => ""
              }
              {
                "results": Json::array([
                  Json::string(r1),
                  Json::string(r2),
                  Json::string(r3),
                  Json::string(r4),
                ]),
                "calls": redis_oracle_norm_calls(calls),
              }
            },
          )
        }
        "noscript_twice" => {
          let lua = redis_jstr(m, "lua")
          let script = @Redis.redis_script(lua, number_of_keys=1)
          let mut n = 0
          redis_oracle_with_fake(
            (cmd, _args) => {
              if cmd == "EVALSHA" {
                n += 1
                if n == 1 || n == 3 {
                  Error("NOSCRIPT No matching script. Please use EVAL.")
                } else {
                  Bulk(@utf8.encode("hit-" + n.to_string()))
                }
              } else {
                Simple("OK")
              }
            },
            (redis, calls) => {
              let r1 = match redis.eval(script, keys=["k1"]) {
                Success(v) => v.as_string().unwrap_or("")
                _ => ""
              }
              let r2 = match redis.eval(script, keys=["k2"]) {
                Success(v) => v.as_string().unwrap_or("")
                _ => ""
              }
              {
                "r1": Json::string(r1),
                "r2": Json::string(r2),
                "calls": redis_oracle_norm_calls(calls),
              }
            },
          )
        }
        "load_error" => {
          let lua = redis_jstr(m, "lua")
          let script = @Redis.redis_script(lua, number_of_keys=1)
          let calls : Array[RecordedCall] = []
          let mut out : Json = Json::null()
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
                        let parsed = redis_oracle_parse_cmd(reader) catch {
                          _ => break
                        }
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
                            ignore(
                              server_sock.write(
                                @utf8.encode("-ERR syntax error\r\n"),
                              ),
                            )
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
            let ok = match redis.eval(script, keys=["k1"]) {
              Success(_) => true
              _ => false
            }
            redis.close()
            out = {
              "ok": Json::boolean(ok),
              "calls": redis_oracle_norm_calls(calls),
            }
          })
          out
        }
        "reply" => {
          let lua = redis_jstr(m, "lua")
          let key = redis_jstr(m, "key")
          let reply = w22_decode_typed_reply(
            m.get("reply").unwrap_or(Json::null()),
          )
          let script = @Redis.redis_script(lua, number_of_keys=1)
          redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
            let v = match redis.eval(script, keys=[key]) {
              Success(x) => redis_norm_val(x)
              _ => { "kind": "Error" }
            }
            { "value": v, "calls": redis_oracle_norm_calls(calls) }
          })
        }
        _ => fail("unknown w22_eval variant: " + variant)
      }
    }
    "w22_persistence_ns" => {
      let store_id = redis_jstr(m, "storeId")
      let key = redis_jstr(m, "key")
      let clock : @Concurrent.Clock = {
        now_ms: () => 10000L,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake(
        (cmd, _args) => if cmd == "KEYS" { Array([]) } else { Simple("OK") },
        (redis, calls) => {
          let rp = @Redis.ResultPersistenceRedis::from_redis(
            redis,
            clock=Some(clock),
          )
          let store : @Persistence.ResultPersistenceStore[String, Json, String] = rp.make_store(
            store_id~,
            persistable=redis_raw_persistable(),
          )
          ignore(store.set(key, redis_exit_json(Json::string("v"))))
          ignore(store.clear())
          { "calls": redis_oracle_norm_calls(calls) }
        },
      )
    }
    "w22_persistence_ttl" => {
      let store_id = redis_jstr(m, "storeId")
      let key = redis_jstr(m, "key")
      let raw_val = redis_jstr(m, "value")
      let ttl : @Concurrent.Duration = match m.get("ttlMs") {
        Some(Number(n, ..)) => @Concurrent.Duration::millis(n.to_int64())
        _ => @Concurrent.Duration::Infinity
      }
      let clock : @Concurrent.Clock = {
        now_ms: () => 10000L,
        advance_ms: _ => (),
      }
      let inner = match @json.parse(raw_val) {
        Object(vm) =>
          match vm.get("value") {
            Some(String(s)) => @json.parse(s) catch { _ => Json::string(s) }
            _ => Json::null()
          }
        _ => Json::null()
      }
      redis_oracle_with_fake((_cmd, _args) => Simple("OK"), (redis, calls) => {
        let rp = @Redis.ResultPersistenceRedis::from_redis(
          redis,
          clock=Some(clock),
        )
        let store : @Persistence.ResultPersistenceStore[String, Json, String] = rp.make_store(
          store_id~,
          persistable=redis_raw_persistable(),
          time_to_live=(_ex, _k) => ttl,
        )
        ignore(store.set(key, redis_exit_json(inner)))
        { "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "w22_persistence_set_many" => {
      let store_id = redis_jstr(m, "storeId")
      let clock : @Concurrent.Clock = {
        now_ms: () => 10000L,
        advance_ms: _ => (),
      }
      let entries : Array[(String, @Concurrent.Exit[Json, String])] = []
      let ttl_map : Map[String, @Concurrent.Duration] = Map([])
      if m.get("entries") is Some(Array(xs)) {
        for x in xs {
          if x is Array(row) && row.length() == 3 {
            let k = match row[0] {
              String(s) => s
              _ => ""
            }
            let raw_val = match row[1] {
              String(s) => s
              _ => ""
            }
            let inner = match @json.parse(raw_val) {
              Object(vm) =>
                match vm.get("value") {
                  Some(String(s)) =>
                    @json.parse(s) catch {
                      _ => Json::string(s)
                    }
                  _ => Json::null()
                }
              _ => Json::null()
            }
            if row[2] is Number(n, ..) {
              ttl_map[k] = @Concurrent.Duration::millis(n.to_int64())
            }
            entries.push((k, redis_exit_json(inner)))
          }
        }
      }
      redis_oracle_with_fake((_cmd, _args) => Simple("OK"), (redis, calls) => {
        let rp = @Redis.ResultPersistenceRedis::from_redis(
          redis,
          clock=Some(clock),
        )
        let store : @Persistence.ResultPersistenceStore[String, Json, String] = rp.make_store(
          store_id~,
          persistable=redis_raw_persistable(),
          time_to_live=(_ex, k) => {
            ttl_map.get(k).unwrap_or(@Concurrent.Duration::Infinity)
          },
        )
        ignore(store.set_many(entries))
        { "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "w22_persistence_get_many" => {
      let store_id = redis_jstr(m, "storeId")
      let clock : @Concurrent.Clock = {
        now_ms: () => 10000L,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake(
        (cmd, args) => {
          if cmd == "mget" {
            let out : Array[@Redis.RedisValue] = []
            for k in args {
              if k.has_suffix(":miss") {
                out.push(Null)
              } else {
                let obj : Json = {
                  "_tag": "Success",
                  "value": Json::string(Json::string(k).stringify()),
                }
                out.push(Bulk(@utf8.encode(obj.stringify())))
              }
            }
            Array(out)
          } else {
            Simple("OK")
          }
        },
        (redis, calls) => {
          let rp = @Redis.ResultPersistenceRedis::from_redis(
            redis,
            clock=Some(clock),
          )
          let store : @Persistence.ResultPersistenceStore[String, Json, String] = rp.make_store(
            store_id~,
            persistable=redis_raw_persistable(),
          )
          let s1 = match store.get_many(["one"]) {
            Success(xs) => xs.map(redis_show_exit)
            _ => []
          }
          let s2 = match store.get_many(["a", "b", "c"]) {
            Success(xs) => xs.map(redis_show_exit)
            _ => []
          }
          let s3 = match store.get_many(["x:miss", "y:miss"]) {
            Success(xs) => xs.map(redis_show_exit)
            _ => []
          }
          {
            "result": {
              "single": Json::array(s1),
              "hits": Json::array(s2),
              "misses": Json::array(s3),
            },
            "calls": redis_oracle_norm_calls(calls),
          }
        },
      )
    }
    "w22_rl_fixed" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let refill_ms = redis_jint(m, "refillMs")
      let limit : Double? = match m.get("limit") {
        Some(Number(n, ..)) => Some(n)
        _ => None
      }
      let reply = redis_reply_from_json(m.get("reply").unwrap_or(Json::null()))
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.RateLimiterRedis::make_store_redis(
          redis,
          prefix~,
          clock=Some(clock),
        )
        let (rem, reset) = match
          store.fixed_window(
            key~,
            tokens~,
            refill_rate=@Concurrent.Duration::millis(refill_ms),
            limit?,
          ) {
          Success(pair) => pair
          _ => (0.0, 0L)
        }
        {
          "result": Json::array([
            Json::number(rem),
            Json::number(reset.to_double()),
          ]),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "w22_rl_bucket" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let limit = redis_jnum(m, "limit")
      let refill_ms = redis_jint(m, "refillMs")
      let allow_overflow = redis_jbool(m, "allowOverflow")
      let reply = redis_reply_from_json(m.get("reply").unwrap_or(Json::null()))
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.RateLimiterRedis::make_store_redis(
          redis,
          prefix~,
          clock=Some(clock),
        )
        let (rem, reset) = match
          store.token_bucket(
            key~,
            tokens~,
            limit~,
            refill_rate=@Concurrent.Duration::millis(refill_ms),
            allow_overflow~,
          ) {
          Success(pair) => pair
          _ => (0.0, 0.0)
        }
        {
          "result": Json::array([Json::number(rem), Json::number(reset)]),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "w22_rl_adaptive_consume" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let window_ms = redis_jint(m, "windowMs")
      let reply = redis_reply_from_json(m.get("reply").unwrap_or(Json::null()))
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.RateLimiterRedis::make_store_redis(
          redis,
          prefix~,
          clock=Some(clock),
        )
        match
          store.adaptive_consume(
            key~,
            tokens~,
            fallback_window=@Concurrent.Duration::millis(window_ms),
          ) {
          Success(res) => {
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
          }
          _ =>
            { "delayMs": Json::null(), "calls": redis_oracle_norm_calls(calls) }
        }
      })
    }
    "w22_rl_adaptive_feedback" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let epoch = redis_jint(m, "epoch").to_int()
      let tokens = redis_jnum(m, "tokens")
      let status = redis_jint(m, "status").to_int()
      let retry_after : @Concurrent.Duration? = match m.get("retryAfterMs") {
        Some(Number(n, ..)) => Some(@Concurrent.Duration::millis(n.to_int64()))
        _ => None
      }
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      redis_oracle_with_fake((_cmd, _args) => Simple("OK"), (redis, calls) => {
        let store = @Redis.RateLimiterRedis::make_store_redis(
          redis,
          prefix~,
          clock=Some(clock),
        )
        ignore(
          store.adaptive_feedback(key~, epoch~, tokens~, status~, retry_after?),
        )
        { "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "w22_cb_state" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let probe_lease_ms = redis_jint(m, "probeLeaseMs")
      let idle_ttl_ms = redis_jint(m, "idleTtlMs")
      let reply = redis_oracle_json_to_val(
        m.get("reply").unwrap_or(Json::null()),
      )
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.CircuitBreakerRedis::make_store_redis(
          redis,
          prefix~,
          probe_lease=@Concurrent.Duration::millis(probe_lease_ms),
          idle_time_to_live=@Concurrent.Duration::millis(idle_ttl_ms),
        )
        let norm : Json = match store.state(key) {
          Success(Closed) => { "tag": "Closed" }
          Success(Open(retry_after_ms~, consecutive_openings~)) =>
            {
              "tag": "Open",
              "retryAfterMs": Json::number(retry_after_ms.to_double()),
              "consecutiveOpenings": Json::number(
                consecutive_openings.to_double(),
              ),
            }
          Success(HalfOpen(probing~, consecutive_openings~)) =>
            {
              "tag": "HalfOpen",
              "probing": Json::boolean(probing),
              "consecutiveOpenings": Json::number(
                consecutive_openings.to_double(),
              ),
            }
          _ => { "tag": "Error" }
        }
        { "state": norm, "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "w22_cb_admit" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let probe_lease_ms = redis_jint(m, "probeLeaseMs")
      let reply = redis_oracle_json_to_val(
        m.get("reply").unwrap_or(Json::null()),
      )
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.CircuitBreakerRedis::make_store_redis(
          redis,
          prefix~,
          probe_lease=@Concurrent.Duration::millis(probe_lease_ms),
        )
        let norm : Json = match store.admit(key) {
          Success(a) =>
            {
              "ok": true,
              "generation": Json::string(a.generation),
              "probe": Json::boolean(a.probe),
              "consecutiveOpenings": Json::number(
                a.consecutive_openings.to_double(),
              ),
              "movedToHalfOpen": Json::boolean(a.moved_to_half_open),
            }
          _ => { "ok": false }
        }
        { "result": norm, "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "w22_cb_record" => {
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
      let policy : @Resilience.BreakerTripPolicy = match m.get("policy") {
        Some(Object(pm)) =>
          match pm.get("_tag") {
            Some(String("Consecutive")) =>
              Consecutive(redis_jint(pm, "maxFailures").to_int())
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
        let norm_tr = match
          store.record(
            key~,
            generation~,
            outcome~,
            trip_policy=policy,
            open_for=@Concurrent.Duration::millis(open_for_ms),
          ) {
          Success(None) => "None"
          Success(ClosedToOpen(consecutive_openings~)) =>
            "ClosedToOpen:" + consecutive_openings.to_string()
          Success(HalfOpenToOpen(consecutive_openings~)) =>
            "HalfOpenToOpen:" + consecutive_openings.to_string()
          Success(HalfOpenToClosed) => "HalfOpenToClosed"
          _ => "Error"
        }
        {
          "transition": Json::string(norm_tr),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "w22_cb_renew" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let generation = redis_jstr(m, "generation")
      let probe_lease_ms = redis_jint(m, "probeLeaseMs")
      let reply = redis_oracle_json_to_val(
        m.get("reply").unwrap_or(Json::null()),
      )
      redis_oracle_with_fake((_cmd, _args) => reply, (redis, calls) => {
        let store = @Redis.CircuitBreakerRedis::make_store_redis(
          redis,
          prefix~,
          probe_lease=@Concurrent.Duration::millis(probe_lease_ms),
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
    "w22_pq_offer" => {
      let prefix = redis_jstr(m, "prefix")
      let name = redis_jstr(m, "name")
      let id = redis_jstr(m, "id")
      let element = redis_jstr(m, "element")
      let is_custom_id = redis_jbool(m, "isCustomId")
      let now_ms = redis_jint(m, "nowMs")
      let deduplicate : @Persistence.PersistedQueueDeduplicate = match
        m.get("deduplicate") {
        Some(String("untilExecuted")) => UntilExecuted
        _ => UntilRemoved
      }
      let delay : @Concurrent.Duration? = match m.get("delayMs") {
        Some(Number(n, ..)) => Some(@Concurrent.Duration::millis(n.to_int64()))
        _ => None
      }
      let clock : @Concurrent.Clock = {
        now_ms: () => now_ms,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake((_cmd, _args) => Integer(1L), (redis, calls) => {
        let store = @Redis.PersistedQueueRedis::make_store_redis(
          redis,
          prefix~,
          clock=Some(clock),
        )
        ignore(
          store.offer({ name, id, element, is_custom_id, delay, deduplicate, }),
        )
        { "calls": redis_norm_lock_calls(calls) }
      })
    }
    "w22_pq_take" => {
      let prefix = redis_jstr(m, "prefix")
      let name = redis_jstr(m, "name")
      let mode = redis_jstr(m, "mode")
      let max_attempts = redis_jint(m, "maxAttempts").to_int()
      let retry_ms = redis_jint(m, "retryMs")
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      let mut takes = 0
      redis_oracle_with_fake(
        (cmd, args) => {
          if cmd == "EVALSHA" && args.iter().any(a => a.contains("lock:")) {
            takes += 1
            if takes == 1 {
              let att = if mode == "fail_last" {
                max_attempts.to_string()
              } else {
                "1"
              }
              Array([
                Bulk(
                  @utf8.encode("{\"id\":\"j-1\",\"element\":\"{\\\"v\\\":1}\"}"),
                ),
                Bulk(@utf8.encode(att)),
                Bulk(@utf8.encode("lk1")),
              ])
            } else {
              Array([])
            }
          } else {
            Integer(1L)
          }
        },
        (redis, calls) => {
          let store = @Redis.PersistedQueueRedis::make_store_redis(
            redis,
            prefix~,
            clock=Some(clock),
          )
          let claim = match
            store.poll(name, max_attempts~, retry_delay=_ => {
              @Concurrent.Duration::millis(retry_ms)
            }) {
            Success(c) => c
            _ => None
          }
          let mut result : Json = { "ok": false }
          if claim is Some(c) {
            let settlement : @Persistence.PersistedQueueSettlement = match
              mode {
              "success" => Completed
              "fail_last" =>
                if c.attempts >= max_attempts {
                  DeadLettered("Error: err")
                } else {
                  Failed(
                    "Error: err",
                    delay=if retry_ms > 0L {
                      Some(@Concurrent.Duration::millis(retry_ms))
                    } else {
                      None
                    },
                  )
                }
              "fail" =>
                Failed(
                  "Error: err",
                  delay=if retry_ms > 0L {
                    Some(@Concurrent.Duration::millis(retry_ms))
                  } else {
                    None
                  },
                )
              _ => Released
            }
            ignore(c.settle(settlement))
            if mode == "success" {
              result = {
                "ok": true,
                "item": {
                  "id": Json::string(c.id),
                  "attempts": Json::number(c.attempts.to_double()),
                  "element": Json::string(c.element),
                },
              }
            }
          }
          { "result": result, "calls": redis_norm_lock_calls(calls) }
        },
      )
    }
    "w22_pq_cleanup" => {
      let prefix = redis_jstr(m, "prefix")
      let now_ms = redis_jint(m, "nowMs")
      let ttl_ms = redis_jint(m, "ttlMs")
      let failed_ttl : @Concurrent.Duration? = match m.get("failedTtlMs") {
        Some(Number(n, ..)) => Some(@Concurrent.Duration::millis(n.to_int64()))
        _ => None
      }
      let scan_pages : Map[String, (String, Array[String])] = Map([])
      if m.get("scanPages") is Some(Object(pm)) {
        for cur, val in pm {
          if val is Array(pair) && pair.length() == 2 {
            let next_cur = match pair[0] {
              String(s) => s
              _ => "0"
            }
            let ks : Array[String] = []
            if pair[1] is Array(kxs) {
              for kx in kxs {
                if kx is String(s) {
                  ks.push(s)
                }
              }
            }
            scan_pages[cur] = (next_cur, ks)
          }
        }
      }
      let clock : @Concurrent.Clock = {
        now_ms: () => now_ms,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake(
        (cmd, args) => {
          if cmd == "SCAN" && args.length() >= 3 {
            let cur = args[0]
            let pat = args[2]
            let (next_cur, ks) = scan_pages.get(cur).unwrap_or(("0", []))
            let mapped : Array[@Redis.RedisValue] = []
            for k in ks {
              let out_k = if pat.has_suffix(":failed") && k.has_suffix(":ids") {
                k[:k.length() - 4].to_owned() + ":failed"
              } else {
                k
              }
              mapped.push(Bulk(@utf8.encode(out_k)))
            }
            Array([Bulk(@utf8.encode(next_cur)), Array(mapped)])
          } else {
            Integer(1L)
          }
        },
        (redis, calls) => {
          let store = @Redis.PersistedQueueRedis::make_store_redis(
            redis,
            prefix~,
            clock=Some(clock),
          )
          ignore(
            store.cleanup(
              time_to_live=@Concurrent.Duration::millis(ttl_ms),
              failed_time_to_live?=failed_ttl,
            ),
          )
          { "calls": redis_norm_lock_calls(calls) }
        },
      )
    }
    "w22_resp_decode_err" => {
      let wire = redis_jstr(m, "wire")
      let ok = try {
        ignore(@Redis.decode_value(@utf8.encode(wire)))
        true
      } catch {
        _ => false
      }
      { "ok": Json::boolean(ok) }
    }
    _ => fail("unknown redis wave22 op: " + op)
  }
}
