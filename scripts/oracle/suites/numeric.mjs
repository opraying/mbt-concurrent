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
    const seen = new Set()
    const add = (id, op, input, value, tags) => {
      const key = `${op}/${id}`
      if (seen.has(key)) return
      seen.add(key)
      out.push({ id: key, op, tags, in: input, out: value })
    }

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

    // ---- Wave 25: BigDecimal scientific notation, scale limits, rounding
    // ties, clamping, digit access and constructors --------------------------
    const pad = (n, d) => d + "0".repeat(n)
    const w25Parse = [
      "-0", "00", "000.000", "-0.000", "0.0", "+1", ".5", "5.", "-.5", "1.", "-0e5", "0e-3", "0.000e10",
      "1e15", "1e16", "1e-15", "1e-16", "-1e16", "9.99e15", "1.0e16", "1.2300e20", "123e-20", "-123e-20",
      "1E+2", "1e+0", "1e-0", "1e0003", "1e-0003", "12.5e2", "12.5e-2", "0.0000000000000001", "0.00000000000000001",
      "1000000000000000", "10000000000000000", "-10000000000000000", "1234567890123456789e-3",
      "1e10000", "1e10001", "1e-10000", "1e-10001", "1e-10002", "0e10001", "0e99999", "0.0e-10000",
      pad(9998, "1e-"), pad(9999, "1e-"), pad(10000, "0."), "1e+10000", "1e20", "1e-20", "5e-324",
      "1e99999999999999999999", "1e 3", "1e+", "1e-", "e5", ".e5", "1.2.3e4", "1e1e1", "\t1", "1\n", "1,5",
      "NaN", "-Infinity", "١٢", "１", "0b1", "+0", "-0.5e-3", "000123", "-000123.4500"
    ]
    for (const s of w25Parse) {
      add(JSON.stringify(s), "bd.fromString", s, opt(B.fromString(s), B.format))
    }
    const w25Unary = [
      "-0", "00.100", "1e15", "1e16", "1e-15", "1e-16", "1.5e16", "-1.5e-16", "1e-10000", "1e10000", "1e-10001",
      "0e7", "-0.000", "123456789012345678901234567890", "1.0000000000000000000001", "9.999999999999999e15",
      "0.30000000000000004", "2.5e-324", "1e21", "-1e21", "123000000000000000000"
    ]
    for (const s of w25Unary) {
      const o = B.fromString(s)
      if (!O.isSome(o)) continue
      const x = o.value
      add(s, "bd.unary", s, {
        format: B.format(x), exp: B.toExponential(x), normalized: B.format(B.normalize(x)), abs: B.format(B.abs(x)),
        negate: B.format(B.negate(x)), sign: B.sign(x), isInteger: B.isInteger(x), isZero: B.isZero(x),
        isPositive: B.isPositive(x), isNegative: B.isNegative(x), number: B.toNumberUnsafe(x)
      })
    }
    const w25Round = [
      "0.5", "-0.5", "1.5", "-1.5", "2.5", "-2.5", "3.5", "-3.5", "0.49999", "-0.49999", "0.50001", "-0.50001",
      "2.25", "-2.25", "2.35", "-2.35", "0.125", "-0.125", "0.375", "-0.375", "1.45", "-1.45", "9.5", "-9.5",
      "99.5", "-99.5", "999.5", "-999.5", "1450", "-1450", "1500", "-1500", "2500", "-2500", "0.0005", "-0.0005",
      "1.005", "-1.005", "2.675", "-2.675", "8.835", "1.255", "0.15", "-0.15", "123456789.987654321", "-0"
    ]
    for (const s of w25Round) {
      const x = D(s)
      for (const scale of [-3, -2, -1, 0, 1, 2, 3, 4]) {
        add(s + "|" + scale, "bd.scaled", [s, scale], {
          floor: B.format(B.floor(x, scale)), ceil: B.format(B.ceil(x, scale)), truncate: B.format(B.truncate(x, scale)),
          scale: B.format(B.scale(x, scale)),
          round: modes.map((mode) => B.format(B.round(x, { scale, mode })))
        })
      }
    }
    const w25Div = [
      "1", "3", "-3", "7", "-7", "0", "0.1", "0.3", "-0.25", "1e-20", "1e20", "2.5", "100", "0.000001", "-1", "9.99", "1.10"
    ]
    for (const a of w25Div) {
      for (const b of w25Div) {
        const x = D(a), y = D(b)
        add(a + "|" + b, "bd.binary", [a, b], {
          sum: B.format(B.sum(x, y)), subtract: B.format(B.subtract(x, y)), multiply: B.format(B.multiply(x, y)),
          divide: opt(B.divide(x, y), B.format), remainder: opt(B.remainder(x, y), B.format),
          compare: B.Order(x, y), equals: B.equals(x, y), min: B.format(B.min(x, y)), max: B.format(B.max(x, y))
        })
      }
    }
    // Remainder and comparison across very different scales.
    for (const [a, b] of [["1", "0.3"], ["-1", "0.3"], ["1", "-0.3"], ["-1", "-0.3"], ["0.3", "1"], ["1e-20", "3e-21"],
      ["1e20", "3"], ["5", "1e-3"], ["1e-3", "5"], ["0.10", "0.1"], ["1.0", "1.00"], ["0.000", "0"], ["-0.0", "0"],
      ["1e300", "1"], ["1", "1e-300"], ["1e-300", "1"], ["-1e300", "-1"], ["123.456", "0.001"], ["10", "3.0"]]) {
      const x = D(a), y = D(b)
      add(a + "|" + b, "bd.binary", [a, b], {
        sum: B.format(B.sum(x, y)), subtract: B.format(B.subtract(x, y)), multiply: B.format(B.multiply(x, y)),
        divide: opt(B.divide(x, y), B.format), remainder: opt(B.remainder(x, y), B.format),
        compare: B.Order(x, y), equals: B.equals(x, y), min: B.format(B.min(x, y)), max: B.format(B.max(x, y))
      })
    }
    const w25Nums = [
      -0, 0.30000000000000004, 1e-6, 1e-7, 1e20, 1e21, -1e21, 0.1 + 0.2, 1 / 7, 2 ** -60, 123456789.123456789,
      Number.MIN_VALUE, -Number.MAX_VALUE, 2 ** 53, -(2 ** 53) - 2, 1e-323, 4.35, 1.005, -0.000001, 5e-7, 1.5e22
    ]
    for (const d of w25Nums) {
      add(Object.is(d, -0) ? "-0" : String(d), "bd.fromNumber", d, opt(B.fromNumber(d), B.format))
    }
    // Clamping and range checks.
    const w25Clamp = ["-5", "-1", "-0.5", "0", "0.1", "1", "2.5", "10", "1e20"]
    for (const s of w25Clamp) {
      for (const [lo, hi] of [["-1", "2.5"], ["0", "0"], ["2.5", "-1"], ["-0.5", "-0.5"], ["1e-20", "1e20"]]) {
        const x = D(s)
        add(s + "|" + lo + "|" + hi, "bd.clamp", [s, lo, hi], {
          clamp: B.format(B.clamp(x, { minimum: D(lo), maximum: D(hi) })),
          between: B.between(x, { minimum: D(lo), maximum: D(hi) }),
          lt: B.isLessThan(x, D(lo)), lte: B.isLessThanOrEqualTo(x, D(lo)),
          gt: B.isGreaterThan(x, D(hi)), gte: B.isGreaterThanOrEqualTo(x, D(hi))
        })
      }
    }
    // Constructed decimals: internal value + scale, digit access.
    const w25Make = [
      [0n, 0], [0n, 5], [0n, -5], [12300n, 2], [-12300n, 2], [1n, 20], [-1n, -20], [5n, 1], [-5n, 1],
      [123456789n, 4], [123456789n, -4], [9876543210n, 10], [-9876543210n, -10], [100n, 0], [10n, 16],
      [1n, 100], [1n, -100], [999999999999999999999n, 3], [-7n, 0], [25n, 1], [-25n, 1]
    ]
    for (const [v, s] of w25Make) {
      const x = B.make(v, s)
      add(v + "|" + s, "bd.make", [String(v), s], {
        format: B.format(x), exp: B.toExponential(x), normalized: B.format(B.normalize(x)),
        digits: [-2, -1, 0, 1, 2, 3, 5, 20, -20].map((k) => String(B.digitAt(x, k))),
        scaleUp: attempt(() => B.format(B.scale(x, s + 3))),
        isInteger: B.isInteger(x), number: B.toNumberUnsafe(x)
      })
    }
    const lists = [
      [], ["1"], ["0.1", "0.2"], ["1.5", "-1.5", "3"], ["1e-20", "1"], ["1e20", "-1e20", "0.5"], ["-0", "0.00"],
      ["123.456", "0.0001", "-100", "2.5e3"]
    ]
    for (const [i, xs] of lists.entries()) {
      add(String(i), "bd.all", xs, {
        sumAll: B.format(B.sumAll(xs.map(D))), multiplyAll: B.format(B.multiplyAll(xs.map(D)))
      })
    }

    // ---- Wave 25: Rational strings, clamping, roots, powers -------------------
    for (const s of ["1/3", "-1/3", "1/-3", "-1/-3", "+1/3", "2/4", "0/0", "1/0", "0/5", "5", "-5", "+5", "0",
      "", "1/", "/3", "1/2/3", "1.5", "1/2.0", " 1/2", "1/2 ", "1e3", "--1", "1/-0", "-0", "0x10", "123456789012345678901234567890/7"]) {
      add(JSON.stringify(s), "q.fromString", s, opt(Q.fromString(s), Q.format))
    }
    const w25Q = [[1n, 3n], [-2n, 3n], [5n, 1n], [0n, 1n], [22n, 7n], [-7n, 2n], [1n, 1000000007n], [49n, 4n], [-8n, 27n], [16n, 81n], [100n, 1n], [-1n, 1n]]
    for (const f of w25Q) {
      const x = R(f)
      add(f[0] + "/" + f[1], "q.ext", [String(f[0]), String(f[1])], {
        pow: [-3, -1, 0, 2, 5, 10].map((e) => opt(Q.pow(x, e), Q.format)),
        nthRoot: [-1, 0, 1, 2, 3, 4, 5].map((e) => { const r = attempt(() => Q.nthRoot(x, e)); return r.raised ? null : opt(r, Q.format) }),
        toBigDecimal: [-2, -1, 1, 3, 7].flatMap((scale) => modes.map((mode) => B.format(Q.toBigDecimal(x, { scale, mode })))),
        isZero: Q.isZero(x), isNegative: Q.isNegative(x), isPositive: Q.isPositive(x),
        min: Q.format(Q.min(x, R([1n, 2n]))), max: Q.format(Q.max(x, R([1n, 2n])))
      })
    }
    for (const f of w25Q) {
      for (const [lo, hi] of [[[-1n, 2n], [2n, 3n]], [[0n, 1n], [0n, 1n]], [[1n, 1n], [-1n, 1n]]]) {
        const x = R(f), l = R(lo), h = R(hi)
        add(f.join("/") + "|" + lo.join("/") + "|" + hi.join("/"), "q.clamp", [String(f[0]), String(f[1]), String(lo[0]), String(lo[1]), String(hi[0]), String(hi[1])], {
          clamp: Q.format(Q.clamp(x, { minimum: l, maximum: h })),
          between: Q.between(x, { minimum: l, maximum: h }),
          lt: Q.isLessThan(x, l), lte: Q.isLessThanOrEqualTo(x, l), gt: Q.isGreaterThan(x, h), gte: Q.isGreaterThanOrEqualTo(x, h)
        })
      }
    }
    for (const d of [0.1, -0.1, 2.5, 1e-7, 1e21, 0.30000000000000004, -0, 1 / 7, 2 ** -50, 1e300, Infinity, -Infinity]) {
      add(Object.is(d, -0) ? "-0" : String(d), "q.fromNumber", d, opt(Q.fromNumber(d), Q.format))
    }

    // ---- Wave 25: SemVer / SemVerRange / ByteSize extras -----------------------
    const w25Versions = [
      "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1",
      "1.0.0", "1.0.0+build", "1.0.1", "0.0.1", "0.0.0-0", "1.2.3-0.3.7", "1.2.3-1.0.0", "1.2.3-x-y-z.--",
      "1.2.3-a.b.c.d", "1.2.3-rc.1+build.1", "2.0.0-rc.1", "1.10.0", "1.9.0"
    ]
    const V2 = (s) => SV.parseUnsafe(s)
    for (const a of w25Versions) {
      const va = attempt(() => V2(a))
      if (va.raised) continue
      add(JSON.stringify(a), "sv.ext", a, {
        prerelease: va.prerelease, build: va.build, parts: [va.major, va.minor, va.patch],
        sameCore: w25Versions.map((b) => SV.sameCore(va, V2(b))),
        withPrerelease: [["rc"], ["1"], [], ["01"], ["a-b"], ["x.y"]].map((p) => attempt(() => SV.format(SV.withPrerelease(va, p)))),
        withBuild: [["b1"], [], ["01"], ["a.b"], ["-"]].map((p) => attempt(() => SV.format(SV.withBuild(va, p)))),
        clamp: [SV.format(SV.clamp(va, { minimum: V2("1.0.0"), maximum: V2("2.0.0") })), SV.format(SV.clamp(va, { minimum: V2("1.0.0-alpha"), maximum: V2("1.0.0-rc.1") }))],
        between: [SV.between(va, { minimum: V2("1.0.0"), maximum: V2("2.0.0") }), SV.between(va, { minimum: V2("1.0.0-alpha"), maximum: V2("1.0.0-rc.1") })]
      })
    }
    const w25Ranges = [
      "1.0.0 - 2.0.0", ">=1.0.0 <=2.0.0", ">1.0.0 <2.0.0", "~1.0.0-alpha", "^0.0.0", "^0.0", "^0", "1.2", "1",
      "1.x.x", "*.*.*", "x.x.x", ">=1.0.0-alpha.1", "<1.0.0-rc.1", "<=1.0.0", "!=1.0.0", "1.0.0 || 2.0.0 || 3.0.0",
      ">2.0.0 || <1.0.0", "~>1.2.3", "= 1.2.3", "^ 1.2.3", ">= 1.2.3", "1.2.3 ||", "|| 1.2.3", "1.2.3-beta",
      ">=0.0.0", "<0.0.0", ">999999999999999999999.0.0", "v1.2.3", "=v1.2.3", "~1", "^1", "1.2.3 - 2", "1 - 2.3.4"
    ]
    for (const s of w25Ranges) {
      const r = attempt(() => SR.parseUnsafe(s))
      add(JSON.stringify(s), "sr.ext", s, r.raised ? r : {
        format: SR.format(r),
        matches: w25Versions.map((v) => SR.matches(r, V2(v))),
        matchesPre: w25Versions.map((v) => SR.matches(r, V2(v), { includePrerelease: true })),
        max: opt(SR.maxSatisfying(r, w25Versions.map(V2)), SV.format),
        maxPre: opt(SR.maxSatisfying(r, w25Versions.map(V2), { includePrerelease: true }), SV.format),
        min: opt(SR.minSatisfying(r, w25Versions.map(V2)), SV.format),
        minPre: opt(SR.minSatisfying(r, w25Versions.map(V2), { includePrerelease: true }), SV.format)
      })
    }
    const w25Sizes = [
      "1 zb", "1 yib", "1.5 GB", "1.5 GiB", "0.001 kB", "1.0001 kB", "1024 B",
      "1  kB", "1\tkB", "1KB", "1kb", "1KiB", "1 KIB", "1 megabyte", "2 gigabytes", "3 terabytes", "1 petabyte",
      "1 kibibyte", "4 gibibytes", ".5 kB", "5. kB", "+1 kB", "1e-3 MB", "1.5e3 B", "-0 B", "0", "0.0", "10",
      "1 BB", "kB", "B", "1 B B", "9223372036854775807 B"
    ]
    for (const s of w25Sizes) {
      add(JSON.stringify(s), "bs.fromString", s, opt(BS.fromString(s), (b) => String(BS.toBigInt(b))))
    }
    const w25SizeVals = [0n]
    for (const n of w25SizeVals) {
      const b = BS.bytes(n)
      add(String(n), "bs.ext", String(n), {
        binary: [0, 1, 2, 4].map((precision) => BS.format(b, { system: "binary", precision })),
        binaryTrailing: BS.format(b, { system: "binary", precision: 2, trailingZeros: true }),
        decimalTrailing: [0, 2, 5].map((precision) => BS.format(b, { precision, trailingZeros: true })),
        unitsBinaryDecimal: units.map((unit) => BS.format(b, { unit, system: "decimal" })),
        unitsDecimalBinary: units.map((unit) => BS.format(b, { unit, system: "binary" })),
        times: [0n, 1n, 3n, -1n, 1000000n].map((k) => opt(BS.times(b, k), (x) => String(BS.toBigInt(x)))),
        divide: [0n, 1n, 3n, -2n, 1024n].map((k) => opt(BS.divide(b, k), (x) => String(BS.toBigInt(x)))),
        subtract: [0n, 1n, n, n + 1n].map((k) => opt(BS.subtract(b, BS.bytes(k)), (x) => String(BS.toBigInt(x)))),
        add: [0n, 1n, 9223372036854775807n].map((k) => attempt(() => String(BS.toBigInt(BS.sum(b, BS.bytes(k)))))),
        between: BS.between(b, { minimum: BS.bytes(1n), maximum: BS.bytes(1000000n) }),
        clamp: String(BS.toBigInt(BS.clamp(b, { minimum: BS.bytes(10n), maximum: BS.bytes(1000000n) })))
      })
    }
    return out
  }
}
