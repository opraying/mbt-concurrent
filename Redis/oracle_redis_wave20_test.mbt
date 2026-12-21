///|
// Wave 20 deep oracle replay for Redis-backed persistence, rate limiter,
// circuit breaker, and persisted queue stores.

///|
fn redis_norm_lock_calls(calls : Array[RecordedCall]) -> Json {
  let normed : Array[RecordedCall] = []
  for c in calls {
    let args : Array[String] = []
    for a in c.args {
      args.push(redis_mask_lock(a))
    }
    normed.push({ cmd: c.cmd, args, })
  }
  // MoonBit refreshes active claim locks inline before each poll/settle, while
  // Effect refreshes them from a periodic fiber; drop those expireAll calls.
  let kept : Array[RecordedCall] = []
  for c in normed {
    let is_refresh = (
        c.cmd == "EVALSHA" &&
        c.args.length() >= 1 &&
        c.args[0] == redis_expire_all_sha
      ) ||
      (
        c.cmd == "SCRIPT" &&
        c.args.length() >= 2 &&
        c.args[0] == "LOAD" &&
        @Redis.lua_sha1(c.args[1].trim().to_owned()) == redis_expire_all_sha
      )
    if !is_refresh {
      kept.push(c)
    }
  }
  redis_oracle_norm_calls(kept)
}

///|
let redis_expire_all_sha : String = "6c0f9adf910a1fff951b4b2c08b7e292f574794e"

///|
fn redis_mask_lock(a : String) -> String {
  let i = a.find("lock:")
  guard i is Some(start) else { return a }
  // token shape: lock:<36-char uuid>:
  let uuid_start = start + 5
  if a.length() >= uuid_start + 37 && a[uuid_start + 36] == ':' {
    return a[:uuid_start].to_owned() +
      "<uuid>:" +
      a[uuid_start + 37:].to_owned()
  }
  a
}

///|
fn redis_reply_from_json(j : Json) -> @Redis.RedisValue {
  match j {
    Array(xs) => Array(xs.map(redis_reply_from_json))
    String(s) => Bulk(@utf8.encode(s))
    Number(n, ..) =>
      if n == n.to_int64().to_double() {
        Integer(n.to_int64())
      } else {
        Bulk(@utf8.encode(n.to_string()))
      }
    Null => Null
    _ => Null
  }
}

///|
fn redis_num_json(n : Double) -> Json {
  Json::number(n)
}

///|
fn redis_exit_json(v : Json) -> @Concurrent.Exit[Json, String] {
  @Concurrent.Exit::succeed(v)
}

///|
fn redis_show_exit(e : @Concurrent.Exit[Json, String]?) -> Json {
  match e {
    None => Json::null()
    Some(@Concurrent.Exit::ExitSuccess(v)) =>
      { "_tag": "Success", "value": Json::string(v.stringify()) }
    Some(_) => { "_tag": "Failure" }
  }
}

///|
fn redis_ok_json(failed : Bool) -> Json {
  if failed {
    { "ok": false, "tag": "PersistenceError" }
  } else {
    { "ok": true }
  }
}

///|
fn[A, E] redis_failed(o : @Concurrent.Outcome[A, E]) -> Bool {
  match o {
    Success(_) => false
    _ => true
  }
}

