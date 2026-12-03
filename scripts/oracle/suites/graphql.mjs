// GraphQL: the parser, printer, validator, executor and introspection of the
// GraphQL package against graphql-js 16 (the reference implementation), on a
// corpus extracted from graphql-js's own test sources
// (scripts/oracle/graphql-corpus.json), plus Effect's graphql client
// encodings (document templates, error classification).
//
// graphql-js is not a dependency of this repo: set GRAPHQL_JS_DIR to an
// installed graphql@16 package directory (npm i graphql@16). Without it the
// committed fixture is kept as is, so regenerating other suites still works.
import { existsSync, readFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"

const here = dirname(fileURLToPath(import.meta.url))
const root = resolve(here, "..", "..", "..")

function findGraphQL() {
  const candidates = [
    process.env.GRAPHQL_JS_DIR,
    join(root, "..", "mbt-effect", "node_modules", "graphql"),
    join(root, "node_modules", "graphql")
  ].filter(Boolean)
  for (const c of candidates) if (existsSync(join(c, "index.mjs"))) return resolve(c)
  return undefined
}

// Stable short id of an input.
function hash(s) {
  let h = 0x811c9dc5
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i)
    h = Math.imul(h, 0x01000193) >>> 0
  }
  return h.toString(16).padStart(8, "0")
}

const errorJson = (e) => {
  const out = { message: e.message }
  if (e.locations && e.locations.length) out.locations = e.locations.map(({ line, column }) => ({ line, column }))
  if (e.path) out.path = e.path
  return out
}


