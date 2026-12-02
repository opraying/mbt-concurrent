// Cron: parse/format round trips, match, and next/prev over many instants in
// UTC, fixed offsets and DST-observing IANA zones (zone tables are recorded
// from Effect's DateTime so the MoonBit side needs no tz database).
export const zoneIds = [
  "America/New_York", "Europe/London", "Australia/Lord_Howe", "Asia/Kathmandu", "Pacific/Chatham", "America/St_Johns"
]

// Offset table of a named zone between 2018 and 2032: initial offset and the
// exact UTC millisecond of every transition.
export async function zoneTable(DT, id) {
  const zone = DT.zoneMakeNamedUnsafe(id)
  const off = (ms) => DT.zonedOffset(DT.makeZonedUnsafe(ms, { timeZone: zone }))
  const start = Date.UTC(2018, 0, 1)
  const end = Date.UTC(2032, 0, 1)
  const transitions = []
  let prev = off(start)
  const hour = 3600000
  for (let t = start + hour; t <= end; t += hour) {
    const o = off(t)
    if (o !== prev) {
      let lo = t - hour
      let hi = t
      while (hi - lo > 1) {
        const mid = Math.floor((lo + hi) / 2)
        if (off(mid) === prev) lo = mid
        else hi = mid
      }
      transitions.push([hi, o])
      prev = o
    }
  }
  return { id, initial: off(start), transitions }
}

export const suite = {
  name: "cron",
  pkg: "Schedule",
  async cases({ load }) {
    const C = await load("Cron")
    const DT = await load("DateTime")
    const R = await load("Result")
    const out = []
    const add = (id, op, input, fn, tags = []) => {
      let res
      try {
        res = fn()
      } catch {
        res = { raised: true }
      }
      out.push({ id: op + "/" + id, op, tags, in: input, out: res })
    }
    const zones = []
    for (const id of zoneIds) {
      const table = await zoneTable(DT, id)
      zones.push(id)
      add(id, "zone", table, () => table.transitions.length)
    }
    const zoneOf = (z) =>
      z === "UTC" ? DT.zoneMakeNamedUnsafe("UTC") : z.startsWith("+") || z.startsWith("-")
      ? DT.zoneMakeOffset((z.startsWith("-") ? -1 : 1) * (Number(z.slice(1, 3)) * 60 + Number(z.slice(4, 6))) * 60000)
      : DT.zoneMakeNamedUnsafe(z)

    const exprs = [
      "* * * * *", "0 * * * *", "*/15 * * * *", "0 0 * * *", "30 2 * * *", "0 9 * * 1-5", "0 0 1 * *",
      "0 0 1 1 *", "0 0 29 2 *", "0 0 31 * *", "0 12 * * 0", "0 12 * * 7", "0 0 13 * 5", "15 10 1,15 * *",
      "0 0 * * mon,wed,fri", "0 0 1 jan,jul *", "0-10/5 0 * * *", "5/10 * * * *", "0 1-23/6 * * *",
      "0 22 * * 1-5", "59 23 31 12 *", "0 0 8-14 * 1", "30 1 * * *", "30 2 * * 0", "0 3 * 3,10,11 0",
      "*/7 */5 * * *", "0 0 1-7 * 1", "0 */2 * * *", "1 1 1 1 1",
      "0 0 0 * * *", "*/20 * * * * *", "30 30 2 * * *", "0 0 12 1 1 *", "15,45 * * * * *", "0 30 1 * * 0"
    ]
    const invalid = [
      "", "* * * *", "* * * * * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "* * 32 * *", "* * * 0 *",
      "* * * 13 *", "* * * * 8", "*/0 * * * *", "5-1 * * * *", "a * * * *", "1-2-3 * * * *", "*/61 * * * *",
      "1,,2 * * * *", "-1 * * * *", "* * * foo *", "* * * * sun-sat", "*/1.5 * * * *", "0 0 1 */2 *",
      "0 0 * * */2", "1/0 * * * *", "  0  0  *  *  *  ", "0\t0 * * *", "61 * * * * *"
    ]
    for (const e of [...exprs, ...invalid]) {
      add(JSON.stringify(e), "parse", e, () => {
        const r = C.parse(e, "UTC")
        return R.isSuccess(r) ? C.format(r.success, { includeSeconds: true }) : null
      })
      add(JSON.stringify(e), "format", e, () => {
        const r = C.parse(e, "UTC")
        return R.isSuccess(r) ? C.format(r.success) : null
      })
    }

    const zoneSet = ["UTC", "+05:30", "-08:00", "America/New_York", "Europe/London", "Australia/Lord_Howe", "Asia/Kathmandu", "Pacific/Chatham", "America/St_Johns"]
    // Instants: ordinary dates, month/year ends, leap days and the hours
    // around 2024's DST transitions in both hemispheres.
    const instants = [
      "2024-01-01T00:00:00Z", "2024-02-28T23:59:59Z", "2024-02-29T12:34:56Z", "2024-03-10T06:30:00Z",
      "2024-03-10T07:30:00Z", "2024-03-31T00:30:00Z", "2024-03-31T01:30:00Z", "2024-04-06T14:30:00Z",
      "2024-04-06T15:30:00Z", "2024-09-28T13:00:00Z", "2024-10-27T00:30:00Z", "2024-10-27T01:30:00Z",
      "2024-11-03T05:30:00Z", "2024-11-03T06:30:00Z", "2024-12-31T23:59:59.999Z", "2025-06-15T08:00:00.500Z",
      "2023-02-28T10:00:00Z", "2026-07-04T00:00:00Z"
    ].map((s) => Date.parse(s))
    const dstExprs = new Set(["30 2 * * *", "30 1 * * *", "30 2 * * 0", "0 3 * 3,10,11 0", "* * * * *", "*/15 * * * *", "0 * * * *", "30 30 2 * * *", "0 30 1 * * 0", "0 0 * * *"])
    for (const z of zoneSet) {
      const tz = zoneOf(z)
      for (const e of exprs) {
        const cron = C.parseUnsafe(e, tz)
        const pick = z === "UTC" || dstExprs.has(e) ? instants : instants.filter((_, i) => i % 4 === 0)
        for (const from of pick) {
          const input = [e, z, from]
          add(`${z}|${e}|${from}`, "next", input, () => C.next(cron, new Date(from)).getTime())
          add(`${z}|${e}|${from}`, "prev", input, () => C.prev(cron, new Date(from)).getTime())
          if (z === "UTC" || z === "America/New_York") {
            add(`${z}|${e}|${from}`, "match", input, () => C.match(cron, new Date(from)))
          }
        }
      }
    }
    // Sequences: the first 12 occurrences from a fixed instant.
    for (const z of ["UTC", "America/New_York", "Europe/London", "Australia/Lord_Howe"]) {
      for (const e of ["30 1 * * *", "30 2 * * *", "0 */6 * * *", "0 0 29 2 *", "*/30 * * * *"]) {
        const cron = C.parseUnsafe(e, zoneOf(z))
        for (const from of [Date.parse("2024-03-09T00:00:00Z"), Date.parse("2024-10-26T00:00:00Z"), Date.parse("2024-04-05T12:00:00Z")]) {
          add(`${z}|${e}|${from}`, "sequence", [e, z, from], () => {
            const it = C.sequence(cron, new Date(from))
            const xs = []
            for (let i = 0; i < 12; i++) xs.push(it.next().value.getTime())
            return xs
          })
        }
      }
    }
    return out
  }
}