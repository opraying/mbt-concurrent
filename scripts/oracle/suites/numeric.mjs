// Data numerics and versions: BigDecimal, Rational, SemVer, SemVerRange and
// ByteSize. Values travel as strings (BigDecimal/Rational/SemVer formatted by
// Effect's `format`); `null` is Option.none, {raised: true} a thrown error.
import { attempt } from "../lib.mjs"

export const suite = {
  name: "numeric",
  pkg: "Data",
  async cases({ load }) {
    const B = await load("BigDecimal")
    const Q = await load("Rational")
    const SV = await load("SemVer")
    const SR = await load("SemVerRange")
    const BS = await load("ByteSize")
    const O = await load("Option")
    const opt = (o, f = (x) => x) => (O.isSome(o) ? f(o.value) : null)
    const out = []
    const add = (id, op, input, value, tags) => out.push({ id: `${op}/${id}`, op, tags, in: input, out: value })

    // ---- BigDecimal
    const decStrings = [
      "0", "1", "-1", "0.1", "-0.5", "12.345", "100", "1.0", "-12.3400", "0.0001", "999.999", "7", "3", "2.5", "3.5", "-2.5",
      "-3.5", "0.05", "123456789012345678901234567890.5", "-0.000123", "1e3", "1.5e-3", "-2E+2", "5.55", "-0.045"
    ]
    const invalidDec = ["", "abc", "1.2.3", ".5", "5.", "-", "+1", "1e", " 1", "0x10", "1_000", "Infinity", "--1", "1e1.5"]
    for (const s of [...decStrings, ...invalidDec]) {
      add(JSON.stringify(s), "bd.fromString", s, opt(B.fromString(s), B.format))
    }
    const D = (s) => B.fromStringUnsafe(s)
    const modes = ["ceil", "floor", "to-zero", "from-zero", "half-ceil", "half-floor", "half-to-zero", "half-from-zero", "half-even", "half-odd"]
    for (const s of decStrings) {
      const x = D(s)
      add(s, "bd.unary", s, {
        format: B.format(x), exp: B.toExponential(x), normalized: B.format(B.normalize(x)), abs: B.format(B.abs(x)),
        negate: B.format(B.negate(x)), sign: B.sign(x), isInteger: B.isInteger(x), isZero: B.isZero(x),
        isPositive: B.isPositive(x), isNegative: B.isNegative(x), number: B.toNumberUnsafe(x)
      })
      for (const scale of [-1, 0, 1, 2]) {
        add(`${s}|${scale}`, "bd.scaled", [s, scale], {
          floor: B.format(B.floor(x, scale)), ceil: B.format(B.ceil(x, scale)), truncate: B.format(B.truncate(x, scale)),
          scale: B.format(B.scale(x, scale)),
          round: modes.map((mode) => B.format(B.round(x, { scale, mode })))
        })
      }
    }
    const pairs = ["0", "1", "-1", "0.1", "-0.5", "12.345", "7", "3", "-2.5", "0.05", "123456789012345678901234567890.5", "2"]
    for (const a of pairs) {
      for (const b of pairs) {
        const x = D(a), y = D(b)
        add(`${a}|${b}`, "bd.binary", [a, b], {
          sum: B.format(B.sum(x, y)), subtract: B.format(B.subtract(x, y)), multiply: B.format(B.multiply(x, y)),
          divide: opt(B.divide(x, y), B.format), remainder: opt(B.remainder(x, y), B.format),
          compare: B.Order(x, y), equals: B.equals(x, y), min: B.format(B.min(x, y)), max: B.format(B.max(x, y))
        })
      }
    }
    for (const d of [0, 0.1, 1 / 3, 1e21, 1e-7, 123.456, -42.5, 2 ** 53 + 2, 5e-324, 1.7976931348623157e308, NaN, Infinity]) {
      add(String(d), "bd.fromNumber", d, opt(B.fromNumber(d), B.format))
    }

    // ---- Rational
    const fracs = [[1n, 3n], [2n, 4n], [-3n, 6n], [0n, 5n], [5n, 1n], [7n, -2n], [-1n, -3n], [22n, 7n], [1n, 1000000007n], [10n, 4n]]
    for (const [n, d] of [...fracs, [1n, 0n]]) {
      add(`${n}/${d}`, "q.make", [String(n), String(d)], opt(Q.make(n, d), Q.format))
    }
    const R = ([n, d]) => Q.makeUnsafe(n, d)
    for (const f of fracs) {
      const x = R(f)
      add(`${f[0]}/${f[1]}`, "q.unary", [String(f[0]), String(f[1])], {
        format: Q.format(x), abs: Q.format(Q.abs(x)), negate: Q.format(Q.negate(x)), sign: Q.sign(x),
        isInteger: Q.isInteger(x), number: Q.toNumberUnsafe(x),
        pow: [-2, 0, 1, 3].map((e) => opt(Q.pow(x, e), Q.format)),
        nthRoot: [2, 3].map((e) => opt(Q.nthRoot(x, e), Q.format)),
        toBigDecimal: [0, 2, 5].flatMap((scale) => ["half-even", "floor", "ceil"].map((mode) => B.format(Q.toBigDecimal(x, { scale, mode }))))
      })
      for (const g of fracs) {
        const y = R(g)
        add(`${f[0]}/${f[1]}|${g[0]}/${g[1]}`, "q.binary", [String(f[0]), String(f[1]), String(g[0]), String(g[1])], {
          sum: Q.format(Q.sum(x, y)), subtract: Q.format(Q.subtract(x, y)), multiply: Q.format(Q.multiply(x, y)),
          divide: opt(Q.divide(x, y), Q.format), compare: Q.Order(x, y), equals: Q.equals(x, y)
        })
      }
    }
    for (const d of [0, 0.1, 0.5, -0.75, 1 / 3, 123.456, 1e-7, 2 ** 60, NaN]) {
      add(String(d), "q.fromNumber", d, opt(Q.fromNumber(d), Q.format))
    }
    for (const s of ["1.25", "-0.5", "0", "3", "0.001"]) {
      add(s, "q.fromBigDecimal", s, Q.format(Q.fromBigDecimal(D(s))))
    }

    // ---- SemVer
    const versions = [
      "0.0.0", "1.0.0", "1.2.3", "1.2.3-alpha", "1.2.3-alpha.1", "1.2.3-alpha.beta", "1.2.3-beta.2", "1.2.3-beta.11", "1.2.3-rc.1",
      "1.2.3+build.5", "1.2.3-alpha.1+b5", "2.0.0", "2.0.0-0", "0.1.0", "0.0.3", "10.20.30", "1.0.0-x.7.z.92", "3.1.4-1"
    ]
    const invalidVersions = ["", "1", "1.2", "v1.2.3", "01.2.3", "1.02.3", "1.2.3-", "1.2.3+", "1.2.3-01", "1.2.3-a..b", "a.b.c", " 1.2.3", "1.2.3.4", "-1.2.3"]
    for (const s of [...versions, ...invalidVersions]) {
      const v = attempt(() => SV.parseUnsafe(s))
      add(JSON.stringify(s), "sv.parse", s, v.raised ? v : {
        format: SV.format(v), prerelease: SV.isPrerelease(v), initial: SV.isInitialDevelopment(v), build: SV.hasBuild(v),
        release: SV.format(SV.release(v)), major: SV.format(SV.bumpMajor(v)), minor: SV.format(SV.bumpMinor(v)),
        patch: SV.format(SV.bumpPatch(v)),
        bumps: ["premajor", "preminor", "prepatch", "prerelease"].flatMap((t) => [
          attempt(() => SV.format(SV.bump(v, t))), attempt(() => SV.format(SV.bump(v, t, "rc")))
        ])
      })
    }
    const V = (s) => SV.parseUnsafe(s)
    for (const a of versions) {
      for (const b of versions) {
        add(`${a}|${b}`, "sv.compare", [a, b], {
          compare: SV.Order(V(a), V(b)), core: SV.compareCore(V(a), V(b)), equals: SV.equals(V(a), V(b)),
          difference: opt(SV.difference(V(a), V(b)))
        })
      }
    }
    const ranges = [
      "*", "", "1.2.3", "=1.2.3", "^1.2.3", "^0.2.3", "^0.0.3", "~1.2.3", "~1.2", "~1", "1.x", "1.2.x", ">=1.2.3", ">1.2.3", "<2.0.0",
      "<=1.2.3", ">=1.2.3 <2.0.0", "1.2.3 - 2.3.4", "1.2 - 2", "^1.2.3 || ^2.0.0", ">=1.2.3-alpha <1.2.4", "^1.2.3-beta.2",
      "~1.2.3-beta.2", "x", "1 || 2", "^0.0.0", "~0.0.1", "1.2.3-rc.1"
    ]
    const invalidRanges = ["^", ">=", "1.2.3 -", "a.b", "^1.2.3 |", "~>1.2"]
    for (const s of [...ranges, ...invalidRanges]) {
      const r = attempt(() => SR.parseUnsafe(s))
      add(JSON.stringify(s), "sr.parse", s, r.raised ? r : {
        format: SR.format(r),
        matches: versions.map((v) => SR.matches(r, V(v))),
        max: opt(SR.maxSatisfying(r, versions.map(V)), SV.format),
        min: opt(SR.minSatisfying(r, versions.map(V)), SV.format)
      })
    }

    // ---- ByteSize
    const sizeStrings = [
      "0 B", "1 B", "512B", "1 kB", "1 KB", "1.5 kB", "1 KiB", "1.5 KiB", "10 MiB", "1 MB", "2.25 GB", " 3 TiB ", "1 PB", "1 PiB",
      "1 EB", "1 b", "1 kib", "1.5", "-1 B", "1 XB", "", "1.0 B", "0.5 B", "1e3 B", "4 GiB", "1.123456789 GiB", "100 bytes",
      "1 byte", "2 kilobytes", "3 mebibytes"
    ]
    for (const s of sizeStrings) {
      add(JSON.stringify(s), "bs.fromString", s, opt(BS.fromString(s), (b) => String(BS.toBigInt(b))))
    }
    const sizes = [0n, 1n, 999n, 1000n, 1023n, 1024n, 1500n, 1536n, 999999n, 1000000n, 1048576n, 1234567890n, 1099511627776n, 10n ** 15n, 2n ** 62n]
    const units = ["B", "kB", "MB", "GB", "TB", "KiB", "MiB", "GiB", "TiB"]
    for (const n of sizes) {
      const b = BS.bytes(n)
      add(String(n), "bs.format", String(n), {
        format: BS.format(b),
        binary: BS.format(b, { system: "binary" }),
        precision: [0, 1, 3].map((precision) => BS.format(b, { precision })),
        trailing: BS.format(b, { precision: 3, trailingZeros: true }),
        units: units.map((unit) => BS.format(b, { unit, system: unit.includes("i") ? "binary" : "decimal" })),
        toUnit: units.map((unit) => BS.toUnit(b, unit))
      })
    }
    return out
  }
}