const ROOT = {
  user: {
    id: 1, name: "Ada", age: 36, score: 1.5, active: true, role: "ADMIN",
    tags: ["a", null], meta: { x: [1, { y: null }], s: "t" },
    friends: [{ id: "2", name: "Bob", tags: [] }, { id: 3, name: "Cy", tags: ["z"] }],
    best: null
  },
  users: [{ id: "u1", name: "A", tags: [] }, null, { id: "u3", name: "C", tags: ["q"], age: 7 }],
  node: { __typename: "User", id: "n1", name: "Node User", tags: [] },
  search: [
    { __typename: "Post", id: "p1", title: "Hello", author: { id: "a1", name: "Auth", tags: [] } },
    { __typename: "User", id: "u9", name: "Found", tags: [] }
  ],
  nn: "x", list: [1, 2, 3], nested: [[1, null], [], null], version: "1",
  first: "f", second: 2, third: "t"
}
const BAD = {
  user: { id: null, name: null, age: 1.5, score: "abc", active: "yes", role: "NOPE", tags: "notalist", friends: [{ id: "2", name: null, tags: [] }] },
  users: [{ id: "u1", name: null, tags: [] }, { id: "u2", name: "B", tags: [], age: 30000000000 }],
  node: { id: "x" },
  search: [{ __typename: "Query" }],
  nn: null, list: [1, null, 3], nested: [["a"]], version: { v: 1 },
  first: "f", second: null, third: "t"
}
const EXEC = [
  ["{ version nn list nested }", ROOT],
  ["{ user { id name age score active role tags meta } }", ROOT],
  ["{ user { friends { id name tags } best { id } } }", ROOT],
  ["{ users { id name age } }", ROOT],
  ["{ node { id ... on User { name } __typename } }", ROOT],
  ["{ search { __typename ... on Post { title author { name } } ... on User { name } } }", ROOT],
  ["{ a: version b: version, u: user { n: name } }", ROOT],
  ["query Q($skip: Boolean!) { version @skip(if: $skip) nn @include(if: $skip) }", ROOT, { skip: true }],
  ["query Q($skip: Boolean!) { version @skip(if: $skip) nn @include(if: $skip) }", ROOT, { skip: false }],
  ["{ ...F } fragment F on Query { version user { ...U } } fragment U on User { name }", ROOT],
  ["{ __typename user { __typename } }", ROOT],
  ["{ user { id name age score active role tags } }", BAD],
  ["{ user { friends { name } } }", BAD],
  ["{ users { name } }", BAD],
  ["{ users { age } }", BAD],
  ["{ node { id } }", BAD],
  ["{ search { __typename } }", BAD],
  ["{ nn version }", BAD],
  ["{ list }", BAD],
  ["{ nested }", BAD],
  ["{ version }", BAD],
  ["{ user { id } version }", BAD],
  ["mutation { first second third }", ROOT],
  ["mutation { first second third }", BAD],
  ["{ echo }", ROOT],
  ["{ echo(a: 1, b: \"s\", c: [1, 2], r: ADMIN, j: {k: [1, \"x\", null]}, id: 4, fl: 2, bo: false) }", ROOT],
  ["{ echo(f: {role: USER, name: \"n\", tags: [\"a\"]}) }", ROOT],
  ["{ echo(o: {b: \"x\"}) }", ROOT],
  ["{ echo(c: 3) }", ROOT],
  ["query Q($a: Int, $f: Filter, $c: [Int!], $r: Role, $o: One, $j: JSON, $id: ID) { echo(a: $a, f: $f, c: $c, r: $r, o: $o, j: $j, id: $id) }", ROOT,
    { a: 5, f: { role: "GUEST", tags: ["x"] }, c: [1], r: "USER", o: { a: 3 }, j: { any: ["thing", 1.25] }, id: 9 }],
  ["query Q($a: Int, $c: [Int!]) { echo(a: $a, c: $c) }", ROOT, { c: 4 }],
  ["query Q($a: Int) { echo(a: $a) }", ROOT, { a: "nope" }],
  ["query Q($a: Int) { echo(a: $a) }", ROOT, { a: 1.5 }],
  ["query Q($a: Int!) { echo(a: $a) }", ROOT, {}],
  ["query Q($a: Int!) { echo(a: $a) }", ROOT, { a: null }],
  ["query Q($f: Filter) { echo(f: $f) }", ROOT, { f: { role: "NOPE", extra: 1, nmae: "x" } }],
  ["query Q($f: Filter) { echo(f: $f) }", ROOT, { f: "str" }],
  ["query Q($c: [Int!]) { echo(c: $c) }", ROOT, { c: [1, null, "x"] }],
  ["query Q($o: One) { echo(o: $o) }", ROOT, { o: { a: 1, b: "x" } }],
  ["query Q($o: One) { echo(o: $o) }", ROOT, { o: { a: null } }],
  ["query Q($r: Role) { echo(r: $r) }", ROOT, { r: "ADMN" }],
  ["query Q($r: Role) { echo(r: $r) }", ROOT, { r: 1 }],
  ["query Q($id: ID, $fl: Float, $bo: Boolean, $b: String) { echo(id: $id, fl: $fl, bo: $bo, b: $b) }", ROOT, { id: true, fl: "1", bo: 0, b: 2 }],
  ["query Q($a: Int = 3) { echo(a: $a) }", ROOT, {}],
  ["query Q($req: Int) { echo(req: $req) }", ROOT, {}],
  ["query A { version } query B { nn }", ROOT, undefined, "B"],
  ["query A { version } query B { nn }", ROOT],
  ["query A { version }", ROOT, undefined, "C"],
  ["{ nope }", ROOT],
  ["{ version", ROOT],
  ["subscription { tick }", ROOT],
  ["{ users { ... on User { id } id } }", ROOT],
  ["{ user { friends { friends { id } } } }", ROOT]
]

const EXEC_SDL = `
  interface Node { id: ID! }
  type User implements Node {
    id: ID!
    name: String!
    age: Int
    friends: [User!]
    best: User
    tags: [String]!
    score: Float
    active: Boolean
    role: Role
    meta: JSON
  }
  type Post implements Node { id: ID! title: String author: User! }
  union SearchResult = User | Post
  enum Role { ADMIN USER GUEST }
  scalar JSON
  input Filter { role: Role, minAge: Int = 0, name: String, tags: [String!] }
  input One @oneOf { a: Int, b: String }
  type Query {
    user: User
    users: [User]
    node: Node
    search: [SearchResult!]!
    echo(a: Int, b: String, c: [Int!], f: Filter, r: Role, o: One, j: JSON, id: ID, fl: Float, bo: Boolean, req: Int! = 7): JSON
    nn: String!
    list: [Int!]!
    nested: [[Int]]
    version: String
  }
  type Mutation { first: String second: Int! third: String }
  type Subscription { tick: Int }
`
export { EXEC_SDL }

