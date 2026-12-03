// Schema: decoding messages (first and all errors), the re-encoded value of
// every successful decode, and the JSON Schema document of each schema. Schemas
// are named; Schema/oracle_schema_test.mbt builds the same named schemas.
// Decoding runs the schema itself (the JSON codec's messages expose its
// internal string encodings of non-finite numbers); successes are re-encoded
// with the JSON codec (`Schema.toCodecJson`), as our schemas encode to Json.
// Our number schemas also accept the JSON codec's "Infinity"/"-Infinity"/"NaN"
// strings (tag non-finite-string). Effect runs with `reportInput: true`: our issues always carry the input
// ("Expected string, got null"), which Effect only keeps when asked.

export const suite = {
  name: "schema",
  pkg: "Schema",
  async cases({ load }) {
    const S = await load("Schema")
    const Cause = await load("Cause")
    // Our Schema::int is a 32-bit integer: an integral number within the
    // int32 range (S.Int.check(S.isInt32()) would add safe-integer bounds and
    // a duplicate allOf to the JSON Schema, and report 1.5 twice).
    const int32 = S.Number.check(S.isInt(), S.isBetween({ minimum: -2147483648, maximum: 2147483647 }))
    const schemas = {
      string: S.String,
      number: S.Number,
      int: int32,
      boolean: S.Boolean,
      null: S.Null,
      literal: S.Literal("a"),
      literals: S.Literals(["a", "b"]),
      arrayNumber: S.Array(S.Number),
      nonEmptyArray: S.NonEmptyArray(S.String),
      uniqueArray: S.UniqueArray(S.Number),
      tuple: S.Tuple([S.String, S.Number]),
      struct: S.Struct({ a: S.String, b: S.optionalKey(S.Number.check(S.isGreaterThan(0))), c: S.Array(int32) }),
      nested: S.Array(S.Struct({ id: int32, tags: S.Array(S.String).check(S.isMaxLength(2)) })),
      record: S.Record(S.String, S.Number),
      union: S.Union([S.String.check(S.isMaxLength(1)), S.String.check(S.isStartingWith("ab"))]),
      nullable: S.NullOr(S.Number),
      minLength: S.String.check(S.isMinLength(2)),
      maxLength: S.String.check(S.isMaxLength(3)),
      lengthBoth: S.String.check(S.isMinLength(2), S.isMaxLength(3)),
      // JSON Schema patterns are ECMA-262 with Unicode semantics (the u flag),
      // which is what Schema::is_pattern exports.
      pattern: S.String.check(S.isPattern(/^a+$/u)),
      nonEmptyString: S.NonEmptyString,
      between: S.Number.check(S.isBetween({ minimum: 1, maximum: 10 })),
      betweenExclusive: S.Number.check(S.isBetween({ minimum: 1, maximum: 10, exclusiveMinimum: true, exclusiveMaximum: true })),
      greaterThan: S.Number.check(S.isGreaterThan(0)),
      multipleOf: S.Number.check(S.isMultipleOf(3)),
      finite: S.Finite,
      trimmed: S.String.check(S.isTrimmed()),
      lowercased: S.String.check(S.isLowercased()),
      startsWith: S.String.check(S.isStartingWith("ab")),
      numberFromString: S.NumberFromString,
      trim: S.Trim,
      stringFromHex: S.StringFromHex,
      stringFromBase64: S.StringFromBase64,
      json: S.Json,
      // wave 4 audit additions
      lessOrEqual: S.Number.check(S.isLessThanOrEqualTo(5)),
      greaterOrEqual: S.Number.check(S.isGreaterThanOrEqualTo(2)),
      uppercased: S.String.check(S.isUppercased()),
      capitalized: S.String.check(S.isCapitalized()),
      endsWith: S.String.check(S.isEndingWith("c")),
      including: S.String.check(S.isIncluding("b")),
      lengthBetween: S.String.check(S.isBetweenLength(2, 3)),
      arrayMinLength: S.Array(S.Number).check(S.isMinLength(2)),
      uuid: S.String.check(S.isUUID()),
      int32: S.Number.check(S.isInt32()),
      uint32: S.Number.check(S.isUint32()),
      fromJsonString: S.fromJsonString(S.Struct({ a: S.Number })),
      tuple3: S.Tuple([S.String, S.Number, S.Boolean]),
      arrayNullable: S.Array(S.NullOr(S.String)),
      recordNullable: S.Record(S.String, S.NullOr(S.Number))
    }
    const inputs = [
      null, true, false, 0, 1, -1, 1.5, 3, 9, 10, 12, 1e21, "", "a", "b", "aa", "ab", "abc", "abcd", " a ", "AbC", "1.5", "12",
      "-3", " 7 ", "abc1", "Infinity", "NaN", "6869", "aGk=", "zz", [], [1], [1, 2], [1, 1], ["a"], [1, "a"], ["a", 1], ["a", 1, 2],
      {}, { a: "x" }, { a: "x", c: [] }, { a: 1 }, { a: "x", b: -1, c: [1, 1.5, "q"] }, { a: "x", b: 2, c: [1, 2], d: true },
      { k: 1, j: "x" }, { k: 1 }, [{ id: 1, tags: [] }, { id: 1.5, tags: ["a", "b", "c"] }], [{ id: 2 }, "x"],
      "ABC", "Abc", "aBC", "123e4567-e89b-12d3-a456-426614174000", "123E4567-E89B-12D3-A456-42661417400", "{\"a\":1}",
      "{\"a\":\"x\"}", "{\"a\":1,\"b\":2}", "[1]", "{", 2147483647, 2147483648, 4294967295, 4294967296, -5, 5, 2,
      [null, "a"], [null, 1], { k: null }, { k: "x" }, ["a", 1, true], ["a", 1, "t"]
    ]
    const out = []
    for (const [name, schema] of Object.entries(schemas)) {
      out.push({ id: `jsonSchema/${name}`, op: "jsonSchema", in: name, out: S.toJsonSchemaDocument(schema) })
      for (const errors of ["first", "all"]) {
        for (const input of inputs) {
          const codec = S.toCodecJson(schema)
          const exit = S.decodeUnknownExit(schema)(input, { errors, reportInput: true })
          let res
          if (exit._tag === "Success") {
            res = { ok: S.encodeSync(codec)(exit.value) }
          } else {
            res = { error: Cause.squash(exit.cause).message }
          }
          const decoded = exit._tag === "Success" ? exit.value : undefined
          const tags = [
            ["Infinity", "NaN"].includes(input) && "non-finite-string",
            // Effect's NumberFromString is `Number(s)`: "" is 0, " 7 " is 7, junk is NaN.
            name === "numberFromString" && typeof input === "string" &&
              (!Number.isFinite(decoded) || input.trim() !== input || input === "") && "lenient-number-from-string",
            // Effect decodes invalid UTF-8 with replacement characters.
            typeof decoded === "string" && decoded.includes("\uFFFD") && "utf8-replacement"
          ]
          out.push({ id: `${errors}/${name}/${JSON.stringify(input)}`, op: "decode", tags, in: [name, errors, input], out: res })
        }
      }
    }
    return out
  }
}