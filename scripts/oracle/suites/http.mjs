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
    return out
  }
}