export const suite = {
  name: "graphql",
  pkg: "GraphQL",
  async cases(ctx) {
    const dir = findGraphQL()
    if (dir === undefined) {
      console.warn("oracle graphql: graphql-js not found (set GRAPHQL_JS_DIR); keeping the committed fixture")
      const fixture = JSON.parse(readFileSync(join(here, "..", "fixtures", "graphql.json"), "utf8"))
      return fixture.cases
    }
    const effectCases = await clientCases(ctx)
    const g = await import(pathToFileURL(join(dir, "index.mjs")).href)
    const corpus = JSON.parse(readFileSync(join(here, "..", "graphql-corpus.json"), "utf8"))
    const out = []
    const ids = new Set()
    // MoonBit's JSON parser rejects lone surrogates, so cases whose input or
    // output contains one are left out.
    const lone = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/
    const add = (op, input, value, tags) => {
      const hasLone = (v) => typeof v === "string" ? lone.test(v) : v !== null && typeof v === "object" ? Object.values(v).some(hasLone) : false
      if (hasLone(input) || hasLone(value)) return
      let id = op + "/" + hash(JSON.stringify(input))
      while (ids.has(id)) id += "+"
      ids.add(id)
      out.push({ id, op, tags, in: input, out: value })
    }
    const parseCase = (s) => {
      try {
        return { print: g.print(g.parse(s)) }
      } catch (e) {
        return { error: errorJson(e) }
      }
    }
    for (const s of corpus.parse) add("parse", s, parseCase(s))
    for (const s of corpus.sdl) add("parse", s, parseCase(s))
    for (const s of corpus.validate) add("parse", s, parseCase(s))
    // Limits.
    for (const [s, max] of [["{ a b c }", 3], ["{ a b c }", 5], ["query Q($a: Int) { f(a: $a) }", 8], ["{ a }", 10]]) {
      let v
      try {
        v = { print: g.print(g.parse(s, { maxTokens: max })) }
      } catch (e) {
        v = { error: errorJson(e) }
      }
      add("parse_max_tokens", { source: s, max }, v)
    }
    // Schemas from SDL: printSchema, or the SDL / schema validation error.
    const buildCase = (s) => {
      try {
        const schema = g.buildSchema(s)
        const errors = g.validateSchema(schema)
        if (errors.length) return { error: errors.map((e) => e.message).join("\n\n") }
        return { print: g.printSchema(schema) }
      } catch (e) {
        return { error: e.message }
      }
    }
    for (const s of corpus.sdl) add("build", s, buildCase(s))
    add("build", EXEC_SDL, buildCase(EXEC_SDL))
    add("build", corpus.validationSchema, buildCase(corpus.validationSchema))
    // Validation of executable documents against the graphql-js harness schema.
    const harness = g.buildSchema(corpus.validationSchema)
    corpus.validate.forEach((s, i) => {
      let doc
      try {
        doc = g.parse(s)
      } catch {
        return
      }
      const hide = i % 7 === 3
      add("validate", { doc: s, hide }, g.validate(harness, doc, undefined, { hideSuggestions: hide }).map(errorJson))
    })
    // Introspection of SDL schemas with the full introspection query.
    const introspection = g.getIntrospectionQuery({
      descriptions: true, specifiedByUrl: true, directiveIsRepeatable: true,
      schemaDescription: true, inputValueDeprecation: true, oneOf: true
    })
    const introspected = [EXEC_SDL, corpus.validationSchema]
    for (const s of corpus.sdl) {
      if (introspected.length >= 14) break
      if (!("print" in buildCase(s)) || !/type Query/.test(s)) continue
      introspected.push(s)
    }
    for (const s of introspected) {
      const r = g.graphqlSync({ schema: g.buildSchema(s), source: introspection })
      add("introspect", { sdl: s, query: introspection }, JSON.parse(JSON.stringify(r)), ["async"])
    }
    // Execution with default resolvers.
    const execSchema = g.buildSchema(EXEC_SDL)
    const fieldResolver = (source, args, context, info) =>
      info.fieldName === "echo" ? args : g.defaultFieldResolver(source, args, context, info)
    for (const [query, root, variables, operationName] of EXEC) {
      const r = g.graphqlSync({ schema: execSchema, source: query, rootValue: root, variableValues: variables, operationName, fieldResolver })
      const value = {}
      if (r.errors) value.errors = r.errors.map(errorJson)
      if ("data" in r) value.data = r.data
      const input = { query, root }
      if (variables !== undefined) input.variables = variables
      if (operationName !== undefined) input.operationName = operationName
      add("execute", input, JSON.parse(JSON.stringify(value)), ["async"])
    }
    for (const c of effectCases) add(c.op, c.in, c.out, c.tags)
    return out
  }
}

