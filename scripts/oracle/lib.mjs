// Shared helpers for oracle suites.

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
  // Transitions are months apart, so a 6-hour scan cannot miss one.
  const hour = 6 * 3600000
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

// Zone descriptor used by suites: "UTC", a fixed "+HH:MM"/"-HH:MM" offset, or
// one of zoneIds (rebuilt on the MoonBit side from the recorded table).
export function zoneOf(DT, z) {
  if (z === "UTC") return DT.zoneMakeNamedUnsafe("UTC")
  if (z.startsWith("+") || z.startsWith("-")) {
    const sign = z.startsWith("-") ? -1 : 1
    return DT.zoneMakeOffset(sign * (Number(z.slice(1, 3)) * 60 + Number(z.slice(4, 6))) * 60000)
  }
  return DT.zoneMakeNamedUnsafe(z)
}

// Run fn, recording a thrown error as {raised: true}.
export function attempt(fn) {
  try {
    return fn()
  } catch {
    return { raised: true }
  }
}