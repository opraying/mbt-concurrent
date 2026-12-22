// HttpApi: OpenAPI generation (OpenApi.fromApi), endpoint path templates and
// prefixes, the typed URL builder (HttpApiClient.urlBuilder, including
// percent-encoding and base URLs) and HTTP status mapping of success/error
// schemas. APIs are described by a small JSON spec interpreted identically on
// both sides (HttpApi/oracle_http_api_test.mbt): schemas, endpoints, groups,
// security middleware and OpenAPI annotations. Generated documents are split
// into per-root / per-operation / per-component / per-security-scheme cases
// so a difference pinpoints the part of the document that diverges.
import { attempt } from "../lib.mjs"

export const suite = {
  name: "http_api",
  pkg: "HttpApi",
  async cases({ load }) {
    const S = await load("Schema")
    const HA = await load("http-api/HttpApi")
    const HG = await load("http-api/HttpApiGroup")
    const HE = await load("http-api/HttpApiEndpoint")
    const HS = await load("http-api/HttpApiSchema")
    const HM = await load("http-api/HttpApiMiddleware")
    const HErr = await load("http-api/HttpApiError")
    const Sec = await load("http-api/HttpApiSecurity")
    const OA = await load("http-api/OpenApi")
    const HC = await load("http-api/HttpApiClient")

    // ---- schema specs. A spec object stands for one schema value, so each is
    // built once: Effect dedups OpenAPI components by schema identity.
    const built = new WeakMap()
    const schema = (s) => {
      if (typeof s === "object" && s !== null) {
        if (!built.has(s)) built.set(s, buildSchema(s))
        return built.get(s)
      }
      return buildSchema(s)
    }
    const buildSchema = (s) => {
      if (typeof s === "string") {
        switch (s) {
          case "String": return S.String
          case "Int": return S.Int
          case "Number": return S.Number
          case "Finite": return S.Finite
          case "Boolean": return S.Boolean
          case "NumberFromString": return S.NumberFromString
          default: throw new Error("unknown schema " + s)
        }
      }
      if (s.lit) return s.lit.length === 1 ? S.Literal(s.lit[0]) : S.Literals(s.lit)
      if (s.struct) return S.Struct(fields(s.struct))
      if (s.array) return S.Array(schema(s.array))
      if (s.nullable) return S.NullOr(schema(s.nullable))
      if (s.union) return S.Union(s.union.map(schema))
      if (s.record) return S.Record(S.String, schema(s.record))
      if (s.ann) return schema(s.of).annotate(s.ann)
      throw new Error("bad schema " + JSON.stringify(s))
    }
    const fields = (fs) => {
      const out = {}
      for (const [name, s, opt] of fs) out[name] = opt ? S.optional(schema(s)) : schema(s)
      return out
    }
    const builtin = {
      BadRequest: HErr.BadRequest, Unauthorized: HErr.Unauthorized, Forbidden: HErr.Forbidden,
      NotFound: HErr.NotFound, MethodNotAllowed: HErr.MethodNotAllowed, NotAcceptable: HErr.NotAcceptable,
      RequestTimeout: HErr.RequestTimeout, Conflict: HErr.Conflict, Gone: HErr.Gone,
      UnprocessableEntity: HErr.UnprocessableEntity, InternalServerError: HErr.InternalServerError,
      NotImplemented: HErr.NotImplemented, ServiceUnavailable: HErr.ServiceUnavailable
    }
    // Response spec: {builtin} | {empty: status} | {text: true, status?, ct?} | {s, status?, ct?}
    const response = (r) => {
      if (r.builtin) return builtin[r.builtin]
      if (r.empty !== undefined) return HS.Empty(r.empty)
      let sch = r.text ? S.String.pipe(HS.asText(r.ct ? { contentType: r.ct } : undefined)) : schema(r.s)
      if (!r.text && r.ct) sch = sch.pipe(HS.asJson({ contentType: r.ct }))
      if (r.status !== undefined) sch = sch.pipe(HS.status(r.status))
      return sch
    }
    // Payload spec: {s, form?} | {text: true}
    const payload = (p) => {
      if (p.text) return S.String.pipe(HS.asText())
      const sch = schema(p.s)
      return p.form ? sch.pipe(HS.asFormUrlEncoded()) : sch
    }
    const security = (d) => {
      let s
      switch (d.t) {
        case "bearer": s = Sec.bearer; break
        case "basic": s = Sec.basic; break
        case "http": s = Sec.http({ scheme: d.scheme }); break
        case "apiKey": s = Sec.apiKey({ key: d.key, in: d.in }); break
        default: throw new Error("bad security " + d.t)
      }
      if (d.description) s = Sec.annotate(s, OA.Description, d.description)
      if (d.format) s = Sec.annotate(s, OA.Format, d.format)
      return s
    }
    const middlewares = (spec) => {
      const out = {}
      for (const [name, m] of Object.entries(spec.middlewares ?? {})) {
        const sec = {}
        for (const [key, d] of m.security) sec[key] = security(d)
        const opts = { security: sec }
        if (m.error) opts.error = m.error.map(response)
        out[name] = HM.Service()(name, opts)
      }
      return out
    }
    const endpoint = (e, mws) => {
      const opts = {}
      if (e.params) opts.params = fields(e.params)
      if (e.query) opts.query = fields(e.query)
      if (e.headers) opts.headers = fields(e.headers)
      if (e.payload) opts.payload = payload(e.payload)
      if (e.success) opts.success = response(e.success)
      if (e.error) opts.error = e.error.map(response)
      let ep = HE.make(e.method)(e.name, e.path, opts)
      if (e.ann) ep = ep.annotateMerge(OA.annotations(e.ann))
      for (const m of e.mw ?? []) ep = ep.middleware(mws[m])
      if (e.prefix) ep = ep.prefix(e.prefix)
      return ep
    }
    const build = (spec) => {
      const mws = middlewares(spec)
      let api = HA.make(spec.id)
      for (const g of spec.groups) {
        let group = HG.make(g.id, g.topLevel ? { topLevel: true } : undefined)
        for (const e of g.endpoints) group = group.add(endpoint(e, mws))
        if (g.ann) group = group.annotateMerge(OA.annotations(g.ann))
        for (const m of g.mw ?? []) group = group.middleware(mws[m])
        if (g.prefix) group = group.prefix(g.prefix)
        api = api.add(group)
      }
      for (const m of spec.mw ?? []) api = api.middleware(mws[m])
      if (spec.prefix) api = api.prefix(spec.prefix)
      if (spec.ann) api = api.annotateMerge(OA.annotations(spec.ann))
      return api
    }

    const out = []
    const add = (op, id, input, value, tags) => out.push({ id: op + "/" + id, op, tags, in: input, out: value })


    // ---- Classes of intentional differences, tagged from Effect's output
    // (see the "http_api" section of scripts/oracle/allowlist.json).
    const endpointOf = (spec, operationId) => {
      for (const g of spec.groups) {
        for (const e of g.endpoints) {
          const id = e.ann?.identifier ?? (g.topLevel ? e.name : g.id + "." + e.name)
          if (id === operationId) return e
        }
      }
      return undefined
    }
    const optionalNull = (v) => {
      if (Array.isArray(v)) return v.some(optionalNull)
      if (v === null || typeof v !== "object") return false
      if (v.properties) {
        const req = v.required ?? []
        for (const [k, p] of Object.entries(v.properties)) {
          if (!req.includes(k) && Array.isArray(p.anyOf) && p.anyOf.some((x) => x.type === "null")) return true
        }
      }
      return Object.values(v).some(optionalNull)
    }
    const docTags = (value, ep, schemaName) => {
      const text = JSON.stringify(value)
      const tags = []
      if (text.includes("9007199254740991")) tags.push("int-range")
      if (optionalNull(value)) tags.push("optional-null")
      if (text.includes("effect_HttpApiError_") || schemaName?.startsWith("effect_HttpApiError_")) tags.push("builtin-error")
      if (/_\d+"/.test(text) || (schemaName !== undefined && /_\d+$/.test(schemaName))) tags.push("schema-dedup")
      if (ep !== undefined) {
        const inputs = JSON.stringify([ep.params ?? [], ep.query ?? [], ep.headers ?? [], ep.method === "GET" ? ep.payload ?? null : null])
        if (inputs.includes("NumberFromString")) tags.push("number-from-string-format")
        if ((ep.params ?? []).some(([, s]) => s === "Int")) tags.push("int-path-param")
      }
      return tags.length > 0 ? tags : undefined
    }

    // Paths whose prefix/trailing-slash handling once differed (kept as a tag).
    const normalizeTags = (path, prefix) =>
      (path.length > 1 && path.endsWith("/")) || (prefix !== undefined && !prefix.startsWith("/"))
        ? ["path-normalize"]
        : undefined

    // ---- OpenAPI documents, split per part
    const addDoc = (name, spec) => {
      const doc = OA.fromApi(build(spec))
      const root = {
        keys: Object.keys(doc).sort(),
        openapi: doc.openapi,
        info: doc.info,
        servers: doc.servers ?? null,
        security: doc.security,
        tags: doc.tags,
        paths: Object.keys(doc.paths).sort().map((p) => [p, Object.keys(doc.paths[p]).sort()]),
        schemas: Object.keys(doc.components.schemas).sort(),
        securitySchemes: Object.keys(doc.components.securitySchemes).sort()
      }
      add("openapi.root", name, { api: spec }, root, docTags(root))
      for (const p of Object.keys(doc.paths).sort()) {
        for (const m of Object.keys(doc.paths[p]).sort()) {
          const op = doc.paths[p][m]
          add("openapi.operation", name + ":" + m + " " + p, { api: spec, path: p, method: m }, op, docTags(op, endpointOf(spec, op.operationId)))
        }
      }
      for (const k of Object.keys(doc.components.schemas).sort()) {
        const s = doc.components.schemas[k]
        add("openapi.schema", name + ":" + k, { api: spec, name: k }, s, docTags(s, undefined, k))
      }
      for (const k of Object.keys(doc.components.securitySchemes).sort()) {
        add("openapi.securityScheme", name + ":" + k, { api: spec, name: k }, doc.components.securitySchemes[k])
      }
    }

    const Pet = {
      ann: { identifier: "Pet", description: "A pet" },
      of: { struct: [["id", "Int"], ["name", "String"], ["tag", "String", true], ["status", { lit: ["available", "pending", "sold"] }]] }
    }
    const NewPet = { ann: { identifier: "NewPet" }, of: { struct: [["name", "String"], ["tag", "String", true]] } }
    const PetUpdate = { ann: { identifier: "PetUpdate", title: "Pet update" }, of: { struct: [["name", "String", true], ["tag", { nullable: "String" }]] } }
    const PetSummary = { ann: { identifier: "PetSummary" }, of: { struct: [["id", "Finite"], ["name", "String"]] } }
    const PetCreated = { ann: { identifier: "PetCreated", description: "The created pet" }, of: { struct: [["id", "Finite"], ["href", "String"]] } }
    const PetNotFound = { ann: { identifier: "PetNotFound" }, of: { struct: [["petId", "String"]] } }
    const PetConflict = { ann: { identifier: "PetConflict" }, of: { struct: [["message", "String"], ["existing", "Int"]] } }
    const ValidationError = {
      ann: { identifier: "ValidationError", description: "Invalid input" },
      of: { struct: [["field", "String"], ["reason", "String"]] }
    }
    const Order = {
      ann: { identifier: "Order" },
      of: {
        struct: [
          ["id", "Int"], ["petIds", { array: "Int" }], ["note", { nullable: "String" }],
          ["shipping", { struct: [["street", "String"], ["zip", "String", true]] }],
          ["total", "Finite"], ["complete", "Boolean"], ["channel", { union: [{ lit: ["web"] }, { lit: ["store"] }] }]
        ]
      }
    }

    addDoc("petstore", {
      id: "petstore",
      ann: {
        title: "Pet Store", version: "1.2.3", description: "A sample pet store", summary: "Pets!",
        license: { name: "MIT", url: "https://opensource.org/licenses/MIT" },
        servers: [{ url: "https://api.example.com", description: "production" }, { url: "http://localhost:3000" }]
      },
      groups: [
        {
          id: "pets",
          ann: { title: "Pets", description: "Pet operations", externalDocs: { url: "https://docs.example.com/pets", description: "More" } },
          endpoints: [
            {
              name: "list", method: "GET", path: "/pets",
              query: [["limit", "NumberFromString", true], ["tag", "String", true], ["status", { lit: ["available", "sold"] }]],
              success: { s: { array: PetSummary } }
            },
            {
              name: "get", method: "GET", path: "/pets/:petId", params: [["petId", "String"]],
              success: { s: Pet }, error: [{ s: PetNotFound, status: 404 }],
              ann: { summary: "Find pet by id", description: "Returns a single pet" }
            },
            {
              name: "create", method: "POST", path: "/pets", payload: { s: NewPet },
              success: { s: PetCreated, status: 201 }, error: [{ s: PetConflict, status: 409 }]
            },
            {
              name: "update", method: "PUT", path: "/pets/:petId", params: [["petId", "String"]], payload: { s: PetUpdate },
              success: { s: { struct: [["updated", "Boolean"]] } }, error: [{ s: ValidationError, status: 422 }, { s: { struct: [["missing", "String"]] }, status: 404 }]
            },
            { name: "remove", method: "DELETE", path: "/pets/:petId", params: [["petId", "String"]], ann: { deprecated: true } },
            {
              name: "photo", method: "POST", path: "/pets/:petId/photo", params: [["petId", "String"]],
              payload: { text: true }, success: { empty: 202 }
            }
          ]
        },
        {
          id: "store", prefix: "/store",
          endpoints: [
            { name: "inventory", method: "GET", path: "/inventory", success: { s: { record: "Int" } }, ann: { identifier: "getInventory" } },
            {
              name: "order", method: "GET", path: "/orders/:orderId", params: [["orderId", "NumberFromString"]],
              headers: [["x-request-id", "String"], ["x-trace", "String", true]], success: { s: Order }
            }
          ]
        },
        { id: "internal", ann: { exclude: true }, endpoints: [{ name: "ping", method: "GET", path: "/ping", success: { text: true } }] },
        {
          id: "health", topLevel: true,
          endpoints: [
            { name: "health", method: "GET", path: "/health", success: { text: true } },
            { name: "hidden", method: "GET", path: "/hidden", ann: { exclude: true } }
          ]
        }
      ]
    })

    addDoc("security", {
      id: "secure",
      ann: { title: "Secure API" },
      middlewares: {
        Auth: { security: [["bearerAuth", { t: "bearer", format: "JWT", description: "JWT bearer token" }]] },
        Keys: {
          security: [["apiKeyHeader", { t: "apiKey", key: "X-API-Key", in: "header" }], ["apiKeyQuery", { t: "apiKey", key: "api_key", in: "query" }]],
          error: [{ builtin: "Unauthorized" }]
        },
        Basic: { security: [["basicAuth", { t: "basic", description: "Basic credentials" }]] },
        Cookie: { security: [["session", { t: "apiKey", key: "sid", in: "cookie" }]] },
        Digest: { security: [["digest", { t: "http", scheme: "Digest" }]] }
      },
      groups: [
        {
          id: "secure",
          endpoints: [
            { name: "a", method: "GET", path: "/a", mw: ["Auth"], success: { s: "String" } },
            { name: "b", method: "GET", path: "/b", mw: ["Keys"] },
            { name: "c", method: "GET", path: "/c", mw: ["Auth", "Basic"] },
            { name: "d", method: "POST", path: "/d", mw: ["Cookie"], payload: { s: { struct: [["x", "Int"]] } } },
            { name: "e", method: "GET", path: "/e", mw: ["Digest"] },
            { name: "open", method: "GET", path: "/open" }
          ]
        },
        {
          id: "admin", mw: ["Auth"],
          endpoints: [
            { name: "x", method: "GET", path: "/admin/x" },
            { name: "y", method: "DELETE", path: "/admin/y/:id", params: [["id", "Int"]] }
          ]
        }
      ]
    })

    // One identified schema value used by several endpoints is one component.
    const Item = { ann: { identifier: "Item" }, of: { struct: [["sku", "String"]] } }
    addDoc("reuse", {
      id: "reuse",
      groups: [{
        id: "items",
        endpoints: [
          { name: "one", method: "GET", path: "/items/one", success: { s: Item } },
          { name: "two", method: "GET", path: "/items/two", success: { s: Item } },
          { name: "many", method: "GET", path: "/items", success: { s: { array: Item } } },
          { name: "put", method: "PUT", path: "/items", payload: { s: Item } }
        ]
      }]
    })

    addDoc("minimal", { id: "bare", groups: [{ id: "root", endpoints: [{ name: "index", method: "GET", path: "/" }] }] })

    const allBuiltins = Object.keys(builtin)
    addDoc("statuses", {
      id: "statuses",
      ann: { version: "2.0.0" },
      groups: [
        {
          id: "s",
          endpoints: [
            { name: "ok", method: "GET", path: "/ok", success: { s: "String" } },
            { name: "created", method: "POST", path: "/created", success: { empty: 201 } },
            { name: "accepted", method: "POST", path: "/accepted", success: { s: { struct: [["job", "String"]] }, status: 202 } },
            { name: "nonAuth", method: "GET", path: "/203", success: { s: "Int", status: 203 } },
            { name: "noContent", method: "PUT", path: "/nc", success: { empty: 204 } },
            { name: "text", method: "GET", path: "/text", success: { text: true, ct: "text/csv" } },
            { name: "vendorJson", method: "GET", path: "/vendor", success: { s: "Boolean", ct: "application/vnd.api+json" } },
            { name: "defaultError", method: "GET", path: "/err500", error: [{ s: { struct: [["msg", "String"]] } }] },
            { name: "teapot", method: "GET", path: "/teapot", error: [{ s: { ann: { description: "I am a teapot" }, of: { struct: [["brew", "String"]] } }, status: 418 }] },
            {
              name: "sameStatus", method: "GET", path: "/same",
              error: [
                { s: { ann: { identifier: "ErrA" }, of: { struct: [["a", "String"]] } }, status: 400 },
                { s: { ann: { identifier: "ErrB" }, of: { struct: [["b", "Int"]] } }, status: 400 }
              ]
            },
            { name: "builtins", method: "GET", path: "/builtins", error: allBuiltins.map((b) => ({ builtin: b })) },
            { name: "head", method: "HEAD", path: "/head" },
            { name: "options", method: "OPTIONS", path: "/options" },
            { name: "patch", method: "PATCH", path: "/patch", payload: { s: { struct: [["v", "Int", true]] } }, success: { s: "Int" } },
            { name: "getPayload", method: "GET", path: "/search", payload: { s: { struct: [["q", "String"], ["page", "NumberFromString", true]] } } },
            { name: "deleteBody", method: "DELETE", path: "/batch", payload: { s: { struct: [["ids", { array: "Int" }]] } } },
            { name: "form", method: "POST", path: "/form", payload: { s: { struct: [["user", "String"], ["pass", "String"]] }, form: true } },
            { name: "textBody", method: "PUT", path: "/textbody", payload: { text: true }, success: { text: true } },
            { name: "numbers", method: "POST", path: "/numbers", payload: { s: { struct: [["n", "Number"], ["f", "Finite"], ["i", "Int"]] } } }
          ]
        }
      ]
    })

    // ---- path templates: OpenAPI path key and the path parameters
    const paths = [
      ["/users/:id", ["id"]], ["/users/:id/posts/:postId", ["id", "postId"]], ["/files/:name.json", ["name"]],
      ["/range/:from-:to", ["from", "to"]], ["/opt/:id?", ["id"]], ["/re/:id(\\d+)", ["id"]], ["/x::y", []],
      ["/:a", ["a"]], ["/", []], ["/plain/path", []], ["/a/:b/c/:d/e", ["b", "d"]], ["/v1/:ver/items", ["ver"]],
      ["/users/:id", ["id", "extra"]], ["/users/:id/:name", ["id"]], ["/trailing/", []], ["/x/:id_2", ["id_2"]]
    ]
    for (const [path, names] of paths) {
      const input = { path, params: names }
      const r = attempt(() => {
        const params = {}
        for (const n of names) params[n] = path.includes(":" + n + "?") ? S.optional(S.String) : S.String
        const api = HA.make("p").add(HG.make("g").add(HE.get("e", path, names.length ? { params } : {})))
        const doc = OA.fromApi(api)
        const key = Object.keys(doc.paths)[0]
        return { key, params: doc.paths[key].get.parameters.map((p) => [p.name, p.in, p.required]) }
      })
      add("path", JSON.stringify(input), input, r, normalizeTags(path))
    }

    // ---- prefixes
    const prefixes = [
      ["/users", "/v1"], ["/users", "/v1/"], ["/users", "/"], ["/", "/v1"], ["/users/:id", "/api/v2"], ["/users", "v1"],
      ["/users", "/a/b/"], ["/users/", "/v1"]
    ]
    for (const [path, prefix] of prefixes) {
      const input = { path, prefix }
      add("prefix", JSON.stringify(input), input, attempt(() => {
        const params = path.includes(":id") ? { params: { id: S.String } } : {}
        const ep = HE.get("e", path, params)
        const g = HG.make("g").add(ep).prefix(prefix)
        return { path: g.endpoints.e.path, key: Object.keys(OA.fromApi(HA.make("p").add(g)).paths)[0] }
      }), normalizeTags(path, prefix))
    }

    // ---- URL builder: params and query encoding, base URLs
    const urlCase = (path, params, query, baseUrl) => {
      const input = { path, params, query, baseUrl }
      const r = attempt(() => {
        const opts = {}
        if (params) {
          opts.params = {}
          for (const k of Object.keys(params.schema)) {
            opts.params[k] = path.includes(":" + k + "?") ? S.optional(schema(params.schema[k])) : schema(params.schema[k])
          }
        }
        if (query) opts.query = fields(query.schema)
        const api = HA.make("u").add(HG.make("g").add(HE.get("e", path, opts)))
        const b = HC.urlBuilder(api, baseUrl === null ? undefined : { baseUrl })
        const req = {}
        if (params) req.params = params.value
        if (query) req.query = query.value
        return { url: b.g.e(req) }
      })
      add("url", JSON.stringify(input), input, r)
    }
    const values = [
      "abc", "hello world", "a/b", "a?b", "a#b", "a&b=c", "100%", "café", "日本", "😀", "a+b", "~-._*!'()", ".", "..", "...", "", " "
    ]
    for (const v of values) urlCase("/items/:id", { schema: { id: "String" }, value: { id: v } }, null, null)
    for (const v of ["x y", "a/b", "é"]) urlCase("/items/:id", { schema: { id: "String" }, value: { id: v } }, null, "https://api.example.com")
    for (const base of ["https://api.example.com", "https://api.example.com/", "https://api.example.com/base", "https://api.example.com/base/", "http://localhost:8080"]) {
      urlCase("/users/:id/posts", { schema: { id: "String" }, value: { id: "42" } }, { schema: [["q", "String"]], value: { q: "a b&c" } }, base)
    }
    urlCase("/users/:id/posts/:postId", { schema: { id: "String", postId: "String" }, value: { id: "1", postId: "2" } }, null, null)
    urlCase("/users/:id/posts/:postId", { schema: { id: "String", postId: "String" }, value: { id: "1" } }, null, null)
    urlCase("/n/:num", { schema: { num: "NumberFromString" }, value: { num: 12.5 } }, null, null)
    urlCase("/n/:num", { schema: { num: "NumberFromString" }, value: { num: -3 } }, null, null)
    urlCase("/files/:name.json", { schema: { name: "String" }, value: { name: "re port" } }, null, null)
    urlCase("/opt/:id?", { schema: { id: "String" }, value: {} }, null, null)
    urlCase("/opt/:id?", { schema: { id: "String" }, value: { id: "z" } }, null, null)
    urlCase("/static", null, null, null)
    urlCase("/static", null, null, "https://h.example")
    const queries = [
      [[["q", "String"]], { q: "hello world" }], [[["q", "String"]], { q: "a&b=c" }], [[["q", "String"]], { q: "café ☕" }],
      [[["q", "String"]], { q: "" }], [[["q", "String"], ["r", "String", true]], { q: "1" }],
      [[["q", "String"], ["r", "String", true]], { q: "1", r: "2" }], [[["tags", { array: "String" }]], { tags: ["a", "b", "c d"] }],
      [[["tags", { array: "String" }]], { tags: [] }], [[["n", "NumberFromString"]], { n: 7 }], [[["n", "NumberFromString"]], { n: 0.25 }],
      [[["plus", "String"]], { plus: "1+1=2" }], [[["slash", "String"]], { slash: "/a/b?c" }], [[["star", "String"]], { star: "~-._*!'()" }],
      [[["a b", "String"]], { "a b": "x" }], [[["emoji", "String"]], { emoji: "😀" }], [[["z", "String"], ["a", "String"]], { z: "1", a: "2" }]
    ]
    for (const [schemaFields, value] of queries) {
      urlCase("/search", null, { schema: schemaFields, value }, null)
      urlCase("/search", null, { schema: schemaFields, value }, "https://api.example.com/v1")
    }

    // ---- status mapping of single success/error schemas: response key, description, content types
    const statusOf = (kind, r, method = "GET") => {
      const input = { kind, r, method }
      add("status", JSON.stringify(input), input, attempt(() => {
        const opts = kind === "success" ? { success: response(r) } : { error: [response(r)] }
        const api = HA.make("st").add(HG.make("g").add(HE.make(method)("e", "/e", opts)))
        const doc = OA.fromApi(api)
        const op = doc.paths["/e"][method.toLowerCase()]
        return Object.entries(op.responses).map(([k, v]) => [k, v.description, Object.keys(v.content ?? {})])
      }))
    }
    for (const method of ["GET", "POST", "PUT", "PATCH", "DELETE"]) {
      add("status", "default:" + method, { kind: "none", r: null, method }, (() => {
        const api = HA.make("st").add(HG.make("g").add(HE.make(method)("e", "/e", {})))
        const op = OA.fromApi(api).paths["/e"][method.toLowerCase()]
        return Object.entries(op.responses).map(([k, v]) => [k, v.description, Object.keys(v.content ?? {})])
      })())
      statusOf("success", { s: "String" }, method)
    }
    for (const st of [200, 201, 202, 203, 206, 299]) statusOf("success", { s: "Int", status: st })
    for (const st of [201, 202, 204, 205]) statusOf("success", { empty: st })
    statusOf("success", { s: { ann: { identifier: "Named" }, of: { struct: [["a", "Int"]] } } })
    statusOf("success", { s: { ann: { description: "Described" }, of: "String" } })
    statusOf("success", { s: { ann: { identifier: "Both", description: "Wins" }, of: "String" } })
    statusOf("success", { text: true })
    statusOf("success", { text: true, ct: "text/html" })
    statusOf("success", { s: "String", ct: "application/problem+json" })
    for (const st of [400, 401, 403, 404, 409, 418, 422, 429, 500, 502, 503]) statusOf("error", { s: "String", status: st })
    statusOf("error", { s: "String" })
    statusOf("error", { s: { ann: { identifier: "Oops" }, of: { struct: [["e", "String"]] } } })
    statusOf("error", { empty: 404 })
    for (const b of allBuiltins) statusOf("error", { builtin: b })


    // ---- HttpApiBuilder end-to-end request/response round-trips (live Effect 4.2.0)
    const Eff = await load("Effect")
    const Lay = await load("Layer")
    const Str = await load("Stream")
    const Log = await load("Logger")
    const Redacted = await load("Redacted")
    const Context = await load("Context")
    const HR = await load("http/HttpRouter")
    const HB = await load("http-api/HttpApiBuilder")
    const HSec = await load("http-api/HttpApiSecurity")

    const NotFoundErr = S.Struct({ error: S.Literal("not_found"), id: S.String }).pipe(HS.status(404))
    const CurrentUser = Context.Service("OracleCurrentUser")

    class OracleAuthMiddleware extends HM.Service()("OracleAuthMiddleware", {
      security: {
        bearer: HSec.bearer,
        apiKeyHeader: HSec.apiKey({ key: "x-api-key", in: "header" }),
        apiKeyQuery: HSec.apiKey({ key: "api_key", in: "query" }),
        basic: HSec.basic,
      },
      provides: CurrentUser,
      error: HErr.Unauthorized,
    }) {}

    const rtGetUser = HE.get("getUser", "/users/:id", {
      params: { id: S.FiniteFromString },
      query: { limit: S.optional(S.FiniteFromString) },
      headers: { "x-req-id": S.optional(S.String) },
      success: S.Struct({ id: S.Number, limit: S.Number, reqId: S.String }),
      error: [NotFoundErr],
    })
    const rtCreateItem = HE.post("createItem", "/items", {
      payload: S.Struct({ name: S.String, count: S.Int }),
      success: S.Struct({ ok: S.Boolean, name: S.String, count: S.Int }).pipe(HS.status(201)),
    })
    const rtDeleteItem = HE.delete("deleteItem", "/items/:id", {
      params: { id: S.String },
      success: HS.NoContent,
    })
    const rtSecret = HE.get("secret", "/secret", {
      success: S.Struct({ user: S.String }),
    }).middleware(OracleAuthMiddleware)
    const rtSse = HE.get("events", "/events", {
      success: HS.StreamSse({ data: S.Struct({ n: S.Int }) }),
    })
    const rtSseKa = HE.get("eventsKa", "/events-ka", {
      success: HS.StreamSse({ data: S.Struct({ n: S.Int }), keepAlive: "15 millis" }),
    })

    const rtApi = HA.make("rtDemo").add(
      HG.make("api").add(rtGetUser, rtCreateItem, rtDeleteItem, rtSecret, rtSse, rtSseKa)
    )

    const rtAuthLayer = Lay.succeed(OracleAuthMiddleware, {
      bearer: (httpEffect, { credential }) => {
        const t = Redacted.value(credential)
        if (t === "good-token") return Eff.provideService(httpEffect, CurrentUser, "bearer:" + t)
        return Eff.fail(new HErr.Unauthorized())
      },
      apiKeyHeader: (httpEffect, { credential }) => {
        const k = Redacted.value(credential)
        if (k === "k-123") return Eff.provideService(httpEffect, CurrentUser, "apikey-hdr:" + k)
        return Eff.fail(new HErr.Unauthorized())
      },
      apiKeyQuery: (httpEffect, { credential }) => {
        const k = Redacted.value(credential)
        if (k === "q-999") return Eff.provideService(httpEffect, CurrentUser, "apikey-qry:" + k)
        return Eff.fail(new HErr.Unauthorized())
      },
      basic: (httpEffect, { credential }) => {
        const pw = Redacted.value(credential.password)
        if (credential.username === "alice" && pw === "secret") {
          return Eff.provideService(httpEffect, CurrentUser, "basic:" + credential.username)
        }
        return Eff.fail(new HErr.Unauthorized())
      },
    })

    const rtGroupLive = HB.group(rtApi, "api", (handlers) =>
      handlers
        .handle("getUser", ({ params, query, headers }) => {
          if (params.id === 404) return Eff.fail({ error: "not_found", id: "404" })
          return Eff.succeed({
            id: params.id,
            limit: query.limit ?? 10,
            reqId: headers["x-req-id"] ?? "none",
          })
        })
        .handle("createItem", ({ payload }) =>
          Eff.succeed({ ok: true, name: payload.name, count: payload.count })
        )
        .handle("deleteItem", () => Eff.void)
        .handle("secret", () =>
          Eff.gen(function* () {
            const user = yield* CurrentUser
            return { user }
          })
        )
        .handle("events", () => Eff.succeed(Str.fromIterable([{ n: 1 }, { n: 2 }])))
        .handle("eventsKa", () =>
          Eff.succeed(Str.concat(
            Str.make({ n: 1 }),
            Str.fromEffect(Eff.sleep("45 millis").pipe(Eff.as({ n: 2 }))),
          ))
        )
    )

    const rtLayer = HB.layer(rtApi).pipe(
      Lay.provide(rtGroupLive),
      Lay.provide(rtAuthLayer),
      Lay.merge(Log.layer([])),
    )

    const { handler: rtHandler, dispose: rtDispose } = HR.toWebHandler(rtLayer)
    try {
      const rtCases = [
        ["getUser_ok", "GET", "/users/42?limit=5", [["x-req-id", "r1"]], null],
        ["getUser_defaults", "GET", "/users/7", [], null],
        ["getUser_bad_param", "GET", "/users/notanumber", [], null],
        ["getUser_bad_query", "GET", "/users/7?limit=abc", [], null],
        ["getUser_not_found", "GET", "/users/404", [], null],
        ["createItem_ok", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "pen", count: 3 })],
        ["createItem_bad_payload", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "pen", count: "three" })],
        ["createItem_bad_json", "POST", "/items", [["content-type", "application/json"]], "{bad"],
        ["deleteItem_204", "DELETE", "/items/abc", [], null],
        ["missing_route_404", "GET", "/no-such-route", [], null],
        ["secret_no_auth", "GET", "/secret", [], null],
        ["secret_bearer_ok", "GET", "/secret", [["authorization", "Bearer good-token"]], null],
        ["secret_bearer_bad", "GET", "/secret", [["authorization", "Bearer wrong"]], null],
        ["secret_apikey_hdr_ok", "GET", "/secret", [["x-api-key", "k-123"]], null],
        ["secret_apikey_hdr_bad", "GET", "/secret", [["x-api-key", "nope"]], null],
        ["secret_apikey_qry_ok", "GET", "/secret?api_key=q-999", [], null],
        ["secret_apikey_qry_bad", "GET", "/secret?api_key=bad", [], null],
        ["secret_basic_ok", "GET", "/secret", [["authorization", "Basic " + Buffer.from("alice:secret").toString("base64")]], null],
        ["secret_basic_bad", "GET", "/secret", [["authorization", "Basic " + Buffer.from("alice:wrong").toString("base64")]], null],
        ["events_sse", "GET", "/events", [], null],
        ["events_sse_ka", "GET", "/events-ka", [], null],
      ]
      for (const [id, method, path, headers, body] of rtCases) {
        const resp = await rtHandler(new Request("http://localhost" + path, {
          method,
          headers: Object.fromEntries(headers),
          body: body === null ? undefined : body,
        }))
        const text = await resp.text()
        const ct = resp.headers.get("content-type")
        if (id === "events_sse_ka") {
          const dataFrames = text.split("\n\n").filter((f) => f.startsWith("data:"))
          add("builder.sseKeepAlive", id, { method, path, headers, body }, {
            status: resp.status,
            contentType: ct,
            hasKeepalive: text.includes(": keepalive\n\n"),
            dataFrames,
          })
        } else {
          const isJson = ct !== null && ct.startsWith("application/json")
          add("builder.roundtrip", id, { method, path, headers, body }, {
            status: resp.status,
            contentType: ct,
            body: isJson && text !== "" ? JSON.parse(text) : text,
          })
        }
      }
    } finally {
      await rtDispose()
    }


    // ---- Wave 21: Scalar CDN page (Effect HttpApiScalar.layerCdn)
    const Scalar = await load("http-api/HttpApiScalar")
    const scalarCase = async (id, spec, options, docsPath) => {
      const api = build(spec)
      const layer = Scalar.layerCdn(api, options)
      const { handler, dispose } = HR.toWebHandler(layer)
      try {
        const resp = await handler(new Request("http://localhost" + docsPath))
        add("scalar.cdn", id, { api: spec, options: scalarOptionsJson(options), path: docsPath }, {
          status: resp.status,
          contentType: resp.headers.get("content-type"),
          html: await resp.text(),
        })
      } finally {
        await dispose()
      }
    }
    const scalarOptionsJson = (o) => o === undefined ? null : JSON.parse(JSON.stringify(o))
    const plainApi = (id, ann) => ({ id, ann, groups: [{ id: "g", endpoints: [{ name: "ping", method: "GET", path: "/ping", success: { s: "String" } }] }] })
    const scalarCases = [
      ["default", plainApi("plain"), undefined, "/docs"],
      ["title_desc", plainApi("t", { title: "My API", description: "Does things", version: "2.0" }), undefined, "/docs"],
      ["title_special", plainApi("t", { title: "A <b> & \"q\" 's' </title>", description: "d <i> & \"dq\" 'sq'" }), undefined, "/docs"],
      ["title_unicode", plainApi("t", { title: "日本 😀 café", description: "描述 & more" }), undefined, "/docs"],
      ["separators", plainApi("t", { title: "line\u2028sep\u2029para", description: "a\u2028b" }), undefined, "/docs"],
      ["spec_lt", plainApi("t", { title: "T", description: "<\/script><script>alert(1)<\/script>" }), undefined, "/docs"],
      ["empty_desc", plainApi("t", { title: "T", description: "" }), undefined, "/docs"],
      ["config_theme", plainApi("cfg"), { scalar: { theme: "moon", darkMode: false, layout: "classic" } }, "/docs"],
      ["config_spread", plainApi("cfg", { title: "Cfg" }), { scalar: { hideModels: true, customCss: ".x{content:'<'}/* </style> */ & >", showSidebar: false } }, "/docs"],
      ["config_separators", plainApi("cfg"), { scalar: { customCss: "a\u2028b\u2029c<d" } }, "/docs"],
      ["version_pinned", plainApi("v"), { version: "1.25.0" }, "/docs"],
      ["version_special", plainApi("v"), { version: "1.0.0 beta&x" }, "/docs"],
      ["custom_path", plainApi("p"), { path: "/reference" }, "/reference"],
      ["servers", { id: "s", ann: { title: "S", servers: [{ url: "https://api.example.com" }] }, groups: [{ id: "g", endpoints: [{ name: "ping", method: "GET", path: "/ping" }] }] }, undefined, "/docs"],
    ]
    for (const [id, spec, options, p] of scalarCases) await scalarCase(id, spec, options, p)

    // ---- Wave 21: typed client requests and responses (Effect HttpApiClient.makeWith)
    const HCli = await load("http/HttpClient")
    const HResp = await load("http/HttpClientResponse")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const RedactedMod = Redacted
    const clientApi = {
      id: "client",
      prefix: "/api",
      groups: [
        {
          id: "users", prefix: "/users",
          endpoints: [
            { name: "get", method: "GET", path: "/:id", params: [["id", "String"]], query: [["verbose", "Boolean", true], ["limit", "NumberFromString", true]], headers: [["x-trace", "String", true]], success: { s: { struct: [["id", "String"], ["name", "String"]] } }, error: [{ s: { struct: [["reason", "String"]] }, status: 404 }, { builtin: "Unauthorized" }] },
            { name: "create", method: "POST", path: "/", payload: { s: { struct: [["name", "String"], ["age", "Int", true]] } }, success: { s: { struct: [["id", "String"], ["name", "String"]] }, status: 201 }, error: [{ s: { struct: [["field", "String"]] }, status: 422 }] },
            { name: "form", method: "POST", path: "/form", payload: { s: { struct: [["user", "String"], ["pass", "String"]] }, form: true }, success: { s: "Boolean" } },
            { name: "text", method: "PUT", path: "/text", payload: { text: true }, success: { text: true } },
            { name: "search", method: "GET", path: "/search", payload: { s: { struct: [["q", "String"], ["page", "NumberFromString", true]] } }, success: { s: { array: "String" } } },
            { name: "remove", method: "DELETE", path: "/:id", params: [["id", "String"]] },
            { name: "plain", method: "GET", path: "/plain", success: { text: true } },
            { name: "none", method: "POST", path: "/none" },
            { name: "sub", method: "GET", path: "/me", prefix: "/v2", success: { s: "Int" } },
          ],
        },
        {
          id: "health", topLevel: true,
          endpoints: [{ name: "health", method: "GET", path: "/health", success: { text: true } }],
        },
      ],
    }
    const textOfBody = (b) => {
      if (b === undefined || b === null || b._tag === "Empty") return null
      const raw = b.body
      if (typeof raw === "string") return raw
      if (raw instanceof Uint8Array) return Buffer.from(raw).toString("utf8")
      if (b._tag === "UrlParams") return String(b.urlParams)
      return "<" + b._tag + ">"
    }
    const describeRequest = (req) => {
      const u = HCliReqToWebUrl(req)
      return {
        method: req.method,
        url: u,
        headers: Object.entries(req.headers).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)),
        bodyTag: req.body?._tag ?? null,
        body: textOfBody(req.body),
        contentType: req.body?.contentType ?? null,
      }
    }
    const UrlParamsMod = await load("http/UrlParams")
    const HCliReqToWebUrl = (req) => {
      const qs = UrlParamsMod.toString(req.urlParams)
      return req.url + (qs === "" ? "" : "?" + qs)
    }
    const jsonSafe = (v) => {
      if (v === undefined) return null
      try { return JSON.parse(JSON.stringify(v)) } catch { return String(v) }
    }
    const describeError = (e) => {
      if (e === null || typeof e !== "object") return { value: jsonSafe(e) }
      if (e._tag === "HttpClientError") {
        const r = e.reason
        return { kind: "HttpClientError", reason: r?._tag ?? null, status: r?.response?.status ?? null, description: r?.description ?? null }
      }
      if (e._tag === "SchemaError") return { kind: "SchemaError", message: e.message }
      return { kind: e._tag ?? "error", value: jsonSafe(e) }
    }
    const describeExit = (exit) => {
      if (Exit.isSuccess(exit)) return { ok: true, value: jsonSafe(exit.value) }
      return { ok: false, reasons: exit.cause.reasons.map((r) => r._tag === "Fail" ? { kind: "Fail", error: describeError(r.error) } : r._tag === "Die" ? { kind: "Die", defect: describeError(r.defect) } : { kind: r._tag }) }
    }
    const respond = (req, r) => {
      const init = { status: r.status, headers: r.headers ?? {} }
      const body = r.status === 204 || r.status === 205 || r.status === 304 ? null : (r.body ?? null)
      return HResp.fromWeb(req, new Response(body, init))
    }
    const clientFor = async (api, baseUrl, responder, layers) => {
      const http = HCli.makeWith(Eff.fnUntraced(function* (reqEffect) {
        const req = yield* reqEffect
        return responder(req)
      }), Eff.succeed)
      let program = HC.makeWith(api, baseUrl === null ? { httpClient: http } : { httpClient: http, baseUrl })
      if (layers) program = program.pipe(Eff.provide(layers))
      return await Eff.runPromise(program)
    }
    const clientCases = []
    const creq = (id, group, endpoint, request, baseUrl = null, api = clientApi) =>
      clientCases.push({ id, kind: "request", group, endpoint, request, baseUrl, api, response: { status: 204 } })
    const cresp = (id, group, endpoint, request, response, api = clientApi) =>
      clientCases.push({ id, kind: "response", group, endpoint, request, baseUrl: null, api, response })
    // requests
    creq("path_simple", "users", "get", { params: { id: "42" } })
    creq("path_encoded", "users", "get", { params: { id: "a b/c?" } })
    creq("query_params", "users", "get", { params: { id: "7" }, query: { verbose: true, limit: 5 } })
    creq("query_partial", "users", "get", { params: { id: "7" }, query: { limit: 0.5 } })
    creq("header", "users", "get", { params: { id: "7" }, headers: { "x-trace": "t-1" } })
    creq("all_inputs", "users", "get", { params: { id: "x y" }, query: { verbose: false }, headers: { "x-trace": "zz" } })
    creq("base_url", "users", "get", { params: { id: "1" } }, "https://api.example.com")
    creq("base_url_path", "users", "get", { params: { id: "1" }, query: { verbose: true } }, "https://api.example.com/root/")
    creq("json_payload", "users", "create", { payload: { name: "ann", age: 3 } })
    creq("json_payload_optional_missing", "users", "create", { payload: { name: "bob" } })
    creq("form_payload", "users", "form", { payload: { user: "a b", pass: "p&q" } })
    creq("text_payload", "users", "text", { payload: "hello <world>" })
    creq("get_payload", "users", "search", { payload: { q: "a b", page: 2 } })
    creq("delete_no_body", "users", "remove", { params: { id: "9" } })
    creq("endpoint_prefix", "users", "sub", {})
    creq("top_level_group", "health", "health", {})
    creq("bad_payload_encode", "users", "create", { payload: { name: "x", age: "old" } })
    creq("bad_query_encode", "users", "get", { params: { id: "1" }, query: { limit: "NaNish" } })
    // responses
    const userJson = JSON.stringify({ id: "1", name: "ann" })
    const jsonH = { "content-type": "application/json" }
    cresp("get_200_json", "users", "get", { params: { id: "1" } }, { status: 200, headers: jsonH, body: userJson })
    cresp("get_200_json_charset", "users", "get", { params: { id: "1" } }, { status: 200, headers: { "content-type": "application/json; charset=utf-8" }, body: userJson })
    cresp("get_200_bad_json", "users", "get", { params: { id: "1" } }, { status: 200, headers: jsonH, body: "{bad" })
    cresp("get_200_wrong_shape", "users", "get", { params: { id: "1" } }, { status: 200, headers: jsonH, body: JSON.stringify({ id: 1 }) })
    cresp("get_200_empty_body", "users", "get", { params: { id: "1" } }, { status: 200, headers: jsonH, body: "" })
    cresp("get_201_undeclared", "users", "get", { params: { id: "1" } }, { status: 201, headers: jsonH, body: userJson })
    cresp("get_204_undeclared", "users", "get", { params: { id: "1" } }, { status: 204 })
    cresp("get_404_decoded", "users", "get", { params: { id: "1" } }, { status: 404, headers: jsonH, body: JSON.stringify({ reason: "missing" }) })
    cresp("get_404_decode_failure", "users", "get", { params: { id: "1" } }, { status: 404, headers: jsonH, body: JSON.stringify({ nope: 1 }) })
    cresp("get_401_builtin", "users", "get", { params: { id: "1" } }, { status: 401, headers: jsonH, body: JSON.stringify({ _tag: "Unauthorized" }) })
    cresp("get_500_undeclared", "users", "get", { params: { id: "1" } }, { status: 500, headers: jsonH, body: "boom" })
    cresp("get_302_undeclared", "users", "get", { params: { id: "1" } }, { status: 302, headers: {}, body: "" })
    cresp("create_201_json", "users", "create", { payload: { name: "ann" } }, { status: 201, headers: jsonH, body: userJson })
    cresp("create_200_undeclared", "users", "create", { payload: { name: "ann" } }, { status: 200, headers: jsonH, body: userJson })
    cresp("create_422_decoded", "users", "create", { payload: { name: "ann" } }, { status: 422, headers: jsonH, body: JSON.stringify({ field: "name" }) })
    cresp("plain_200_text", "users", "plain", {}, { status: 200, headers: { "content-type": "text/plain; charset=utf-8" }, body: "hello" })
    cresp("text_200_text", "users", "text", { payload: "x" }, { status: 200, headers: { "content-type": "text/plain" }, body: "echo" })
    cresp("remove_204", "users", "remove", { params: { id: "1" } }, { status: 204 })
    cresp("remove_200_no_success_schema", "users", "remove", { params: { id: "1" } }, { status: 200, headers: {}, body: "" })
    cresp("none_204", "users", "none", {}, { status: 204 })
    cresp("none_200_no_success_schema", "users", "none", {}, { status: 200, headers: jsonH, body: "{}" })
    cresp("none_404_undeclared", "users", "none", {}, { status: 404, headers: jsonH, body: "{}" })
    cresp("search_200_array", "users", "search", { payload: { q: "a" } }, { status: 200, headers: jsonH, body: JSON.stringify(["a", "b"]) })
    cresp("health_200_text", "health", "health", {}, { status: 200, headers: { "content-type": "text/plain" }, body: "ok" })
    for (const c of clientCases) {
      let captured = null
      const client = await clientFor(build(c.api), c.baseUrl, (req) => {
        captured = describeRequest(req)
        return respond(req, c.kind === "request" ? { status: 200, headers: jsonH, body: c.endpoint === "get" || c.endpoint === "create" ? userJson : c.endpoint === "search" ? "[]" : c.endpoint === "sub" ? "1" : c.endpoint === "form" ? "true" : "x" } : c.response)
      })
      const fn = c.group === "health" ? client.health : client[c.group][c.endpoint]
      // \`get\` declares optional \`query\` and \`headers\` structs; Effect requires
      // them to be objects, so supply \`{}\` where a case omits them.
      const request = c.endpoint === "get" ? { query: {}, headers: {}, ...c.request } : c.request
      const exit = await Eff.runPromiseExit(fn(request))
      const input = { api: c.api, group: c.group, endpoint: c.endpoint, request: c.request, baseUrl: c.baseUrl, response: c.response }
      if (c.kind === "request") add("client.request", c.id, input, captured)
      else add("client.response", c.id, input, describeExit(exit))
    }

    // ---- Wave 21: client security middleware headers, OpenAPI security schemes, prefixes, groups
    const mwApi = {
      id: "mw",
      prefix: "/root",
      middlewares: {
        Bearer: { security: [["bearer", { t: "bearer" }]] },
        KeyHdr: { security: [["key", { t: "apiKey", key: "x-api-key", in: "header" }]] },
        KeyQry: { security: [["keyQuery", { t: "apiKey", key: "api_key", in: "query" }]] },
        Sess: { security: [["session", { t: "apiKey", key: "sid", in: "cookie" }]] },
        BasicMw: { security: [["basic", { t: "basic" }]] },
      },
      groups: [
        { id: "a", prefix: "/a", mw: ["Bearer"], endpoints: [
          { name: "one", method: "GET", path: "/one", success: { s: "String" } },
          { name: "two", method: "GET", path: "/two", mw: ["KeyHdr"], success: { s: "String" } },
          { name: "three", method: "GET", path: "/three", prefix: "/deep", mw: ["Sess"], success: { s: "String" } },
        ] },
        { id: "b", mw: ["KeyQry"], endpoints: [{ name: "four", method: "GET", path: "/b/four", success: { s: "String" } }] },
        { id: "top", topLevel: true, endpoints: [{ name: "five", method: "GET", path: "/five", mw: ["BasicMw"], success: { s: "String" } }] },
      ],
    }
    class BearerMw extends HM.Service()("Bearer", { security: { bearer: Sec.bearer } }) {}
    class KeyHdrMw extends HM.Service()("KeyHdr", { security: { key: Sec.apiKey({ key: "x-api-key", in: "header" }) } }) {}
    class KeyQryMw extends HM.Service()("KeyQry", { security: { keyQuery: Sec.apiKey({ key: "api_key", in: "query" }) } }) {}
    class SessMw extends HM.Service()("Sess", { security: { session: Sec.apiKey({ key: "sid", in: "cookie" }) } }) {}
    class BasicMwCls extends HM.Service()("BasicMw", { security: { basic: Sec.basic } }) {}
    const mwBuild = () => {
      const a = HG.make("a").add(
        HE.get("one", "/one", { success: S.String }),
        HE.get("two", "/two", { success: S.String }).middleware(KeyHdrMw),
        HE.get("three", "/three", { success: S.String }).middleware(SessMw).prefix("/deep"),
      ).middleware(BearerMw).prefix("/a")
      const b = HG.make("b").add(HE.get("four", "/b/four", { success: S.String })).middleware(KeyQryMw)
      const top = HG.make("top", { topLevel: true }).add(HE.get("five", "/five", { success: S.String }).middleware(BasicMwCls))
      return HA.make("mw").add(a, b, top).prefix("/root")
    }
    const mwLayers = Lay.mergeAll(
      HM.layerClientSecurity(BearerMw, "bearer", Eff.succeed(Redacted.make("tok en"))),
      HM.layerClientSecurity(KeyHdrMw, "key", Eff.succeed(Redacted.make("hk"))),
      HM.layerClientSecurity(KeyQryMw, "keyQuery", Eff.succeed(Redacted.make("q k&"))),
      HM.layerClientSecurity(SessMw, "session", Eff.succeed(Redacted.make("s/1"))),
      HM.layerClientSecurity(BasicMwCls, "basic", Eff.succeed({ username: "alice", password: Redacted.make("secret") })),
    )
    const mwReqCases = [
      ["bearer_group", "a", "one", true],
      ["bearer_group_apikey_header", "a", "two", true],
      ["bearer_group_cookie", "a", "three", true],
      ["apikey_query_group", "b", "four", true],
      ["basic_top_level", "top", "five", true],
      ["no_middleware_provided", "a", "two", false],
    ]
    for (const [id, group, endpoint, withMw] of mwReqCases) {
      let captured = null
      const client = await clientFor(mwBuild(), "https://h.example", (req) => {
        captured = describeRequest(req)
        return respond(req, { status: 200, headers: { "content-type": "application/json" }, body: JSON.stringify("ok") })
      }, withMw ? mwLayers : undefined)
      const fn = group === "top" ? client[endpoint] : client[group][endpoint]
      await Eff.runPromiseExit(fn({}))
      add("middleware", id, { api: mwApi, group, endpoint, withMiddleware: withMw }, captured)
    }
    {
      const doc = OA.fromApi(mwBuild())
      for (const k of Object.keys(doc.components.securitySchemes).sort()) {
        add("middleware.securityScheme", k, { api: mwApi, name: k }, doc.components.securitySchemes[k])
      }
      for (const p of Object.keys(doc.paths).sort()) {
        for (const m of Object.keys(doc.paths[p]).sort()) {
          add("group", m + " " + p, { api: mwApi, path: p, method: m }, { security: doc.paths[p][m].security ?? null, operationId: doc.paths[p][m].operationId })
        }
      }
    }


    // ---- Wave 24: Deep OpenAPI 3.1, HttpApiError, HttpApiSecurity, URL/Path/Status, Builder & Client edges
    {
      // 1. Rich OpenAPI 3.1 document with tags, descriptions, deprecated, security schemes, all HTTP methods, schemas
      const CatalogItem = {
        ann: { identifier: "CatalogItem", description: "A catalog item" },
        of: {
          struct: [
            ["sku", "String"],
            ["title", "String"],
            ["price", "Finite"],
            ["inStock", "Boolean"],
            ["tags", { array: "String" }],
            ["note", { nullable: "String" }],
          ],
        },
      }
      const CreateCatalogItem = {
        ann: { identifier: "CreateCatalogItem", description: "Payload to create an item" },
        of: {
          struct: [
            ["sku", "String"],
            ["title", "String"],
            ["price", "Finite"],
            ["category", { lit: ["books", "electronics", "clothing"] }],
          ],
        },
      }
      const PatchCatalogItem = {
        ann: { identifier: "PatchCatalogItem" },
        of: {
          struct: [
            ["title", "String", true],
            ["price", "Finite", true],
            ["inStock", "Boolean", true],
          ],
        },
      }
      const RateLimitBody = {
        ann: { identifier: "RateLimitBody", description: "Too many requests" },
        of: { struct: [["retryAfterSeconds", "Finite"], ["message", "String"]] },
      }
      const ConflictBody = {
        ann: { identifier: "ConflictBody" },
        of: { struct: [["sku", "String"], ["reason", "String"]] },
      }
      const WebhookEvent = {
        ann: { identifier: "WebhookEvent" },
        of: {
          struct: [
            ["event", { union: [{ lit: ["created"] }, { lit: ["updated"] }, { lit: ["deleted"] }] }],
            ["sku", "String"],
            ["meta", { record: "String" }],
          ],
        },
      }

      addDoc("wave24_catalog", {
        id: "catalog",
        prefix: "/v2",
        ann: {
          title: "Catalog API",
          version: "2.1.0",
          description: "Product catalog and admin endpoints",
          summary: "Catalog v2",
          license: { name: "Apache-2.0", url: "https://www.apache.org/licenses/LICENSE-2.0" },
          servers: [{ url: "https://catalog.example.com/v2", description: "prod" }],
        },
        middlewares: {
          JwtAuth: { security: [["jwt", { t: "bearer", format: "JWT", description: "JWT bearer token" }]] },
          AdminBasic: { security: [["adminBasic", { t: "basic", description: "Admin basic credentials" }]] },
          ApiKeyHdr: { security: [["apiKeyHdr", { t: "apiKey", key: "x-catalog-key", in: "header" }]] },
          HookQueryKey: { security: [["hookKey", { t: "apiKey", key: "hook_token", in: "query" }]] },
          SessionCookie: { security: [["sessCookie", { t: "apiKey", key: "catalog_sid", in: "cookie" }]] },
        },
        groups: [
          {
            id: "items",
            prefix: "/items",
            mw: ["JwtAuth"],
            ann: {
              title: "Items",
              description: "Catalog item operations",
              externalDocs: { url: "https://docs.example.com/catalog/items", description: "Item docs" },
            },
            endpoints: [
              {
                name: "list",
                method: "GET",
                path: "/",
                query: [["q", "String", true], ["category", { lit: ["books", "electronics", "clothing"] }, true], ["inStock", "Boolean", true]],
                headers: [["x-trace-id", "String", true]],
                success: { s: { array: CatalogItem } },
                error: [{ s: RateLimitBody, status: 429 }],
                ann: { summary: "List catalog items", description: "Search and filter items" },
              },
              {
                name: "get",
                method: "GET",
                path: "/:sku",
                params: [["sku", "String"]],
                success: { s: CatalogItem },
                error: [{ empty: 404 }],
                ann: { summary: "Get item by SKU" },
              },
              {
                name: "create",
                method: "POST",
                path: "/",
                payload: { s: CreateCatalogItem },
                success: { s: CatalogItem, status: 201 },
                error: [{ s: ConflictBody, status: 409 }, { s: RateLimitBody, status: 429 }],
              },
              {
                name: "patch",
                method: "PATCH",
                path: "/:sku",
                params: [["sku", "String"]],
                payload: { s: PatchCatalogItem },
                success: { s: CatalogItem },
                error: [{ empty: 404 }],
              },
              {
                name: "remove",
                method: "DELETE",
                path: "/:sku",
                params: [["sku", "String"]],
                success: { empty: 204 },
                ann: { deprecated: true, summary: "Delete item (deprecated)" },
              },
              {
                name: "exists",
                method: "HEAD",
                path: "/:sku",
                params: [["sku", "String"]],
                success: { empty: 200 },
              },
              {
                name: "options",
                method: "OPTIONS",
                path: "/:sku",
                params: [["sku", "String"]],
                success: { empty: 204 },
              },
            ],
          },
          {
            id: "admin",
            prefix: "/admin",
            mw: ["AdminBasic", "ApiKeyHdr"],
            ann: { title: "Admin", description: "Administrative operations" },
            endpoints: [
              {
                name: "reindex",
                method: "POST",
                path: "/reindex",
                payload: { form: true, s: { struct: [["scope", "String"], ["force", "String", true]] } },
                success: { empty: 202 },
                ann: { summary: "Trigger reindex" },
              },
              {
                name: "statusText",
                method: "GET",
                path: "/status",
                success: { text: true },
              },
            ],
          },
          {
            id: "hooks",
            topLevel: true,
            mw: ["HookQueryKey"],
            endpoints: [
              {
                name: "ingestHook",
                method: "POST",
                path: "/hooks/:hookId",
                params: [["hookId", "String"]],
                payload: { s: WebhookEvent },
                mw: ["SessionCookie"],
                success: { s: { struct: [["accepted", "Boolean"]] }, status: 202 },
              },
            ],
          },
        ],
      })

      // 2. Extra Path Templates & Prefixes (~14 cases)
      const extraPaths = [
        "/orgs/:orgId/repos/:repoId/issues/:num",
        "/files/:dir/:name",
        "/v1/items/:id/tags/:tag",
        "/api/v1.0/health-check",
        "/a/:x/b/:y/c/:z",
        "/:single",
      ]
      for (const path of extraPaths) {
        const api = HA.make("p").add(HG.make("g").add(HE.get("e", path)))
        const doc = OA.fromApi(api)
        const key = Object.keys(doc.paths)[0]
        const params = (doc.paths[key].get.parameters ?? []).map((p) => ({ name: p.name, in: p.in, required: p.required }))
        add("path", "w24:" + path, { path }, { key, params }, normalizeTags(path))
      }
      const extraPrefixes = [
        ["/api/v2", "/items", "/:id"],
        ["/api", "/v1", "/users/:id/profile"],
        ["/", "/items", "/:id"],
        ["/root", "/", "/ping"],
      ]
      for (const [ap, gp, ep] of extraPrefixes) {
        const api = HA.make("p").add(HG.make("g").add(HE.get("e", ep)).prefix(gp)).prefix(ap)
        const key = Object.keys(OA.fromApi(api).paths)[0]
        add("prefix", "w24:" + [ap, gp, ep].join("|"), { api: ap, group: gp, endpoint: ep }, key, normalizeTags(ep, gp) ?? normalizeTags(ep, ap))
      }

      // 3. Extra URL Builder cases with special chars & base URLs (~22 cases)
      const w24UrlParams = [
        ["/items/:id", [["id", "String"]], { id: "a/b" }],
        ["/items/:id", [["id", "String"]], { id: "hello world" }],
        ["/items/:id", [["id", "String"]], { id: "a?b#c&d=e" }],
        ["/items/:id", [["id", "String"]], { id: "a+b%20c" }],
        ["/items/:id", [["id", "String"]], { id: "你好" }],
        ["/orgs/:org/repos/:repo", [["org", "String"], ["repo", "String"]], { org: "my-org", repo: "my.repo" }],
      ]
      for (const [path, ps, val] of w24UrlParams) {
        urlCase(path, { schema: ps, value: val }, null, null)
        urlCase(path, { schema: ps, value: val }, null, "https://api.example.com/v2/")
      }
      const w24UrlQueries = [
        [[["q", "String"], ["active", "Boolean"]], { q: "a&b=c", active: true }],
        [[["q", "String"], ["page", "Finite"]], { q: "hello world", page: 3 }],
        [[["a", "String", true], ["b", "String", true]], { b: "only" }],
        [[["tag", "String"], ["empty", "String"]], { tag: "x+y", empty: "" }],
      ]
      for (const [qs, val] of w24UrlQueries) {
        urlCase("/items", null, { schema: qs, value: val }, null)
        urlCase("/items", null, { schema: qs, value: val }, "https://api.example.com/v2")
      }

      // 4. Extra Status Mapping cases (~14 cases)
      for (const method of ["HEAD", "OPTIONS"]) {
        add("status", "w24_default:" + method, { kind: "none", r: null, method }, (() => {
          const api = HA.make("st").add(HG.make("g").add(HE.make(method)("e", "/e", {})))
          const op = OA.fromApi(api).paths["/e"][method.toLowerCase()]
          return Object.entries(op.responses).map(([k, v]) => [k, v.description, Object.keys(v.content ?? {})])
        })())
      }
      for (const st of [200, 201, 202, 204]) statusOf("success", { text: true, status: st })
      for (const st of [400, 401, 403, 409, 422, 429, 503]) statusOf("error", { empty: st })

      // 5. HttpApiError status codes & JSON bodies for all 13 built-in error classes + NoContent (~26 cases)
      const builtinErrorNames = [
        "BadRequest",
        "Unauthorized",
        "Forbidden",
        "NotFound",
        "MethodNotAllowed",
        "NotAcceptable",
        "RequestTimeout",
        "Conflict",
        "Gone",
        "UnprocessableEntity",
        "InternalServerError",
        "NotImplemented",
        "ServiceUnavailable",
      ]
      for (const name of builtinErrorNames) {
        const cls = HErr[name]
        const status = HS.getStatusErrorSchema(cls)
        const encoded = S.encodeSync(cls)(new cls({}))
        add("http_api_error", name, { name, noContent: false }, { status, body: encoded })
        const nc = HErr[name + "NoContent"]
        if (nc) {
          const ncStatus = HS.getStatusErrorSchema(nc)
          add("http_api_error", name + "NoContent", { name, noContent: true }, { status: ncStatus, isNoContent: HS.isNoContent(nc) })
        }
      }

      // 6. HttpApiSecurity OpenAPI scheme & encoding/decoding edges (~16 cases)
      const secSchemeSpecs = [
        ["bearer_plain", { t: "bearer" }],
        ["bearer_jwt", { t: "bearer", ann: { format: "JWT", description: "Bearer JWT" } }],
        ["basic_plain", { t: "basic" }],
        ["basic_desc", { t: "basic", ann: { description: "HTTP Basic" } }],
        ["apiKey_header", { t: "apiKey", key: "x-api-key", in: "header" }],
        ["apiKey_query", { t: "apiKey", key: "api_key", in: "query" }],
        ["apiKey_cookie", { t: "apiKey", key: "sid", in: "cookie" }],
        ["apiKey_header_desc", { t: "apiKey", key: "x-token", in: "header", ann: { description: "Custom token" } }],
        ["http_digest", { t: "http", scheme: "digest" }],
        ["http_custom_fmt", { t: "http", scheme: "bearer", ann: { format: "Opaque", description: "Opaque token" } }],
      ]
      for (const [label, spec] of secSchemeSpecs) {
        let s =
          spec.t === "bearer" ? HSec.bearer
          : spec.t === "basic" ? HSec.basic
          : spec.t === "apiKey" ? HSec.apiKey({ key: spec.key, in: spec.in })
          : HSec.http({ scheme: spec.scheme })
        if (spec.ann) s = HSec.annotateMerge(s, OA.annotations(spec.ann))
        class TmpMw extends HM.Service()("TmpMw_" + label, { security: { [label]: s } }) {}
        const api = HA.make("sec").add(HG.make("g").add(HE.get("e", "/e").middleware(TmpMw)))
        const doc = OA.fromApi(api)
        add("security.scheme", label, spec, doc.components.securitySchemes[label])
      }

      // 7. Extra Builder Round-Trip cases (~14 cases)
      const { handler: rtHandler2, dispose: rtDispose2 } = HR.toWebHandler(rtLayer)
      try {
        const w24RtCases = [
          ["secret_basic_colon_pw", "GET", "/secret", [["authorization", "Basic " + Buffer.from("alice:secret:extra").toString("base64")]], null],
          ["secret_basic_empty_pw", "GET", "/secret", [["authorization", "Basic " + Buffer.from("alice:").toString("base64")]], null],
          ["secret_basic_invalid_b64", "GET", "/secret", [["authorization", "Basic !!!not-base64!!!"]], null],
          ["secret_wrong_scheme", "GET", "/secret", [["authorization", "Digest abc"]], null],
          ["secret_empty_bearer", "GET", "/secret", [["authorization", "Bearer "]], null],
          ["secret_apikey_hdr_upper", "GET", "/secret", [["X-API-KEY", "k-123"]], null],
          ["secret_apikey_query_extra", "GET", "/secret?foo=bar&api_key=q-999", [], null],
          ["get_user_with_query_and_hdr", "GET", "/users/7?limit=5", [["x-req-id", "req-7"]], null],
          ["get_user_invalid_query_type", "GET", "/users/7?limit=nan", [], null],
          ["get_user_not_found_404", "GET", "/users/404?limit=1", [], null],
          ["create_item_missing_field", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "only" })],
          ["create_item_wrong_field_type", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "x", count: "not-int" })],
          ["create_item_malformed_json", "POST", "/items", [["content-type", "application/json"]], "{bad"],
          ["delete_item_ok", "DELETE", "/items/abc-123", [], null],
        ]
        for (const [id, method, path, headers, body] of w24RtCases) {
          const resp = await rtHandler2(new Request("http://localhost" + path, {
            method,
            headers: Object.fromEntries(headers),
            body: body === null ? undefined : body,
          }))
          const text = await resp.text()
          const ct = resp.headers.get("content-type")
          let parsed = text
          if (ct && ct.includes("json") && text.length > 0) {
            try { parsed = JSON.parse(text) } catch {}
          }
          add("builder.roundtrip", "w24:" + id, { method, path, headers, body }, {
            status: resp.status,
            contentType: ct ? ct.split(";")[0].trim() : null,
            body: parsed,
          })
        }
      } finally {
        await rtDispose2()
      }

      // 8. Extra Client Request & Response cases (~14 cases)
      const w24ClientCases = [
        ["req", "w24_get_special_id", "users", "get", { params: { id: "a/b c" }, query: { tag: "x&y" }, headers: { "x-req": "r1" } }, "https://api.example.com/v1"],
        ["req", "w24_search_payload", "users", "search", { payload: { q: "moonbit", page: 2 } }, "https://api.example.com"],
        ["req", "w24_form_special", "users", "form", { payload: { a: "x&y=z", b: "1 2" } }, "https://api.example.com"],
        ["req", "w24_remove_encoded", "users", "remove", { params: { id: "id?1#2" } }, "https://api.example.com"],
        ["req", "w24_text_payload", "users", "text", { payload: "line1\nline2" }, "https://api.example.com"],
        ["resp", "w24_get_400_undeclared", "users", "get", { params: { id: "1" } }, { status: 400, headers: jsonH, body: JSON.stringify({ msg: "bad" }) }],
        ["resp", "w24_get_403_undeclared", "users", "get", { params: { id: "1" } }, { status: 403, headers: jsonH, body: JSON.stringify({ msg: "no" }) }],
        ["resp", "w24_get_429_undeclared", "users", "get", { params: { id: "1" } }, { status: 429, headers: jsonH, body: JSON.stringify({ msg: "slow" }) }],
        ["resp", "w24_get_503_undeclared", "users", "get", { params: { id: "1" } }, { status: 503, headers: {}, body: "unavailable" }],
        ["resp", "w24_create_409_undeclared", "users", "create", { payload: { name: "ann" } }, { status: 409, headers: jsonH, body: "{}" }],
        ["resp", "w24_create_201_wrong_shape", "users", "create", { payload: { name: "ann" } }, { status: 201, headers: jsonH, body: JSON.stringify({ wrong: true }) }],
        ["resp", "w24_search_200_empty_arr", "users", "search", { payload: { q: "none" } }, { status: 200, headers: jsonH, body: "[]" }],
        ["resp", "w24_plain_200_empty_text", "users", "plain", {}, { status: 200, headers: { "content-type": "text/plain" }, body: "" }],
        ["resp", "w24_health_500_undeclared", "health", "health", {}, { status: 500, headers: {}, body: "down" }],
      ]
      for (const [kind, id, group, endpoint, request, arg] of w24ClientCases) {
        let captured = null
        const baseUrl = kind === "req" ? arg : "https://api.example.com"
        const response = kind === "resp" ? arg : undefined
        const client = await clientFor(build(clientApi), baseUrl, (req) => {
          captured = describeRequest(req)
          return respond(req, kind === "req" ? { status: 200, headers: jsonH, body: endpoint === "get" || endpoint === "create" ? userJson : endpoint === "search" ? "[]" : endpoint === "sub" ? "1" : endpoint === "form" ? "true" : "x" } : response)
        })
        const fn = group === "health" ? client.health : client[group][endpoint]
        const reqObj = endpoint === "get" ? { query: {}, headers: {}, ...request } : request
        const exit = await Eff.runPromiseExit(fn(reqObj))
        const input = { api: clientApi, group, endpoint, request, baseUrl, response }
        if (kind === "req") add("client.request", id, input, captured)
        else add("client.response", id, input, describeExit(exit))
      }
    }


    // -------------------------------------------------------------------------
    // Wave 27: deep HttpApi OpenAPI, path/prefix, url, status, builder & client
    // -------------------------------------------------------------------------
    {
      // 1. Rich OpenAPI spec with nested structs, unions, records, nullable, security & custom content types
      const TagMap = { ann: { identifier: "TagMap" }, of: { record: "String" } }
      const AuditMeta = {
        ann: { identifier: "AuditMeta", description: "Audit metadata" },
        of: { struct: [["actor", "String"], ["ts", "Int"], ["note", { nullable: "String" }, true]] },
      }
      const OrderItem = {
        ann: { identifier: "OrderItem" },
        of: { struct: [["sku", "String"], ["qty", "Int"], ["price", "Finite"], ["meta", TagMap, true]] },
      }
      const OrderState = {
        ann: { identifier: "OrderState" },
        of: { union: [{ lit: ["pending", "paid", "shipped", "cancelled"] }] },
      }
      const OrderRecord = {
        ann: { identifier: "OrderRecord" },
        of: {
          struct: [
            ["id", "String"],
            ["state", OrderState],
            ["items", { array: OrderItem }],
            ["audit", { nullable: AuditMeta }],
            ["tags", { array: "String" }, true],
          ],
        },
      }
      const ProblemBody = {
        ann: { identifier: "ProblemBody" },
        of: { struct: [["type", "String"], ["title", "String"], ["status", "Int"], ["detail", "String", true]] },
      }
      addDoc("w27_orders", {
        id: "orders",
        prefix: "/v3",
        ann: {
          title: "Orders API",
          description: "Wave 27 OpenAPI parity suite",
          version: "3.1.0",
          servers: [{ url: "https://orders.example.com/v3", description: "Production" }],
        },
        middlewares: {
          OAuthBearer: { security: [["oauth", { t: "bearer", format: "JWT", description: "OAuth2 JWT" }]] },
          TenantKey: { security: [["tenant", { t: "apiKey", key: "x-tenant-id", in: "header", description: "Tenant header" }]] },
          ExportCookie: { security: [["sess", { t: "apiKey", key: "export_sess", in: "cookie" }]] },
        },
        mw: ["OAuthBearer"],
        groups: [
          {
            id: "orders",
            prefix: "/orders",
            mw: ["TenantKey"],
            ann: { title: "Orders", description: "Order lifecycle" },
            endpoints: [
              {
                name: "list",
                method: "GET",
                path: "/",
                query: [
                  ["state", OrderState, true],
                  ["limit", "NumberFromString", true],
                  ["cursor", "String", true],
                ],
                headers: [["x-correlation-id", "String", true]],
                success: { s: { struct: [["orders", { array: OrderRecord }], ["next", { nullable: "String" }]] } },
                error: [{ builtin: "BadRequest" }, { builtin: "Unauthorized" }],
                ann: { summary: "List orders" },
              },
              {
                name: "create",
                method: "POST",
                path: "/",
                payload: { s: { struct: [["items", { array: OrderItem }], ["note", { nullable: "String" }, true]] } },
                success: { s: OrderRecord, status: 201 },
                error: [
                  { s: ProblemBody, status: 422, ct: "application/problem+json" },
                  { builtin: "Conflict" },
                ],
              },
              {
                name: "get",
                method: "GET",
                path: "/:orderId",
                params: [["orderId", "String"]],
                success: { s: OrderRecord },
                error: [{ builtin: "NotFound" }],
              },
              {
                name: "replace",
                method: "PUT",
                path: "/:orderId",
                params: [["orderId", "String"]],
                payload: { s: OrderRecord },
                success: { s: OrderRecord },
                error: [{ builtin: "NotFound" }, { builtin: "PreconditionFailed" in HErr ? "PreconditionFailed" : "Conflict" }],
              },
              {
                name: "exportCsv",
                method: "GET",
                path: "/:orderId/export",
                params: [["orderId", "String"]],
                mw: ["ExportCookie"],
                success: { text: true, ct: "text/csv" },
                error: [{ empty: 404 }],
              },
              {
                name: "cancel",
                method: "DELETE",
                path: "/:orderId",
                params: [["orderId", "String"]],
                success: { empty: 204 },
                error: [{ builtin: "NotFound" }, { builtin: "Gone" }],
                ann: { deprecated: true },
              },
            ],
          },
          {
            id: "metrics",
            topLevel: true,
            endpoints: [
              { name: "healthz", method: "GET", path: "/healthz", success: { text: true } },
              { name: "readyz", method: "HEAD", path: "/readyz", success: { empty: 200 } },
            ],
          },
        ],
      })

      // 2. Extra Path Templates & Prefix Stacking (+20 cases)
      const w27Paths = [
        "/a/:b/:c/:d",
        "/v1/users/:user_id/settings/profile",
        "/files/:name.tar.gz",
        "/my-api/v1.2/:item-id",
        "/opt/:a/:b?",
        "/re/:id([0-9]+)/sub",
        "/range/:start..:end",
        "/static/only/path/here",
        "/trailing/slash/",
        "/:x/:y/end",
      ]
      for (const p of w27Paths) {
        const api = HA.make("p").add(HG.make("g").add(HE.get("e", p)))
        const doc = OA.fromApi(api)
        const key = Object.keys(doc.paths)[0]
        const params = (doc.paths[key].get.parameters ?? []).map((pr) => ({ name: pr.name, in: pr.in, required: pr.required }))
        add("path", "w27:" + p, { path: p }, { key, params }, normalizeTags(p))
      }
      const w27Prefixes = [
        ["/", "/", "/"],
        ["/api", "/", "/:id"],
        ["/", "/v1", "/"],
        ["/a/b", "/c/d", "/e/:f"],
        ["/v1", "/users", "/:id/posts/:postId"],
        ["/api/v1", "/admin", "/health"],
        ["/x", "/y", "/z/"],
        ["/svc", "/v2", "/items/:id/meta"],
      ]
      for (const [ap, gp, ep] of w27Prefixes) {
        const api = HA.make("p").add(HG.make("g").add(HE.get("e", ep)).prefix(gp)).prefix(ap)
        const key = Object.keys(OA.fromApi(api).paths)[0]
        add("prefix", "w27:" + [ap, gp, ep].join("|"), { api: ap, group: gp, endpoint: ep }, key, normalizeTags(ep, gp) ?? normalizeTags(ep, ap))
      }

      // 3. Extra URL Builder cases: combined params + query + RFC3986 chars + baseUrls (+36 cases)
      const w27UrlCombined = [
        ["/users/:id/posts", [["id", "String"]], { id: "u-1" }, [["limit", "Finite"], ["q", "String", true]], { limit: 10, q: "hello world" }],
        ["/users/:id/posts", [["id", "String"]], { id: "a/b" }, [["tag", "String"], ["active", "Boolean"]], { tag: "c+d&e=f", active: false }],
        ["/users/:id/posts", [["id", "String"]], { id: "用户" }, [["q", "String"]], { q: "搜索🚀" }],
        ["/orgs/:org/repos/:repo", [["org", "String"], ["repo", "String"]], { org: "o:1", repo: "r@2" }, [["page", "Finite", true]], {}],
        ["/items/:id", [["id", "String"]], { id: "100%25" }, [["k", "String"]], { k: "a#b?c" }],
        ["/items/:id", [["id", "String"]], { id: "a!b'c(d)e*f" }, [["v", "String"]], { v: "" }],
        ["/v1/:a/:b", [["a", "String"], ["b", "String"]], { a: "x y", b: "z/w" }, [["f", "Boolean", true], ["n", "Finite", true]], { f: true, n: 0 }],
        ["/plain", null, null, [["a", "String"], ["b", "String"], ["c", "Boolean"]], { a: "1", b: "2", c: true }],
        ["/plain", null, null, [["opt1", "String", true], ["opt2", "Finite", true]], { opt1: "x" }],
      ]
      for (const [p, ps, pv, qs, qv] of w27UrlCombined) {
        const pObj = ps ? { schema: ps, value: pv } : null
        const qObj = qs ? { schema: qs, value: qv } : null
        urlCase(p, pObj, qObj, null)
        urlCase(p, pObj, qObj, "http://localhost:8080/api")
        urlCase(p, pObj, qObj, "https://api.example.com/v1/")
      }

      // 4. Extra Status Mapping cases (+24 cases)
      for (const method of ["GET", "POST", "PUT", "PATCH", "DELETE"]) {
        add("status", "w27_default:" + method, { kind: "none", r: null, method }, (() => {
          const api = HA.make("st").add(HG.make("g").add(HE.make(method)("e", "/e", {})))
          const op = OA.fromApi(api).paths["/e"][method.toLowerCase()]
          return Object.entries(op.responses).map(([k, v]) => [k, v.description, Object.keys(v.content ?? {})])
        })())
      }
      for (const st of [200, 201, 202, 203, 206]) statusOf("success", { s: "String", status: st })
      for (const ct of ["text/csv", "application/xml", "text/markdown"]) statusOf("success", { text: true, ct })
      for (const st of [405, 406, 408, 410, 415, 501, 504]) statusOf("error", { s: "String", status: st })
      for (const st of [405, 408, 410, 500]) statusOf("error", { empty: st })

      // 5. Extra HttpApiBuilder round-trip cases against rtApi (+25 cases)
      const { handler: rtHandler2, dispose: rtDispose2 } = HR.toWebHandler(rtLayer)
      try {
        const w27RtCases = [
          ["w27_getUser_zero", "GET", "/users/0", [], null],
          ["w27_getUser_neg", "GET", "/users/-42", [], null],
          ["w27_getUser_float", "GET", "/users/3.5?limit=2.5", [], null],
          ["w27_getUser_limit_zero", "GET", "/users/1?limit=0", [], null],
          ["w27_getUser_limit_nan", "GET", "/users/1?limit=NaN", [], null],
          ["w27_getUser_limit_inf", "GET", "/users/1?limit=Infinity", [], null],
          ["w27_getUser_extra_query", "GET", "/users/7?limit=3&extra=ignored", [], null],
          ["w27_getUser_header_case", "GET", "/users/7", [["X-Req-Id", "UPPER-1"]], null],
          ["w27_getUser_header_empty", "GET", "/users/7", [["x-req-id", ""]], null],
          ["w27_createItem_float_count", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "pen", count: 1.5 })],
          ["w27_createItem_missing_field", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "pen" })],
          ["w27_createItem_extra_field", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "pen", count: 2, extra: true })],
          ["w27_createItem_neg_count", "POST", "/items", [["content-type", "application/json"]], JSON.stringify({ name: "", count: -5 })],
          ["w27_createItem_empty_body", "POST", "/items", [["content-type", "application/json"]], ""],
          ["w27_deleteItem_encoded", "DELETE", "/items/hello%20world", [], null],
          ["w27_deleteItem_punct", "DELETE", "/items/a-b_c.1", [], null],
          ["w27_wrong_method_users", "POST", "/users/42", [], null],
          ["w27_wrong_method_items_get", "GET", "/items", [], null],
          ["w27_wrong_method_secret_post", "POST", "/secret", [], null],
          ["w27_secret_bearer_empty", "GET", "/secret", [["authorization", "Bearer "]], null],
          ["w27_secret_bearer_nospace", "GET", "/secret", [["authorization", "Bearer"]], null],
          ["w27_secret_basic_malformed", "GET", "/secret", [["authorization", "Basic !!!"]], null],
          ["w27_secret_basic_empty", "GET", "/secret", [["authorization", "Basic "]], null],
          ["w27_secret_apikey_qry_empty", "GET", "/secret?api_key=", [], null],
          ["w27_secret_multi_valid_bearer", "GET", "/secret", [["authorization", "Bearer good-token"], ["x-api-key", "nope"]], null],
        ]
        for (const [id, method, p, headers, body] of w27RtCases) {
          const resp = await rtHandler2(new Request("http://localhost" + p, {
            method,
            headers: Object.fromEntries(headers),
            body: body === null ? undefined : body,
          }))
          const text = await resp.text()
          const ct = resp.headers.get("content-type")
          const isJson = ct !== null && ct.startsWith("application/json")
          add("builder.roundtrip", id, { method, path: p, headers, body }, {
            status: resp.status,
            contentType: ct,
            body: isJson && text !== "" ? JSON.parse(text) : text,
          })
        }
      } finally {
        await rtDispose2()
      }

      // 6. Extra Client Request & Response cases (+44 cases)
      const jsonH = { "content-type": "application/json" }
      const userJson = JSON.stringify({ id: "1", name: "Ada" })
      const w27ClientCases = [
        // Request encoding
        ["req", "w27_get_id_slash", "users", "get", { params: { id: "a/b" } }, "https://api.example.com"],
        ["req", "w27_get_id_space", "users", "get", { params: { id: "hello world" } }, "https://api.example.com"],
        ["req", "w27_get_id_unicode", "users", "get", { params: { id: "用户" } }, "https://api.example.com"],
        ["req", "w27_get_verbose_false", "users", "get", { params: { id: "1" }, query: { verbose: false, limit: 25 }, headers: { "x-trace": "tr-9" } }, "https://api.example.com"],
        ["req", "w27_get_base_port", "users", "get", { params: { id: "9" } }, "http://localhost:8080"],
        ["req", "w27_get_base_slash", "users", "get", { params: { id: "9" } }, "https://api.example.com/"],
        ["req", "w27_create_with_age", "users", "create", { payload: { name: "Ada", age: 36 } }, "https://api.example.com"],
        ["req", "w27_create_no_age", "users", "create", { payload: { name: "Grace" } }, "https://api.example.com"],
        ["req", "w27_form_special", "users", "form", { payload: { user: "a&b=c", pass: "p+q r" } }, "https://api.example.com"],
        ["req", "w27_form_unicode", "users", "form", { payload: { user: "用户", pass: "密码🔑" } }, "https://api.example.com"],
        ["req", "w27_text_empty", "users", "text", { payload: "" }, "https://api.example.com"],
        ["req", "w27_text_multiline", "users", "text", { payload: "line1\nline2\n🚀" }, "https://api.example.com"],
        ["req", "w27_search_with_page", "users", "search", { payload: { q: "a b&c", page: 2 } }, "https://api.example.com"],
        ["req", "w27_search_no_page", "users", "search", { payload: { q: "only" } }, "https://api.example.com"],
        ["req", "w27_remove_special", "users", "remove", { params: { id: "a?b#c" } }, "https://api.example.com"],
        ["req", "w27_sub_prefix", "users", "sub", {}, "https://api.example.com"],
        ["req", "w27_none_post", "users", "none", {}, "https://api.example.com"],
        ["req", "w27_health_top", "health", "health", {}, "https://api.example.com"],
        ["req", "w27_plain_get", "users", "plain", {}, "https://api.example.com"],
        // Response decoding
        ["resp", "w27_get_200_ok", "users", "get", { params: { id: "1" } }, { status: 200, headers: jsonH, body: userJson }],
        ["resp", "w27_get_200_bad_json", "users", "get", { params: { id: "1" } }, { status: 200, headers: jsonH, body: "{broken" }],
        ["resp", "w27_get_200_missing_name", "users", "get", { params: { id: "1" } }, { status: 200, headers: jsonH, body: JSON.stringify({ id: "1" }) }],
        ["resp", "w27_get_404_declared", "users", "get", { params: { id: "1" } }, { status: 404, headers: jsonH, body: JSON.stringify({ reason: "gone" }) }],
        ["resp", "w27_get_404_bad_shape", "users", "get", { params: { id: "1" } }, { status: 404, headers: jsonH, body: JSON.stringify({ wrong: 1 }) }],
        ["resp", "w27_get_401_unauth", "users", "get", { params: { id: "1" } }, { status: 401, headers: jsonH, body: "{}" }],
        ["resp", "w27_get_418_undeclared", "users", "get", { params: { id: "1" } }, { status: 418, headers: {}, body: "teapot" }],
        ["resp", "w27_create_201_ok", "users", "create", { payload: { name: "Ada" } }, { status: 201, headers: jsonH, body: userJson }],
        ["resp", "w27_create_422_declared", "users", "create", { payload: { name: "Ada" } }, { status: 422, headers: jsonH, body: JSON.stringify({ field: "name" }) }],
        ["resp", "w27_create_422_bad_json", "users", "create", { payload: { name: "Ada" } }, { status: 422, headers: jsonH, body: "nope" }],
        ["resp", "w27_form_200_true", "users", "form", { payload: { user: "u", pass: "p" } }, { status: 200, headers: jsonH, body: "true" }],
        ["resp", "w27_form_200_false", "users", "form", { payload: { user: "u", pass: "p" } }, { status: 200, headers: jsonH, body: "false" }],
        ["resp", "w27_form_200_bad", "users", "form", { payload: { user: "u", pass: "p" } }, { status: 200, headers: jsonH, body: "\"yes\"" }],
        ["resp", "w27_text_200_unicode", "users", "text", { payload: "hi" }, { status: 200, headers: { "content-type": "text/plain" }, body: "你好🎉" }],
        ["resp", "w27_search_200_items", "users", "search", { payload: { q: "x" } }, { status: 200, headers: jsonH, body: JSON.stringify(["a", "b", "c"]) }],
        ["resp", "w27_search_200_bad_elem", "users", "search", { payload: { q: "x" } }, { status: 200, headers: jsonH, body: JSON.stringify(["a", 123]) }],
        ["resp", "w27_remove_204_ok", "users", "remove", { params: { id: "1" } }, { status: 204, headers: {}, body: "" }],
        ["resp", "w27_sub_200_int", "users", "sub", {}, { status: 200, headers: jsonH, body: "42" }],
        ["resp", "w27_sub_200_float_bad", "users", "sub", {}, { status: 200, headers: jsonH, body: "4.5" }],
        ["resp", "w27_none_204_ok", "users", "none", {}, { status: 204, headers: {}, body: "" }],
        ["resp", "w27_health_200_ok", "health", "health", {}, { status: 200, headers: { "content-type": "text/plain" }, body: "ok" }],
      ]
      for (const [kind, id, group, endpoint, request, arg] of w27ClientCases) {
        let captured = null
        const baseUrl = kind === "req" ? arg : "https://api.example.com"
        const response = kind === "resp" ? arg : undefined
        const client = await clientFor(build(clientApi), baseUrl, (req) => {
          captured = describeRequest(req)
          return respond(req, kind === "req" ? { status: 200, headers: jsonH, body: endpoint === "get" || endpoint === "create" ? userJson : endpoint === "search" ? "[]" : endpoint === "sub" ? "1" : endpoint === "form" ? "true" : "x" } : response)
        })
        const fn = group === "health" ? client.health : client[group][endpoint]
        const reqObj = endpoint === "get" ? { query: {}, headers: {}, ...request } : request
        const exit = await Eff.runPromiseExit(fn(reqObj))
        const input = { api: clientApi, group, endpoint, request, baseUrl, response }
        if (kind === "req") add("client.request", id, input, captured)
        else add("client.response", id, input, describeExit(exit))
      }
    }

    return out
  }
}