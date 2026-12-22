// Differential oracle for Effect 4.2.0 Redis & Redis-backed Persistence stores:
//   - Redis.eval (SCRIPT LOAD, EVALSHA cache, NOSCRIPT reload fallback)
//   - Persistence.layerBackingRedis (GET, mget, SET [PX], setManyRedis Lua, DEL, KEYS+DEL, storeNamespace, escapeRedisGlob)
//   - RateLimiter.makeStoreRedis (fixedWindow, tokenBucket, adaptiveConsume, adaptiveFeedback + 4 Lua scripts)
//   - CircuitBreaker.layerStoreRedis (state, admit, record + 4 Lua scripts)
//   - PersistedQueue.makeStoreRedis (offer, offerDelayed + 10 Lua scripts)
//   - RESP2 encode/decode & Pub/Sub frame decoding

import { createHash } from "node:crypto"

const sha1 = (s) => createHash("sha1").update(s, "utf8").digest("hex")
const normLua = (s) => s.trim()

function normCalls(calls) {
  // Replace raw Lua script bodies in SCRIPT LOAD with their trimmed SHA1,
  // and replace EVALSHA sha arg with trimmed-Lua SHA1 so leading/trailing
  // template-literal newlines do not obscure exact script parity.
  const shaMap = new Map()
  const out = []
  for (const c of calls) {
    if (c.command === "SCRIPT" && c.args[0] === "LOAD") {
      const rawSha = sha1(c.args[1])
      const trimSha = sha1(normLua(c.args[1]))
      shaMap.set(rawSha, trimSha)
      out.push({ cmd: "SCRIPT", args: ["LOAD", trimSha] })
    } else if (c.command === "EVALSHA") {
      const mapped = shaMap.get(c.args[0]) ?? c.args[0]
      out.push({ cmd: "EVALSHA", args: [mapped, ...c.args.slice(1)] })
    } else {
      out.push({ cmd: c.command, args: [...c.args] })
    }
  }
  return out
}