// Document templates used for Effect's template rendering and slicing.
const TEMPLATES = [
  { variables: [], selections: [{ name: "viewer", body: ["{id}"] }], fragments: [] },
  {
    variables: [{ name: "id", body: "ID!" }],
    selections: [{ name: "user", body: ["(id:$", "id", "){...U}"] }],
    fragments: [{ name: "U", body: ["on User{id name}"] }]
  },
  {
    variables: [{ name: "id", body: "ID!" }, { name: "n", body: "Int=3" }],
    directives: ["@cached"],
    selections: [
      { alias: "a", name: "user", body: ["(id:$", "id", "){...F}"] },
      { name: "posts", body: ["(first:$", "n", ")"] }
    ],
    fragments: [{ name: "F", body: ["on User{friends(first:$", "n", "){id}}"] }]
  },
  {
    variables: [{ name: "id", body: "ID!" }],
    directives: ["@include(if:$", "x", ")"],
    selections: [{ name: "user", body: ["(id:$", "id", ")"] }],
    fragments: []
  },
  { variables: [], selections: [{ body: ["...Root"] }], fragments: [{ name: "Root", body: ["on Query{a}"] }] },
  {
    variables: [{ name: "id", body: "ID!" }],
    selections: [{ name: "user", body: ["(id:$", "id", "){..._0_F ...F}"] }],
    fragments: [
      { name: "_0_F", body: ["on User{id}"] },
      { name: "F", body: ["on User{friends(id:$", "id", "){id}}"] }
    ]
  },
  { variables: [{ name: "q", body: "String" }], selections: [{ alias: "x-y", name: "search", body: ["(q:$", "q", ")"] }], fragments: [] }
]