///|
async fn redis_wave20_case(op : String, m : Map[String, Json]) -> Json {
  match op {
    "persistence_edges" => {
      let variant = redis_jstr(m, "variant")
      let store_id = redis_jstr(m, "storeId")
      let clock : @Concurrent.Clock = {
        now_ms: () => 10000L,
        advance_ms: _ => (),
      }
      redis_dup_seen.val = false
      redis_oracle_with_fake(
        (cmd, args) => {
          if variant == "backend_errors" {
            Error("ERR backend down on " + cmd)
          } else if variant == "empty_and_missing" {
            if cmd == "mget" {
              Array([])
            } else if cmd == "DEL" {
              Integer(0L)
            } else if cmd == "KEYS" {
              Array([])
            } else if cmd == "GET" {
              Null
            } else {
              Simple("OK")
            }
          } else if cmd == "GET" {
            Bulk(
              @utf8.encode(
                "{\"_tag\":\"Success\",\"value\":\"{\\\"v\\\":\\\"got\\\"}\"}",
              ),
            )
          } else if cmd == "mget" {
            let items : Array[@Redis.RedisValue] = []
            for i in 0..<args.length() {
              if i % 2 == 0 {
                items.push(
                  Bulk(
                    @utf8.encode(
                      "{\"_tag\":\"Success\",\"value\":\"" +
                      i.to_string() +
                      "\"}",
                    ),
                  ),
                )
              } else {
                items.push(Null)
              }
            }
            Array(items)
          } else if cmd == "DEL" {
            Integer(1L)
          } else if cmd == "KEYS" {
            Array([
              Bulk(@utf8.encode("g%2A:%3F:a")),
              Bulk(@utf8.encode("g%2A:%3F:b")),
              Bulk(@utf8.encode("g%2A:%3F:c")),
            ])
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
            time_to_live=(_ex, k) => {
              if k == "dup" && redis_dup_seen.val {
                @Concurrent.Duration::millis(250L)
              } else if k == "dup" {
                redis_dup_seen.val = true
                @Concurrent.Duration::Infinity
              } else if k == "unicode-你好" {
                @Concurrent.Duration::seconds(2L)
              } else if k == "zero" {
                @Concurrent.Duration::zero()
              } else if k == "neg" {
                @Concurrent.Duration::millis(-5L)
              } else {
                @Concurrent.Duration::Infinity
              }
            },
          )
          let result : Json = if variant == "empty_and_missing" {
            ignore(store.remove("missing"))
            ignore(store.clear())
            let g = store.get("missing")
            {
              "getMissing": match g {
                Success(x) => redis_show_exit(x)
                _ => Json::string("err")
              },
            }
          } else if variant == "duplicates_ttl_unicode" {
            ignore(
              store.set_many([
                ("dup", redis_exit_json(Json::number(1.0))),
                ("dup", redis_exit_json(Json::number(2.0))),
                ("unicode-你好", @Concurrent.Exit::fail("boom")),
                ("zero", redis_exit_json(Json::number(3.0))),
                ("neg", redis_exit_json(Json::number(4.0))),
              ]),
            )
            let gm = store.get_many(["dup", "unicode-你好", "zero", "missing"])
            ignore(
              store.set(
                "frac",
                redis_exit_json(Json::number(5.5)),
                ttl=@Concurrent.Duration::millis(1500L),
              ),
            )
            let g = store.get("dup")
            ignore(store.remove("dup"))
            ignore(store.remove("dup"))
            ignore(store.clear())
            {
              "getMany": match gm {
                Success(xs) => Json::array(xs.map(redis_show_exit))
                _ => Json::string("err")
              },
              "get": match g {
                Success(x) => redis_show_exit(x)
                _ => Json::string("err")
              },
            }
          } else {
            let r : Map[String, Json] = Map([])
            r["get"] = redis_ok_json(redis_failed(store.get("k")))
            r["set"] = redis_ok_json(
              redis_failed(
                store.set(
                  "k",
                  redis_exit_json(Json::number(1.0)),
                  ttl=@Concurrent.Duration::Infinity,
                ),
              ),
            )
            r["remove"] = redis_ok_json(redis_failed(store.remove("k")))
            r["clear"] = redis_ok_json(redis_failed(store.clear()))
            r["getMany"] = redis_ok_json(redis_failed(store.get_many(["k"])))
            r["setMany"] = redis_ok_json(
              redis_failed(
                store.set_many([("k", redis_exit_json(Json::number(1.0)))]),
              ),
            )
            Json::object(r)
          }
          { "result": result, "calls": redis_oracle_norm_calls(calls) }
        },
      )
    }
    "rl_fixed_window_reply" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let refill_ms = redis_jint(m, "refillMs")
      let limit = redis_jnum(m, "limit")
      let reply = redis_reply_from_json(m.get("reply").unwrap_or(Json::null()))
      redis_oracle_with_fake((_c, _a) => reply, (redis, calls) => {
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
          "count": redis_num_json(count),
          "ttlMs": Json::number(ttl_ms.to_double()),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "rl_token_bucket_reply" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let refill_ms = redis_jint(m, "refillMs")
      let limit = redis_jnum(m, "limit")
      let now_ms = redis_jint(m, "nowMs")
      let allow_overflow = redis_jbool(m, "allowOverflow")
      let reply = redis_reply_from_json(m.get("reply").unwrap_or(Json::null()))
      let clock : @Concurrent.Clock = {
        now_ms: () => now_ms,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake((_c, _a) => reply, (redis, calls) => {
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
          "remaining": redis_num_json(remaining),
          "elapsed": redis_num_json(elapsed),
          "calls": redis_oracle_norm_calls(calls),
        }
      })
    }
    "rl_adaptive_consume_reply" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let tokens = redis_jnum(m, "tokens")
      let fallback_ms = redis_jint(m, "fallbackMs")
      let reply = redis_reply_from_json(m.get("reply").unwrap_or(Json::null()))
      redis_oracle_with_fake((_c, _a) => reply, (redis, calls) => {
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
      })
    }
    "rl_adaptive_feedback_more" => {
      let prefix = redis_jstr(m, "prefix")
      let key = redis_jstr(m, "key")
      let epoch = redis_jint(m, "epoch").to_int()
      let tokens = redis_jnum(m, "tokens")
      redis_oracle_with_fake((_c, _a) => Simple("OK"), (redis, calls) => {
        let store = @Redis.RateLimiterRedis::make_store_redis(redis, prefix~)
        ignore(store.adaptive_feedback(key~, epoch~, tokens~, status=503))
        ignore(
          store.adaptive_feedback(
            key~,
            epoch~,
            tokens~,
            status=500,
            retry_after=@Concurrent.Duration::millis(250L),
          ),
        )
        { "calls": redis_oracle_norm_calls(calls) }
      })
    }
    "pq_take_settle" => {
      let prefix = redis_jstr(m, "prefix")
      let name = redis_jstr(m, "name")
      let mode = redis_jstr(m, "mode")
      let max_attempts = redis_jint(m, "maxAttempts").to_int()
      let clock : @Concurrent.Clock = { now_ms: () => 0L, advance_ms: _ => (), }
      let takes : Ref[Int32] = { val: 0, }
      redis_oracle_with_fake(
        (cmd, args) => {
          if cmd == "EVALSHA" && args.iter().any(a => a.contains("lock:")) {
            takes.val = takes.val + 1
            if takes.val == 1 {
              Array([
                Bulk(
                  @utf8.encode(
                    "{\"id\":\"job-1\",\"element\":\"{\\\"n\\\":1}\"}",
                  ),
                ),
                Bulk(@utf8.encode(if mode == "fail_last" { "3" } else { "1" })),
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
            store.poll(name, max_attempts~, retry_delay=n => {
              @Concurrent.Duration::seconds((n * 2).to_int64())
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
                  DeadLettered("Error: handler failed")
                } else {
                  Failed("Error: handler failed", delay=None)
                }
              "fail" | "die" => Failed("Error: handler failed", delay=None)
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
    "pq_cleanup" => {
      let prefix = redis_jstr(m, "prefix")
      let name = redis_jstr(m, "name")
      let now_ms = redis_jint(m, "nowMs")
      let clock : @Concurrent.Clock = {
        now_ms: () => now_ms,
        advance_ms: _ => (),
      }
      redis_oracle_with_fake(
        (cmd, args) => {
          if cmd == "SCAN" {
            let pat = if args.length() > 2 { args[2] } else { "" }
            Array([
              Bulk(@utf8.encode("0")),
              Array([
                Bulk(
                  @utf8.encode(
                    if pat == "q:*:ids" {
                      "q:jobs:ids"
                    } else {
                      "q:jobs:failed"
                    },
                  ),
                ),
              ]),
            ])
          } else {
            Integer(2L)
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
              time_to_live=@Concurrent.Duration::seconds(60L),
              failed_time_to_live=@Concurrent.Duration::seconds(120L),
            ),
          )
          ignore(store.cleanup(time_to_live=@Concurrent.Duration::seconds(60L)))
          ignore(
            store.offer({
              name,
              id: "auto",
              element: "x",
              is_custom_id: false,
              delay: None,
              deduplicate: @Persistence.PersistedQueueDeduplicate::UntilRemoved,
            }),
          )
          ignore(
            store.offer({
              name,
              id: "auto2",
              element: "y",
              is_custom_id: false,
              delay: Some(@Concurrent.Duration::seconds(5L)),
              deduplicate: @Persistence.PersistedQueueDeduplicate::UntilRemoved,
            }),
          )
          { "calls": redis_norm_lock_calls(calls) }
        },
      )
    }
    _ => Json::string("unknown redis oracle op: " + op)
  }
}

///|
let redis_dup_seen : Ref[Bool] = { val: false, }
