// Duration: string/ISO parsing, formatting, parts, conversions and arithmetic.
export const suite = {
  name: "duration",
  pkg: "Concurrent",
  async cases({ load }) {
    const D = await load("Duration")
    const O = await load("Option")
    const enc = (d) =>
      d.value._tag === "Infinity" ? "Infinity" : d.value._tag === "NegativeInfinity" ? "-Infinity" : D.toNanosUnsafe(d).toString()
    // Effect keeps whole-millisecond durations in its Millis representation
    // (what Duration.millis/seconds/... build) and the rest as bigint Nanos.
    const dec = (s) => {
      if (s === "Infinity") return D.infinity
      if (s === "-Infinity") return D.negativeInfinity
      const n = BigInt(s)
      return n % 1000000n === 0n ? D.millis(Number(n / 1000000n)) : D.nanos(n)
    }
    const subMilli = (s) => s !== "Infinity" && s !== "-Infinity" && BigInt(s) % 1000000n !== 0n
    const negative = (r) => typeof r === "string" && r.startsWith("-") && r !== "-0"
    const opt = (o, f) => (O.isSome(o) ? f(o.value) : null)
    const out = []
    const add = (id, op, input, fn, tag) => {
      let res
      try {
        res = fn()
      } catch {
        res = { raised: true }
      }
      const tags = tag ? tag(res).filter(Boolean) : []
      out.push({ id: op + "/" + id, op, tags, in: input, out: res })
    }
    // Inputs the MoonBit parser accepts on purpose although Effect's
    // fromInput regex does not (short units, surrounding whitespace,
    // case-insensitive "infinity"/"inf").
    const lenient = new Set(["infinity", "inf", "10s", "10 s", "10ms", "5m", "2h", "1d", "1w", " 10 seconds", "10 seconds ", "10 Seconds", "10 SECONDS"])
    const values = [
      "0", "1", "999", "1000", "1500", "999999", "1000000", "1500000", "999999999", "1000000000",
      "1500000000", "59000000000", "60000000000", "61001000001", "3599999999999", "3600000000000",
      "86400000000000", "90061001000001", "604800000000000", "123456789012345", "-1", "-1500000",
      "-1000000000", "-86400000000001", "Infinity", "-Infinity"
    ]
    const small = ["0", "1", "1500000", "1000000000", "61001000001", "86400000000000", "-1", "-1000000000", "-86400000000001", "Infinity", "-Infinity"]

    const inputs = [
      "0 nanos", "1 nano", "10 nanos", "5 micros", "1 micro", "1 milli", "10 millis", "1.5 millis", "1 second",
      "10 seconds", "1.5 seconds", "0.001 seconds", "2 minutes", "1.25 minutes", "3 hours", "1 day", "2 days",
      "1 week", "3 weeks", "0.5 weeks", "-5 seconds", "-1 day", "-0 seconds", "-1.5 millis", "Infinity", "-Infinity",
      "infinity", "inf", "10s", "10 s", "10ms", "5m", "2h", "1d", "1w", "10  seconds", " 10 seconds", "10 seconds ",
      "10 Seconds", "10 SECONDS", "10", "seconds", "", "1.5.5 seconds", ".5 seconds", "5. seconds", "1e3 millis",
      "+5 seconds", "10\tseconds", "1 secondss", "1.123456789 seconds", "1.5 nanos", "1.5 micros", "2.25 hours",
      "9007199254740993 nanos", "1000000 weeks"
    ]
    for (const s of inputs) {
      add(JSON.stringify(s), "fromInput", s, () => opt(D.fromInput(s), enc), (r) => [
        lenient.has(s) && "lenient-parse",
        typeof r === "string" && r.length > 19 && "int64-range"
      ])
    }

    const isoIn = [
      "PT0S", "P0D", "PT1S", "PT1.5S", "PT1,5S", "PT0.000000001S", "PT0.0000000001S", "PT1H30M", "P1DT2H", "P1W2D",
      "P1W", "PT36H", "-PT1.5S", "+PT1S", "-P1D", "-PT0S", "P", "PT", "P1M", "P1Y", "PT1.5H", "PT1.5H30M", "PT1H1.5M",
      "PT1M1.5S", "P1.5D", "PT1.123456789S", "pt1s", "P1DT", "PT1S1M", "P2D1W", "PT01H", "P10000D", " PT1S", "PT-1S"
    ]
    for (const s of isoIn) add(JSON.stringify(s), "fromIso", s, () => opt(D.fromIso(s), enc))

    for (const v of values) {
      const d = dec(v)
      add(v, "format", v, () => D.format(d))
      add(v, "formatIso", v, () => opt(D.formatIso(d), (x) => x))
      add(v, "parts", v, () => {
        const p = D.parts(d)
        return [p.days, p.hours, p.minutes, p.seconds, p.millis, p.nanos]
      })
      add(v, "toNanos", v, () => opt(D.toNanos(d), (n) => n.toString()))
      add(v, "toMillis", v, () => D.toMillis(d), (r) => [Number.isFinite(r) && !Number.isInteger(r) && "int64-millis"])
      add(v, "toSeconds", v, () => D.toSeconds(d))
      add(v, "toMinutes", v, () => D.toMinutes(d))
      add(v, "toHours", v, () => D.toHours(d))
      add(v, "toDays", v, () => D.toDays(d))
      add(v, "toWeeks", v, () => D.toWeeks(d))
      add(v, "toHrTime", v, () => D.toHrTime(d))
      add(v, "predicates", v, () => [D.isZero(d), D.isPositive(d), D.isNegative(d), D.isFinite(d)])
      add(v, "abs", v, () => enc(D.abs(d)))
      add(v, "negate", v, () => enc(D.negate(d)))
    }
    for (const a of values) {
      for (const b of values) {
        const x = dec(a)
        const y = dec(b)
        add(a + "," + b, "compare", [a, b], () => D.Order(x, y))
        if (small.includes(a) && small.includes(b)) {
          add(a + "," + b, "sum", [a, b], () => enc(D.sum(x, y)))
          add(a + "," + b, "subtract", [a, b], () => enc(D.subtract(x, y)), (r) => [negative(r) && "non-negative-arith"])
          add(a + "," + b, "min", [a, b], () => enc(D.min(x, y)))
          add(a + "," + b, "max", [a, b], () => enc(D.max(x, y)))
          add(a + "," + b, "equals", [a, b], () => D.equals(x, y))
        }
      }
    }
    const bounds = [["0", "1000000000"], ["1000000", "60000000000"], ["-1000000000", "1000000000"], ["0", "Infinity"]]
    for (const v of values) {
      for (const [lo, hi] of bounds) {
        add(v + "," + lo + "," + hi, "clamp", [v, lo, hi], () => enc(D.clamp(dec(v), { minimum: dec(lo), maximum: dec(hi) })))
        add(v + "," + lo + "," + hi, "between", [v, lo, hi], () => D.between(dec(v), { minimum: dec(lo), maximum: dec(hi) }))
      }
    }
    const intFactors = [0, 1, 2, 3, -1, -2, 1000]
    const fracFactors = [0.5, 1.5, 0.1, 2.5, -0.5, 1e-9]
    const divisors = [1, 2, 3, 7, -2, 0.5, 1.5, 0, -0, NaN, Infinity, -Infinity]
    for (const v of small) {
      const d = dec(v)
      const signed = (f) => (r) => [(f < 0 || negative(r)) && "non-negative-arith"]
      for (const f of intFactors) add(v + "*" + f, "times", [v, f], () => enc(D.times(d, f)), signed(f))
      for (const f of fracFactors) add(v + "*" + f, "scale", [v, f], () => enc(D.times(d, f)), signed(f))
      for (const f of divisors) {
        const fs = Object.is(f, -0) ? "-0" : String(f)
        const fin = Object.is(f, -0) ? "-0" : f
        const tag = (r) => [
          (f < 0 || Object.is(f, -0) || negative(r)) && "non-negative-arith",
          subMilli(v) && "nanos-backed-division"
        ]
        add(v + "/" + fs, "divide", [v, fin], () => opt(D.divide(d, f), enc), tag)
        add(v + "/" + fs, "divideUnsafe", [v, fin], () => enc(D.divideUnsafe(d, f)), tag)
      }
    }
    // Unit constructors keep negative values (Effect has no clamping).
    // (Effect has no micros constructor.) Past the Int64 nanosecond range ours
    // saturates to +-Infinity (tag int64-range).
    const units = { nanos: 1n, millis: 1000000n, seconds: 1000000000n, minutes: 60000000000n, hours: 3600000000000n, days: 86400000000000n, weeks: 604800000000000n }
    for (const [u, scale] of Object.entries(units)) {
      for (const n of [0, 1, 5, -1, -5, 1000, -1000, 2147483647, -2147483648]) {
        const ns = BigInt(n) * scale
        const big = ns > 9223372036854775807n || ns < -9223372036854775807n
        add(u + "(" + n + ")", "make", [u, n], () => enc(u === "nanos" ? D.nanos(BigInt(n)) : D[u](n)), () => [big && "int64-range"])
      }
    }
    return out
  }
}