// DateTime: string parsing, ISO formatting, parts, calendar math, rounding
// and wall-clock zone resolution (with DST disambiguation) in UTC, fixed
// offsets and DST-observing zones.
import { attempt, zoneIds, zoneOf, zoneTable } from "../lib.mjs"

export const suite = {
  name: "datetime",
  pkg: "Data",
  async cases({ load }) {
    const DT = await load("DateTime")
    const O = await load("Option")
    const D = await load("Duration")
    const out = []
    const add = (id, op, input, fn, tags = []) => out.push({ id: op + "/" + id, op, tags, in: input, out: attempt(fn) })
    for (const id of zoneIds) {
      const table = await zoneTable(DT, id)
      add(id, "zone", table, () => table.transitions.length)
    }

    const strings = [
      "2024-01-01", "2024-01-01T00:00:00Z", "2024-01-01T12:34:56.789Z", "2024-02-29T23:59:59.999Z", "2023-02-29",
      "2024-13-01", "2024-00-10", "2024-04-31", "2024-01-01T24:00:00Z", "2024-01-01T23:60:00Z", "2024-01-01T12:00:00+01:00",
      "2024-01-01T12:00:00-0530", "2024-01-01T12:00:00+14:00", "2024-01-01T12:00", "2024-01-01T12:00:00",
      "2024-01-01 12:00:00Z", "2024", "2024-06", "+002024-01-01T00:00:00Z", "-000001-01-01T00:00:00Z", "1970-01-01T00:00:00Z",
      "1969-12-31T23:59:59.999Z", "2024-1-1", "2024-01-01T12:00:00.5Z", "2024-01-01T12:00:00.123456Z", "2024-01-01T12Z",
      "", "not a date", "2024-01-01T12:00:00z", "2024-01-01t12:00:00Z", "2024-01-01T12:00:00+01", "March 7, 2024",
      "2024/01/01", "Mon, 01 Jan 2024 00:00:00 GMT", " 2024-01-01", "2024-01-01T00:00:00.000+00:00"
    ]
    // Impossible calendar dates that JS Date rolls over into the next month/day.
    const overflow = new Set(["2023-02-29", "2024-04-31", "2024-01-01T24:00:00Z"])
    const iso = /^([+-]\d{6}|\d{4})(-\d{2}(-\d{2})?)?([T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?([Zz]|[+-]\d{2}(:?\d{2})?)?)?$/
    for (const s of strings) {
      add(JSON.stringify(s), "make", s, () => O.getOrNull(O.map(DT.make(s), DT.toEpochMillis)), [
        !iso.test(s) && "js-date-lenient",
        overflow.has(s) && "js-date-overflow"
      ])
    }

    const instants = [
      "2024-01-15T10:20:30.456Z", "2024-02-29T23:59:59.999Z", "2024-03-10T06:59:59.999Z", "2024-03-10T07:00:00Z",
      "2024-03-31T00:30:00Z", "2024-03-31T01:30:00Z", "2024-04-06T15:30:00Z", "2024-10-06T15:59:00Z",
      "2024-10-27T00:30:00Z", "2024-10-27T01:30:00Z", "2024-11-03T05:30:00Z", "2024-11-03T06:30:00Z",
      "2024-12-31T23:59:59.999Z", "2020-02-29T12:00:00Z", "1999-12-31T23:30:00Z", "2023-01-31T12:00:00Z"
    ].map((s) => Date.parse(s))
    const roundingInstants = new Set(instants.filter((_, i) => i % 2 === 0))
    const zones = ["UTC", "+05:30", "-03:00", "+13:45", ...zoneIds]
    const parts = (p) => [p.year, p.month, p.day, p.hour, p.minute, p.second, p.millisecond, p.weekDay]
    const amounts = [
      { years: 1 }, { months: 1 }, { months: -1 }, { years: 1, months: 1 }, { months: -25 }, { weeks: 1 },
      { days: 1 }, { days: -40 }, { hours: 24 }, { minutes: 90 }, { milliseconds: 1 }, { months: 1, days: 1, hours: 1, minutes: 1 }
    ]
    const units = ["millisecond", "second", "minute", "hour", "day", "week", "month", "year"]
    for (const z of zones) {
      const tz = zoneOf(DT, z)
      for (const ms of instants) {
        const dt = z === "UTC" ? DT.makeUnsafe(ms) : DT.makeZonedUnsafe(ms, { timeZone: tz })
        const key = `${z}|${ms}`
        const input = [z, ms]
        add(key, "formatIso", input, () => DT.formatIso(dt))
        add(key, "formatIsoDate", input, () => DT.formatIsoDate(dt))
        add(key, "formatIsoDateUtc", input, () => DT.formatIsoDateUtc(dt))
        add(key, "formatIsoOffset", input, () => DT.formatIsoOffset(dt))
        if (z !== "UTC") {
          add(key, "formatIsoZoned", input, () => DT.formatIsoZoned(dt))
          add(key, "zonedOffsetIso", input, () => DT.zonedOffsetIso(dt))
        }
        add(key, "toParts", input, () => parts(DT.toParts(dt)))
        add(key, "toPartsUtc", input, () => parts(DT.toPartsUtc(dt)))
        for (const a of amounts) {
          const k = Object.entries(a).map(([u, n]) => u + n).join(",")
          add(key + "|" + k, "add", [z, ms, a], () => DT.toEpochMillis(DT.add(dt, a)))
          add(key + "|" + k, "subtract", [z, ms, a], () => DT.toEpochMillis(DT.subtract(dt, a)))
        }
        for (const u of roundingInstants.has(ms) ? units : []) {
          for (const w of u === "week" ? [0, 1, 6] : [0]) {
            const k = key + "|" + u + "|" + w
            add(k, "startOf", [z, ms, u, w], () => DT.toEpochMillis(DT.startOf(dt, u, { weekStartsOn: w })))
            add(k, "endOf", [z, ms, u, w], () => DT.toEpochMillis(DT.endOf(dt, u, { weekStartsOn: w })))
            add(k, "nearest", [z, ms, u, w], () => DT.toEpochMillis(DT.nearest(dt, u, { weekStartsOn: w })))
          }
        }
        if (z !== "UTC") {
          // The instant's UTC fields read as wall-clock time in the zone.
          for (const d of ["compatible", "earlier", "later", "reject"]) {
            add(key + "|" + d, "adjust", [z, ms, d], () =>
              DT.toEpochMillis(DT.makeZonedUnsafe(ms, { timeZone: tz, adjustForTimeZone: true, disambiguation: d })))
          }
        }
        for (const p of [{ day: 31 }, { month: 2 }, { hour: 2, minute: 30 }, { year: 2023, month: 2, day: 29 }]) {
          const k = key + "|" + Object.entries(p).map(([u, n]) => u + n).join(",")
          add(k, "setParts", [z, ms, p], () => DT.toEpochMillis(DT.setParts(dt, p)))
          add(k, "setPartsUtc", [z, ms, p], () => DT.toEpochMillis(DT.setPartsUtc(dt, p)))
        }
      }
    }
    // Wall-clock times inside the 2024 gaps and overlaps, adjusted with each
    // disambiguation.
    const walls = [
      ["America/New_York", "2024-03-10T02:30:00Z"], ["America/New_York", "2024-11-03T01:30:00Z"],
      ["Europe/London", "2024-03-31T01:15:00Z"], ["Europe/London", "2024-10-27T01:45:00Z"],
      ["Australia/Lord_Howe", "2024-04-07T01:45:00Z"], ["Australia/Lord_Howe", "2024-10-06T02:15:00Z"],
      ["Pacific/Chatham", "2024-04-07T02:50:00Z"], ["Pacific/Chatham", "2024-09-29T03:10:00Z"],
      ["America/St_Johns", "2024-03-10T02:00:00Z"], ["America/St_Johns", "2024-11-03T01:00:00Z"]
    ]
    for (const [z, s] of walls) {
      const ms = Date.parse(s)
      for (const d of ["compatible", "earlier", "later", "reject"]) {
        add(`${z}|${s}|${d}`, "adjust", [z, ms, d], () =>
          DT.toEpochMillis(DT.makeZonedUnsafe(ms, { timeZone: zoneOf(DT, z), adjustForTimeZone: true, disambiguation: d })))
      }
    }
    for (const z of ["+05:30", "-08:00", "+00:00", "UTC", "Etc/UTC", "GMT", "GMT+05:30", "+0530", "-12", "+24:00", "+25:00", "bogus"]) {
      add(JSON.stringify(z), "zoneFromString", z, () => O.getOrNull(O.map(DT.zoneFromString(z), DT.zoneToString)))
    }
    for (const a of instants.slice(0, 6)) {
      for (const b of instants.slice(8, 15)) {
        add(a + "|" + b, "distance", [a, b], () => D.toMillis(DT.distance(DT.makeUnsafe(a), DT.makeUnsafe(b))))
      }
    }
    return out
  }
}