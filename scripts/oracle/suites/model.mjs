// Model / VariantSchema: which fields each variant of a model has, the
// decoding messages and re-encoded values of each variant, and the JSON Schema
// document of each variant. Schema/oracle_model_test.mbt builds the same models
// (User, Admin, Order) and generic variant struct with Model / VariantSchema.

export const suite = {
  name: "model",
  pkg: "Schema",
  async cases({ load }) {
    const S = await load("Schema")
    const Cause = await load("Cause")
    const Model = await load("schema/Model")
    const VS = await load("schema/VariantSchema")
    const int32 = S.Number.check(S.isInt(), S.isBetween({ minimum: -2147483648, maximum: 2147483647 }))
    class User extends Model.Class("User")({
      id: Model.GeneratedByDb(int32),
      externalId: Model.GeneratedByApp(S.String),
      name: S.String,
      passwordHash: Model.Sensitive(S.String),
      bio: Model.FieldOption(S.String),
      nickname: Model.optionalOption(S.String),
      active: Model.BooleanSqlite,
      settings: Model.JsonFromString(S.Struct({ theme: S.String })),
      birthday: Model.Date,
      createdAt: Model.DateTimeInsert,
      updatedAt: Model.DateTimeUpdate,
      seenAt: Model.DateTimeInsertFromNumber,
      score: Model.FieldOnly(["json", "jsonCreate"])(S.Number),
      note: Model.FieldExcept(["select", "insert"])(S.String),
      tag: Model.fieldEvolve(S.String, { json: (s) => s.check(S.isMaxLength(3)) })
    }) {}
    class Admin extends User.extend("Admin")({
      level: int32,
      secret: Model.Sensitive(S.String)
    }) {}
    class Order extends Model.Class("Order")({
      id: Model.GeneratedByDb(int32),
      code: Model.GeneratedByApp(S.String.check(S.isMinLength(3))),
      isPaid: Model.BooleanSqlite,
      discount: Model.FieldOption(int32),
      meta: Model.JsonFromString(S.Struct({ tags: S.Array(S.String), priority: int32 })),
      shipDate: Model.Date,
      createdAt: Model.DateTimeInsert,
      updatedAt: Model.DateTimeUpdate,
      updatedNum: Model.DateTimeUpdateFromNumber,
      auditTag: Model.FieldOnly(["select", "update"])(S.String),
      internalFlag: Model.FieldExcept(["json", "jsonCreate", "jsonUpdate"])(S.Boolean),
      secretCode: Model.Sensitive(S.String),
    }) {}
    const V = VS.make({ variants: ["a", "b", "c"], defaultVariant: "a" })
    const Generic = V.Struct({
      x: S.String,
      y: V.Field({ a: S.Number, b: S.Number.check(S.isGreaterThan(0)) }),
      z: V.FieldExcept(["a"])(S.Boolean),
      w: V.fieldEvolve(V.FieldOnly(["a", "c"])(S.String), { c: (s) => s.check(S.isMinLength(2)) })
    })
    const schemas = {}
    for (const v of ["select", "insert", "update", "json", "jsonCreate", "jsonUpdate"]) {
      schemas["User." + v] = User[v]
      schemas["Admin." + v] = Admin[v]
      schemas["Order." + v] = Order[v]
    }
    for (const v of ["a", "b", "c"]) schemas["Generic." + v] = V.extract(Generic, v)
    const out = []
    for (const [name, schema] of Object.entries(schemas)) {
      out.push({ id: "keys/" + name, op: "keys", in: name, out: Object.keys(schema.fields) })
    }
    const full = {
      id: 1, externalId: "e-1", name: "ann", passwordHash: "h", bio: "hi", nickname: "an", active: 1,
      settings: '{"theme":"dark"}', birthday: "2024-02-03", createdAt: "2024-01-01T00:00:00.000Z",
      updatedAt: "2024-01-02T03:04:05.006Z", seenAt: 1700000000000, note: "n", tag: "t"
    }
    const json = {
      id: 1, externalId: "e-1", name: "ann", bio: "hi", active: true, settings: { theme: "dark" },
      birthday: "2024-02-03", createdAt: "2024-01-01T00:00:00.000Z", updatedAt: "2024-01-02T03:04:05.006Z",
      seenAt: 1700000000000, score: 2.5, note: "n", tag: "abc"
    }
    const inputs = {
      full,
      json,
      nulls: { ...full, bio: null, nickname: null, active: 0 },
      missingOptional: (({ bio, nickname, ...rest }) => rest)(json),
      badBit: { ...full, active: 2 },
      badJsonText: { ...full, settings: "{" },
      badNestedJson: { ...full, settings: '{"theme":123}' },
      badDate: { ...full, createdAt: "nope" },
      badBirthday: { ...full, birthday: "not-a-date" },
      badSeenAt: { ...full, seenAt: "nope" },
      longTag: { ...json, tag: "abcd" },
      empty: {},
      notObject: "x"
    }
    const adminInputs = {
      ...inputs,
      validAdmin: { ...full, level: 5, secret: "s3cr3t" },
      validAdminJson: { ...json, level: 5 },
      badAdminLevel: { ...full, level: 1.5, secret: "s" },
    }
    const orderFull = {
      id: 10, code: "ORD-1", isPaid: 1, discount: 5,
      meta: '{"tags":["vip","rush"],"priority":1}',
      shipDate: "2024-02-29",
      createdAt: "2024-01-01T00:00:00.000Z",
      updatedAt: "2024-01-02T00:00:00.000Z",
      updatedNum: 1700000000000,
      auditTag: "v1",
      internalFlag: true,
      secretCode: "xyz",
    }
    const orderJson = {
      id: 10, code: "ORD-1", isPaid: true, discount: 5,
      meta: { tags: ["vip", "rush"], priority: 1 },
      shipDate: "2024-02-29",
      createdAt: "2024-01-01T00:00:00.000Z",
      updatedAt: "2024-01-02T00:00:00.000Z",
      updatedNum: 1700000000000,
    }
    const orderInputs = {
      full: orderFull,
      json: orderJson,
      nullDiscount: { ...orderFull, discount: null, isPaid: 0 },
      badCodeShort: { ...orderFull, code: "ab" },
      badDiscountType: { ...orderFull, discount: "five" },
      badMetaTag: { ...orderFull, meta: '{"tags":["ok",42],"priority":1}' },
      badMetaPriority: { ...orderJson, meta: { tags: ["ok"], priority: 1.5 } },
      badShipDate: { ...orderFull, shipDate: "2024-13-40" },
    }
    const genericInputs = {
      a: { x: "s", y: 1, w: "w" },
      b: { x: "s", y: 2, z: true },
      bNegative: { x: "s", y: -1, z: true },
      c: { x: "s", z: false, w: "ww" },
      short: { x: "s", z: false, w: "w" },
      wrong: { x: 1, y: true, z: "no" }
    }
    for (const [name, schema] of Object.entries(schemas)) {
      const ins = name.startsWith("Generic.") ? genericInputs
        : name.startsWith("Order.") ? orderInputs
        : name.startsWith("Admin.") ? adminInputs
        : inputs
      for (const errors of ["first", "all"]) {
        for (const [inName, input] of Object.entries(ins)) {
          const exit = S.decodeUnknownExit(schema)(input, { errors, reportInput: true })
          let res
          if (exit._tag === "Success") {
            res = { ok: S.encodeSync(schema)(exit.value) }
          } else {
            res = { error: Cause.squash(exit.cause).message }
          }
          out.push({ id: errors + "/" + name + "/" + inName, op: "decode", in: [name, errors, input], out: res })
        }
      }
    }
    for (const name of [
      "User.select", "User.insert", "User.update", "User.json", "User.jsonCreate", "User.jsonUpdate",
      "Admin.select", "Admin.json",
      "Order.select", "Order.insert", "Order.json",
      "Generic.a", "Generic.b", "Generic.c",
    ]) {
      out.push({ id: "jsonSchema/" + name, op: "jsonSchema", in: name, out: S.toJsonSchemaDocument(schemas[name]) })
    }
    // ---- Wave 26: Model.Date / DateWithNow / DateTime* input edges on a
    // dedicated Dates model (calendar rollover, offsets, unpadded fields,
    // lenient JS date parsing, epoch-millis bounds, missing keys).
    class Dates extends Model.Class("Dates")({
      birthday: Model.Date,
      seenDay: Model.DateWithNow,
      createdAt: Model.DateTimeInsert,
      updatedAt: Model.DateTimeUpdate,
      seenAt: Model.DateTimeInsertFromNumber,
      updatedNum: Model.DateTimeUpdateFromNumber,
    }) {}
    const dateSchemas = {}
    for (const v of ["select", "insert", "update", "json", "jsonCreate", "jsonUpdate"]) {
      dateSchemas["Dates." + v] = Dates[v]
    }
    for (const [name, schema] of Object.entries(dateSchemas)) {
      out.push({ id: "keys/" + name, op: "keys", in: name, out: Object.keys(schema.fields) })
    }
    const dateBase = {
      birthday: "2024-02-03", seenDay: "2024-03-04", createdAt: "2024-01-01T00:00:00.000Z",
      updatedAt: "2024-01-02T03:04:05.006Z", seenAt: 1700000000000, updatedNum: 1700000001000,
    }
    const omit = (obj, key) => { const c = { ...obj }; delete c[key]; return c }
    const dateInputs = { base: dateBase, empty: {}, notObject: 7, nullInput: null }
    const birthdayValues = [
      "2023-02-29", "2024-02-29", "2024-1-1", "2024/01/01", "2024-01-01T00:00:00+05:00",
      "2024-01-01T00:00:00-05:00", "1999-12-31T23:00:00-02:00", " 2024-01-01 ", "Jan 1 2024",
      "2024-02-30", "2024-13-01", "2024-04-31", "20240101", "2024-01-01t00:00:00z", "+002024-01-01",
      "0000-01-01", "2024-01-01T25:00:00Z", "2024-00-10", "2024-01-00", "", "2024-01-01 12:30",
      "December 17, 1995 03:24:00", "2024-01-01T00:00:00.000+14:00", "01/02/2024",
    ]
    birthdayValues.forEach((v, i) => { dateInputs["birthday" + i] = { ...dateBase, birthday: v } })
    ;[1, null, true, ["2024-01-01"], {}].forEach((v, i) => { dateInputs["birthdayType" + i] = { ...dateBase, birthday: v } })
    ;["2024-02-30", "2024-01-01T00:00:00+05:00", "2023-02-29", "nope"].forEach((v, i) => { dateInputs["seenDay" + i] = { ...dateBase, seenDay: v } })
    dateInputs.seenDayMissing = omit(dateBase, "seenDay")
    dateInputs.birthdayMissing = omit(dateBase, "birthday")
    const dateTimeValues = [
      "2024-01-01", "2024-01-01T00:00:00+05:00", "2024-02-30T00:00:00Z", "2023-02-29T00:00:00Z",
      "2024-01-01 00:00:00", "2024-01-01T00:00:00+08", "2024-01-01T00:00", "2024-1-1T0:0:0Z",
      "2024-01-01T00:00:00.123456Z", "2024-01-01T24:00:00Z", "2024-01-01T00:00:60Z",
      "2024-01-01T00:00:00", "2024-01-01T00:00:00-00:00", "2024-01-01T00:00:00+23:59",
      "2024-01-01T00:00:00+24:00", "2024-01-01t00:00:00z", " 2024-01-01T00:00:00Z", "2024-01-01T00:00:00.5Z",
    ]
    dateTimeValues.forEach((v, i) => { dateInputs["createdAt" + i] = { ...dateBase, createdAt: v } })
    dateTimeValues.slice(0, 8).forEach((v, i) => { dateInputs["updatedAt" + i] = { ...dateBase, updatedAt: v } })
    dateInputs.createdAtNumber = { ...dateBase, createdAt: 1700000000000 }
    dateInputs.createdAtMissing = omit(dateBase, "createdAt")
    dateInputs.updatedAtMissing = omit(dateBase, "updatedAt")
    const millisValues = [0, -1, 1.5, "1700000000000", 8640000000000000, 8640000000000001, -8640000000000000, -8640000000000001, null, 1e20, NaN]
    millisValues.forEach((v, i) => { dateInputs["seenAt" + i] = { ...dateBase, seenAt: Number.isNaN(v) ? "NaN" : v } })
    ;[1.5, 8640000000000001, -5].forEach((v, i) => { dateInputs["updatedNum" + i] = { ...dateBase, updatedNum: v } })
    dateInputs.seenAtMissing = omit(dateBase, "seenAt")
    dateInputs.multiBad = { ...dateBase, birthday: "2024-13-01", createdAt: "nope", seenAt: 1.5 }
    for (const [name, schema] of Object.entries(dateSchemas)) {
      for (const errors of ["first", "all"]) {
        for (const [inName, input] of Object.entries(dateInputs)) {
          const exit = S.decodeUnknownExit(schema)(input, { errors, reportInput: true })
          let res
          if (exit._tag === "Success") {
            res = { ok: S.encodeSync(schema)(exit.value) }
          } else {
            res = { error: Cause.squash(exit.cause).message }
          }
          out.push({ id: errors + "/" + name + "/" + inName, op: "decode", in: [name, errors, input === undefined ? null : input], out: res })
        }
      }
    }
    for (const name of Object.keys(dateSchemas)) {
      out.push({ id: "jsonSchema/" + name, op: "jsonSchema", in: name, out: S.toJsonSchemaDocument(dateSchemas[name]) })
    }
    return out
  }
}