// Effect's graphql client encodings: template rendering and slicing, close
// codes, retry classification and response decoding.
async function clientCases({ load }) {
  const internal = await load("internal/graphql")
  const Err = await load("graphql/GraphQLClientError")
  const GraphQL = await load("graphql/GraphQL")
  const Schema = await load("Schema")
  const Effect = await load("Effect")
  const Exit = await load("Exit")
  const Cause = await load("Cause")
  const Duration = await load("Duration")
  const Headers = await load("http/Headers")
  const out = []
  const add = (op, input, value, tags) => out.push({ op, in: input, out: value, tags })
  TEMPLATES.forEach((t, i) => {
    for (const kind of ["query", "mutation"]) {
      add("template_join", { kind, name: "Op" + i, template: t }, internal.joinTemplate(kind, "Op" + i, t))
    }
    for (const prefixes of [["_0_"], ["_0_", "_1_"], ["_0_", "_1_", "_2_"]]) {
      let v
      try {
        v = { doc: internal.renderSlices("query", "Op" + i, t, prefixes) }
      } catch (e) {
        v = { error: e.message }
      }
      add("template_slices", { name: "Op" + i, template: t, prefixes }, v)
    }
  })
  const splitTemplate = TEMPLATES[2]
  const splits = [
    { data: { _0_a: { id: "1" }, _0_posts: [1], _1_a: null, _1_posts: [] } },
    { data: { _0_a: 1, _1_posts: 2 }, errors: [{ message: "x", path: ["_1_a", "friends", 0] }] },
    { data: { _0_a: 1 }, errors: [{ message: "x", path: ["other"] }] },
    { data: { _0_a: 1 }, errors: [{ message: "x" }] },
    { data: null, errors: [{ message: "x", path: ["_0_a"] }] },
    { errors: [] }
  ]
  for (const r of splits) {
    const v = internal.splitSlices(r, splitTemplate, ["_0_", "_1_"])
    add("template_split", { result: r, prefixes: ["_0_", "_1_"] }, v === undefined ? null : JSON.parse(JSON.stringify(v)))
  }
  for (let code = 999; code <= 1016; code++) add("close_code", code, Err.isFatalCloseCode(code))
  for (const code of [2000, 3000, 3999, 4000, 4399, 4400, 4401, 4402, 4403, 4404, 4406, 4408, 4409, 4429, 4499, 4500, 4501, 4999]) {
    add("close_code", code, Err.isFatalCloseCode(code))
  }
  const transports = [
    {}, { status: 500 }, { status: 503 }, { status: 429 }, { status: 400 }, { status: 404 },
    { closeCode: 1006 }, { closeCode: 4403 }, { closeCode: 4500 }, { closeCode: 4408 },
    { fatal: true }, { status: 400, retryAfter: 1000 }, { closeCode: 4400, retryAfter: 1000 }
  ]
  for (const t of transports) {
    const { retryAfter, ...rest } = t
    const e = new Err.TransportError({
      description: "d",
      ...rest,
      ...(retryAfter === undefined ? {} : { retryAfter: Duration.millis(retryAfter) })
    })
    add("retryable", { reason: "TransportError", ...t }, e.isRetryable)
  }
  for (const r of [{}, { status: 500 }, { status: 400 }, { status: 429 }, { status: 400, retryAfter: "5" }]) {
    const e = new Err.ResponseError({
      errors: [{ message: "a" }, { message: "b" }],
      ...(r.status === undefined ? {} : { status: r.status }),
      ...(r.retryAfter === undefined ? {} : { headers: Headers.fromInput({ "retry-after": r.retryAfter }) })
    })
    add("retryable", { reason: "ResponseError", ...r }, e.isRetryable)
  }
  // decodeStrict / decodePartial of execution results.
  const op = GraphQL.query("Op", { document: "query Op { a }", result: Schema.Struct({ a: Schema.String }) })
  const codec = internal.makeCodec(op)
  const results = [
    { data: { a: "x" } },
    { data: { a: "x" }, status: 200 },
    { data: { a: 1 } },
    { data: null },
    {},
    { data: { a: "x" }, errors: [{ message: "e1" }, { message: "e2", path: ["a"] }] },
    { data: null, errors: [{ message: "e1" }], status: 400 },
    { status: 500 },
    { status: 503, headers: { "retry-after": "2" } },
    { data: { a: "x" }, status: 502 },
    { data: { a: "x" }, errors: [], status: 200 }
  ]
  const run = (effect) => {
    const exit = Effect.runSync(Effect.exit(effect))
    if (Exit.isSuccess(exit)) return { ok: JSON.parse(JSON.stringify(exit.value)) }
    const err = Cause.squash(exit.cause)
    return { tag: err.reason._tag, message: err.message, status: err.status ?? null, retryable: err.isRetryable }
  }
  for (const r of results) {
    const live = r.headers === undefined ? r : { ...r, headers: Headers.fromInput(r.headers) }
    add("decode_result", { result: r, partial: false }, run(codec.decodeStrict(live)), ["async"])
    add("decode_result", { result: r, partial: true }, run(codec.decodePartial(live)), ["async"])
  }
  return out
}