export const suite = {
  name: "redis",
  pkg: "Redis",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Duration = await load("Duration")
    const Exit = await load("Exit")
    const Redis = await load("persistence/Redis")
    const Persistence = await load("persistence/Persistence")
    const RateLimiter = await load("persistence/RateLimiter")
    const CircuitBreaker = await load("persistence/CircuitBreaker")
    const PersistedQueue = await load("persistence/PersistedQueue")
    const TestClock = await load("testing/TestClock")

    const cases = []
    const add = (id, op, inp, out) => cases.push({ id, op, in: inp, out })

    async function makeFakeRedis(responder) {
      const calls = []
      const redis = await Effect.runPromise(Effect.scoped(Redis.make({
        send: (command, ...args) => Effect.suspend(() => {
          calls.push({ command, args })
          if (command === "SCRIPT" && args[0] === "LOAD") {
            return Effect.succeed(sha1(args[1]))
          }
          const r = responder(command, args, calls)
          if (r && r.__fail) {
            return Effect.fail(new Redis.RedisError({ cause: new Error(r.__fail) }))
          }
          return Effect.succeed(r)
        }),
      })))
      return { redis, calls }
    }

    // -------------------------------------------------------------------------
    // 1. Redis.eval: SCRIPT LOAD caching & NOSCRIPT fallback
    // -------------------------------------------------------------------------
    {
      const script = Redis.script((k, v) => [k, v], { numberOfKeys: 1, lua: "return redis.call('GET', KEYS[1])" })
      const fake = await makeFakeRedis(() => "val1")
      const evalFn = fake.redis.eval(script)
      const r1 = await Effect.runPromise(evalFn("k1", "a1"))
      const r2 = await Effect.runPromise(evalFn("k2", "a2"))
      add("eval.cached", "eval_cached", { lua: script.lua, k1: "k1", a1: "a1", k2: "k2", a2: "a2" }, {
        r1, r2, calls: normCalls(fake.calls),
      })
    }
    {
      const script = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return 42" })
      let evalCount = 0
      const fake = await makeFakeRedis((cmd) => {
        if (cmd === "EVALSHA") {
          evalCount++
          if (evalCount === 1) return { __fail: "NOSCRIPT No matching script. Please use EVAL." }
          return 42
        }
        return "OK"
      })
      const r = await Effect.runPromise(fake.redis.eval(script)("k1"))
      add("eval.noscript_reload", "eval_noscript", { lua: script.lua, k1: "k1" }, {
        result: r, calls: normCalls(fake.calls),
      })
    }

    // -------------------------------------------------------------------------
    // 2. Persistence.layerBackingRedis (commands, escaping, setManyRedis)
    // -------------------------------------------------------------------------
    const storeIds = ["simple", "my:store%1", "glob*?[a]\\end"]
    for (let i = 0; i < storeIds.length; i++) {
      const storeId = storeIds[i]
      const fake = await makeFakeRedis((cmd) => {
        if (cmd === "GET") return JSON.stringify({ ok: 1 })
        if (cmd === "KEYS") return []
        return "OK"
      })
      await Effect.runPromise(Effect.gen(function* () {
        const bp = yield* Persistence.BackingPersistence
        const store = yield* bp.make(storeId)
        yield* store.get("k1")
        yield* store.clear
      }).pipe(Effect.provide(Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis)))))
      add("persistence.escaping." + i, "persistence_escaping", { storeId, key: "k1" }, {
        calls: normCalls(fake.calls),
      })
    }

    {
      const fake = await makeFakeRedis((cmd) => {
        if (cmd === "GET") return JSON.stringify({ hello: "world" })
        if (cmd === "mget") return [JSON.stringify(1), null]
        if (cmd === "KEYS") return ["s1:a", "s1:b"]
        if (cmd === "DEL") return 1
        return "OK"
      })
      await Effect.runPromise(Effect.gen(function* () {
        const bp = yield* Persistence.BackingPersistence
        const store = yield* bp.make("s1")
        yield* store.get("k1")
        yield* store.getMany(["k1", "k2"])
        yield* store.set("k1", { _tag: "Success", value: JSON.stringify({ a: 1 }) }, undefined)
        yield* store.set("k2", { _tag: "Success", value: JSON.stringify({ b: 2 }) }, Duration.seconds(5))
        yield* store.setMany([["a", { _tag: "Success", value: "1" }, undefined], ["b", { _tag: "Success", value: "2" }, Duration.millis(1500)], ["a", { _tag: "Success", value: "3" }, undefined]])
        yield* store.remove("k1")
        yield* store.clear
      }).pipe(Effect.provide(Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis)))))
      add("persistence.full_lifecycle", "persistence_lifecycle", { storeId: "s1" }, {
        calls: normCalls(fake.calls),
      })
    }

    // -------------------------------------------------------------------------
    // 3. RateLimiter.makeStoreRedis (all 4 ops + key escaping)
    // -------------------------------------------------------------------------
    {
      const fake = await makeFakeRedis(() => [3, 9500])
      const res = await Effect.runPromise(Effect.gen(function* () {
        const store = yield* RateLimiter.makeStoreRedis({ prefix: "rl:" })
        return yield* store.fixedWindow({ key: "user:42%a", tokens: 2, refillRate: Duration.seconds(10), limit: 5 })
      }).pipe(Effect.provide(Layer.succeed(Redis.Redis, fake.redis))))
      add("ratelimiter.fixed_window", "rl_fixed_window", {
        prefix: "rl:", key: "user:42%a", tokens: 2, refillMs: 10000, limit: 5,
      }, { count: res[0], ttlMs: res[1], calls: normCalls(fake.calls) })
    }
    for (const allowOverflow of [false, true]) {
      const fake = await makeFakeRedis(() => [7, 250])
      const res = await Effect.runPromise(Effect.gen(function* () {
        yield* TestClock.setTime(1700000000000)
        const store = yield* RateLimiter.makeStoreRedis({ prefix: "rl:" })
        return yield* store.tokenBucket({ key: "api:1", tokens: 3, refillRate: Duration.seconds(1), limit: 10, allowOverflow })
      }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
      add("ratelimiter.token_bucket." + (allowOverflow ? "overflow" : "strict"), "rl_token_bucket", {
        prefix: "rl:", key: "api:1", tokens: 3, refillMs: 1000, limit: 10, nowMs: 1700000000000, allowOverflow,
      }, { remaining: res[0], elapsed: res[1], calls: normCalls(fake.calls) })
    }
    {
      const fake = await makeFakeRedis(() => [120, 4, "learning"])
      const res = await Effect.runPromise(Effect.gen(function* () {
        const store = yield* RateLimiter.makeStoreRedis({ prefix: "rl:" })
        return yield* store.adaptiveConsume({ key: "svc:a", tokens: 1, fallbackWindow: Duration.seconds(5) })
      }).pipe(Effect.provide(Layer.succeed(Redis.Redis, fake.redis))))
      add("ratelimiter.adaptive_consume", "rl_adaptive_consume", {
        prefix: "rl:", key: "svc:a", tokens: 1, fallbackMs: 5000,
      }, { delayMs: Duration.toMillis(res.delay), epoch: res.epoch, phase: res.phase, calls: normCalls(fake.calls) })
    }
    {
      const fake = await makeFakeRedis(() => "OK")
      await Effect.runPromise(Effect.gen(function* () {
        const store = yield* RateLimiter.makeStoreRedis({ prefix: "rl:" })
        yield* store.adaptiveFeedback({ key: "svc:a", epoch: 4, tokens: 1, status: 429, retryAfter: Duration.seconds(2) })
        yield* store.adaptiveFeedback({ key: "svc:a", epoch: 4, tokens: 1, status: 200, retryAfter: Duration.seconds(2) })
      }).pipe(Effect.provide(Layer.succeed(Redis.Redis, fake.redis))))
      add("ratelimiter.adaptive_feedback", "rl_adaptive_feedback", {
        prefix: "rl:", key: "svc:a", epoch: 4, tokens: 1, retryAfterMs: 2000,
      }, { calls: normCalls(fake.calls) })
    }

    // -------------------------------------------------------------------------
    // 4. CircuitBreaker.layerStoreRedis (state, admit, record)
    // -------------------------------------------------------------------------
    const cbStates = [
      ["closed", ["closed", 0, 0]],
      ["open", ["open", 4500, 2]],
      ["halfopen_probing", ["halfopen", 1, 3]],
      ["halfopen_idle", ["halfopen", 0, 1]],
    ]
    for (const [name, reply] of cbStates) {
      const fake = await makeFakeRedis(() => reply)
      const st = await Effect.runPromise(Effect.gen(function* () {
        const store = yield* CircuitBreaker.CircuitBreakerStore
        return yield* store.state("svc1")
      }).pipe(Effect.provide(Layer.provide(CircuitBreaker.layerStoreRedis({ prefix: "cb:" }), Layer.succeed(Redis.Redis, fake.redis)))))
      const norm = st._tag === "Closed" ? { tag: "Closed" }
        : st._tag === "Open" ? { tag: "Open", retryAfterMs: Duration.toMillis(st.retryAfter), openings: st.consecutiveOpenings }
        : { tag: "HalfOpen", probing: st.probing, openings: st.consecutiveOpenings }
      add("cb.state." + name, "cb_state", { prefix: "cb:", key: "svc1", reply }, { state: norm, calls: normCalls(fake.calls) })
    }

    const cbAdmits = [
      ["ok_closed", ["ok", "7", 0, 0, 0]],
      ["ok_probe_moved", ["ok", "8", 1, 2, 1]],
      ["rejected_open", ["open", 3000]],
      ["rejected_halfopen", ["halfopen"]],
    ]
    for (const [name, reply] of cbAdmits) {
      const fake = await makeFakeRedis(() => reply)
      const exit = await Effect.runPromiseExit(Effect.scoped(Effect.gen(function* () {
        const store = yield* CircuitBreaker.CircuitBreakerStore
        return yield* store.admit("svc1")
      }).pipe(Effect.provide(Layer.provide(CircuitBreaker.layerStoreRedis({ prefix: "cb:", probeLease: Duration.seconds(10), idleTimeToLive: Duration.hours(1) }), Layer.succeed(Redis.Redis, fake.redis))))))
      const out = Exit.isSuccess(exit)
        ? { ok: true, generation: String(exit.value.generation), probe: exit.value.probe, openings: exit.value.consecutiveOpenings, moved: exit.value.transition !== undefined }
        : { ok: false, reason: exit.cause.reasons[0]?.error?.reason?._tag ?? "err" }
      add("cb.admit." + name, "cb_admit", { prefix: "cb:", key: "svc1", reply }, { result: out, calls: normCalls(fake.calls) })
    }

    const cbRecords = [
      ["consecutive_none", "Success", { _tag: "Consecutive", failures: 3 }, ["none", 0]],
      ["consecutive_closed_open", "Failure", { _tag: "Consecutive", failures: 3 }, ["closed-open", 1]],
      ["rate_halfopen_open", "Failure", { _tag: "Rate", threshold: 0.5, minimumCalls: 10, size: 20 }, ["halfopen-open", 2]],
      ["consecutive_halfopen_closed", "Success", { _tag: "Consecutive", failures: 3 }, ["halfopen-closed", 0]],
    ]
    for (const [name, outcome, tripPolicy, reply] of cbRecords) {
      const fake = await makeFakeRedis(() => reply)
      const tr = await Effect.runPromise(Effect.gen(function* () {
        const store = yield* CircuitBreaker.CircuitBreakerStore
        return yield* store.record({ key: "svc1", generation: "7", outcome, tripPolicy, openFor: Duration.seconds(5) })
      }).pipe(Effect.provide(Layer.provide(CircuitBreaker.layerStoreRedis({ prefix: "cb:" }), Layer.succeed(Redis.Redis, fake.redis)))))
      const normTr = tr === undefined ? "None"
        : tr.from === "Closed" && tr.to === "Open" ? "ClosedToOpen:" + tr.consecutiveOpenings
        : tr.from === "HalfOpen" && tr.to === "Open" ? "HalfOpenToOpen:" + tr.consecutiveOpenings
        : "HalfOpenToClosed"
      add("cb.record." + name, "cb_record", {
        prefix: "cb:", key: "svc1", generation: "7", outcome, tripPolicy, openForMs: 5000, reply,
      }, { transition: normTr, calls: normCalls(fake.calls) })
    }

    {
      let evalIdx = 0
      const fake = await makeFakeRedis((cmd) => {
        if (cmd === "EVALSHA") {
          evalIdx++
          if (evalIdx === 1) return ["ok", "9", 1, 1, 1]
          return 1
        }
        return "OK"
      })
      await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
        const store = yield* CircuitBreaker.CircuitBreakerStore
        yield* store.admit("svc_renew")
        yield* TestClock.adjust(Duration.seconds(4))
      }).pipe(Effect.provide(Layer.merge(Layer.provide(CircuitBreaker.layerStoreRedis({ prefix: "cb:", probeLease: Duration.seconds(9), idleTimeToLive: Duration.minutes(5) }), Layer.succeed(Redis.Redis, fake.redis)), TestClock.layer())))))
      const renewCalls = normCalls(fake.calls).slice(2)
      add("cb.renew.ok", "cb_renew", { prefix: "cb:", key: "svc_renew", generation: "9", leaseMs: 9000, idleMs: 300000, reply: 1 }, { renewed: true, calls: renewCalls })
    }
    // -------------------------------------------------------------------------
    // 5. PersistedQueue.makeStoreRedis (offer & offerDelayed commands)
    // -------------------------------------------------------------------------
    {
      const fake = await makeFakeRedis(() => 1)
      await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
        const store = yield* PersistedQueue.makeStoreRedis({ prefix: "effectq:" })
        yield* store.offer({ name: "jobs", id: "id-1", element: "{\"task\":\"send\"}", isCustomId: true })
        yield* store.offer({ name: "jobs", id: "id-2", element: "{\"task\":\"later\"}", isCustomId: true, delay: Duration.seconds(30) })
      }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer())))))
      add("pq.offer_and_delayed", "pq_offer", {
        prefix: "effectq:", name: "jobs", id1: "id-1", id2: "id-2", delayMs: 30000,
      }, { calls: normCalls(fake.calls) })
    }

    {
      const fake = await makeFakeRedis(() => 1)
      await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
        const store = yield* PersistedQueue.makeStoreRedis({ prefix: "q:" })
        yield* store.offer({ name: "work", id: "u-1", element: "payload", isCustomId: true, deduplicate: "untilExecuted" })
      }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer())))))
      add("pq.offer.until_executed", "pq_offer_until_executed", { prefix: "q:", name: "work", id: "u-1", element: "payload" }, { calls: normCalls(fake.calls) })
    }
    // -------------------------------------------------------------------------
    // 6. RESP2 wire codec & Pub/Sub frame decoding
    // -------------------------------------------------------------------------
    const respEncodeCases = [
      ["ping", ["PING"], "*1\r\n$4\r\nPING\r\n"],
      ["set_utf8", ["SET", "k:1", "hello 世界"], "*3\r\n$3\r\nSET\r\n$3\r\nk:1\r\n$12\r\nhello 世界\r\n"],
      ["empty_arg", ["SET", "empty", ""], "*3\r\n$3\r\nSET\r\n$5\r\nempty\r\n$0\r\n\r\n"],
    ]
    for (const [name, args, expected] of respEncodeCases) {
      add("resp.encode." + name, "resp_encode", { args }, { wire: expected })
    }

    const respDecodeCases = [
      ["simple", ["+OK\r\n"], { kind: "Simple", v: "OK" }],
      ["error", ["-ERR wrong type\r\n"], { kind: "Error", v: "ERR wrong type" }],
      ["int_pos", [":42\r\n"], { kind: "Integer", v: "42" }],
      ["int_neg", [":-7\r\n"], { kind: "Integer", v: "-7" }],
      ["bulk", ["$5\r\nhello\r\n"], { kind: "Bulk", v: "hello" }],
      ["bulk_empty", ["$0\r\n\r\n"], { kind: "Bulk", v: "" }],
      ["bulk_null", ["$-1\r\n"], { kind: "Null" }],
      ["array_null", ["*-1\r\n"], { kind: "Null" }],
      ["array_nested", ["*2\r\n+a\r\n*2\r\n:1\r\n$-1\r\n"], { kind: "Array", v: [{ kind: "Simple", v: "a" }, { kind: "Array", v: [{ kind: "Integer", v: "1" }, { kind: "Null" }] }] }],
      ["chunked_1byte", Array.from("*2\r\n$3\r\nfoo\r\n:99\r\n"), { kind: "Array", v: [{ kind: "Bulk", v: "foo" }, { kind: "Integer", v: "99" }] }],
      ["pubsub_message", ["*3\r\n$7\r\nmessage\r\n$4\r\nnews\r\n$2\r\nhi\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "message" }, { kind: "Bulk", v: "news" }, { kind: "Bulk", v: "hi" }] }],
      ["pubsub_pmessage", ["*4\r\n$8\r\npmessage\r\n$6\r\nnews.*\r\n$7\r\nnews.hk\r\n$2\r\nok\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "pmessage" }, { kind: "Bulk", v: "news.*" }, { kind: "Bulk", v: "news.hk" }, { kind: "Bulk", v: "ok" }] }],
    ]
    for (const [name, chunks, expected] of respDecodeCases) {
      add("resp.decode." + name, "resp_decode", { chunks }, expected)
    }

    
    // -------------------------------------------------------------------------
    // Wave 20: Persistence setMany/getMany/remove/clear edges
    // -------------------------------------------------------------------------
    const exitObj = (v) => ({ _tag: "Success", value: JSON.stringify(v) })
    const normExit = (x) => x === undefined ? null : x
    {
      const backing = (fake) => Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis))
      // empty getMany / setMany, remove missing, clear empty
      {
        const fake = await makeFakeRedis((cmd) => {
          if (cmd === "mget") return []
          if (cmd === "DEL") return 0
          if (cmd === "KEYS") return []
          if (cmd === "GET") return null
          return "OK"
        })
        const out = await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("edge")
                    yield* store.remove("missing")
          yield* store.clear
          const g = yield* store.get("missing")
          return { getMissing: normExit(g) }
        }).pipe(Effect.provide(backing(fake))))
        add("persistence.edges.empty_and_missing", "persistence_edges", { variant: "empty_and_missing", storeId: "edge" }, { result: out, calls: normCalls(fake.calls) })
      }
      // duplicates, ttl mix, unicode/glob keys, failure exits
      {
        const fake = await makeFakeRedis((cmd, args) => {
          if (cmd === "GET") return JSON.stringify(exitObj({ v: "got" }))
          if (cmd === "mget") return args.map((_, i) => i % 2 === 0 ? JSON.stringify(exitObj(i)) : null)
          if (cmd === "DEL") return 1
          if (cmd === "KEYS") return ["g%2A:%3F:a", "g%2A:%3F:b", "g%2A:%3F:c"]
          return "OK"
        })
        const out = await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("g*:?")
          yield* store.setMany([
            ["dup", exitObj(1), undefined],
            ["dup", exitObj(2), Duration.millis(250)],
            ["unicode-你好", { _tag: "Failure", cause: [{ _tag: "Fail", error: "boom" }] }, Duration.seconds(2)],
          ])
          const gm = yield* store.getMany(["dup", "unicode-你好", "zero", "missing"])
          yield* store.set("frac", exitObj(5.5), Duration.millis(1500))
          const g = yield* store.get("dup")
          yield* store.remove("dup")
          yield* store.remove("dup")
          yield* store.clear
          return { getMany: gm.map(normExit), get: normExit(g) }
        }).pipe(Effect.provide(backing(fake))))
        add("persistence.edges.duplicates_ttl_unicode", "persistence_edges", { variant: "duplicates_ttl_unicode", storeId: "g*:?" }, { result: out, calls: normCalls(fake.calls) })
      }
      // backend errors
      {
        const fake = await makeFakeRedis((cmd) => ({ __fail: "ERR backend down on " + cmd }))
        const out = await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("errs")
          const r = {}
          for (const [name, eff] of [["get", store.get("k")], ["set", store.set("k", exitObj(1), undefined)], ["remove", store.remove("k")], ["clear", store.clear], ["getMany", store.getMany(["k"])], ["setMany", store.setMany([["k", exitObj(1), undefined]])]]) {
            const ex = yield* Effect.exit(eff)
            r[name] = Exit.isSuccess(ex) ? { ok: true } : { ok: false, tag: ex.cause.reasons[0]?.error?._tag ?? "err" }
          }
          return r
        }).pipe(Effect.provide(backing(fake))))
        add("persistence.edges.backend_errors", "persistence_edges", { variant: "backend_errors", storeId: "errs" }, { result: out, calls: normCalls(fake.calls) })
      }
    }

    // -------------------------------------------------------------------------
    // Wave 20: RateLimiter boundaries
    // -------------------------------------------------------------------------
    {
      const rlCases = [
        ["cost_zero", { key: "u:0", tokens: 0, refillMs: 1000, limit: 5 }, [5, 1000]],
        ["cost_over_limit", { key: "u:big", tokens: 50, refillMs: 1000, limit: 5 }, [50, 60000]],
        ["fractional", { key: "u:frac", tokens: 0.5, refillMs: 250, limit: 1.5 }, [1.5, 0]],
        ["glob_key", { key: "u:*?[x]\\", tokens: 1, refillMs: 60000, limit: 100 }, [0, -1]],
      ]
      for (const [name, inp, reply] of rlCases) {
        const fake = await makeFakeRedis(() => reply)
        const res = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix: "rl%:" })
          return yield* store.fixedWindow({ key: inp.key, tokens: inp.tokens, refillRate: Duration.millis(inp.refillMs), limit: inp.limit })
        }).pipe(Effect.provide(Layer.succeed(Redis.Redis, fake.redis))))
        add("ratelimiter.fixed_window." + name, "rl_fixed_window_reply", { prefix: "rl%:", ...inp, reply }, { count: res[0], ttlMs: res[1], calls: normCalls(fake.calls) })
      }
      const tbCases = [
        ["cost_over_limit", { key: "api:big", tokens: 20, refillMs: 1000, limit: 10, allowOverflow: false }, [0, 5000]],
        ["overflow_cost_over_limit", { key: "api:big", tokens: 20, refillMs: 1000, limit: 10, allowOverflow: true }, [-10, 5000]],
        ["fractional", { key: "api:frac", tokens: 0.25, refillMs: 100, limit: 2.5, allowOverflow: false }, [2.25, 10]],
        ["zero_cost", { key: "api:zero", tokens: 0, refillMs: 100, limit: 2.5, allowOverflow: false }, [2.5, 0]],
      ]
      for (const [name, inp, reply] of tbCases) {
        const fake = await makeFakeRedis(() => reply)
        const res = await Effect.runPromise(Effect.gen(function* () {
          yield* TestClock.setTime(1700000000123)
          const store = yield* RateLimiter.makeStoreRedis({ prefix: "tb:" })
          return yield* store.tokenBucket({ key: inp.key, tokens: inp.tokens, refillRate: Duration.millis(inp.refillMs), limit: inp.limit, allowOverflow: inp.allowOverflow })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("ratelimiter.token_bucket." + name, "rl_token_bucket_reply", { prefix: "tb:", ...inp, nowMs: 1700000000123, reply }, { remaining: res[0], elapsed: res[1], calls: normCalls(fake.calls) })
      }
      // adaptive phases
      for (const phase of ["cooldown", "learned", "inactive"]) {
        const fake = await makeFakeRedis(() => [0, 9, phase])
        const res = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix: "ad:" })
          return yield* store.adaptiveConsume({ key: "svc:b", tokens: 2, fallbackWindow: Duration.millis(1500) })
        }).pipe(Effect.provide(Layer.succeed(Redis.Redis, fake.redis))))
        add("ratelimiter.adaptive_consume." + phase, "rl_adaptive_consume_reply", { prefix: "ad:", key: "svc:b", tokens: 2, fallbackMs: 1500, reply: [0, 9, phase] }, { delayMs: Duration.toMillis(res.delay), epoch: res.epoch, phase: res.phase, calls: normCalls(fake.calls) })
      }
      {
        const fake = await makeFakeRedis(() => "OK")
        await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix: "ad:" })
          yield* store.adaptiveFeedback({ key: "svc:b", epoch: 9, tokens: 2, status: 503, retryAfter: undefined })
          yield* store.adaptiveFeedback({ key: "svc:b", epoch: 9, tokens: 2, status: 500, retryAfter: Duration.millis(250) })
        }).pipe(Effect.provide(Layer.succeed(Redis.Redis, fake.redis))))
        add("ratelimiter.adaptive_feedback.no_retry_after", "rl_adaptive_feedback_more", { prefix: "ad:", key: "svc:b", epoch: 9, tokens: 2 }, { calls: normCalls(fake.calls) })
      }
    }

    // -------------------------------------------------------------------------
    // Wave 20: CircuitBreaker transitions & renewal
    // -------------------------------------------------------------------------
    {
      const recs = [
        ["ignored_none", "Ignored", { _tag: "Consecutive", failures: 3 }, ["none", 0]],
        ["ignored_halfopen_closed", "Ignored", { _tag: "Consecutive", failures: 3 }, ["halfopen-closed", 0]],
        ["rate_success_none", "Success", { _tag: "Rate", threshold: 0.5, minimumCalls: 10, size: 20 }, ["none", 0]],
        ["consecutive_open_open", "Failure", { _tag: "Consecutive", failures: 3 }, ["open-open", 3]],
        ["rate_closed_open", "Failure", { _tag: "Rate", threshold: 0.25, minimumCalls: 4, size: 8 }, ["closed-open", 1]],
        ["unknown_transition", "Success", { _tag: "Consecutive", failures: 1 }, ["weird", 0]],
      ]
      for (const [name, outcome, tripPolicy, reply] of recs) {
        const fake = await makeFakeRedis(() => reply)
        const ex = await Effect.runPromiseExit(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          return yield* store.record({ key: "svc:cb", generation: "11", outcome, tripPolicy, openFor: Duration.millis(2500) })
        }).pipe(Effect.provide(Layer.provide(CircuitBreaker.layerStoreRedis({ prefix: "cb:" }), Layer.succeed(Redis.Redis, fake.redis)))))
        const tr = Exit.isSuccess(ex) ? ex.value : undefined
        const normTr = !Exit.isSuccess(ex) ? "Error"
          : tr === undefined ? "None"
          : tr.from === "Closed" && tr.to === "Open" ? "ClosedToOpen:" + tr.consecutiveOpenings
          : tr.from === "HalfOpen" && tr.to === "Open" ? "HalfOpenToOpen:" + tr.consecutiveOpenings
          : tr.from === "HalfOpen" && tr.to === "Closed" ? "HalfOpenToClosed"
          : "Other:" + tr.from + "->" + tr.to
        add("cb.record." + name, "cb_record", { prefix: "cb:", key: "svc:cb", generation: "11", outcome, tripPolicy, openForMs: 2500, reply }, { transition: normTr, calls: normCalls(fake.calls) })
      }
    }

    // -------------------------------------------------------------------------
    // Wave 20: PersistedQueue take / settle / cleanup
    // -------------------------------------------------------------------------
    {
      const expireAllSha = "6c0f9adf910a1fff951b4b2c08b7e292f574794e"
      const normLock = (calls) => normCalls(calls).map((c) => ({
        cmd: c.cmd,
        args: c.args.map((a) => typeof a === "string" ? a.replace(/lock:[0-9a-f-]{36}:/g, "lock:<uuid>:") : a),
      })).filter((c) => !((c.cmd === "EVALSHA" && c.args[0] === expireAllSha) || (c.cmd === "SCRIPT" && c.args[1] === expireAllSha)))
      const pqCases = [
        ["complete", "success"],
        ["retry", "fail"],
        ["dead_letter_max_attempts", "fail_last"],
        ["dead_letter_cause", "die"],
        ["release_interrupt", "interrupt"],
      ]
      for (const [name, mode] of pqCases) {
        const calls = []
        let takes = 0
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "EVALSHA" && args.some((a) => typeof a === "string" && a.includes("lock:"))) {
              takes++
              if (takes === 1) return Effect.succeed([JSON.stringify({ id: "job-1", element: "{\"n\":1}" }), mode === "fail_last" ? "3" : "1", "lk1"])
              return Effect.succeed([])
            }
            return Effect.succeed(1)
          }),
        })))
        const out = await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          const store = yield* PersistedQueue.makeStoreRedis({ prefix: "q:" })
          const exit = yield* Effect.exit(Effect.scoped(Effect.gen(function* () {
            const item = yield* store.take({ name: "jobs", maxAttempts: 3, retryDelay: (n) => Effect.succeed(Duration.seconds(n * 2)) })
            if (mode === "fail" || mode === "fail_last") return yield* Effect.fail("handler failed")
            if (mode === "die") return yield* Effect.die(new Error("cannot decode"))
            if (mode === "interrupt") return yield* Effect.interrupt
            return { id: item.id, attempts: item.attempts, element: item.element }
          })))
          yield* TestClock.adjust(Duration.millis(10))
          return Exit.isSuccess(exit) ? { ok: true, item: exit.value } : { ok: false }
        })).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, redis), TestClock.layer())), Effect.timeout("3 seconds")))
        add("pq.take." + name, "pq_take_settle", { prefix: "q:", name: "jobs", mode, maxAttempts: 3 }, { result: out, calls: normLock(calls) })
      }
      {
        const calls = []
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "SCAN") return Effect.succeed(["0", args[2] === "q:*:ids" ? ["q:jobs:ids"] : ["q:jobs:failed"]])
            return Effect.succeed(2)
          }),
        })))
        const out = await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          yield* TestClock.setTime(1000000)
          const store = yield* PersistedQueue.makeStoreRedis({ prefix: "q:" })
          yield* store.cleanup({ timeToLive: Duration.seconds(60), failedTimeToLive: Duration.seconds(120) })
          yield* store.cleanup({ timeToLive: Duration.seconds(60), failedTimeToLive: undefined })
          yield* store.offer({ name: "jobs", id: "auto", element: "x", isCustomId: false })
          yield* store.offer({ name: "jobs", id: "auto2", element: "y", isCustomId: false, delay: Duration.seconds(5) })
        })).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, redis), TestClock.layer())), Effect.timeout("3 seconds")))
        add("pq.cleanup_and_auto_ids", "pq_cleanup", { prefix: "q:", name: "jobs", nowMs: 1000000 }, { calls: normLock(calls) })
      }
    }

    // -------------------------------------------------------------------------
    // Wave 20: RESP2 more frames & Pub/Sub frames
    // -------------------------------------------------------------------------
    {
      const enc = [
        ["pubsub", ["SUBSCRIBE", "news", "sports"]],
        ["binary_safe", ["SET", "k", "a\r\nb\u0000c"]],
        ["quotes", ["SET", "k", "\"quoted\" \\ back"]],
        ["many", ["MSET", "a", "1", "b", "2", "c", "3"]],
      ]
      for (const [name, args] of enc) {
        const wire = "*" + args.length + "\r\n" + args.map((a) => "$" + Buffer.byteLength(a, "utf8") + "\r\n" + a + "\r\n").join("")
        add("resp.encode." + name, "resp_encode", { args }, { wire })
      }
      const dec = [
        ["int_big", [":9223372036854775807\r\n"], { kind: "Integer", v: "9223372036854775807" }],
        ["int_min", [":-9223372036854775808\r\n"], { kind: "Integer", v: "-9223372036854775808" }],
        ["int_zero", [":0\r\n"], { kind: "Integer", v: "0" }],
        ["error_wrongtype", ["-WRONGTYPE Operation against a key holding the wrong kind of value\r\n"], { kind: "Error", v: "WRONGTYPE Operation against a key holding the wrong kind of value" }],
        ["error_noauth", ["-NOAUTH Authentication required.\r\n"], { kind: "Error", v: "NOAUTH Authentication required." }],
        ["array_empty", ["*0\r\n"], { kind: "Array", v: [] }],
        ["array_with_errors", ["*3\r\n-ERR a\r\n$-1\r\n+OK\r\n"], { kind: "Array", v: [{ kind: "Error", v: "ERR a" }, { kind: "Null" }, { kind: "Simple", v: "OK" }] }],
        ["array_deep", ["*1\r\n*1\r\n*2\r\n*0\r\n$-1\r\n"], { kind: "Array", v: [{ kind: "Array", v: [{ kind: "Array", v: [{ kind: "Array", v: [] }, { kind: "Null" }] }] }] }],
        ["bulk_utf8", ["$12\r\nhello 世界\r\n"], { kind: "Bulk", v: "hello 世界" }],
        ["bulk_crlf_inside", ["$4\r\na\r\nb\r\n"], { kind: "Bulk", v: "a\r\nb" }],
        ["split_header", ["$5\r", "\nhel", "lo\r\n"], { kind: "Bulk", v: "hello" }],
        ["split_array", ["*2\r\n$3\r", "\nfoo\r\n", ":1", "\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "foo" }, { kind: "Integer", v: "1" }] }],
        ["pubsub_subscribe_ack", ["*3\r\n$9\r\nsubscribe\r\n$4\r\nnews\r\n:1\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "subscribe" }, { kind: "Bulk", v: "news" }, { kind: "Integer", v: "1" }] }],
        ["pubsub_unsubscribe_ack", ["*3\r\n$11\r\nunsubscribe\r\n$4\r\nnews\r\n:0\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "unsubscribe" }, { kind: "Bulk", v: "news" }, { kind: "Integer", v: "0" }] }],
        ["pubsub_psubscribe_ack", ["*3\r\n$10\r\npsubscribe\r\n$6\r\nnews.*\r\n:1\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "psubscribe" }, { kind: "Bulk", v: "news.*" }, { kind: "Integer", v: "1" }] }],
        ["pubsub_message_unicode", ["*3\r\n$7\r\nmessage\r\n$6\r\n频道\r\n$10\r\n你好🚀\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "message" }, { kind: "Bulk", v: "频道" }, { kind: "Bulk", v: "你好🚀" }] }],
        ["pubsub_pmessage_empty", ["*4\r\n$8\r\npmessage\r\n$1\r\n*\r\n$3\r\nabc\r\n$0\r\n\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "pmessage" }, { kind: "Bulk", v: "*" }, { kind: "Bulk", v: "abc" }, { kind: "Bulk", v: "" }] }],
      ]
      for (const [name, chunks, expected] of dec) {
        add("resp.decode." + name, "resp_decode", { chunks }, expected)
      }
    }


    // -------------------------------------------------------------------------
    // Wave 22: Deep Redis.eval, Persistence, RateLimiter, CircuitBreaker,
    //          PersistedQueue & RESP2 codec parity (+80 cases)
    // -------------------------------------------------------------------------
    {
      // --- 1. Redis.eval (+12 cases) ---
      {
        const script = Redis.script((a, b) => [a, b], { numberOfKeys: 0, lua: "return ARGV[1] .. ':' .. ARGV[2]" })
        const fake = await makeFakeRedis(() => "x:y")
        const fn = fake.redis.eval(script)
        const r = await Effect.runPromise(fn("x", "y"))
        add("w22.eval.zero_keys", "w22_eval", { variant: "zero_keys", lua: script.lua, args: ["x", "y"], reply: { kind: "Bulk", v: "x:y" } }, { ok: true, value: r, calls: normCalls(fake.calls) })
      }
      {
        const script = Redis.script((k1, k2, k3, a1, a2) => [k1, k2, k3, a1, a2], { numberOfKeys: 3, lua: "return #KEYS + #ARGV" })
        const fake = await makeFakeRedis(() => 5)
        const fn = fake.redis.eval(script)
        const r = await Effect.runPromise(fn("k1", "k2", "k3", "a1", "a2"))
        add("w22.eval.multi_keys", "w22_eval", { variant: "multi_keys", lua: script.lua, keys: ["k1", "k2", "k3"], args: ["a1", "a2"], reply: { kind: "Integer", v: "5" } }, { ok: true, value: String(r), calls: normCalls(fake.calls) })
      }
      {
        const script = Redis.script((ks, as) => [...ks, ...as], { numberOfKeys: (ks) => ks.length, lua: "return #KEYS" })
        const fake = await makeFakeRedis(() => 2)
        const fn = fake.redis.eval(script)
        const r1 = await Effect.runPromise(fn(["ka", "kb"], ["v1"]))
        const r2 = await Effect.runPromise(fn(["kc"], ["v2", "v3"]))
        add("w22.eval.dynamic_keys", "w22_eval", { variant: "dynamic_keys", lua: script.lua }, { r1: String(r1), r2: String(r2), calls: normCalls(fake.calls) })
      }
      {
        const script = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return redis.call('INCR', KEYS[1])" })
        const fake = await makeFakeRedis((cmd) => cmd === "EVALSHA" ? { __fail: "ERR value is not an integer" } : "OK")
        const fn = fake.redis.eval(script)
        const exit = await Effect.runPromise(Effect.exit(fn("k1")))
        add("w22.eval.non_noscript_error", "w22_eval", { variant: "non_noscript_error", lua: script.lua, key: "k1", err: "ERR value is not an integer" }, { ok: Exit.isSuccess(exit), calls: normCalls(fake.calls) })
      }
      {
        const s1 = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return 's1:' .. KEYS[1]" })
        const s2 = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return 's2:' .. KEYS[1]" })
        const fake = await makeFakeRedis((cmd, args) => cmd === "EVALSHA" ? "ok:" + args[2] : "OK")
        const f1 = fake.redis.eval(s1)
        const f2 = fake.redis.eval(s2)
        const r1 = await Effect.runPromise(f1("a"))
        const r2 = await Effect.runPromise(f2("b"))
        const r3 = await Effect.runPromise(f1("c"))
        const r4 = await Effect.runPromise(f2("d"))
        add("w22.eval.two_scripts_cached", "w22_eval", { variant: "two_scripts_cached", lua1: s1.lua, lua2: s2.lua }, { results: [r1, r2, r3, r4], calls: normCalls(fake.calls) })
      }
      {
        const script = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return redis.call('GET', KEYS[1])" })
        let n = 0
        const fake = await makeFakeRedis((cmd) => {
          if (cmd === "EVALSHA") {
            n++
            if (n === 1 || n === 3) return { __fail: "NOSCRIPT No matching script. Please use EVAL." }
            return "hit-" + n
          }
          return "OK"
        })
        const fn = fake.redis.eval(script)
        const r1 = await Effect.runPromise(fn("k1"))
        const r2 = await Effect.runPromise(fn("k2"))
        add("w22.eval.noscript_twice", "w22_eval", { variant: "noscript_twice", lua: script.lua }, { r1, r2, calls: normCalls(fake.calls) })
      }
      {
        const script = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return 1" })
        const calls = []
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            return Effect.fail(new Redis.RedisError({ cause: new Error("ERR syntax error") }))
          }),
        })))
        const fn = redis.eval(script)
        const exit = await Effect.runPromise(Effect.exit(fn("k1")))
        add("w22.eval.load_error", "w22_eval", { variant: "load_error", lua: script.lua }, { ok: Exit.isSuccess(exit), calls: normCalls(calls) })
      }
      const evalReplyCases = [
        ["reply_null", null, { kind: "Null" }, { kind: "Null" }],
        ["reply_int", 99, { kind: "Integer", v: "99" }, { kind: "Integer", v: "99" }],
        ["reply_neg_int", -42, { kind: "Integer", v: "-42" }, { kind: "Integer", v: "-42" }],
        ["reply_array", ["a", "b"], { kind: "Array", v: [{ kind: "Bulk", v: "a" }, { kind: "Bulk", v: "b" }] }, { kind: "Array", v: [{ kind: "Bulk", v: "a" }, { kind: "Bulk", v: "b" }] }],
        ["reply_empty_array", [], { kind: "Array", v: [] }, { kind: "Array", v: [] }],
      ]
      for (const [name, jsReply, mbtReply, expected] of evalReplyCases) {
        const script = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return 1 -- " + name })
        const fake = await makeFakeRedis(() => jsReply)
        const fn = fake.redis.eval(script)
        await Effect.runPromise(fn("k"))
        add("w22.eval." + name, "w22_eval", { variant: "reply", lua: script.lua, key: "k", reply: mbtReply }, { value: expected, calls: normCalls(fake.calls) })
      }

      // --- 2. Persistence.layerBackingRedis (+14 cases) ---
      const backing = (fake) => Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis))
      const nsCases = [
        ["star", "s*a"],
        ["question", "s?b"],
        ["brackets", "s[a-z]"],
        ["backslash", "s\\x"],
        ["colon", "a:b:c"],
        ["percent", "100%"],
        ["unicode", "存储:测试"],
      ]
      for (const [name, storeId] of nsCases) {
        const fake = await makeFakeRedis((cmd) => cmd === "KEYS" ? [] : "OK")
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make(storeId)
          yield* store.set("k", exitObj("v"), undefined)
          yield* store.clear
        }).pipe(Effect.provide(backing(fake))))
        add("w22.persistence.ns." + name, "w22_persistence_ns", { storeId, key: "k" }, { calls: normCalls(fake.calls) })
      }

      const ttlCases = [
        ["none", undefined],
        ["1ms", Duration.millis(1)],
        ["500ms", Duration.millis(500)],
        ["1h", Duration.hours(1)],
      ]
      for (const [name, ttl] of ttlCases) {
        const fake = await makeFakeRedis(() => "OK")
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("ttl")
          yield* store.set("k:" + name, exitObj(name), ttl)
        }).pipe(Effect.provide(backing(fake))))
        add("w22.persistence.ttl." + name, "w22_persistence_ttl", { storeId: "ttl", key: "k:" + name, value: JSON.stringify(exitObj(name)), ttlMs: ttl === undefined ? null : Duration.toMillis(ttl) }, { calls: normCalls(fake.calls) })
      }

      {
        // setMany single entry without TTL
        const fake = await makeFakeRedis(() => "OK")
        const entries = [["only", JSON.stringify(exitObj("solo")), null]]
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("sm")
          yield* store.setMany(entries.map(([k, v]) => [k, JSON.parse(v), undefined]))
        }).pipe(Effect.provide(backing(fake))))
        add("w22.persistence.set_many_single_no_ttl", "w22_persistence_set_many", { storeId: "sm", entries }, { calls: normCalls(fake.calls) })
      }
      {
        // setMany 5 mixed entries
        const fake = await makeFakeRedis(() => "OK")
        const entries = [
          ["k1", JSON.stringify(exitObj(1)), null],
          ["k2", JSON.stringify(exitObj(2)), 1000],
          ["k3", JSON.stringify(exitObj(3)), null],
          ["k4", JSON.stringify(exitObj(4)), 5000],
          ["k5", JSON.stringify(exitObj(5)), 60000],
        ]
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("sm5")
          yield* store.setMany(entries.map(([k, v, ttl]) => [k, JSON.parse(v), ttl === null ? undefined : Duration.millis(ttl)]))
        }).pipe(Effect.provide(backing(fake))))
        add("w22.persistence.set_many_5_mixed", "w22_persistence_set_many", { storeId: "sm5", entries }, { calls: normCalls(fake.calls) })
      }
      {
        // getMany all hits, all misses, single key
        const fake = await makeFakeRedis((cmd, args) => {
          if (cmd === "mget") return args.map((k) => k.endsWith(":miss") ? null : JSON.stringify(exitObj(k)))
          return "OK"
        })
        const out = await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("gm")
          const single = yield* store.getMany(["one"])
          const hits = yield* store.getMany(["a", "b", "c"])
          const misses = yield* store.getMany(["x:miss", "y:miss"])
          return {
            single: single.map(normExit),
            hits: hits.map(normExit),
            misses: misses.map(normExit),
          }
        }).pipe(Effect.provide(backing(fake))))
        add("w22.persistence.get_many_variants", "w22_persistence_get_many", { storeId: "gm" }, { result: out, calls: normCalls(fake.calls) })
      }

      // --- 3. RateLimiter.makeStoreRedis (+16 cases) ---
      const rlFixedCases = [
        ["frac_tokens", "rl:", "k1", 0.5, 1000, 10, [9.5, 950]],
        ["no_limit", "rl:", "k2", 1, 2000, null, [0, 2000]],
        ["denied_zero", "rl:", "k3", 5, 5000, 5, [-1, 4200]],
        ["custom_prefix", "app:rl:", "user:42", 10, 60000, 100, [90, 59000]],
        ["large_burst", "rl:", "burst", 100, 100, 1000, [900, 99]],
      ]
      for (const [name, prefix, key, tokens, refillMs, limit, reply] of rlFixedCases) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          return yield* store.fixedWindow({
            key,
            tokens,
            refillRate: Duration.millis(refillMs),
            ...(limit === null ? {} : { limit }),
          })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w22.rl.fixed." + name, "w22_rl_fixed", { prefix, key, tokens, refillMs, limit, reply }, { result: out, calls: normCalls(fake.calls) })
      }

      const rlBucketCases = [
        ["overflow_true", "rl:", "tb1", 2, 10, 1000, true, ["8", "0"]],
        ["overflow_false", "rl:", "tb2", 2, 10, 1000, false, ["8", "0"]],
        ["frac_values", "tb:", "tb3", 0.25, 2.5, 500, false, ["2.25", "125"]],
        ["denied_bucket", "tb:", "tb4", 5, 5, 2000, false, ["-2", "800"]],
      ]
      for (const [name, prefix, key, tokens, limit, refillMs, allowOverflow, reply] of rlBucketCases) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          return yield* store.tokenBucket({
            key,
            tokens,
            limit,
            refillRate: Duration.millis(refillMs),
            allowOverflow,
          })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w22.rl.bucket." + name, "w22_rl_bucket", { prefix, key, tokens, limit, refillMs, allowOverflow, reply }, { result: out, calls: normCalls(fake.calls) })
      }

      const rlAdaptConsumeCases = [
        ["allowed_fresh", "ad:", "api1", 1, 5000, [0, 1, "inactive"]],
        ["denied_retry", "ad:", "api2", 2, 10000, [3500, 4, "cooldown"]],
        ["high_epoch", "ad:", "api3", 0.5, 1000, [250, 99, "learning"]],
        ["custom_window", "rl:", "api4", 3, 60000, [0, 2, "learned"]],
      ]
      for (const [name, prefix, key, tokens, windowMs, reply] of rlAdaptConsumeCases) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          return yield* store.adaptiveConsume({
            key,
            tokens,
            fallbackWindow: Duration.millis(windowMs),
          })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w22.rl.adaptive_consume." + name, "w22_rl_adaptive_consume", { prefix, key, tokens, windowMs, reply }, { delayMs: Duration.toMillis(out.delay), epoch: out.epoch, phase: out.phase, calls: normCalls(fake.calls) })
      }

      const rlAdaptFeedbackCases = [
        ["ok_200", "ad:", "api1", 1, 1, 200, null],
        ["rate_429_retry", "ad:", "api2", 4, 2, 429, 3000],
        ["err_503_no_retry", "rl:", "api3", 7, 1, 503, null],
      ]
      for (const [name, prefix, key, epoch, tokens, status, retryAfterMs] of rlAdaptFeedbackCases) {
        const fake = await makeFakeRedis(() => "OK")
        await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          yield* store.adaptiveFeedback({
            key,
            epoch,
            tokens,
            status,
            ...(retryAfterMs === null ? {} : { retryAfter: Duration.millis(retryAfterMs) }),
          })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w22.rl.adaptive_feedback." + name, "w22_rl_adaptive_feedback", { prefix, key, epoch, tokens, status, retryAfterMs }, { calls: normCalls(fake.calls) })
      }

      // --- 4. CircuitBreaker.layerStoreRedis (+14 cases) ---
      const cbStateCases = [
        ["closed", "cb:", "s1", 30000, 300000, ["Closed", "0", "0", "0"]],
        ["open_1", "cb:", "s2", 30000, 300000, ["Open", "1500", "1", "0"]],
        ["open_5", "app:cb:", "s3", 10000, 60000, ["Open", "9999", "5", "0"]],
        ["half_open_probing", "cb:", "s4", 15000, 120000, ["HalfOpen", 0, 3, 1]],
      ]
      for (const [name, prefix, key, probeLeaseMs, idleTtlMs, reply] of cbStateCases) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          return yield* store.state(key)
        }).pipe(Effect.provide(Layer.provide(
          CircuitBreaker.layerStoreRedis({ prefix, probeLease: Duration.millis(probeLeaseMs), idleTimeToLive: Duration.millis(idleTtlMs) }),
          Layer.succeed(Redis.Redis, fake.redis),
        ))))
        const normState = out._tag === "Open"
          ? { tag: "Open", retryAfterMs: Duration.toMillis(out.retryAfter), consecutiveOpenings: out.consecutiveOpenings }
          : out._tag === "HalfOpen"
          ? { tag: "HalfOpen", probing: out.probing, consecutiveOpenings: out.consecutiveOpenings }
          : { tag: "Closed" }
        add("w22.cb.state." + name, "w22_cb_state", { prefix, key, probeLeaseMs, idleTtlMs, reply }, { state: normState, calls: normCalls(fake.calls) })
      }

      const cbAdmitCases = [
        ["closed", "cb:", "a1", 30000, ["ok", "0", 0, 0, 0]],
        ["half_open_moved", "cb:", "a2", 15000, ["ok", "7", 1, 2, 1]],
        ["half_open_existing", "cb:", "a3", 15000, ["ok", "8", 1, 2, 0]],
        ["rejected_open", "cb:", "a4", 30000, ["open", "2500"]],
      ]
      for (const [name, prefix, key, probeLeaseMs, reply] of cbAdmitCases) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.scoped(Effect.exit(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          return yield* store.admit(key)
        }))).pipe(Effect.provide(Layer.merge(
          Layer.provide(
            CircuitBreaker.layerStoreRedis({ prefix, probeLease: Duration.millis(probeLeaseMs) }),
            Layer.succeed(Redis.Redis, fake.redis),
          ),
          TestClock.layer(),
        ))))
        const normAdmit = Exit.isSuccess(out)
          ? {
              ok: true,
              generation: String(out.value.generation),
              probe: out.value.probe,
              consecutiveOpenings: out.value.consecutiveOpenings,
              movedToHalfOpen: out.value.transition !== undefined,
            }
          : { ok: false }
        add("w22.cb.admit." + name, "w22_cb_admit", { prefix, key, probeLeaseMs, reply }, { result: normAdmit, calls: normCalls(fake.calls) })
      }

      const cbRecordCases = [
        ["success_none", "cb:", "r1", "1", "Success", { _tag: "Consecutive", maxFailures: 5 }, 5000, ["none", "0"]],
        ["failure_closed_to_open", "cb:", "r2", "2", "Failure", { _tag: "Consecutive", maxFailures: 3 }, 10000, ["closed-open", "1"]],
        ["rate_policy_open", "app:cb:", "r3", "3", "Failure", { _tag: "Rate", threshold: 0.5, size: 20, minimumCalls: 10 }, 20000, ["closed-open", "2"]],
        ["half_open_to_closed", "cb:", "r4", "4", "Success", { _tag: "Consecutive", maxFailures: 3 }, 5000, ["halfopen-closed", "0"]],
      ]
      for (const [name, prefix, key, generation, outcome, policy, openForMs, reply] of cbRecordCases) {
        const fake = await makeFakeRedis(() => reply)
        const tripPolicy = policy._tag === "Consecutive"
          ? CircuitBreaker.consecutive(policy.maxFailures)
          : CircuitBreaker.rate({ threshold: policy.threshold, size: policy.size, minimumCalls: policy.minimumCalls })
        const tr = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          return yield* store.record({
            key,
            generation: Number(generation),
            outcome,
            tripPolicy,
            openFor: Duration.millis(openForMs),
          })
        }).pipe(Effect.provide(Layer.provide(
          CircuitBreaker.layerStoreRedis({ prefix }),
          Layer.succeed(Redis.Redis, fake.redis),
        ))))
        const normTr = tr === undefined
          ? "None"
          : tr.from === "Closed" && tr.to === "Open" ? "ClosedToOpen:" + tr.consecutiveOpenings
          : tr.from === "HalfOpen" && tr.to === "Open" ? "HalfOpenToOpen:" + tr.consecutiveOpenings
          : tr.from === "HalfOpen" && tr.to === "Closed" ? "HalfOpenToClosed"
          : "Other:" + tr.from + "->" + tr.to
        add("w22.cb.record." + name, "w22_cb_record", { prefix, key, generation, outcome, policy, openForMs, reply }, { transition: normTr, calls: normCalls(fake.calls) })
      }

      // Probe lease renew script via admit(probe=1) + TestClock.adjust(lease/3)
      for (const [name, prefix, key, generation, probeLeaseMs, renewReply] of [
        ["renew_true", "cb:", "rn1", "5", 9000, 1],
        ["renew_false", "app:cb:", "rn2", "6", 9000, 0],
      ]) {
        const calls = []
        let evals = 0
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "EVALSHA") {
              evals++
              if (evals === 1) return Effect.succeed(["admitted", generation, 1, 1, 1])
              return Effect.succeed(renewReply)
            }
            return Effect.succeed(1)
          }),
        })))
        await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          yield* store.admit(key)
          yield* TestClock.adjust(Duration.millis(probeLeaseMs / 3))
        })).pipe(Effect.provide(Layer.merge(
          Layer.provide(
            CircuitBreaker.layerStoreRedis({ prefix, probeLease: Duration.millis(probeLeaseMs) }),
            Layer.succeed(Redis.Redis, redis),
          ),
          TestClock.layer(),
        ))))
        // Extract only the renew SCRIPT LOAD + EVALSHA calls (after the first admit SCRIPT LOAD + EVALSHA)
        const normed = normCalls(calls).slice(2)
        add("w22.cb." + name, "w22_cb_renew", { prefix, key, generation, probeLeaseMs, reply: renewReply }, { renewed: renewReply === 1, calls: normed })
      }

      // --- 5. PersistedQueue.makeStoreRedis (+12 cases) ---
      const expireAllSha = "6c0f9adf910a1fff951b4b2c08b7e292f574794e"
      const normLock = (calls) => normCalls(calls).map((c) => ({
        cmd: c.cmd,
        args: c.args.map((a) => typeof a === "string" ? a.replace(/lock:[0-9a-f-]{36}:/g, "lock:<uuid>:") : a),
      })).filter((c) => !((c.cmd === "EVALSHA" && c.args[0] === expireAllSha) || (c.cmd === "SCRIPT" && c.args[1] === expireAllSha)))

      const pqOfferCases = [
        ["custom_forever", "q:", "jobs", "id-1", "{\"a\":1}", true, "forever", null],
        ["custom_until_exec", "q:", "jobs", "id-2", "{\"a\":2}", true, "untilExecuted", null],
        ["auto_immediate", "q:", "jobs", "auto-1", "plain", false, null, null],
        ["delayed_100ms", "pq:", "email", "id-3", "{\"to\":\"a@b\"}", true, null, 100],
        ["delayed_1h_until_exec", "pq:", "email", "id-4", "hi 世界", true, "untilExecuted", 3600000],
        ["delayed_auto_0ms", "q:", "jobs", "auto-2", "", false, null, 0],
      ]
      for (const [name, prefix, queueName, id, element, isCustomId, deduplicate, delayMs] of pqOfferCases) {
        const fake = await makeFakeRedis(() => 1)
        await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          yield* TestClock.setTime(500000)
          const store = yield* PersistedQueue.makeStoreRedis({ prefix })
          yield* store.offer({
            name: queueName,
            id,
            element,
            isCustomId,
            ...(deduplicate === null ? {} : { deduplicate }),
            ...(delayMs === null ? {} : { delay: Duration.millis(delayMs) }),
          })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer())))))
        add("w22.pq.offer." + name, "w22_pq_offer", { prefix, name: queueName, id, element, isCustomId, deduplicate, delayMs, nowMs: 500000 }, { calls: normLock(fake.calls) })
      }

      const pqTakeCases = [
        ["max_attempts_1_dlq", "fail_last", 1, 0],
        ["max_attempts_5_zero_delay", "fail", 5, 0],
        ["max_attempts_5_success", "success", 5, 500],
      ]
      for (const [name, mode, maxAttempts, retryMs] of pqTakeCases) {
        const calls = []
        let takes = 0
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "EVALSHA" && args.some((a) => typeof a === "string" && a.includes("lock:"))) {
              takes++
              if (takes === 1) return Effect.succeed([JSON.stringify({ id: "j-1", element: "{\"v\":1}" }), mode === "fail_last" ? String(maxAttempts) : "1", "lk1"])
              return Effect.succeed([])
            }
            return Effect.succeed(1)
          }),
        })))
        const out = await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          const store = yield* PersistedQueue.makeStoreRedis({ prefix: "q:" })
          const exit = yield* Effect.exit(Effect.scoped(Effect.gen(function* () {
            const item = yield* store.take({ name: "jobs", maxAttempts, retryDelay: () => Effect.succeed(Duration.millis(retryMs)) })
            if (mode === "fail" || mode === "fail_last") return yield* Effect.fail("err")
            return { id: item.id, attempts: item.attempts, element: item.element }
          })))
          yield* TestClock.adjust(Duration.millis(10))
          return Exit.isSuccess(exit) ? { ok: true, item: exit.value } : { ok: false }
        })).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, redis), TestClock.layer())), Effect.timeout("3 seconds")))
        add("w22.pq.take." + name, "w22_pq_take", { prefix: "q:", name: "jobs", mode, maxAttempts, retryMs }, { result: out, calls: normLock(calls) })
      }

      const pqCleanupCases = [
        ["empty_scan", "q:", 2000000, 30000, 60000, { "0": ["0", []] }],
        ["multi_page_scan", "q:", 2000000, 30000, null, { "0": ["42", ["q:a:ids"]], "42": ["0", ["q:b:ids"]] }],
        ["multi_queue_failed", "pq:", 2000000, 10000, 20000, { "0": ["0", ["pq:q1:ids", "pq:q2:ids"]] }],
      ]
      for (const [name, prefix, nowMs, ttlMs, failedTtlMs, scanPages] of pqCleanupCases) {
        const calls = []
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "SCAN") {
              const cur = args[0]
              const pat = args[2]
              if (pat.endsWith(":failed")) {
                const page = scanPages[cur] ?? ["0", []]
                return Effect.succeed([page[0], page[1].map((k) => k.replace(/:ids$/, ":failed"))])
              }
              return Effect.succeed(scanPages[cur] ?? ["0", []])
            }
            return Effect.succeed(1)
          }),
        })))
        await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          yield* TestClock.setTime(nowMs)
          const store = yield* PersistedQueue.makeStoreRedis({ prefix })
          yield* store.cleanup({
            timeToLive: Duration.millis(ttlMs),
            failedTimeToLive: failedTtlMs === null ? undefined : Duration.millis(failedTtlMs),
          })
        })).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, redis), TestClock.layer())), Effect.timeout("3 seconds")))
        add("w22.pq.cleanup." + name, "w22_pq_cleanup", { prefix, nowMs, ttlMs, failedTtlMs, scanPages }, { calls: normLock(calls) })
      }

      // --- 6. RESP2 codec deep & error cases (+12 cases) ---
      const w22Enc = [
        ["empty_cmd", []],
        ["single_arg", ["INFO"]],
        ["ten_args", ["HSET", "h", "f1", "v1", "f2", "v2", "f3", "v3", "f4", "v4"]],
        ["long_300", ["SET", "big", "x".repeat(300)]],
        ["ctrl_chars", ["SET", "ctrl", "\t\r\n\u0000\u001b"]],
      ]
      for (const [name, args] of w22Enc) {
        const wire = "*" + args.length + "\r\n" + args.map((a) => "$" + Buffer.byteLength(a, "utf8") + "\r\n" + a + "\r\n").join("")
        add("w22.resp.encode." + name, "resp_encode", { args }, { wire })
      }
      const w22Dec = [
        ["chunked_2byte", ["*2", "\r\n", "$3", "\r\n", "ab", "c\r", "\n:", "7\r", "\n"], { kind: "Array", v: [{ kind: "Bulk", v: "abc" }, { kind: "Integer", v: "7" }] }],
        ["crlf_boundary", ["+PONG\r", "\n"], { kind: "Simple", v: "PONG" }],
        ["mixed_5_types", ["*5\r\n+OK\r\n-ERR x\r\n:123\r\n$2\r\nhi\r\n$-1\r\n"], { kind: "Array", v: [{ kind: "Simple", v: "OK" }, { kind: "Error", v: "ERR x" }, { kind: "Integer", v: "123" }, { kind: "Bulk", v: "hi" }, { kind: "Null" }] }],
        ["nested_empty_arrays", ["*3\r\n*0\r\n*0\r\n*1\r\n*0\r\n"], { kind: "Array", v: [{ kind: "Array", v: [] }, { kind: "Array", v: [] }, { kind: "Array", v: [{ kind: "Array", v: [] }] }] }],
      ]
      for (const [name, chunks, expected] of w22Dec) {
        add("w22.resp.decode." + name, "resp_decode", { chunks }, expected)
      }
      const w22DecErr = [
        ["unknown_prefix", "?bad\r\n"],
        ["invalid_int", ":notanint\r\n"],
        ["neg_bulk_len", "$-5\r\n"],
      ]
      for (const [name, wire] of w22DecErr) {
        add("w22.resp.decode_err." + name, "w22_resp_decode_err", { wire }, { ok: false })
      }
    }


    // -------------------------------------------------------------------------
    // Wave 27: Deep RESP2, Pipelining, Redis.eval, Persistence, RateLimiter,
    //          CircuitBreaker & PersistedQueue parity (+184 cases)
    // -------------------------------------------------------------------------
    {
      const Cause = await load("Cause")

      // --- 1. RESP2 encode (+15), decode (+15), decode_err (+15), pipeline (+15) ---
      const w27Enc = [
        ["get_simple", ["GET", "mykey"]],
        ["set_px_nx", ["SET", "lock:1", "tok", "PX", "30000", "NX"]],
        ["set_ex", ["SET", "sess:9", "val", "EX", "3600"]],
        ["mget_3", ["MGET", "a", "b", "c"]],
        ["mset_3", ["MSET", "k1", "v1", "k2", "v2", "k3", "v3"]],
        ["del_4", ["DEL", "a", "b", "c", "d"]],
        ["keys_glob", ["KEYS", "store\\*:*"]],
        ["scan_match_count", ["SCAN", "0", "MATCH", "q:*:ids", "COUNT", "100"]],
        ["script_load", ["SCRIPT", "LOAD", "return redis.call('GET', KEYS[1])"]],
        ["evalsha_2keys", ["EVALSHA", "da39a3ee5e6b4b0d3255bfef95601890afd80709", "2", "k1", "k2", "arg1"]],
        ["publish_utf8", ["PUBLISH", "ch:通知", "你好🚀世界"]],
        ["subscribe_multi", ["SUBSCRIBE", "ch:1", "ch:2", "ch:3"]],
        ["psubscribe", ["PSUBSCRIBE", "events:*", "alerts:?"]],
        ["zadd_nx", ["ZADD", "q:delayed", "NX", "1700000000000", "item-1"]],
        ["embedded_crlf_quotes", ["SET", "k\"'\\", "line1\r\nline2\r\n"]],
      ]
      for (const [name, args] of w27Enc) {
        const wire = "*" + args.length + "\r\n" + args.map((a) => "$" + Buffer.byteLength(a, "utf8") + "\r\n" + a + "\r\n").join("")
        add("w27.resp.encode." + name, "resp_encode", { args }, { wire })
      }

      const w27Dec = [
        ["simple_empty", ["+\r\n"], { kind: "Simple", v: "" }],
        ["err_wrongtype", ["-WRONGTYPE Operation against a key holding the wrong kind of value\r\n"], { kind: "Error", v: "WRONGTYPE Operation against a key holding the wrong kind of value" }],
        ["err_noscript", ["-NOSCRIPT No matching script. Please use EVAL.\r\n"], { kind: "Error", v: "NOSCRIPT No matching script. Please use EVAL." }],
        ["err_moved", ["-MOVED 3999 127.0.0.1:6381\r\n"], { kind: "Error", v: "MOVED 3999 127.0.0.1:6381" }],
        ["int_zero", [":0\r\n"], { kind: "Integer", v: "0" }],
        ["int_neg1", [":-1\r\n"], { kind: "Integer", v: "-1" }],
        ["int64_max", [":9223372036854775807\r\n"], { kind: "Integer", v: "9223372036854775807" }],
        ["int64_min", [":-9223372036854775808\r\n"], { kind: "Integer", v: "-9223372036854775808" }],
        ["bulk_empty", ["$0\r\n\r\n"], { kind: "Bulk", v: "" }],
        ["bulk_embedded_crlf", ["$8\r\nab\r\ncd\r\n\r\n"], { kind: "Bulk", v: "ab\r\ncd\r\n" }],
        ["bulk_utf8_emoji", ["$16\r\n你好🚀世界\r\n"], { kind: "Bulk", v: "你好🚀世界" }],
        ["bulk_1byte_stream", ["$", "4", "\r", "\n", "t", "e", "s", "t", "\r", "\n"], { kind: "Bulk", v: "test" }],
        ["null_array", ["*-1\r\n"], { kind: "Null" }],
        ["pubsub_pmessage", ["*4\r\n$8\r\npmessage\r\n$5\r\nnews*\r\n$7\r\nnews.us\r\n$5\r\nhello\r\n"], { kind: "Array", v: [{ kind: "Bulk", v: "pmessage" }, { kind: "Bulk", v: "news*" }, { kind: "Bulk", v: "news.us" }, { kind: "Bulk", v: "hello" }] }],
        ["nested_6_deep", ["*1\r\n*1\r\n*1\r\n*1\r\n*1\r\n*1\r\n:42\r\n"], { kind: "Array", v: [{ kind: "Array", v: [{ kind: "Array", v: [{ kind: "Array", v: [{ kind: "Array", v: [{ kind: "Array", v: [{ kind: "Integer", v: "42" }] }] }] }] }] }] }],
      ]
      for (const [name, chunks, expected] of w27Dec) {
        add("w27.resp.decode." + name, "resp_decode", { chunks }, expected)
      }

      const w27DecErr = [
        ["bulk_bad_crlf", "$3\r\nabcXX"],
        ["bulk_bad_lf", "$3\r\nabc\rX"],
        ["bulk_neg2", "$-2\r\n"],
        ["bulk_neg100", "$-100\r\n"],
        ["array_neg2", "*-2\r\n"],
        ["array_neg99", "*-99\r\n"],
        ["int_empty", ":\r\n"],
        ["int_float", ":12.34\r\n"],
        ["int_overflow", ":9223372036854775808\r\n"],
        ["bulk_len_alpha", "$abc\r\n"],
        ["array_len_alpha", "*xyz\r\n"],
        ["truncated_simple", "+OK"],
        ["truncated_bulk", "$5\r\nabc"],
        ["truncated_array", "*2\r\n+OK\r\n"],
        ["trailing_bytes", "+OK\r\n+EXTRA\r\n"],
      ]
      for (const [name, wire] of w27DecErr) {
        add("w27.resp.decode_err." + name, "w22_resp_decode_err", { wire }, { ok: false })
      }

      const w27Pipe = [
        ["two_simple", ["+OK\r\n+PONG\r\n"], [{ kind: "Simple", v: "OK" }, { kind: "Simple", v: "PONG" }]],
        ["three_mixed", ["+OK\r\n:42\r\n$3\r\nfoo\r\n"], [{ kind: "Simple", v: "OK" }, { kind: "Integer", v: "42" }, { kind: "Bulk", v: "foo" }]],
        ["five_all_types", ["+OK\r\n-ERR x\r\n:0\r\n$-1\r\n*0\r\n"], [{ kind: "Simple", v: "OK" }, { kind: "Error", v: "ERR x" }, { kind: "Integer", v: "0" }, { kind: "Null" }, { kind: "Array", v: [] }]],
        ["split_mid_frame", ["+OK\r\n$5\r\nhel", "lo\r\n:99\r\n"], [{ kind: "Simple", v: "OK" }, { kind: "Bulk", v: "hello" }, { kind: "Integer", v: "99" }]],
        ["split_mid_crlf", ["+A\r", "\n+B\r", "\n+C\r\n"], [{ kind: "Simple", v: "A" }, { kind: "Simple", v: "B" }, { kind: "Simple", v: "C" }]],
        ["split_1byte_2frames", [":", "1", "\r", "\n", ":", "2", "\r", "\n"], [{ kind: "Integer", v: "1" }, { kind: "Integer", v: "2" }]],
        ["pubsub_two_msgs", ["*3\r\n$7\r\nmessage\r\n$2\r\nc1\r\n$1\r\na\r\n*3\r\n$7\r\nmessage\r\n$2\r\nc2\r\n$1\r\nb\r\n"], [
          { kind: "Array", v: [{ kind: "Bulk", v: "message" }, { kind: "Bulk", v: "c1" }, { kind: "Bulk", v: "a" }] },
          { kind: "Array", v: [{ kind: "Bulk", v: "message" }, { kind: "Bulk", v: "c2" }, { kind: "Bulk", v: "b" }] },
        ]],
        ["array_then_null", ["*2\r\n$1\r\nx\r\n$-1\r\n$-1\r\n"], [{ kind: "Array", v: [{ kind: "Bulk", v: "x" }, { kind: "Null" }] }, { kind: "Null" }]],
        ["error_then_ok", ["-NOSCRIPT\r\n$40\r\n0123456789012345678901234567890123456789\r\n+OK\r\n"], [
          { kind: "Error", v: "NOSCRIPT" },
          { kind: "Bulk", v: "0123456789012345678901234567890123456789" },
          { kind: "Simple", v: "OK" },
        ]],
        ["empty_bulks", ["$0\r\n\r\n$0\r\n\r\n$0\r\n\r\n"], [{ kind: "Bulk", v: "" }, { kind: "Bulk", v: "" }, { kind: "Bulk", v: "" }]],
        ["nested_arrays_pipe", ["*1\r\n*2\r\n:1\r\n:2\r\n*1\r\n*1\r\n+Z\r\n"], [
          { kind: "Array", v: [{ kind: "Array", v: [{ kind: "Integer", v: "1" }, { kind: "Integer", v: "2" }] }] },
          { kind: "Array", v: [{ kind: "Array", v: [{ kind: "Simple", v: "Z" }] }] },
        ]],
        ["utf8_bulks_pipe", ["$6\r\n你好\r\n$4\r\n🚀\r\n"], [{ kind: "Bulk", v: "你好" }, { kind: "Bulk", v: "🚀" }]],
        ["int_extremes_pipe", [":9223372036854775807\r\n:-9223372036854775808\r\n"], [{ kind: "Integer", v: "9223372036854775807" }, { kind: "Integer", v: "-9223372036854775808" }]],
        ["split_chunks_3", ["*2\r\n$3\r", "\nabc\r\n$3\r\ndef", "\r\n+DONE\r\n"], [
          { kind: "Array", v: [{ kind: "Bulk", v: "abc" }, { kind: "Bulk", v: "def" }] },
          { kind: "Simple", v: "DONE" },
        ]],
        ["null_array_and_bulk", ["*-1\r\n$-1\r\n*0\r\n"], [{ kind: "Null" }, { kind: "Null" }, { kind: "Array", v: [] }]],
      ]
      for (const [name, chunks, values] of w27Pipe) {
        add("w27.resp.pipeline." + name, "w27_resp_pipeline", { chunks }, { values })
      }

      // --- 2. Redis.eval (+15 cases) ---
      const w27EvalReplies = [
        ["empty_bulk", "", { kind: "Bulk", v: "" }],
        ["neg_int", -42, { kind: "Integer", v: "-42" }],
        ["zero_int", 0, { kind: "Integer", v: "0" }],
        ["unicode_bulk", "你好世界", { kind: "Bulk", v: "你好世界" }],
        ["nested_2d_array", [["a", 1], ["b", 2]], { kind: "Array", v: [{ kind: "Array", v: [{ kind: "Bulk", v: "a" }, { kind: "Integer", v: "1" }] }, { kind: "Array", v: [{ kind: "Bulk", v: "b" }, { kind: "Integer", v: "2" }] }] }],
        ["array_with_nulls", ["x", null, "y"], { kind: "Array", v: [{ kind: "Bulk", v: "x" }, { kind: "Null" }, { kind: "Bulk", v: "y" }] }],
        ["empty_array", [], { kind: "Array", v: [] }],
        ["null_reply", null, { kind: "Null" }],
      ]
      for (const [name, jsReply, mbtReply] of w27EvalReplies) {
        const fake = await makeFakeRedis(() => jsReply)
        const script = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return '" + name + "'" })
        await Effect.runPromise(fake.redis.eval(script)("k"))
        add("w27.eval." + name, "w22_eval", { variant: "reply", lua: script.lua, key: "k", reply: mbtReply }, { value: mbtReply, calls: normCalls(fake.calls) })
      }
      for (const [name, args] of [
        ["zero_keys_empty_args", []],
        ["zero_keys_4_args", ["a", "b", "c", "d"]],
        ["zero_keys_unicode", ["键", "值🚀"]],
      ]) {
        const fake = await makeFakeRedis(() => "ok:" + name)
        const script = Redis.script((...as) => as, { numberOfKeys: 0, lua: "return '" + name + "'" })
        const r = await Effect.runPromise(fake.redis.eval(script)(...args))
        add("w27.eval." + name, "w22_eval", { variant: "zero_keys", lua: script.lua, args, reply: { kind: "Bulk", v: "ok:" + name } }, { ok: true, value: r, calls: normCalls(fake.calls) })
      }
      for (const [name, keys, args] of [
        ["multi_1k_0a", ["k1"], []],
        ["multi_5k_3a", ["k1", "k2", "k3", "k4", "k5"], ["a1", "a2", "a3"]],
      ]) {
        const fake = await makeFakeRedis(() => keys.length + args.length)
        const script = Redis.script((...all) => all, { numberOfKeys: keys.length, lua: "return #KEYS + #ARGV -- " + name })
        const r = await Effect.runPromise(fake.redis.eval(script)(...keys, ...args))
        add("w27.eval." + name, "w22_eval", { variant: "multi_keys", lua: script.lua, keys, args, reply: { kind: "Integer", v: String(keys.length + args.length) } }, { ok: true, value: String(r), calls: normCalls(fake.calls) })
      }
      for (const [name, err] of [
        ["err_wrongtype", "WRONGTYPE Operation against a key holding the wrong kind of value"],
        ["err_busy", "BUSY Redis is busy running a script"],
      ]) {
        const fake = await makeFakeRedis((cmd) => cmd === "EVALSHA" ? { __fail: err } : "OK")
        const script = Redis.script((k) => [k], { numberOfKeys: 1, lua: "return redis.call('GET', KEYS[1]) -- " + name })
        const exit = await Effect.runPromise(Effect.exit(fake.redis.eval(script)("k1")))
        add("w27.eval." + name, "w22_eval", { variant: "non_noscript_error", lua: script.lua, key: "k1", err }, { ok: Exit.isSuccess(exit), calls: normCalls(fake.calls) })
      }

      // --- 3. Persistence.layerBackingRedis (+25 cases) ---
      const w27NsCases = [
        ["star_only", "*"],
        ["qmark_only", "?"],
        ["bracket_range", "[a-z0-9]"],
        ["backslash_twice", "a\\\\b"],
        ["percent_colon", "p%:q"],
        ["unicode_colon", "商店:订单"],
        ["empty_store", ""],
        ["all_globs", "*?[a]\\:x"],
      ]
      for (const [name, storeId] of w27NsCases) {
        const fake = await makeFakeRedis((cmd) => cmd === "KEYS" ? [] : "OK")
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make(storeId)
          yield* store.set("k", exitObj("v"), undefined)
          yield* store.clear
        }).pipe(Effect.provide(Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis)))))
        add("w27.persistence.ns." + name, "w22_persistence_ns", { storeId, key: "k" }, { calls: normCalls(fake.calls) })
      }

      const w27TtlCases = [
        ["1ms", Duration.millis(1)],
        ["500ms", Duration.millis(500)],
        ["1s", Duration.seconds(1)],
        ["60s", Duration.seconds(60)],
        ["24h", Duration.hours(24)],
        ["365d", Duration.days(365)],
        ["no_ttl", undefined],
        ["fail_exit_ttl", Duration.seconds(30)],
      ]
      for (const [name, ttl] of w27TtlCases) {
        const fake = await makeFakeRedis(() => "OK")
        const payload = exitObj(name)
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make("ttl27")
          yield* store.set("k:" + name, payload, ttl)
        }).pipe(Effect.provide(Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis)))))
        add("w27.persistence.ttl." + name, "w22_persistence_ttl", {
          storeId: "ttl27",
          key: "k:" + name,
          value: JSON.stringify(payload),
          ttlMs: ttl === undefined ? null : Duration.toMillis(ttl),
        }, { calls: normCalls(fake.calls) })
      }

      const w27SetManyCases = [
        ["dup_keys_last_wins", "sm27a", [["k1", JSON.stringify(exitObj("v1")), 1000], ["k1", JSON.stringify(exitObj("v2")), 5000]]],
        ["six_no_ttl", "sm27b", [1, 2, 3, 4, 5, 6].map((i) => ["k" + i, JSON.stringify(exitObj(i)), null])],
        ["six_all_ttl", "sm27c", [1, 2, 3, 4, 5, 6].map((i) => ["k" + i, JSON.stringify(exitObj(i)), i * 1000])],
        ["unicode_special_keys", "sm27d", [["键:1", JSON.stringify(exitObj("你好")), 2000], ["a*b?c", JSON.stringify(exitObj("ok")), null]]],
        ["single_with_ttl", "sm27e", [["only", JSON.stringify(exitObj("one")), 1500]]],
      ]
      for (const [name, storeId, entries] of w27SetManyCases) {
        const fake = await makeFakeRedis(() => "OK")
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make(storeId)
          yield* store.setMany(entries.map(([k, v, ttlMs]) => [k, JSON.parse(v), ttlMs === null ? undefined : Duration.millis(ttlMs)]))
        }).pipe(Effect.provide(Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis)))))
        add("w27.persistence.set_many." + name, "w22_persistence_set_many", { storeId, entries }, { calls: normCalls(fake.calls) })
      }

      const w27ClearRemCases = [
        ["clear_empty", "clr0", "clear", [], "k1"],
        ["clear_one", "clr1", "clear", ["clr1:a"], "k1"],
        ["clear_four", "clr4", "clear", ["clr4:a", "clr4:b", "clr4:c", "clr4:d"], "k1"],
        ["remove_special", "rem1", "remove", [], "a*b?c:你好"],
      ]
      for (const [name, storeId, mode, keysReply, key] of w27ClearRemCases) {
        const fake = await makeFakeRedis((cmd) => {
          if (cmd === "KEYS") return keysReply
          if (cmd === "DEL") return keysReply.length
          return "OK"
        })
        await Effect.runPromise(Effect.gen(function* () {
          const bp = yield* Persistence.BackingPersistence
          const store = yield* bp.make(storeId)
          if (mode === "clear") yield* store.clear
          else yield* store.remove(key)
        }).pipe(Effect.provide(Layer.provide(Persistence.layerBackingRedis, Layer.succeed(Redis.Redis, fake.redis)))))
        add("w27.persistence." + name, "w27_persistence_clear_remove", { storeId, mode, keysReply, key }, { calls: normCalls(fake.calls) })
      }

      // --- 4. RateLimiter.makeStoreRedis (+28 cases) ---
      const w27RlFixed = [
        ["t1_l1_ok", "rl:", "f1", 1, 1000, 1, [0, 1000]],
        ["t1_l1_deny", "rl:", "f2", 1, 1000, 1, [-1, 500]],
        ["t10_l50", "rl:", "f3", 10, 5000, 50, [40, 4900]],
        ["short_100ms", "rl:", "f4", 1, 100, 10, [9, 95]],
        ["long_60s", "rl:", "f5", 5, 60000, 100, [95, 59500]],
        ["no_limit_big", "rl:", "f6", 20, 3000, null, [0, 3000]],
        ["special_key", "rl%:", "user:a*b?", 2, 2000, 10, [8, 1800]],
        ["unicode_key", "限流:", "用户:1", 3, 1500, 5, [2, 1200]],
      ]
      for (const [name, prefix, key, tokens, refillMs, limit, reply] of w27RlFixed) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          return yield* store.fixedWindow({ key, tokens, refillRate: Duration.millis(refillMs), ...(limit === null ? {} : { limit }) })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w27.rl.fixed." + name, "w22_rl_fixed", { prefix, key, tokens, refillMs, limit, reply }, { result: out, calls: normCalls(fake.calls) })
      }

      const w27RlBucket = [
        ["exact_zero", "tb:", "b1", 5, 5, 1000, false, ["0", "0"]],
        ["overflow_neg", "tb:", "b2", 10, 5, 1000, true, ["-5", "1000"]],
        ["no_overflow_neg", "tb:", "b3", 10, 5, 1000, false, ["-5", "1000"]],
        ["small_frac", "tb:", "b4", 0.1, 1.0, 200, false, ["0.9", "20"]],
        ["large_cap", "app:tb:", "b5", 50, 1000, 60000, true, ["950", "0"]],
        ["single_token", "tb:", "b6", 1, 1, 500, false, ["0", "500"]],
        ["special_prefix", "tb*:", "k:1", 2, 8, 2500, false, ["6", "0"]],
        ["unicode_bucket", "桶:", "键:2", 1, 4, 1000, true, ["3", "0"]],
      ]
      for (const [name, prefix, key, tokens, limit, refillMs, allowOverflow, reply] of w27RlBucket) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          return yield* store.tokenBucket({ key, tokens, limit, refillRate: Duration.millis(refillMs), allowOverflow })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w27.rl.bucket." + name, "w22_rl_bucket", { prefix, key, tokens, limit, refillMs, allowOverflow, reply }, { result: out, calls: normCalls(fake.calls) })
      }

      const w27RlAdaptConsume = [
        ["inactive_0", "ad:", "c1", 1, 1000, [0, 0, "inactive"]],
        ["learning_delay", "ad:", "c2", 2, 5000, [1200, 3, "learning"]],
        ["learned_ok", "ad:", "c3", 5, 10000, [0, 12, "learned"]],
        ["cooldown_long", "ad:", "c4", 1, 30000, [15000, 8, "cooldown"]],
        ["special_key", "ad%:", "svc:a*b", 4, 2000, [500, 2, "learning"]],
        ["unicode_key", "适配:", "服务:1", 1, 4000, [0, 1, "inactive"]],
      ]
      for (const [name, prefix, key, tokens, windowMs, reply] of w27RlAdaptConsume) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          return yield* store.adaptiveConsume({ key, tokens, fallbackWindow: Duration.millis(windowMs) })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w27.rl.adaptive_consume." + name, "w22_rl_adaptive_consume", { prefix, key, tokens, windowMs, reply }, { delayMs: Duration.toMillis(out.delay), epoch: out.epoch, phase: out.phase, calls: normCalls(fake.calls) })
      }

      const w27RlAdaptFb = [
        ["ok_200_t5", "ad:", "fb1", 2, 5, 200, null],
        ["ok_201_zero_ra", "ad:", "fb2", 3, 1, 201, 0],
        ["rate_429_500ms", "ad:", "fb3", 5, 2, 429, 500],
        ["rate_429_30s", "ad:", "fb4", 9, 10, 429, 30000],
        ["err_500_no_ra", "rl:", "fb5", 1, 1, 500, null],
        ["err_503_with_ra", "ad%:", "svc:1", 6, 3, 503, 2500],
      ]
      for (const [name, prefix, key, epoch, tokens, status, retryAfterMs] of w27RlAdaptFb) {
        const fake = await makeFakeRedis(() => "OK")
        await Effect.runPromise(Effect.gen(function* () {
          const store = yield* RateLimiter.makeStoreRedis({ prefix })
          yield* store.adaptiveFeedback({ key, epoch, tokens, status, ...(retryAfterMs === null ? {} : { retryAfter: Duration.millis(retryAfterMs) }) })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer()))))
        add("w27.rl.adaptive_feedback." + name, "w22_rl_adaptive_feedback", { prefix, key, epoch, tokens, status, retryAfterMs }, { calls: normCalls(fake.calls) })
      }

      // --- 5. CircuitBreaker.layerStoreRedis (+28 cases) ---
      const w27CbState = [
        ["closed_custom", "svc:cb:", "k1", 5000, 60000, ["Closed", "0", "0", "0"]],
        ["open_short", "cb:", "k2", 30000, 300000, ["Open", "100", "1", "0"]],
        ["open_long", "cb:", "k3", 30000, 300000, ["Open", "120000", "12", "0"]],
        ["half_open_idle", "cb:", "k4", 15000, 120000, ["HalfOpen", 0, 2, 0]],
        ["half_open_probing2", "app:cb:", "k5", 10000, 60000, ["HalfOpen", 0, 7, 1]],
        ["unicode_key", "熔断:", "服务:1", 20000, 180000, ["Closed", "0", "0", "0"]],
      ]
      for (const [name, prefix, key, probeLeaseMs, idleTtlMs, reply] of w27CbState) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          return yield* store.state(key)
        }).pipe(Effect.provide(Layer.provide(
          CircuitBreaker.layerStoreRedis({ prefix, probeLease: Duration.millis(probeLeaseMs), idleTimeToLive: Duration.millis(idleTtlMs) }),
          Layer.succeed(Redis.Redis, fake.redis),
        ))))
        const normState = out._tag === "Open"
          ? { tag: "Open", retryAfterMs: Duration.toMillis(out.retryAfter), consecutiveOpenings: out.consecutiveOpenings }
          : out._tag === "HalfOpen"
          ? { tag: "HalfOpen", probing: out.probing, consecutiveOpenings: out.consecutiveOpenings }
          : { tag: "Closed" }
        add("w27.cb.state." + name, "w22_cb_state", { prefix, key, probeLeaseMs, idleTtlMs, reply }, { state: normState, calls: normCalls(fake.calls) })
      }

      const w27CbAdmit = [
        ["closed_gen0", "cb:", "ad1", 10000, ["ok", "0", 0, 0, 0]],
        ["closed_gen42", "app:cb:", "ad2", 20000, ["ok", "42", 0, 0, 0]],
        ["half_open_probe_moved", "cb:", "ad3", 15000, ["ok", "9", 1, 3, 1]],
        ["half_open_probe_stay", "cb:", "ad4", 15000, ["ok", "10", 1, 1, 0]],
        ["rejected_open_1ms", "cb:", "ad5", 30000, ["open", "1"]],
        ["rejected_open_60s", "svc:cb:", "ad6", 30000, ["open", "60000"]],
      ]
      for (const [name, prefix, key, probeLeaseMs, reply] of w27CbAdmit) {
        const fake = await makeFakeRedis(() => reply)
        const out = await Effect.runPromise(Effect.scoped(Effect.exit(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          return yield* store.admit(key)
        }))).pipe(Effect.provide(Layer.merge(
          Layer.provide(
            CircuitBreaker.layerStoreRedis({ prefix, probeLease: Duration.millis(probeLeaseMs) }),
            Layer.succeed(Redis.Redis, fake.redis),
          ),
          TestClock.layer(),
        ))))
        const normAdmit = Exit.isSuccess(out)
          ? {
              ok: true,
              generation: String(out.value.generation),
              probe: out.value.probe,
              consecutiveOpenings: out.value.consecutiveOpenings,
              movedToHalfOpen: out.value.transition !== undefined,
            }
          : { ok: false }
        add("w27.cb.admit." + name, "w22_cb_admit", { prefix, key, probeLeaseMs, reply }, { result: normAdmit, calls: normCalls(fake.calls) })
      }

      const w27CbRecord = [
        ["consec1_fail_open", "cb:", "rc1", "1", "Failure", { _tag: "Consecutive", maxFailures: 1 }, 1000, ["closed-open", "1"]],
        ["consec3_fail_none", "cb:", "rc2", "1", "Failure", { _tag: "Consecutive", maxFailures: 3 }, 5000, ["none", "0"]],
        ["consec10_succ_none", "cb:", "rc3", "2", "Success", { _tag: "Consecutive", maxFailures: 10 }, 5000, ["none", "0"]],
        ["consec_halfopen_open", "cb:", "rc4", "5", "Failure", { _tag: "Consecutive", maxFailures: 3 }, 15000, ["halfopen-open", "3"]],
        ["consec_halfopen_closed", "cb:", "rc5", "6", "Success", { _tag: "Consecutive", maxFailures: 3 }, 5000, ["halfopen-closed", "0"]],
        ["rate_05_open", "cb:", "rc6", "7", "Failure", { _tag: "Rate", threshold: 0.5, size: 10, minimumCalls: 5 }, 10000, ["closed-open", "1"]],
        ["rate_025_none", "cb:", "rc7", "8", "Failure", { _tag: "Rate", threshold: 0.25, size: 20, minimumCalls: 4 }, 10000, ["none", "0"]],
        ["rate_succ_none", "cb:", "rc8", "9", "Success", { _tag: "Rate", threshold: 0.5, size: 10, minimumCalls: 5 }, 10000, ["none", "0"]],
        ["rate_halfopen_open", "app:cb:", "rc9", "10", "Failure", { _tag: "Rate", threshold: 0.5, size: 10, minimumCalls: 5 }, 30000, ["halfopen-open", "4"]],
        ["rate_halfopen_closed", "app:cb:", "rc10", "11", "Success", { _tag: "Rate", threshold: 0.5, size: 10, minimumCalls: 5 }, 5000, ["halfopen-closed", "0"]],
        ["rate_100pct_open", "cb:", "rc11", "12", "Failure", { _tag: "Rate", threshold: 1.0, size: 5, minimumCalls: 5 }, 2000, ["closed-open", "2"]],
        ["unicode_record", "熔断:", "服务:2", "13", "Failure", { _tag: "Consecutive", maxFailures: 2 }, 3000, ["closed-open", "1"]],
      ]
      for (const [name, prefix, key, generation, outcome, policy, openForMs, reply] of w27CbRecord) {
        const fake = await makeFakeRedis(() => reply)
        const tripPolicy = policy._tag === "Consecutive"
          ? CircuitBreaker.consecutive(policy.maxFailures)
          : CircuitBreaker.rate({ threshold: policy.threshold, size: policy.size, minimumCalls: policy.minimumCalls })
        const tr = await Effect.runPromise(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          return yield* store.record({ key, generation: Number(generation), outcome, tripPolicy, openFor: Duration.millis(openForMs) })
        }).pipe(Effect.provide(Layer.provide(CircuitBreaker.layerStoreRedis({ prefix }), Layer.succeed(Redis.Redis, fake.redis)))))
        const normTr = tr === undefined
          ? "None"
          : tr.from === "Closed" && tr.to === "Open" ? "ClosedToOpen:" + tr.consecutiveOpenings
          : tr.from === "HalfOpen" && tr.to === "Open" ? "HalfOpenToOpen:" + tr.consecutiveOpenings
          : tr.from === "HalfOpen" && tr.to === "Closed" ? "HalfOpenToClosed"
          : "Other:" + tr.from + "->" + tr.to
        add("w27.cb.record." + name, "w22_cb_record", { prefix, key, generation, outcome, policy, openForMs, reply }, { transition: normTr, calls: normCalls(fake.calls) })
      }

      for (const [name, prefix, key, generation, probeLeaseMs, renewReply] of [
        ["renew_short_ok", "cb:", "rn27_1", "1", 3000, 1],
        ["renew_short_fail", "cb:", "rn27_2", "2", 3000, 0],
        ["renew_long_ok", "svc:cb:", "rn27_3", "99", 60000, 1],
        ["renew_long_fail", "svc:cb:", "rn27_4", "100", 60000, 0],
      ]) {
        const calls = []
        let evals = 0
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "EVALSHA") {
              evals++
              if (evals === 1) return Effect.succeed(["admitted", generation, 1, 1, 1])
              return Effect.succeed(renewReply)
            }
            return Effect.succeed(1)
          }),
        })))
        await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          const store = yield* CircuitBreaker.CircuitBreakerStore
          yield* store.admit(key)
          yield* TestClock.adjust(Duration.millis(Math.floor(probeLeaseMs / 3) + 1))
        }).pipe(Effect.provide(Layer.merge(
          Layer.provide(
            CircuitBreaker.layerStoreRedis({ prefix, probeLease: Duration.millis(probeLeaseMs) }),
            Layer.succeed(Redis.Redis, redis),
          ),
          TestClock.layer(),
        )))))
        const normed = normCalls(calls).slice(2)
        add("w27.cb." + name, "w22_cb_renew", { prefix, key, generation, probeLeaseMs, reply: renewReply }, { renewed: renewReply === 1, calls: normed })
      }

      // --- 6. PersistedQueue.makeStoreRedis (+28 cases) ---
      const expireAllSha = "6c0f9adf910a1fff951b4b2c08b7e292f574794e"
      const normLock = (calls) => normCalls(calls).map((c) => ({
        cmd: c.cmd,
        args: c.args.map((a) => typeof a === "string" ? a.replace(/lock:[0-9a-f-]{36}:/g, "lock:<uuid>:") : a),
      })).filter((c) => !((c.cmd === "EVALSHA" && c.args[0] === expireAllSha) || (c.cmd === "SCRIPT" && c.args[1] === expireAllSha)))
      const w27PqOffer = [
        ["custom_no_dedup", "q:", "emails", "e-1", "{\"a\":1}", true, null, null],
        ["custom_forever_delay", "q:", "emails", "e-2", "{\"a\":2}", true, "forever", 500],
        ["custom_until_exec_1ms", "q:", "emails", "e-3", "1", true, "untilExecuted", 1],
        ["auto_until_exec", "q:", "emails", "a-1", "2", false, "untilExecuted", null],
        ["auto_delayed_5s", "pq:", "jobs", "a-2", "[1,2,3]", false, null, 5000],
        ["delayed_24h", "pq:", "jobs", "e-4", "null", true, "forever", 86400000],
        ["unicode_queue_elem", "队列:", "邮件:v1", "任务-1", "你好🚀", true, "untilExecuted", 250],
        ["special_id_chars", "q:", "jobs", "id'1\"2;3", "ok", true, "forever", null],
        ["empty_payload", "q:", "jobs", "e-empty", "", true, null, null],
        ["nested_payload", "app:q:", "orders", "ord-9", "{\"items\":[{\"sku\":\"x\",\"qty\":2}]}", true, "untilExecuted", 1500],
      ]
      for (const [name, prefix, queueName, id, element, isCustomId, deduplicate, delayMs] of w27PqOffer) {
        const fake = await makeFakeRedis(() => 1)
        await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          yield* TestClock.setTime(500000)
          const store = yield* PersistedQueue.makeStoreRedis({ prefix })
          yield* store.offer({
            name: queueName,
            id,
            element,
            isCustomId,
            ...(deduplicate === null ? {} : { deduplicate }),
            ...(delayMs === null ? {} : { delay: Duration.millis(delayMs) }),
          })
        }).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, fake.redis), TestClock.layer())))))
        add("w27.pq.offer." + name, "w22_pq_offer", { prefix, name: queueName, id, element, isCustomId, deduplicate, delayMs, nowMs: 500000 }, { calls: normLock(fake.calls) })
      }

      const w27PqTake = [
        ["max2_fail_retry", "fail", 2, 250],
        ["max2_fail_last", "fail_last", 2, 250],
        ["max3_success", "success", 3, 1000],
        ["max10_fail_5s", "fail", 10, 5000],
        ["max10_fail_last", "fail_last", 10, 5000],
        ["max1_success", "success", 1, 0],
      ]
      for (const [name, mode, maxAttempts, retryMs] of w27PqTake) {
        const calls = []
        let takes = 0
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "EVALSHA" && args.some((a) => typeof a === "string" && a.includes("lock:"))) {
              takes++
              if (takes === 1) return Effect.succeed([JSON.stringify({ id: "j-1", element: "{\"v\":1}" }), mode === "fail_last" ? String(maxAttempts) : "1", "lk1"])
              return Effect.succeed([])
            }
            return Effect.succeed(1)
          }),
        })))
        const out = await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          const store = yield* PersistedQueue.makeStoreRedis({ prefix: "q:" })
          const exit = yield* Effect.exit(Effect.scoped(Effect.gen(function* () {
            const item = yield* store.take({ name: "jobs", maxAttempts, retryDelay: () => Effect.succeed(Duration.millis(retryMs)) })
            if (mode === "fail" || mode === "fail_last") return yield* Effect.fail("err")
            return { id: item.id, attempts: item.attempts, element: item.element }
          })))
          yield* TestClock.adjust(Duration.millis(10))
          return Exit.isSuccess(exit) ? { ok: true, item: exit.value } : { ok: false }
        })).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, redis), TestClock.layer())), Effect.timeout("3 seconds")))
        add("w27.pq.take." + name, "w22_pq_take", { prefix: "q:", name: "jobs", mode, maxAttempts, retryMs }, { result: out, calls: normLock(calls) })
      }

      const w27PqTakeExt = [
        ["interrupt_max3", "q:", "jobs", "interrupt", 3, 1000],
        ["interrupt_max1", "pq:", "jobs", "interrupt", 1, 500],
        ["dead_letter_max5", "q:", "jobs", "dead_letter", 5, 1000],
        ["dead_letter_max1", "pq:", "jobs", "dead_letter", 1, 0],
        ["die_max3_retry", "q:", "jobs", "die", 3, 750],
        ["die_max1_dlq", "pq:", "jobs", "die", 1, 750],
      ]
      for (const [name, prefix, queueName, mode, maxAttempts, retryMs] of w27PqTakeExt) {
        const calls = []
        let takes = 0
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "EVALSHA" && args.some((a) => typeof a === "string" && a.includes("lock:"))) {
              takes++
              if (takes === 1) return Effect.succeed([JSON.stringify({ id: "j-1", element: "{\"v\":1}" }), "1", "lk1"])
              return Effect.succeed([])
            }
            return Effect.succeed(1)
          }),
        })))
        const out = await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          const store = yield* PersistedQueue.makeStoreRedis({ prefix })
          const exit = yield* Effect.exit(Effect.scoped(Effect.gen(function* () {
            yield* store.take({ name: queueName, maxAttempts, retryDelay: () => Effect.succeed(Duration.millis(retryMs)) })
            if (mode === "interrupt") return yield* Effect.interrupt
            if (mode === "dead_letter") return yield* Effect.fail({ _tag: "~effect/persistence/PersistedQueue/DeadLetter", cause: Cause.fail("poison") })
            return yield* Effect.die("defect_boom")
          })))
          yield* TestClock.adjust(Duration.millis(10))
          return Exit.isSuccess(exit) ? { ok: true } : { ok: false }
        })).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, redis), TestClock.layer())), Effect.timeout("3 seconds")))
        add("w27.pq.take_ext." + name, "w27_pq_take_ext", { prefix, name: queueName, mode, maxAttempts, retryMs }, { result: out, calls: normLock(calls) })
      }

      const w27PqCleanup = [
        ["single_queue_no_failed", "q:", 3000000, 5000, null, { "0": ["0", ["q:emails:ids"]] }],
        ["three_page_scan", "q:", 3000000, 10000, 20000, { "0": ["10", ["q:a:ids"]], "10": ["20", ["q:b:ids"]], "20": ["0", ["q:c:ids"]] }],
        ["zero_ttls", "pq:", 3000000, 0, 0, { "0": ["0", ["pq:jobs:ids"]] }],
        ["large_ttls", "pq:", 5000000000, 86400000, 2592000000, { "0": ["0", ["pq:q1:ids", "pq:q2:ids"]] }],
        ["empty_middle_page", "q:", 3000000, 60000, null, { "0": ["7", []], "7": ["0", ["q:z:ids"]] }],
        ["custom_prefix_multi", "app:q:", 3000000, 15000, 45000, { "0": ["0", ["app:q:x:ids", "app:q:y:ids", "app:q:z:ids"]] }],
      ]
      for (const [name, prefix, nowMs, ttlMs, failedTtlMs, scanPages] of w27PqCleanup) {
        const calls = []
        const redis = await Effect.runPromise(Effect.scoped(Redis.make({
          send: (command, ...args) => Effect.suspend(() => {
            calls.push({ command, args })
            if (command === "SCRIPT" && args[0] === "LOAD") return Effect.succeed(sha1(args[1]))
            if (command === "SCAN") {
              const cur = args[0]
              const pat = args[2]
              if (pat.endsWith(":failed")) {
                const page = scanPages[cur] ?? ["0", []]
                return Effect.succeed([page[0], page[1].map((k) => k.replace(/:ids$/, ":failed"))])
              }
              return Effect.succeed(scanPages[cur] ?? ["0", []])
            }
            return Effect.succeed(1)
          }),
        })))
        await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
          yield* TestClock.setTime(nowMs)
          const store = yield* PersistedQueue.makeStoreRedis({ prefix })
          yield* store.cleanup({
            timeToLive: Duration.millis(ttlMs),
            failedTimeToLive: failedTtlMs === null ? undefined : Duration.millis(failedTtlMs),
          })
        })).pipe(Effect.provide(Layer.merge(Layer.succeed(Redis.Redis, redis), TestClock.layer())), Effect.timeout("3 seconds")))
        add("w27.pq.cleanup." + name, "w22_pq_cleanup", { prefix, nowMs, ttlMs, failedTtlMs, scanPages }, { calls: normLock(calls) })
      }
    }

    return cases
  },
}
