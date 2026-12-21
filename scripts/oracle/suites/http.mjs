// Http parsers and serializers: HTTP dates, Link and Retry-After headers,
// Headers.fromInput, UrlParams (parsed from query strings via
// URLSearchParams, as Effect's fromInput expects), Cookie header parsing,
// Set-Cookie parsing/serialization, and Url parsing.
import { attempt } from "../lib.mjs"

export const suite = {
  name: "http",
  pkg: "Http",
  async cases({ load }) {
    const H = await load("http/Headers")
    const U = await load("http/UrlParams")
    const C = await load("http/Cookies")
    const Url = await load("http/Url")
    const DT = await load("DateTime")
    const D = await load("Duration")
    const R = await load("Result")
    const out = []
    const add = (op, id, input, value, tags) => out.push({ id: `${op}/${id}`, op, tags, in: input, out: value })
    const ok = (r, f = (x) => x) => (R.isSuccess(r) ? f(r.success) : { raised: true })

    // ---- HTTP dates
    const dates = [
      "Sun, 06 Nov 1994 08:49:37 GMT", "Sunday, 06-Nov-94 08:49:37 GMT", "Sun Nov  6 08:49:37 1994", "Thu, 01 Jan 1970 00:00:00 GMT",
      "Wed, 21 Oct 2015 07:28:00 GMT", "Mon, 29 Feb 2016 23:59:59 GMT", "Tue, 29 Feb 2015 00:00:00 GMT", "Sun, 06 Nov 1994 08:49:37 UTC",
      "Sun, 06 Nov 1994 08:49:37", "06 Nov 1994 08:49:37 GMT", "Sun, 6 Nov 1994 08:49:37 GMT", "sun, 06 nov 1994 08:49:37 gmt",
      "Sun, 06 Nov 1994 24:00:00 GMT", "Sun, 06 Nov 1994 08:60:00 GMT", "", "garbage", "Friday, 31-Dec-99 23:59:59 GMT",
      "Saturday, 01-Jan-00 00:00:00 GMT", "Fri Dec 31 23:59:59 1999", "Sun,  06 Nov 1994 08:49:37 GMT", " Sun, 06 Nov 1994 08:49:37 GMT "
    ]
    for (const s of dates) add("httpDate.parse", JSON.stringify(s), s, ok(H.parseHttpDate(s), (d) => DT.toEpochMillis(d)))
    for (const ms of [0, 784111777000, 1445412480000, 951782400000, 4102444799000, -86400000, 1700000000123]) {
      add("httpDate.format", String(ms), ms, H.formatHttpDate(DT.makeUnsafe(ms)))
    }

    // ---- Link
    const links = [
      '<https://a.b/c?page=2>; rel="next"', '<https://a.b/c?page=2>; rel="next", <https://a.b/c?page=9>; rel="last"',
      '<https://a.b/1>; rel=prev; title="a, b"', '<https://a.b/1>; rel="prev next"; type="text/html"', '<https://a.b/1>',
      "<https://a.b/1>; rel=next; title*=UTF-8''%E2%82%AC%20rates", '<x>; rel="NEXT"; Title="Hi"', "", "garbage", "<a>, <b>; rel=x",
      '<https://a.b/1>; rel="next"; rel="last"', ' <https://a.b/1> ; rel = "next" ', '<https://a.b/1>; anchor="#x"; hreflang=en'
    ]
    const linkJson = (l) => ({ target: l.target, rel: [...l.rel], params: Object.entries(l.params) })
    for (const s of links) {
      const parsed = attempt(() => H.parseLink(s))
      add("link", JSON.stringify(s), s, parsed.raised ? parsed : { parsed: parsed.map(linkJson), formatted: H.formatLink(parsed) })
    }

    // ---- Retry-After
    for (const s of ["120", "0", "1.5", "-1", "Wed, 21 Oct 2015 07:28:00 GMT", "abc", "", " 30 ", "999999999"]) {
      add("retryAfter", JSON.stringify(s), s, ok(H.parseRetryAfter(s), (r) => ({
        value: r._tag === "Duration" ? { delayMs: D.toMillis(r.duration) } : { at: DT.toEpochMillis(r.dateTime) },
        formatted: H.formatRetryAfter(r)
      })))
    }
    for (const ms of [0, 1, 999, 1000, 1500, 60000]) {
      add("retryAfter.format", String(ms), ms, H.formatRetryAfter({ _tag: "Duration", duration: D.millis(ms) }))
    }

    // ---- Headers
    const headerInputs = [
      [["A", "1"], ["a", "2"], ["B", "x"]], [["Content-Type", "text/html"], ["content-type", "text/plain"]], [],
      [["X-Empty", ""], ["x-SPACE", " v "]], [["Set-Cookie", "a=1"], ["Set-Cookie", "b=2"]], [["ÄÖ", "1"]]
    ]
    for (const pairs of headerInputs) {
      add("headers.fromInput", JSON.stringify(pairs), pairs, Object.entries(H.fromInput(pairs)))
    }

    // ---- UrlParams
    const queries = [
      "a=1&b=2&a=3", "c&=x&d=%20+", "", "?a=1", "a=%E2%82%AC&b=%ZZ", "a+b=c+d", "a=1&&b=2&", "=&=", "a==b", "%26=%3D",
      "x=1;y=2", "a=%2B", "a=caf%C3%A9", "%E0%A4%A=1"
    ]
    for (const q of queries) {
      const p = U.fromInput(new URLSearchParams(q))
      add("urlParams.parse", JSON.stringify(q), q, {
        params: p.params.map(([k, v]) => [k, v]), string: U.toString(p),
        getAll: U.getAll(p, "a"), first: U.getFirst(p, "a").pipe ? (U.getFirst(p, "a")._tag === "Some" ? U.getFirst(p, "a").value : null) : null,
        record: Object.entries(U.toRecord(p))
      })
    }
    const paramPairs = [[["a b", "c&d"], ["é", "="]], [["k", "v1"], ["k", "v2"], ["j", ""]], [["~-._*", "!'()"]], [["emoji", "😀"]]]
    for (const pairs of paramPairs) {
      const p = U.fromInput(pairs)
      add("urlParams.toString", JSON.stringify(pairs), pairs, U.toString(p))
    }

    // ---- Cookies
    const cookieHeaders = [
      "a=1; b=2; a=3", 'c="q"; d=%41', "", "novalue", "=x", "a=1;b=2", " a = 1 ; b= 2 ", "a=%ZZ", "a=b=c", "a=1;; ;b=2",
      'q="a b"', "é=1"
    ]
    for (const s of cookieHeaders) add("cookies.parseHeader", JSON.stringify(s), s, Object.entries(C.parseHeader(s)))
    const setCookies = [
      ["id=a3fWa; Expires=Wed, 21 Oct 2015 07:28:00 GMT; Secure; HttpOnly"],
      ["x=y; Max-Age=60; Path=/; SameSite=Lax; Domain=example.com"],
      ["a=1", "a=2"], ["bad"], ["s=%20v; Partitioned; Secure; SameSite=None; Priority=High"], ["m=1; Max-Age=-5"],
      ["d=1; Domain=.Example.com; Path=/a"], ["e=1; Expires=garbage"], ["f=1; SameSite=bogus"], ["g=; Max-Age=0"]
    ]
    for (const hs of setCookies) {
      const cs = C.fromSetCookie(hs)
      add("cookies.fromSetCookie", JSON.stringify(hs), hs, {
        values: Object.entries(C.toRecord(cs)),
        setCookie: attempt(() => C.toSetCookieHeaders(cs)),
        cookie: C.toCookieHeader(cs)
      })
    }
    const cookieDefs = [
      ["n", "v", {}], ["n", "v w", { maxAge: 3600000, path: "/", sameSite: "strict", partitioned: true, secure: true }],
      ["n", "v", { domain: "example.com", httpOnly: true, sameSite: "lax" }], ["n", "é;", { expires: 1445412480000 }],
      ["n", "v", { maxAge: 1500 }], ["n", "v", { priority: "high", sameSite: "none", secure: true }], ["bad name", "v", {}],
      ["n", "v", { domain: "bad domain" }], ["n", "v", { path: "/a;b" }], ["", "v", {}]
    ]
    for (const [name, value, o] of cookieDefs) {
      const options = { ...o }
      if (o.maxAge !== undefined) options.maxAge = D.millis(o.maxAge)
      if (o.expires !== undefined) options.expires = new Date(o.expires)
      add("cookies.serialize", JSON.stringify([name, value, o]), [name, value, o],
        ok(C.makeCookie(name, value, options), (c) => C.serializeCookie(c)))
    }

    // setCookie / setAllCookie replace by (name, domain, path) and move the
    // new cookie to the end; get returns the cookie set last for a name.
    const cookieSeqs = [
      [["a", "1", {}], ["b", "2", {}], ["a", "3", {}]],
      [["a", "1", { domain: "example.com" }], ["a", "2", { domain: ".Example.COM" }], ["a", "3", {}]],
      [["a", "1", { path: "/" }], ["a", "2", {}], ["a", "3", { path: "/x" }], ["a", "4", { path: "/" }]],
      [["s", "1", { domain: "a.com", path: "/p" }], ["t", "2", {}], ["s", "3", { domain: "b.com", path: "/p" }], ["s", "4", { domain: "A.com", path: "/p" }]],
      [["a", "1", { domain: "x.org", path: "/" }], ["a", "2", {}], ["b", "x y", {}], ["a", "5", { domain: ".X.org", path: "/" }]]
    ]
    for (const seq of cookieSeqs) {
      let cs = C.empty
      for (const [name, value, o] of seq) cs = C.setCookie(cs, C.makeCookieUnsafe(name, value, o))
      const names = [...new Set(seq.map((s) => s[0]))]
      add("cookies.setSequence", JSON.stringify(seq), seq, {
        setCookie: attempt(() => C.toSetCookieHeaders(cs)),
        cookie: C.toCookieHeader(cs),
        values: Object.entries(C.toRecord(cs)),
        get: names.map((n) => { const c = C.get(cs, n); return c._tag === "Some" ? c.value.value : null }),
        removed: C.toSetCookieHeaders(C.remove(cs, names[0]))
      })
    }

    // ---- Url
    const urls = [
      ["http://u:p@Example.COM:80/a/../b?x=1#h"], ["https://a.b/c/d"], ["/x?y=2", "https://a.b/c/d"], ["../z", "https://a.b/c/d/e"],
      ["https://a.b:8443/"], ["http://a.b:65536/"], ["not a url"], ["mailto:x@y.z"], ["file:///tmp/a b"], ["https://a.b/%7Efoo?q=a b"],
      ["https://[::1]:8080/p"], ["HTTPS://A.B/P?Q#F"], ["https://a.b?"], ["https://a.b#"], ["//c.d/e", "https://a.b/"],
      ["https://xn--nxasmq6b.com/"], ["https://例え.jp/"], ["http://a.b/./c/./d/../e"], ["https://a.b/p?a=1&a=2"], ["?q=1", "https://a.b/c?d=e#f"]
    ]
    for (const [s, base] of urls) {
      add("url.parse", JSON.stringify([s, base ?? null]), [s, base ?? null], ok(base ? Url.fromString(s, base) : Url.fromString(s), (u) => ({
        href: u.href, protocol: u.protocol, username: u.username, password: u.password, host: u.host, hostname: u.hostname,
        port: u.port, pathname: u.pathname, search: u.search, hash: u.hash, origin: u.origin
      })))
    }

    // ---- Url setters (Effect setHost / setPort / ... via WHATWG assignment)
    const urlFields = (u) => ({
      href: u.href, protocol: u.protocol, username: u.username, password: u.password, host: u.host, hostname: u.hostname,
      port: u.port, pathname: u.pathname, search: u.search, hash: u.hash, origin: u.origin
    })
    const urlBases = [
      "https://user:pass@example.com:8443/a/b?x=1&y=2#frag",
      "http://example.com/test",
      "https://a.b/x?",
      "https://a.b/x#",
      "https://[::1]:8080/p"
    ]
    const setterOps = [
      ["setHost", "other.com:9"], ["setHost", "other.com:443"], ["setHost", "a b"], ["setHost", "ü.com:81"],
      ["setHostname", "Other.COM"], ["setHostname", "a b"], ["setHostname", "c.d:81"], ["setHostname", ""],
      ["setPort", "8080"], ["setPort", ""], ["setPort", "443"], ["setPort", "99999"], ["setPort", "abc"],
      ["setProtocol", "http"], ["setProtocol", "http:"], ["setProtocol", "HTTPS"],
      ["setPathname", "/x y"], ["setPathname", "z"], ["setPathname", "/a\tb"],
      ["setSearch", "a=b c"], ["setSearch", "?a=1"], ["setSearch", "?"], ["setSearch", ""],
      ["setHash", "x y"], ["setHash", "#z"], ["setHash", "#"], ["setHash", ""],
      ["setUsername", "u:ser"], ["setUsername", ""],
      ["setPassword", "p@ss"], ["setPassword", ""],
      ["setHref", "http://a.b/c"], ["setHref", "not a url"]
    ]
    const UrlParams = await load("http/UrlParams")
    for (const base of urlBases) {
      const parsed = Url.fromString(base)
      if (!R.isSuccess(parsed)) continue
      const u0 = parsed.success
      for (const [op, value] of setterOps) {
        const fn = Url[op]
        let out
        try {
          out = urlFields(fn(u0, value))
        } catch (e) {
          out = { raised: true }
        }
        add("url.setter", JSON.stringify([base, op, value]), [base, op, value], out)
      }
      // setUrlParams / modifyUrlParams / mutate chain
      add("url.setter", JSON.stringify([base, "setUrlParams", [["k", "v"]]]), [base, "setUrlParams", [["k", "v"]]],
        urlFields(Url.setUrlParams(u0, UrlParams.fromInput([["k", "v"]]))))
      add("url.setter", JSON.stringify([base, "modifyUrlParams", ["z", "9"]]), [base, "modifyUrlParams", ["z", "9"]],
        urlFields(Url.modifyUrlParams(u0, (p) => UrlParams.append(p, "z", "9"))))
      add("url.setter", JSON.stringify([base, "mutate", ["user", "99", "/z"]]), [base, "mutate", ["user", "99", "/z"]],
        urlFields(Url.mutate(u0, (url) => { url.username = "user"; url.port = "99"; url.pathname = "/z" })))
    }

    // ---- W3C baggage (HttpTraceContext, Effect 4.2.0)
    const T = await load("http/HttpTraceContext")
    const baggageJson = (b) => [...b].map(([k, e]) => [k, e.value, e.properties ?? null])
    const baggageHeaders = [
      "tenant=acme%20corp;ttl=30", "a=1,b=2", " a = 1 , b=2 ;  p ; q=1 ", "noeq,=v,bad key=1,ok=1", "k=%E2%82%AC", "s=%ZZ%25%",
      "x=%FF%FE", "dup=1,dup=2,other=3,dup=4", "", ",,,", "k=v=w", "k=", "a=%e2%82", "emoji=%F0%9F%98%80;x;y",
      "k!#$&'*+-.^_`|~=1", "k(=1", "k=v;"
    ]
    for (const h of baggageHeaders) add("baggage.fromHeader", JSON.stringify(h), h, baggageJson(T.baggageFromHeader(h)))
    const baggageMaps = [
      [["tenant", "acme corp", "ttl=30"]], [["a", "1", null], ["b", "x,y;z", null]], [["bad key", "1", null], ["ok", "é€😀", null]],
      [["k", "v", "bad,prop"]], [["k", "v", "tab\there"]], [["k", "v", "é"]], [], [["k", "", ""]],
      [["k", "-_.!~*'()", null]]
    ]
    for (const m of baggageMaps) {
      const map = new Map(m.map(([k, v, p]) => [k, p === null ? { value: v } : { value: v, properties: p }]))
      add("baggage.toHeader", JSON.stringify(m), m, T.baggageToHeader(map))
    }

    // ---- Etag (Effect http/Etag): toString of the file-info generators
    const Etag = await load("http/Etag")
    const Eff = await load("Effect")
    const Lay = await load("Layer")
    const Opt = await load("Option")
    const etagCases = [[0, null], [0, 0], [255, 1700000000123], [1024, -1], [4096, 86400000], [9007199254740991, 8640000000000000], [1, -8640000000000000]]
    for (const weak of [false, true]) {
      for (const [size, mtime] of etagCases) {
        const info = { type: "File", size: BigInt(size), mtime: mtime === null ? Opt.none() : Opt.some(new Date(mtime)) }
        const tag = await Eff.runPromise(Eff.gen(function*() {
          const g = yield* Etag.Generator
          return yield* g.fromFileInfo(info)
        }).pipe(Eff.provide(weak ? Etag.layerWeak : Etag.layer)))
        add("etag", JSON.stringify([size, mtime, weak]), [size, mtime, weak], { tag: tag._tag, value: tag.value, header: Etag.toString(tag) })
      }
    }
    // Effect Generator.fromFileWeb (size + lastModified hex). MoonBit mirrors it as from_file_web.
    const fileWebCases = [[0, 0], [255, 1700000000123], [1024, -1], [4096, 86400000], [1, -8640000000000000], [9007199254740991, 8640000000000000]]
    for (const weak of [false, true]) {
      for (const [size, lastModified] of fileWebCases) {
        const tag = await Eff.runPromise(Eff.gen(function*() {
          const g = yield* Etag.Generator
          return yield* g.fromFileWeb({ size, lastModified })
        }).pipe(Eff.provide(weak ? Etag.layerWeak : Etag.layer)))
        add("etag.fromFileWeb", JSON.stringify([size, lastModified, weak]), [size, lastModified, weak], { tag: tag._tag, value: tag.value, header: Etag.toString(tag) })
      }
    }
    // Ours-only Etag.from_bytes: content FNV-1a 64, recorded here with the same algorithm MoonBit uses.
    const fnv1a64 = (bytes) => {
      let hash = 14695981039346656037n
      for (const b of bytes) {
        hash ^= BigInt(b)
        hash = BigInt.asUintN(64, hash * 1099511628211n)
      }
      return hash
    }
    const toHex = (n) => {
      if (typeof n === "bigint") return n.toString(16)
      if (n < 0) return "-" + (-n).toString(16)
      return n.toString(16)
    }
    const fromBytesCases = ["", "hello world", "hello world!", "a", "\u0000\u0001\u00ff", "é€😀"]
    for (const weak of [false, true]) {
      for (const s of fromBytesCases) {
        const bytes = Array.from(Buffer.from(s, "utf8"))
        const value = `${toHex(bytes.length)}-${toHex(fnv1a64(bytes))}`
        const tag = weak ? "Weak" : "Strong"
        const header = weak ? `W/"${value}"` : `"${value}"`
        add("etag.fromBytes", JSON.stringify([s, weak]), [s, weak], { tag, value, header }, ["ours-only"])
      }
    }
    void Lay

    // ---- Template (Effect http/Template): make / stream over string parts.
    // A part is ["raw", s] (template text), ["text", s], ["opt", s | null],
    // ["async", s], ["fail", e] or ["stream", [s...]] (stream only).
    const Tpl = await load("http/Template")
    const Str = await load("Stream")
    const tplArgs = (parts) => {
      const strings = [""]
      const args = []
      for (const [k, v] of parts) {
        if (k === "raw") { strings[strings.length - 1] += v; continue }
        args.push(k === "text" ? v
          : k === "opt" ? (v === null ? Opt.none() : Opt.some(v))
          : k === "async" ? Eff.suspend(() => Eff.succeed(v))
          : k === "fail" ? Eff.suspend(() => Eff.fail(v))
          : k === "stream" ? Str.fromIterable(v)
          : k === "streamFail" ? Str.concat(Str.fromIterable(v[0]), Str.fail(v[1]))
          : undefined)
        strings.push("")
      }
      return [Object.assign(strings, { raw: strings }), args]
    }
    const tplExit = async (eff) => {
      const ex = await Eff.runPromiseExit(eff)
      return ex._tag === "Success" ? { ok: ex.value } : { err: ex.cause.reasons[0].error ?? null }
    }
    const tplCases = [
      [], [["raw", "hello"]], [["raw", "<p>"], ["text", "a&b"], ["raw", "</p>"]], [["text", "x"], ["text", "y"]],
      [["raw", "a"], ["opt", null], ["raw", "b"], ["opt", "c"]], [["raw", "n="], ["async", "1"], ["raw", ";"]],
      [["async", "a"], ["async", ""], ["async", "c"]], [["raw", "x"], ["fail", "boom"], ["raw", "y"]],
      [["text", ""], ["raw", ""], ["opt", ""]], [["raw", "é€"], ["text", "😀"], ["async", "'\""]]
    ]
    for (const parts of tplCases) {
      const [s, a] = tplArgs(parts)
      add("template.make", JSON.stringify(parts), parts, await tplExit(Tpl.make(s, ...a)))
    }
    const streamCases = [
      ...tplCases,
      [["raw", "a"], ["stream", ["b", "c"]], ["raw", "d"]], [["stream", []]], [["stream", ["", "x"]], ["text", "y"]],
      [["raw", "<"], ["streamFail", [["1", "2"], "bad"]], ["raw", ">"]], [["async", "a"], ["stream", ["b"]], ["opt", "c"], ["raw", ""]]
    ]
    for (const parts of streamCases) {
      const [s, a] = tplArgs(parts)
      add("template.stream", JSON.stringify(parts), parts, await tplExit(Str.runCollect(Tpl.stream(s, ...a))))
    }

    // ---- HttpRouter dispatch, CORS, and middleware composition (live Effect 4.2.0)
    const HR = await load("http/HttpRouter")
    const HM = await load("http/HttpMiddleware")
    const HSR = await load("http/HttpServerRequest")
    const HSP = await load("http/HttpServerResponse")
    const S = await load("Schema")
    const Cause = await load("Cause")
    const Log = await load("Logger")

    const quietLayer = Log.layer([])
    const runWeb = async (layer, reqs) => {
      const { handler, dispose } = HR.toWebHandler(Lay.mergeAll(layer, quietLayer))
      try {
        const res = []
        for (const r of reqs) {
          const resp = await handler(new Request("http://localhost" + r.path, { method: r.method, headers: r.headers ?? {} }))
          const hdrs = Object.fromEntries(
            [...resp.headers.entries()]
              .filter(([k]) => k.startsWith("access-control-") || k === "vary" || k.startsWith("x-"))
              .sort(([a], [b]) => a.localeCompare(b))
          )
          res.push({ status: resp.status, body: await resp.text(), headers: hdrs })
        }
        return res
      } finally {
        await dispose()
      }
    }

    const baseRoutes = Lay.mergeAll(
      HR.add("GET", "/hello", Eff.succeed(HSP.text("hi"))),
      HR.add("GET", "/users/me", Eff.succeed(HSP.text("static-me"))),
      HR.add("GET", "/users/:id", Eff.gen(function* () {
        const params = yield* HR.params
        return HSP.jsonUnsafe(params)
      })),
      HR.add("GET", "/orgs/:org/repos/:repo", Eff.gen(function* () {
        const params = yield* HR.params
        return HSP.jsonUnsafe(params)
      })),
      HR.add("GET", "/files/*", Eff.gen(function* () {
        const params = yield* HR.params
        return HSP.jsonUnsafe(params)
      })),
      HR.add("POST", "/items", Eff.succeed(HSP.text("created", { status: 201 }))),
      HR.add("GET", "/api/v1/ping", Eff.succeed(HSP.text("pong"))),
    )

    const dispatchReqs = [
      { id: "get_static", method: "GET", path: "/hello" },
      { id: "head_fallback", method: "HEAD", path: "/hello" },
      { id: "static_beats_param", method: "GET", path: "/users/me" },
      { id: "param_single", method: "GET", path: "/users/42" },
      { id: "param_trailing_slash", method: "GET", path: "/users/42/" },
      { id: "param_percent_decoded", method: "GET", path: "/users/alice%20smith" },
      { id: "param_multi", method: "GET", path: "/orgs/acme/repos/mbt" },
      { id: "wildcard", method: "GET", path: "/files/a/b/c" },
      { id: "post_201", method: "POST", path: "/items" },
      { id: "method_mismatch_404", method: "POST", path: "/hello" },
      { id: "not_found_404", method: "GET", path: "/missing" },
      { id: "mounted_prefix", method: "GET", path: "/api/v1/ping" },
    ]
    const dispatchRes = await runWeb(baseRoutes, dispatchReqs)
    for (let k = 0; k < dispatchReqs.length; k++) {
      const r = dispatchReqs[k]
      add("router.dispatch", r.id, { method: r.method, path: r.path }, {
        status: dispatchRes[k].status,
        body: dispatchRes[k].body,
      })
    }

    // ---- router.cors
    const corsConfigs = [
      {
        name: "default",
        opts: {},
        reqs: [
          { id: "preflight_req_hdrs", method: "OPTIONS", path: "/items", headers: { origin: "https://any.example.com", "access-control-request-method": "POST", "access-control-request-headers": "x-custom" } },
          { id: "preflight_no_req_hdrs", method: "OPTIONS", path: "/items", headers: { origin: "https://any.example.com", "access-control-request-method": "POST" } },
          { id: "simple_origin", method: "GET", path: "/hello", headers: { origin: "https://any.example.com" } },
          { id: "simple_no_origin", method: "GET", path: "/hello", headers: {} },
          { id: "not_found_with_origin", method: "GET", path: "/missing", headers: { origin: "https://any.example.com" } },
        ],
      },
      {
        name: "single_origin",
        opts: {
          allowedOrigins: ["https://app.example.com"],
          allowedMethods: ["GET", "POST"],
          allowedHeaders: ["Content-Type", "Authorization"],
          exposedHeaders: ["X-Request-Id", "X-Total"],
          credentials: true,
          maxAge: 600,
        },
        reqs: [
          { id: "preflight_allowed", method: "OPTIONS", path: "/items", headers: { origin: "https://app.example.com", "access-control-request-method": "POST" } },
          { id: "preflight_other", method: "OPTIONS", path: "/items", headers: { origin: "https://evil.example.com", "access-control-request-method": "POST" } },
          { id: "simple_allowed", method: "GET", path: "/hello", headers: { origin: "https://app.example.com" } },
          { id: "simple_no_origin", method: "GET", path: "/hello", headers: {} },
        ],
      },
      {
        name: "multi_origin",
        opts: {
          allowedOrigins: ["https://a.example.com", "https://b.example.com"],
          allowedMethods: ["GET", "POST"],
          allowedHeaders: ["Authorization"],
          exposedHeaders: ["X-Trace"],
          credentials: true,
          maxAge: 300,
        },
        reqs: [
          { id: "preflight_a", method: "OPTIONS", path: "/items", headers: { origin: "https://a.example.com", "access-control-request-method": "POST" } },
          { id: "preflight_b", method: "OPTIONS", path: "/items", headers: { origin: "https://b.example.com", "access-control-request-method": "POST" } },
          { id: "preflight_denied", method: "OPTIONS", path: "/items", headers: { origin: "https://evil.example.com", "access-control-request-method": "POST" } },
          { id: "simple_a", method: "GET", path: "/hello", headers: { origin: "https://a.example.com" } },
          { id: "simple_denied", method: "GET", path: "/hello", headers: { origin: "https://evil.example.com" } },
          { id: "simple_no_origin", method: "GET", path: "/hello", headers: {} },
        ],
      },
    ]
    for (const cfg of corsConfigs) {
      const layer = Lay.mergeAll(baseRoutes, HR.cors(cfg.opts))
      const res = await runWeb(layer, cfg.reqs)
      for (let k = 0; k < cfg.reqs.length; k++) {
        const r = cfg.reqs[k]
        add("router.cors", cfg.name + "/" + r.id, {
          config: cfg.name,
          method: r.method,
          path: r.path,
          headers: Object.entries(r.headers),
        }, {
          status: res[k].status,
          headers: Object.entries(res[k].headers),
        })
      }
    }

    // ---- router.middleware (composition order, short-circuit, xForwardedHeaders)
    const mwOuter = HM.make((app) =>
      Eff.gen(function* () {
        const req = yield* HSR.HttpServerRequest
        const prev = req.headers["x-trace"] ?? ""
        const nextReq = req.modify({ headers: H.set(req.headers, "x-trace", prev ? prev + ">outer" : "outer") })
        const resp = yield* Eff.provideService(app, HSR.HttpServerRequest, nextReq)
        const rprev = resp.headers["x-order"] ?? ""
        return HSP.setHeader(resp, "x-order", rprev ? rprev + ">outer" : "outer")
      })
    )
    const mwInner = HM.make((app) =>
      Eff.gen(function* () {
        const req = yield* HSR.HttpServerRequest
        const prev = req.headers["x-trace"] ?? ""
        const nextReq = req.modify({ headers: H.set(req.headers, "x-trace", prev ? prev + ">inner" : "inner") })
        const resp = yield* Eff.provideService(app, HSR.HttpServerRequest, nextReq)
        const rprev = resp.headers["x-order"] ?? ""
        return HSP.setHeader(resp, "x-order", rprev ? rprev + ">inner" : "inner")
      })
    )
    const mwGuard = HM.make((app) =>
      Eff.gen(function* () {
        const req = yield* HSR.HttpServerRequest
        if (req.headers["x-auth"] !== "ok") {
          return HSP.text("unauthorized", { status: 401 })
        }
        return yield* app
      })
    )
    const mwRoutes = Lay.mergeAll(
      HR.add("GET", "/trace", Eff.gen(function* () {
        const req = yield* HSR.HttpServerRequest
        return HSP.text(req.headers["x-trace"] ?? "", { headers: { "x-order": "handler" } })
      })),
      HR.add("GET", "/host", Eff.gen(function* () {
        const req = yield* HSR.HttpServerRequest
        return HSP.text(req.headers["host"] ?? "")
      })),
    )

    {
      const layer = Lay.mergeAll(mwRoutes, HR.middleware(HM.make((app) => mwOuter(mwInner(app))), { global: true }))
      const [res] = await runWeb(layer, [{ method: "GET", path: "/trace", headers: {} }])
      add("router.middleware", "compose_order", { kind: "compose", method: "GET", path: "/trace", headers: [] }, {
        status: res.status,
        body: res.body,
        headers: Object.entries(res.headers),
      })
    }
    {
      const layer = Lay.mergeAll(mwRoutes, HR.middleware(mwGuard, { global: true }))
      const [deny, allow] = await runWeb(layer, [
        { method: "GET", path: "/trace", headers: {} },
        { method: "GET", path: "/trace", headers: { "x-auth": "ok" } },
      ])
      add("router.middleware", "guard_deny", { kind: "guard", method: "GET", path: "/trace", headers: [] }, {
        status: deny.status,
        body: deny.body,
        headers: Object.entries(deny.headers),
      })
      add("router.middleware", "guard_allow", { kind: "guard", method: "GET", path: "/trace", headers: [["x-auth", "ok"]] }, {
        status: allow.status,
        body: allow.body,
        headers: Object.entries(allow.headers),
      })
    }
    {
      const mwHeader = HM.make((app) =>
        Eff.gen(function* () {
          const req = yield* HSR.HttpServerRequest
          const xfh = req.headers["x-forwarded-host"]
          const nextReq = xfh ? req.modify({ headers: H.set(req.headers, "host", xfh.split(",")[0].trim()) }) : req
          return yield* Eff.provideService(app, HSR.HttpServerRequest, nextReq)
        })
      )
      const layer = Lay.mergeAll(mwRoutes, HR.middleware(mwHeader, { global: true }))
      const [xf1, xf2] = await runWeb(layer, [
        { method: "GET", path: "/host", headers: { "x-forwarded-host": "public.example.com" } },
        { method: "GET", path: "/host", headers: { "x-forwarded-host": "first.example.com, second.example.com" } },
      ])
      add("router.middleware", "x_forwarded_single", { kind: "x_forwarded", method: "GET", path: "/host", headers: [["x-forwarded-host", "public.example.com"]] }, {
        status: xf1.status,
        body: xf1.body,
        headers: Object.entries(xf1.headers),
      })
      add("router.middleware", "x_forwarded_multi", { kind: "x_forwarded", method: "GET", path: "/host", headers: [["x-forwarded-host", "first.example.com, second.example.com"]] }, {
        status: xf2.status,
        body: xf2.body,
        headers: Object.entries(xf2.headers),
      })
    }
    // ---- Multipart streaming parser and persistence (live Effect 4.2.0)
    {
      const MP = await load("http/Multipart")
      const Str = await load("Stream")
      const Eff = await load("Effect")
      const Lay = await load("Layer")
      const FSy = await load("FileSystem")
      const { pathToFileURL } = await import("node:url")
      const pathMod = await import("node:path")
      const pnodeDist = process.env.EFFECT_DIR ? pathMod.resolve(process.env.EFFECT_DIR, "../@effect/platform-node/dist") : null
      const NFS = await import(pnodeDist ? pathToFileURL(pathMod.join(pnodeDist, "NodeFileSystem.js")).href : new URL("../../../../mbt-effect/node_modules/@effect/platform-node/dist/NodeFileSystem.js", import.meta.url).href)
      const NP = await import(pnodeDist ? pathToFileURL(pathMod.join(pnodeDist, "NodePath.js")).href : new URL("../../../../mbt-effect/node_modules/@effect/platform-node/dist/NodePath.js", import.meta.url).href)
      const plat = Lay.mergeAll(NFS.layer, NP.layer)
      const B = "----X"
      const CT = "multipart/form-data; boundary=" + B
      const enc = new TextEncoder()
      // A part spec: [headerLines, data] where data is a string or { repeat, n }.
      const dataOf = (d) => (typeof d === "string" ? d : d.repeat.repeat(d.n))
      const build = (spec) => {
        if (typeof spec.body === "string") return spec.body
        const parts = spec.parts.map((p) => "--" + B + "\r\n" + p[0] + "\r\n\r\n" + dataOf(p[1]) + "\r\n").join("")
        return (spec.prefix ?? "") + parts + (spec.end === false ? "" : "--" + B + "--\r\n") + (spec.suffix ?? "")
      }
      const reasonOf = (exit) => {
        const f = exit.cause?.reasons?.find((r) => r._tag === "Fail")
        return f?.error?.reason?._tag ?? "Unknown"
      }
      const limitsOf = (l) => MP.limitsServices(l ?? {})
      const runStream = async (spec) => {
        const bytes = enc.encode(build(spec))
        const chunks = []
        if (spec.chunk > 0) {
          for (let i = 0; i < bytes.length; i += spec.chunk) chunks.push(bytes.subarray(i, i + spec.chunk))
        } else chunks.push(bytes)
        const parts = Str.fromIterable(chunks).pipe(Str.pipeThroughChannel(MP.makeChannel({ "content-type": spec.ct ?? CT })))
        const exit = await Eff.runPromiseExit(
          Str.runCollect(parts.pipe(Str.mapEffect((p) => p._tag === "Field"
            ? Eff.succeed({ t: "field", key: p.key, ct: p.contentType, v: p.value.length > 64 ? { len: p.value.length } : p.value })
            : Eff.map(Str.runCollect(p.content), (cs) => ({ t: "file", key: p.key, name: p.name, ct: p.contentType, data: cs.map((c) => new TextDecoder().decode(c)).join("") })))))
            .pipe(Eff.provide(limitsOf(spec.limits)))
        )
        return exit._tag === "Success" ? exit.value : { fail: reasonOf(exit) }
      }
      const runPersisted = async (spec) => {
        const bytes = enc.encode(build(spec))
        const parts = Str.make(bytes).pipe(Str.pipeThroughChannel(MP.makeChannel({ "content-type": spec.ct ?? CT })))
        const exit = await Eff.runPromiseExit(Eff.scoped(Eff.gen(function* () {
          const p = yield* MP.toPersisted(parts)
          const fs = yield* FSy.FileSystem
          const out = []
          for (const k of Object.keys(p).sort()) {
            const v = p[k]
            const norm = Array.isArray(v)
              ? yield* Eff.forEach(v, (x) => typeof x === "string" ? Eff.succeed(x) : Eff.map(fs.readFileString(x.path), (c) => ({ file: x.name, stored: x.path.split("/").pop(), ct: x.contentType, content: c })))
              : v
            out.push([k, norm])
          }
          return out
        })).pipe(Eff.provide(limitsOf(spec.limits)), Eff.provide(plat)))
        return exit._tag === "Success" ? exit.value : { fail: reasonOf(exit) }
      }
      const FD = (name, extra = "") => 'Content-Disposition: form-data; name="' + name + '"' + extra
      const FF = (name, filename, ct) => FD(name, '; filename="' + filename + '"') + (ct ? "\r\nContent-Type: " + ct : "")
      const streamCases = [
        ["field", { parts: [[FD("a"), "hello"]] }],
        ["file_no_ct_octet_stream", { parts: [[FF("f", "q.bin"), "zz"]] }],
        ["missing_disposition", { parts: [["Content-Type: text/plain", "hello"]] }],
        ["attachment_no_name", { parts: [["Content-Disposition: attachment", "zz"]] }],
        ["form_data_no_name", { parts: [["Content-Disposition: form-data", "hello"]] }],
        ["json_file_default_field", { parts: [[FF("j", "j.json", "application/json"), '{"k":1}']] }],
        ["json_file_explicit_empty_mimes", { parts: [[FF("j", "j.json", "application/json"), '{"k":1}']], limits: { fieldMimeTypes: [] } }],
        ["multi_parts", { parts: [[FD("a"), "1"], [FD("a"), "2"], [FF("f", "x", "image/png"), "PNG"]] }],
        ["chunked_1", { parts: [[FD("a"), "hello"], [FF("f", "x.txt", "text/plain"), "DATA"], [FD("b"), "héllo€"]], chunk: 1 }],
        ["chunked_3", { parts: [[FD("a"), "hello"], [FF("f", "x.txt"), "DATA"], [FD("b"), "x\r\n--notboundary\r\ny"]], chunk: 3 }],
        ["default_field_limit_2mib", { parts: [[FD("a"), { repeat: "x", n: 2 * 1024 * 1024 }]] }],
        ["default_field_limit_11mib", { parts: [[FD("a"), { repeat: "x", n: 11 * 1024 * 1024 }]] }],
        ["max_field_size", { parts: [[FD("a"), "hello"]], limits: { maxFieldSize: 3 } }],
        ["max_file_size", { parts: [[FF("f", "x", "application/octet-stream"), "zz"]], limits: { maxFileSize: 1 } }],
        ["max_parts", { parts: [[FD("a"), "1"], [FD("b"), "2"]], limits: { maxParts: 1 } }],
        ["max_total_size", { parts: [[FD("a"), "hello"]], limits: { maxTotalSize: 5 } }],
        ["missing_final_boundary", { parts: [[FD("a"), "hello"]], end: false }],
        ["bad_content_type", { parts: [[FD("a"), "hello"]], ct: "text/plain" }],
        ["bad_header_line", { parts: [["Content-Disposition form-data; name=\"a\"", "hello"]] }],
        ["lf_only", { body: ("--" + B + "\r\n" + FD("a") + "\r\n\r\nhello\r\n--" + B + "--\r\n").replaceAll("\r\n", "\n") }],
      ]
      for (const [id, spec] of streamCases) add("multipart.stream", id, spec, await runStream(spec))
      const persistedCases = [
        ["duplicate_files", { parts: [[FF("f", "x.txt"), "XX"], [FF("f", "x.txt"), "YY"], [FF("f", "../evil"), "ZZ"], [FF("f", ""), "EE"], [FF("f", "a b.txt"), "SS"]] }],
        ["field_then_file_same_key", { parts: [[FD("f"), "field"], [FF("f", "x.txt"), "XX"]] }],
        ["file_then_field_same_key", { parts: [[FF("f", "x.txt"), "XX"], [FD("f"), "field"]] }],
        ["file_field_file", { parts: [[FF("f", "x.txt"), "XX"], [FD("f"), "t1"], [FF("f", "y.txt"), "YY"]] }],
        ["texts_then_file", { parts: [[FD("f"), "t1"], [FD("f"), "t2"], [FF("f", "a"), "1"]] }],
        ["files_then_texts", { parts: [[FF("f", "a"), "1"], [FF("f", "b"), "2"], [FD("f"), "t1"], [FD("f"), "t2"]] }],
        ["three_same_name", { parts: [[FF("f", "a"), "1"], [FF("f", "a"), "2"], [FF("f", "a"), "3"]] }],
        ["dot_names", { parts: [[FF("f", ".."), "1"], [FF("f", "."), "2"], [FF("g", "/"), "3"]] }],
        ["index_prefix_collision", { parts: [[FF("f", "0-a"), "1"], [FF("f", "a"), "2"], [FF("f", "a"), "3"]] }],
        ["long_name_truncated", { parts: [[FF("f", "n".repeat(200) + ".txt"), "1"]] }],
        ["long_multibyte_truncated", { parts: [[FF("f", "€".repeat(60)), "1"]] }],
        ["trailing_slash", { parts: [[FF("f", "dir/"), "1"]] }],
        ["empty_filename_skipped", { parts: [[FF("f", ""), "E"], [FF("f", "x"), "1"]] }],
        ["json_file_is_field", { parts: [[FF("f", "j.json", "application/json"), "{}"]] }],
        ["file_limit", { parts: [[FF("f", "x.txt"), "XX"]], limits: { maxFileSize: 1 } }],
      ]
      for (const [id, spec] of persistedCases) add("multipart.persisted", id, spec, await runPersisted(spec))
    }

    // ---- Wave 22: Headers ops (set, append, remove, removeMany, merge, redact)
    {
      const hOps = [
        ["set_append_remove", [["X-A", "1"], ["X-B", "2"]], [["set", "x-a", "9"], ["append", "X-A", "10"], ["append", "X-C", "3"], ["remove", "x-b"]]],
        ["remove_many", [["A", "1"], ["B", "2"], ["C", "3"], ["D", "4"]], [["removeMany", ["b", "D", "missing"]]]],
        ["merge_override", [["A", "1"], ["B", "2"]], [["merge", [["b", "20"], ["C", "30"]]]]],
        ["redact_default", [["Authorization", "Bearer secret"], ["Cookie", "sid=1"], ["Set-Cookie", "a=1"], ["X-Api-Key", "k"], ["Content-Type", "text/plain"]], [["redact", null]]],
        ["redact_custom", [["X-Secret", "top"], ["X-Public", "ok"], ["Authorization", "Bearer x"]], [["redact", ["x-secret"]]]],
        ["set_cookie_append", [["Set-Cookie", "a=1"]], [["append", "set-cookie", "b=2"]]],
      ]
      for (const [id, init, steps] of hOps) {
        let h = H.fromInput(init)
        for (const [op, a, b] of steps) {
          if (op === "set") h = H.set(h, a, b)
          else if (op === "append") h = H.append(h, a, b)
          else if (op === "remove") h = H.remove(h, a)
          else if (op === "removeMany") h = H.removeMany(h, a)
          else if (op === "merge") h = H.merge(h, H.fromInput(a))
          else if (op === "redact") h = H.redact(h, a ?? H.CurrentRedactedNames.defaultValue())
        }
        add("headers.ops", id, { init, steps }, Object.entries(h).map(([k, v]) => [k, String(v)]))
      }
    }

    // ---- Wave 22: UrlParams ops (set, append, remove, getFirst/Last/All, redact, redactUrl)
    {
      const uOps = [
        ["set_append_remove", [["a", "1"], ["b", "2"], ["a", "3"]], [["set", "a", "9"], ["append", "a", "10"], ["remove", "b"]]],
        ["append_all_and_set_all", [["x", "1"]], [["appendAll", [["x", "2"], ["y", "3"]]], ["setAll", [["x", "99"], ["z", "0"]]]]],
        ["remove_missing_and_empty", [["a", "1"], ["a", "2"]], [["remove", "missing"], ["append", "a", "3"]]],
      ]
      for (const [id, init, steps] of uOps) {
        let p = U.fromInput(init)
        for (const [op, a, b] of steps) {
          if (op === "set") p = U.set(p, a, b)
          else if (op === "append") p = U.append(p, a, b)
          else if (op === "remove") p = U.remove(p, a)
          else if (op === "appendAll") p = U.appendAll(p, a)
          else if (op === "setAll") p = U.setAll(p, a)
        }
        add("urlParams.ops", id, { init, steps }, {
          params: p.params.map(([k, v]) => [k, v]),
          string: U.toString(p),
          firstA: U.getFirst(p, "a")._tag === "Some" ? U.getFirst(p, "a").value : null,
          lastA: U.getLast(p, "a")._tag === "Some" ? U.getLast(p, "a").value : null,
        })
      }
      const redactCases = [
        ["custom_keys", [["token", "abc"], ["page", "2"], ["API_KEY", "xyz"]], ["token", "api_key"]],
        ["no_match", [["a", "1"], ["b", "2"]], ["secret"]],
      ]
      for (const [id, init, names] of redactCases) {
        const p = U.fromInput(init)
        add("urlParams.redact", id, { init, names }, U.redact(p, names).map(([k, v]) => [k, String(v)]))
      }
      const redactUrls = [
        ["default_auth", "https://example.com/api?token=secret&page=1&api_key=k#sec", null],
        ["custom_keys", "https://example.com/p?foo=1&bar=2&baz=3", ["bar"]],
        ["no_query", "https://example.com/p", null],
        ["relative_path", "/items?access_token=xyz&ok=1", null],
      ]
      for (const [id, url, names] of redactUrls) {
        add("urlParams.redactUrl", id, { url, names }, names ? U.redactUrl(url, names) : U.redactUrl(url))
      }
    }

    // ---- Wave 22: HttpBody
    {
      const HB = await load("http/HttpBody")
      const bodyView = (b) => ({
        tag: b._tag,
        contentType: b.contentType ?? null,
        contentLength: b.contentLength ?? null,
      })
      const bodies = [
        ["empty", { kind: "empty" }, HB.empty],
        ["text_default", { kind: "text", s: "hello" }, HB.text("hello")],
        ["text_utf8", { kind: "text", s: "café 😀" }, HB.text("café 😀")],
        ["text_custom_ct", { kind: "text", s: "a=1", ct: "text/csv" }, HB.text("a=1", "text/csv")],
        ["uint8_default", { kind: "bytes", bytes: [1, 2, 3, 4] }, HB.uint8Array(new Uint8Array([1, 2, 3, 4]))],
        ["uint8_custom_ct", { kind: "bytes", bytes: [], ct: "application/pdf" }, HB.uint8Array(new Uint8Array([]), "application/pdf")],
        ["json_obj", { kind: "json", v: { a: 1, b: "café" } }, HB.jsonUnsafe({ a: 1, b: "café" })],
        ["json_arr", { kind: "json", v: [true, null, 42] }, HB.jsonUnsafe([true, null, 42])],
        ["url_params", { kind: "urlParams", pairs: [["a", "1"], ["b", "c d"]] }, HB.urlParams(U.fromInput([["a", "1"], ["b", "c d"]]))],
      ]
      for (const [id, spec, b] of bodies) {
        add("httpBody", id, spec, bodyView(b))
      }
    }

    // ---- Wave 22: HttpClientRequest
    {
      const HCR = await load("http/HttpClientRequest")
      const reqView = (r) => {
        const u = HCR.toUrl(r)
        return {
          method: r.method,
          url: r.url,
          urlParams: r.urlParams.params.map(([k, v]) => [k, v]),
          hash: r.hash._tag === "Some" ? r.hash.value : null,
          headers: Object.entries(r.headers),
          bodyContentType: r.body.contentType ?? null,
          bodyContentLength: r.body.contentLength ?? null,
          toUrl: u._tag === "Some" ? u.value.toString() : null,
        }
      }
      const reqCases = [
        ["get_basic", { method: "GET", url: "https://example.com/items", ops: [] }],
        ["get_with_query_and_hash", { method: "GET", url: "https://example.com/items?a=1#top", ops: [["appendUrlParam", "b", "2"], ["setUrlParam", "a", "9"]] }],
        ["prepend_append_url", { method: "GET", url: "/users", ops: [["prependUrl", "https://api.example.com/v1"], ["appendUrl", "/42"]] }],
        ["hash_set_remove", { method: "GET", url: "https://example.com/p#old", ops: [["setHash", "new"], ["removeHash"]] }],
        ["hash_set_keep", { method: "GET", url: "https://example.com/p", ops: [["setHash", "sec"]] }],
        ["headers_auth_accept", { method: "POST", url: "https://example.com/login", ops: [["basicAuth", "alice", "s3cr3t"], ["acceptJson"], ["appendHeader", "X-Tag", "v1"], ["appendHeader", "X-Tag", "v2"]] }],
        ["bearer_and_remove", { method: "DELETE", url: "https://example.com/r/1", ops: [["bearerToken", "tok123"], ["setHeader", "X-Tmp", "1"], ["removeHeader", "x-tmp"], ["accept", "text/plain"]] }],
        ["body_text", { method: "PUT", url: "https://example.com/doc", ops: [["bodyText", "hello world"]] }],
        ["body_json", { method: "PATCH", url: "https://example.com/doc", ops: [["bodyJson", { ok: true, n: 7 }]] }],
        ["body_url_params", { method: "POST", url: "https://example.com/form", ops: [["bodyUrlParams", [["k", "v 1"], ["x", "2"]]]] }],
        ["relative_url_toUrl_none", { method: "HEAD", url: "/relative/path", ops: [["setUrlParam", "q", "1"]] }],
        ["options_empty_params", { method: "OPTIONS", url: "https://example.com/cors", ops: [["setUrlParams", [["k", "1"], ["k", "2"]]]] }],
      ]
      for (const [id, spec] of reqCases) {
        let r = HCR.make(spec.method)(spec.url)
        for (const [op, a, b] of spec.ops) {
          if (op === "prependUrl") r = HCR.prependUrl(r, a)
          else if (op === "appendUrl") r = HCR.appendUrl(r, a)
          else if (op === "setUrlParam") r = HCR.setUrlParam(r, a, b)
          else if (op === "appendUrlParam") r = HCR.appendUrlParam(r, a, b)
          else if (op === "setUrlParams") r = HCR.setUrlParams(r, a)
          else if (op === "setHash") r = HCR.setHash(r, a)
          else if (op === "removeHash") r = HCR.removeHash(r)
          else if (op === "setHeader") r = HCR.setHeader(r, a, b)
          else if (op === "appendHeader") r = HCR.appendHeader(r, a, b)
          else if (op === "removeHeader") r = HCR.removeHeader(r, a)
          else if (op === "basicAuth") r = HCR.basicAuth(r, a, b)
          else if (op === "bearerToken") r = HCR.bearerToken(r, a)
          else if (op === "accept") r = HCR.accept(r, a)
          else if (op === "acceptJson") r = HCR.acceptJson(r)
          else if (op === "bodyText") r = HCR.bodyText(r, a)
          else if (op === "bodyJson") r = HCR.bodyJsonUnsafe(r, a)
          else if (op === "bodyUrlParams") r = HCR.bodyUrlParams(r, U.fromInput(a))
        }
        add("clientRequest", id, spec, reqView(r))
      }
    }

    // ---- Wave 22: HttpServerResponse
    {
      const respView = (r) => ({
        status: r.status,
        headers: Object.entries(r.headers),
        cookies: C.toSetCookieHeaders(r.cookies),
        bodyContentType: r.body.contentType ?? null,
        bodyContentLength: r.body.contentLength ?? null,
        omitsGet: HSP.omitsBody(r, false),
        omitsHead: HSP.omitsBody(r, true),
      })
      const respCases = [
        ["empty_default", { kind: "empty" }, HSP.empty()],
        ["empty_201", { kind: "empty", status: 201 }, HSP.empty({ status: 201 })],
        ["empty_205", { kind: "empty", status: 205 }, HSP.empty({ status: 205 })],
        ["empty_304", { kind: "empty", status: 304 }, HSP.empty({ status: 304 })],
        ["text_default", { kind: "text", s: "hi" }, HSP.text("hi")],
        ["text_custom", { kind: "text", s: "ok", status: 202, ct: "text/csv" }, HSP.text("ok", { status: 202, contentType: "text/csv" })],
        ["html_basic", { kind: "html", s: "<h1>hi</h1>" }, HSP.html("<h1>hi</h1>")],
        ["json_basic", { kind: "json", v: { x: 1 } }, HSP.jsonUnsafe({ x: 1 })],
        ["url_params", { kind: "urlParams", pairs: [["a", "1"], ["b", "2"]] }, HSP.urlParams(U.fromInput([["a", "1"], ["b", "2"]]))],
        ["redirect_default", { kind: "redirect", loc: "/next" }, HSP.redirect("/next")],
        ["redirect_301", { kind: "redirect", loc: "https://example.com", status: 301 }, HSP.redirect("https://example.com", { status: 301 })],
        ["headers_and_cookies", { kind: "ops" }, HSP.removeCookie(HSP.setCookieUnsafe(HSP.setCookieUnsafe(HSP.setHeader(HSP.setStatus(HSP.text("ok"), 201), "X-A", "1"), "s1", "v1", { path: "/", httpOnly: true }), "s2", "v2"), "s2")],
        ["expire_cookie", { kind: "expire" }, HSP.expireCookieUnsafe(HSP.empty(), "sid", { path: "/" })],
      ]
      for (const [id, spec, r] of respCases) {
        add("serverResponse", id, spec, respView(r))
      }
    }

    // ---- Wave 22: HttpClientError & HttpServerError messages
    {
      const HCE = await load("http/HttpClientError")
      const HSE = await load("http/HttpServerError")
      const HCR = await load("http/HttpClientRequest")
      const req = HCR.get("https://example.com/x")
      const postReq = HCR.post("https://example.com/y")
      const ceCases = [
        ["transport", { kind: "transport", method: "GET", url: "https://example.com/x", desc: "conn refused" }, new HCE.HttpClientError({ reason: new HCE.TransportError({ request: req, description: "conn refused" }) })],
        ["invalidUrl", { kind: "invalidUrl", method: "GET", url: "https://example.com/x", desc: "bad url" }, new HCE.HttpClientError({ reason: new HCE.InvalidUrlError({ request: req, description: "bad url" }) })],
        ["encode", { kind: "encode", method: "POST", url: "https://example.com/y", desc: "bad body" }, new HCE.HttpClientError({ reason: new HCE.EncodeError({ request: postReq, description: "bad body" }) })],
      ]
      for (const [id, spec, e] of ceCases) {
        add("clientError", id, spec, { message: e.message })
      }
      const seCases = [
        ["routeNotFound", { kind: "routeNotFound", method: "GET", url: "/missing" }, new HSE.HttpServerError({ reason: new HSE.RouteNotFound({ request: { method: "GET", url: "/missing" } }) })],
        ["internalError", { kind: "internalError", method: "POST", url: "/boom", desc: "oops" }, new HSE.HttpServerError({ reason: new HSE.InternalError({ request: { method: "POST", url: "/boom" }, description: "oops" }) })],
        ["requestParseError", { kind: "requestParseError", method: "POST", url: "/parse", desc: "bad json" }, new HSE.HttpServerError({ reason: new HSE.RequestParseError({ request: { method: "POST", url: "/parse" }, description: "bad json" }) })],
      ]
      for (const [id, spec, e] of seCases) {
        add("serverError", id, spec, { message: e.message })
      }
    }
    
    // ---- Wave 26: Cookies.mergeIntoArray / toRequestCookieHeader (client jar, RFC 6265 scoping)
    {
      const NOW = 1700000000000
      const opts = (o) => {
        const options = { ...o }
        if (o.maxAge !== undefined) options.maxAge = D.millis(o.maxAge)
        if (o.expires !== undefined) options.expires = new Date(o.expires)
        return options
      }
      const mk = ([name, value, o]) => C.makeCookieUnsafe(name, value, opts(o ?? {}))
      const cookieJson = (c) => {
        const o = c.options ?? {}
        return {
          name: c.name, value: c.value, encoded: c.valueEncoded,
          domain: o.domain ?? null, path: o.path ?? null, hostOnly: o.hostOnly ?? false,
          secure: o.secure ?? false, httpOnly: o.httpOnly ?? false,
          expires: o.expires === undefined ? null : o.expires.getTime(),
          maxAge: o.maxAge === undefined ? null : D.toMillis(o.maxAge),
          sameSite: o.sameSite ?? null,
        }
      }
      const jar = (defs) => defs.map(mk)
      const mergeCases = [
        [[], "https://example.com/", [["a", "1", {}]]],
        [[], "https://example.com/a/b/c", [["a", "1", {}]]],
        [[], "https://example.com/a/b/", [["a", "1", {}]]],
        [[], "https://example.com", [["a", "1", {}]]],
        [[], "https://example.com/a/b", [["a", "1", { path: "rel" }]]],
        [[], "https://example.com/a/b", [["a", "1", { path: "/x" }]]],
        [[], "https://example.com/", [["a", "1", { domain: "example.com" }]]],
        [[], "https://www.example.com/", [["a", "1", { domain: ".example.com" }]]],
        [[], "https://example.org/", [["a", "1", { domain: "example.com" }]]],
        [[], "https://notexample.com/", [["a", "1", { domain: "example.com" }]]],
        [[], "https://example.com/", [["a", "1", { domain: "com" }]]],
        [[], "https://localhost/", [["a", "1", { domain: "localhost" }]]],
        [[], "http://127.0.0.1/", [["a", "1", { domain: "127.0.0.1" }]]],
        [[], "http://127.0.0.1/", [["a", "1", {}]]],
        [[], "http://[::1]:8080/", [["a", "1", { domain: "[::1]" }]]],
        [[], "https://EXAMPLE.com/", [["a", "1", { domain: "Example.COM" }]]],
        [[], "https://example.com/", [["a", "1", { maxAge: 60000 }]]],
        [[], "https://example.com/", [["a", "1", { maxAge: 0 }]]],
        [[], "https://example.com/", [["a", "1", { maxAge: -1000 }]]],
        [[], "https://example.com/", [["a", "1", { expires: NOW + 1000 }]]],
        [[], "https://example.com/", [["a", "1", { expires: NOW }]]],
        [[], "https://example.com/", [["a", "1", { expires: NOW - 1, maxAge: 5000 }]]],
        [[["a", "1", { domain: "example.com", hostOnly: true, path: "/" }]], "https://example.com/", [["a", "1", { maxAge: -1 }]]],
        [[["a", "1", { domain: "example.com", hostOnly: true, path: "/" }]], "https://example.com/", [["a", "2", {}]]],
        [[["a", "1", { domain: "example.com", hostOnly: true, path: "/" }], ["b", "2", { domain: "example.com", path: "/" }]], "https://example.com/", [["b", "3", { path: "/other" }], ["c", "4", {}]]],
        [[["a", "1", {}]], "not a url", [["b", "2", {}]]],
        [[["a", "1", {}]], "/relative", [["b", "2", {}]]],
        [[], "https://example.com/", [["a", "x y;z", { secure: true, httpOnly: true, sameSite: "lax" }], ["a", "second", { path: "/p" }]]],
        [[], "https://sub.example.com/deep/path/file", [["s", "1", { domain: "example.com", path: "/deep" }]]],
        [[], "https://example.com/dir/page", [["p", "1", {}], ["q", "2", { domain: ".Example.com", path: "/dir" }]]],
        [[["a", "1", { domain: "example.com", path: "/x" }]], "https://example.com/y/z", [["a", "2", { expires: NOW - 5, path: "/x" }], ["b", "1", { maxAge: 0 }]]],
        [[["k", "1", { domain: "a.example.com", hostOnly: true, path: "/" }]], "https://b.example.com/", [["k", "2", { domain: "example.com" }]]],
      ]
      mergeCases.forEach(([existing, url, incoming], i) => {
        let out
        try {
          const ex = jar(existing)
          const cs = C.fromIterable(incoming.map(mk))
          out = C.mergeIntoArray(ex, url, cs, NOW).map(cookieJson)
        } catch (e) {
          out = { raised: true }
        }
        add("cookies.mergeIntoArray", String(i), [existing, url, incoming, NOW], out)
      })
      const stored = [
        ["sid", "abc", { domain: "example.com", hostOnly: true, path: "/" }],
        ["wide", "w", { domain: "example.com", path: "/" }],
        ["deep", "d", { domain: "example.com", path: "/app/deep" }],
        ["app", "a", { domain: "example.com", hostOnly: true, path: "/app" }],
        ["sec", "s", { domain: "example.com", path: "/", secure: true }],
        ["old", "o", { domain: "example.com", path: "/", expires: NOW - 1 }],
        ["edge", "e", { domain: "example.com", path: "/", expires: NOW }],
        ["later", "l", { domain: "example.com", path: "/", expires: NOW + 1 }],
        ["dot", "x", { domain: ".example.com", path: "/app" }],
        ["nod", "n", { path: "/" }],
        ["enc", "v w;", { domain: "example.com", path: "/application" }],
        ["rel", "r", { domain: "example.com", path: "noslash" }],
      ]
      const urls = [
        "https://example.com/", "http://example.com/", "https://example.com/app", "https://example.com/app/",
        "https://example.com/app/deep/x", "https://example.com/application", "https://www.example.com/app",
        "https://example.org/", "https://notexample.com/", "https://EXAMPLE.com/app", "not a url", "/rel",
        "https://example.com/app/deeper", "http://www.example.com/app/deep", "https://example.com/noslash",
      ]
      let k = 0
      for (const defs of [stored, stored.slice(0, 3), []]) {
        for (const url of urls) {
          const arr = jar(defs)
          const res = C.toRequestCookieHeader(arr, url, NOW)
          add("cookies.toRequestCookieHeader", String(k++), [defs, url, NOW], res === undefined ? null : res)
        }
      }
    }

    // ---- Wave 26: Mime, HttpMethod, HttpStatus, ProblemDetails
    {
      const M = await load("http/Mime")
      const HM = await load("http/HttpMethod")
      const HS = await load("http/HttpStatus")
      const PD = await load("http/ProblemDetails")
      const HSP = await load("http/HttpServerResponse")
      const opt = (o) => (o._tag === "Some" ? o.value : null)
      const paths = [
        "index.html", "a/b/style.CSS", "file.tar.gz", "archive.Gz", "noext", "dir.d/file", "dir.d/file.txt", ".htaccess",
        "C:\\dir\\file.PNG", "image.jpeg", "image.jpg", "data.json", "feed.xml", "doc.pdf", "x.wasm", "x.mjs", "x.js",
        "x.svg", "x.webp", "x.mp4", "x.woff2", "x.txt", "x.csv", "x.md", "x.", "x.unknownext", "", "a.b/c", "foo\\bar.HTML",
        "x.html?query", "x.HTML#hash", "file.JpG", "html", "png", ".png", "css",
      ]
      for (const p of paths) add("mime.getType", JSON.stringify(p), p, opt(M.getType(p)))
      const types = [
        "text/html", "TEXT/HTML", "text/html; charset=utf-8", "application/json", "image/jpeg", "image/jpg", "application/octet-stream",
        "unknown/type", "", "text/plain", "application/javascript", "text/javascript", "image/svg+xml", "font/woff2", " text/css ",
      ]
      for (const t of types) {
        add("mime.getExtension", JSON.stringify(t), t, opt(M.getExtension(t)))
        const all = M.getAllExtensions(t)
        add("mime.getAllExtensions", JSON.stringify(t), t, all._tag === "Some" ? [...all.value] : null)
      }
      const methods = ["GET", "POST", "PUT", "DELETE", "PATCH", "HEAD", "OPTIONS", "TRACE", "QUERY", "get", "CONNECT", "", "PROPFIND"]
      for (const m of methods) {
        add("method.isHttpMethod", JSON.stringify(m), m, HM.isHttpMethod(m))
        add("method.hasBody", JSON.stringify(m), m, HM.hasBody(m))
      }
      add("method.all", "all", null, [...HM.all])
      add("method.allShort", "allShort", null, HM.allShort.map(([a, b]) => [a, b]))
      const literals = ["OK", "Ok", "Created", "NotFound", "ImATeapot", "TooManyRequests", "InternalServerError", "NetworkAuthenticationRequired",
        "Continue", "EarlyHints", "MultiStatus", "ImUsed", "PermanentRedirect", "UnavailableForLegalReasons", "LoopDetected", "ok", "Nope", "", "AlreadyReported"]
      for (const l of literals) add("status.fromLiteral", JSON.stringify(l), l, HS.fromLiteral(l) ?? null)
      const problems = [
        {}, { type: "https://example.com/probs/out-of-credit", title: "Out of credit", status: 403, detail: "balance 30", instance: "/acct/1" },
        { type: 5 }, { type: null }, { status: "404" }, { status: 503, detail: "overloaded" }, { status: 404 }, { title: 1, detail: [], instance: {} },
        { extra: 1, nested: { a: [1, 2] }, type: "about:blank" }, { status: null }, [], "str", null, 3,
        { type: "t", status: 400, ext: "e" },
      ]
      problems.forEach((p, i) => {
        const exit = S.decodeUnknownExit(PD.Schema)(p, { errors: "all" })
        let decoded
        if (exit._tag === "Success") decoded = { ok: S.encodeSync(PD.Schema)(exit.value) }
        else decoded = { error: Cause.squash(exit.cause).message }
        let response = null
        if (exit._tag === "Success") {
          const r = PD.toResponse(exit.value)
          response = { status: r.status, headers: Object.entries(r.headers), contentType: r.body.contentType ?? null }
        }
        add("problemDetails", String(i), p, { decoded, response })
      })
      add("problemDetails.constants", "c", null, { contentType: PD.contentType, blankType: PD.blankType })
      void HSP
    }

return out
  }
}