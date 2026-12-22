///|
// Wave 27 deep differential oracle replay for RESP2 pipelining,
// Persistence clear/remove edge cases, and PersistedQueue dead-letter/interrupt/die.

///|
async fn redis_wave27_case(op : String, m : Map[String, Json]) -> Json {
  match op {
    "w27_resp_pipeline" => {
      guard m.get("chunks") is Some(Array(chunks)) else {
        fail("w27_resp_pipeline: missing chunks")
      }
      let reader = @Redis.RespReader::new()
      let vals : Array[Json] = []
      for c in chunks {
        guard c is String(s) else { fail("w27_resp_pipeline: bad chunk") }
        reader.feed(@utf8.encode(s))
        while true {
          match reader.next() {
            Some(v) => vals.push(redis_norm_val(v))
            None => break
          }
        }
      }
      { "values": Json::array(vals) }
    }
    "w27_persistence_clear_remove" => {
      let store_id = redis_jstr(m, "storeId")
      let mode = redis_jstr(m, "mode")
      let keys_reply : Array[@Redis.RedisValue] = match m.get("keysReply") {
        Some(Array(xs)) =>
          xs.map(x => {
            match x {
              String(s) => @Redis.RedisValue::Bulk(@utf8.encode(s))
              _ => @Redis.RedisValue::Null
            }
          })
        _ => []
      }
      let remove_key = match m.get("key") {
        Some(String(s)) => s
        _ => "k1"
      }
      redis_oracle_with_fake(
        (cmd, _args) => {
          if cmd == "KEYS" {
            Array(keys_reply)
          } else if cmd == "DEL" {
            Integer(keys_reply.length().to_int64())
          } else {
            Simple("OK")
          }
        },
        (redis, calls) => {
          let rp = @Redis.ResultPersistenceRedis::from_redis(redis)
          let store = rp.make_store(
            store_id~,
            persistable=@Persistence.Persistable::make(
              primary_key=k => k,
              encode_success=v => v,
              decode_success=s => Ok(s),
              encode_error=e => e,
              decode_error=s => Ok(s),
            ),
          )
          if mode == "clear" {
            ignore(store.clear())
          } else {
            ignore(store.remove(remove_key))
          }
          { "calls": redis_oracle_norm_calls(calls) }
        },
      )
    }
    "w27_pq_take_ext" => {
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
            takes = takes + 1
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
            Success(Some(c)) => c
            _ => fail("w27_pq_take_ext: expected claim")
          }
          let settlement : @Persistence.PersistedQueueSettlement = match mode {
            "interrupt" => Released
            "dead_letter" => DeadLettered("Error: poison")
            "die" =>
              if claim.attempts >= max_attempts {
                DeadLettered("Error: defect_boom")
              } else {
                Failed("Error: defect_boom", delay=None)
              }
            "fail" | "fail_last" =>
              if claim.attempts >= max_attempts {
                DeadLettered("Error: err")
              } else {
                Failed("Error: err", delay=None)
              }
            _ => Completed
          }
          ignore(claim.settle(settlement))
          let res_json : Json = match mode {
            "success" =>
              {
                "ok": Json::boolean(true),
                "item": {
                  "id": Json::string(claim.id),
                  "attempts": Json::number(claim.attempts.to_double()),
                  "element": Json::string(claim.element),
                },
              }
            _ => { "ok": Json::boolean(false) }
          }
          { "result": res_json, "calls": redis_norm_lock_calls(calls) }
        },
      )
    }
    _ => fail("redis wave27 oracle: unknown op " + op)
  }
}
