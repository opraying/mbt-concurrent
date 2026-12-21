// Encoding: Base64/Base64Url/Hex, YAML, TOML, INI, JSON5, JSONC, CSV and
// NDJSON (decoded through Effect's string channels), and SSE (incremental
// parser fed in several chunkings, plus the encoder). Errors are compared as
// {raised: true} only (messages are not part of the comparison).

export const suite = {
  name: "encoding",
  pkg: "Encoding",
  async cases({ load, rng }) {
    const B64 = await load("encoding/Base64")
    const B64U = await load("encoding/Base64Url")
    const Hex = await load("encoding/Hex")
    const Yaml = await load("encoding/Yaml")
    const Toml = await load("encoding/Toml")
    const Ini = await load("encoding/Ini")
    const Json5 = await load("encoding/Json5")
    const Jsonc = await load("encoding/Jsonc")
    const Csv = await load("encoding/Csv")
    const Nd = await load("encoding/Ndjson")
    const Sse = await load("encoding/Sse")
    const Xml = await load("encoding/Xml")
    const R = await load("Result")
    const S = await load("Stream")
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const D = await load("Duration")
    const out = []
    const add = (op, id, input, value, tags) => out.push({ id: `${op}/${id}`, op, tags, in: input, out: value })
    const res = (r, f = (x) => x) => (R.isSuccess(r) ? f(r.success) : { raised: true })
    const errRes = (r, f = (x) => x) => (R.isSuccess(r)
      ? { ok: f(r.success) }
      : { module: r.failure.module, kind: r.failure.kind, message: r.failure.message })
    // Effect decodes invalid UTF-8 with replacement characters; ours raises.
    const utf8Tag = (v) => [typeof v === "string" && v.includes("\uFFFD") && "utf8-replacement"]
    const tryIt = (fn) => {
      try {
        const v = fn()
        return R.isResult(v) ? res(v) : v
      } catch {
        return { raised: true }
      }
    }
    const bytes = (u8) => Array.from(u8)

    // ---- Base64 / Base64Url / Hex
    const b64Inputs = [
      "", "aGk=", "aGk", "aGVsbG8gd29ybGQ=", "AQL/", "AQL_", "AQL-", "////", "====", "a===", "ab==", "abc=", "YQ==\n", " YQ==",
      "Y Q = =", "4pyTIMOgIGxhIG1vZGU=", "8J+YgA==", "_-8", "w6k", "w6k=", "YWJj\r\nZGVm"
    ]
    for (const s of b64Inputs) {
      add("base64.decode", JSON.stringify(s), s, res(B64.decode(s), bytes))
      const text = res(B64.decodeString(s))
      add("base64.decodeString", JSON.stringify(s), s, text, utf8Tag(text))
      add("base64.decodeLenient", JSON.stringify(s), s, res(B64.decodeLenient(s), bytes))
      add("base64url.decode", JSON.stringify(s), s, res(B64U.decode(s), bytes))
    }
    const r = rng(5)
    const byteArrays = [[], [0], [255], [1, 2], [1, 2, 3], [0xfb, 0xff, 0xbf], [104, 105]]
    for (let i = 0; i < 25; i++) byteArrays.push(Array.from({ length: Math.floor(r() * 12) }, () => Math.floor(r() * 256)))
    for (const bs of byteArrays) {
      const u8 = new Uint8Array(bs)
      add("bytes.encode", JSON.stringify(bs), bs, {
        base64: B64.encode(u8), unpadded: B64.encodeUnpadded(u8), url: B64U.encode(u8), urlPadded: B64U.encodePadded(u8),
        hex: Hex.encode(u8)
      })
    }
    for (const s of ["", "hi", "hé", "😀", "a\u0000b", "~~~"]) {
      add("string.encode", JSON.stringify(s), s, { base64: B64.encode(s), url: B64U.encode(s), hex: Hex.encode(s) })
    }
    for (const s of ["", "00ff", "00FF", "abc", "zz", "0x00", "6869", "e282ac", "c3", " 00"]) {
      add("hex.decode", JSON.stringify(s), s, res(Hex.decode(s), bytes))
      const text = res(Hex.decodeString(s))
      add("hex.decodeString", JSON.stringify(s), s, text, utf8Tag(text))
    }

    // ---- Base64 / Base64Url / Hex exact EncodingError & boundary parity
    const errorInputs = [
      "", "a", "ab", "abc", "a=", "ab=", "a===", "====", "!===", "a!==", "==", "=", "===",
      "YQ=a", "YQ==a", "aGVs=", "aGVs==",
      "QR==", "ab==", "abc=", "QR", "/+==", "_-8", "__8",
      "\r\n", "YQ==\r\n", "\r\nYQ==", "YW\r\nJj\nZGVm", "aG\rk=", "a\r\n",
      " YQ==", "YQ== ", "\tYQ==", "Y Q==", " 00", "00 ", "00\n",
      "AQL+", "AQL/", "AQL-", "AQL_", "+/-_", "-_/", "AQL+AQL-",
      "é", "éé", "éé==", "日本語", "日本語!",
      "AAAA".repeat(40), "AAAA".repeat(40) + "!", "AAAA".repeat(40) + "==",
      "00ff".repeat(40), "00ff".repeat(40) + "z", "00ff".repeat(40) + "zz"
    ]
    for (const s of errorInputs) {
      add("base64.decodeError", JSON.stringify(s), s, errRes(B64.decode(s), bytes))
      add("base64.decodeLenientError", JSON.stringify(s), s, errRes(B64.decodeLenient(s), bytes))
      add("base64url.decodeError", JSON.stringify(s), s, errRes(B64U.decode(s), bytes))
      add("hex.decodeError", JSON.stringify(s), s, errRes(Hex.decode(s), bytes))
    }
    const b64UrlStrings = [
      "", "aGk", "aGk=", "w6k", "w6k=", "8J-YgA", "8J-YgA==", "77u_aGk", "77u_aGk=",
      "__8", "QR", "QR==", "AQL-", "AQL_", "aGk+", "a", "ab="
    ]
    for (const s of b64UrlStrings) {
      add("base64url.decodeString", JSON.stringify(s), s, errRes(B64U.decodeString(s)))
    }
    const utf8B64Strings = [
      "77u/aGk=", "w6k=", "8J+YgA==", "//8=", "QR==", "YWJj\r\nZGVm", "w6k", "!!!"
    ]
    for (const s of utf8B64Strings) {
      add("base64.decodeStringError", JSON.stringify(s), s, errRes(B64.decodeString(s)))
    }
    const utf8HexStrings = [
      "efbbbf6869", "c3a9", "f09f9880", "ffff", "c328", "e282", "f09f98", "c0af", "6869", "abc", "zz"
    ]
    for (const s of utf8HexStrings) {
      add("hex.decodeStringError", JSON.stringify(s), s, errRes(Hex.decodeString(s)))
    }
    for (const s of ["", "hi", "hé", "😀", "a\u0000b", "\uFEFFhi", "hello?world+foo/bar=baz", "日本語テスト"]) {
      add("string.encodeAll", JSON.stringify(s), s, {
        base64: B64.encode(s),
        unpadded: B64.encodeUnpadded(s),
        url: B64U.encode(s),
        urlPadded: B64U.encodePadded(s),
        hex: Hex.encode(s)
      })
    }

    // ---- YAML
    const yamlDocs = [
      "a: 1\nb: [x, y]\n", "- 1\n- two\n- 3.5\n- true\n- null\n- ~\n", "key: 'single'\nother: \"double\\n\"\n",
      "nested:\n  a:\n    b: c\n  list:\n    - x\n    - y: 1\n", "text: |\n  line1\n  line2\n", "folded: >\n  a\n  b\n\n  c\n",
      "anchors:\n  base: &b {x: 1}\n  copy: *b\n", "empty:\n", "", "# only comment\n", "num: 0x1F\noct: 0o17\nexp: 1e3\n",
      "bools: [yes, no, on, off, True, FALSE]\n", "date: 2024-01-15\n", "quoted: '123'\n", "a: b: c\n", "- [1, [2, [3]]]\n",
      "{a: 1, b: {c: [d]}}\n", "key with spaces: v\n", "\"quoted key\": 1\n", "multi: \"a\n  b\"\n", "a:\n- 1\n- 2\n",
      "inf: .inf\nnan: .nan\nneg: -.inf\n", "s: 'it''s'\n", "tab:\t1\n", "a: [1, 2\n", "a: 1\na: 2\n", "? complex\n: value\n",
      "---\na: 1\n", "a: 1 # comment\n", "list:\n  -\n    a: 1\n", "x: !!str 123\n", "big: 12345678901234567890\n",
      // multi-line quoted scalars
      "k: \"a\n\n  b\n\n\n  c\"", "k: \"a\\\n   b\"", "k: \"a  \n   b  \"", "k: 'a\n  b''c\n\n  d'", "- \"x\n  y\"\n- z",
      "\"top\n line\"", "\"top\nline\"", "k: \"a\nb\"", "k: \"a\n  b\" # c\nz: 1", "k: \"a # x\n  b\"", "k: \"a\n  b",
      "k: \"a\\tb\n  \\tc\"", "- 'p\n  q'\n",
      // compact nested sequences, aliases and merges
      "- - a\n  - b\n", "-   - a\n    - b\n", "- - a\n  b: 1\n", "a: &x [1, 2]\nb: *x\nc: [*x, *x]\n",
      "base: &b\n  x: 1\nderived:\n  <<: *b\n  y: 2\n"
    ]
    for (const doc of yamlDocs) add("yaml.parse", JSON.stringify(doc), doc, res(Yaml.parse(doc)))
    for (const doc of ["a: 1\n---\nb: 2\n", "---\n- x\n...\n---\ny\n", "", "a: 1\n"]) {
      add("yaml.parseAll", JSON.stringify(doc), doc, res(Yaml.parseAll(doc)))
    }
    const yamlValues = [
      { a: 1, b: ["x", "y"] }, [1, "two", 3.5, true, null], "plain", "with: colon", "yes", "123", "", " lead", "multi\nline",
      { nested: { deep: { deeper: [1, { k: "v" }] } } }, [], {}, [[1, 2], [3]], { "key with space": 1, "#hash": 2 }, "it's",
      'quote"d', 0, -1.5, 1e21, "null", "~", "- dash", { list: [] }, "tab\there", "é😀"
    ]
    for (const v of yamlValues) add("yaml.stringify", JSON.stringify(v), v, res(Yaml.stringify(v)))

    // ---- TOML
    const tomlDocs = [
      "a = 1\n[b]\nc = 'x'\n", "title = \"TOML\"\n[owner]\nname = \"Tom\"\n", "arr = [1, 2, 3]\nnested = [[1], [\"a\"]]\n",
      "[[items]]\nid = 1\n[[items]]\nid = 2\n", "inline = { x = 1, y = { z = 2 } }\n", "s = '''\nmulti\nline'''\n",
      "s = \"\"\"\nbasic\\\n  cont\"\"\"\n", "f = 3.14\ne = 5e+22\ni = +17\nn = -0\n", "hex = 0xDEAD_BEEF\noct = 0o755\nbin = 0b1101\n",
      "b = true\nc = false\n", "\"quoted key\" = 1\na.b.c = 2\n", "", "# comment only\n", "a = 1\na = 2\n", "a = \n",
      "[t]\nx = 1\n[t]\ny = 2\n", "inf = inf\nnan = nan\n", "u = \"\\u00e9\\t\"\n", "bad = 'unterminated\n", "[a.b]\nc = 1\n[a]\nd = 2\n",
      "x = 1_000\n", "key = \"value\" # trailing\n", "arr = [\n  1,\n  2,\n]\n"
    ]
    for (const doc of tomlDocs) add("toml.parse", JSON.stringify(doc), doc, res(Toml.parse(doc)))

    // ---- INI, JSON5, JSONC
    const iniDocs = ["[s]\nk=v\n", "a=1\n[b]\nc = d e \n", "; comment\n# other\nk=v\n", "[x]\n[y]\nk=\n", "novalue\n", "k=v=w\n", "", "[s]\nk=1\n[s]\nj=2\n",
      // Effect 4.2.0: a section replaces a scalar or array of the same name
      "a=1\n[a]\nb=2\n", "a[]=1\n[a]\nb=2\n", "[x]\ny=1\n[x.y]\nz=2\n", "[p.q]\nr=1\n[p]\nq=2\n"]
    for (const doc of iniDocs) add("ini.parse", JSON.stringify(doc), doc, tryIt(() => Ini.parse(doc)))
    const json5Docs = [
      "{a:1,}", "[1,2,]", "{'s': 'single'}", "// c\n{a: /* b */ 1}", "0x1F", "+1", ".5", "5.", "Infinity", "NaN", "'\\x41'",
      "{a: 'line\\\ncont'}", "{\"a\": [1, {b: null}]}", "{a 1}", "", "[1 2]"
    ]
    for (const doc of json5Docs) add("json5.parse", JSON.stringify(doc), doc, res(Json5.parse(doc)))
    const jsoncDocs = ["{\"a\":1 // c\n}", "/* x */ [1, 2]", "{\"a\": 1,}", "[1,]", "// only", "{\"a\": \"// not a comment\"}", "{\"a\":1}/*", "{a:1}"]
    for (const doc of jsoncDocs) add("jsonc.parse", JSON.stringify(doc), doc, res(Jsonc.parse(doc)))

    // ---- CSV / NDJSON through Effect's channels
    const runChannel = async (chunks, channel) => {
      const exit = await Effect.runPromiseExit(S.fromIterable(chunks).pipe(S.pipeThroughChannel(channel), S.runCollect))
      return Exit.isSuccess(exit) ? Array.from(exit.value) : { raised: true }
    }
    const csvDocs = [
      "a,b\n\"x,y\",2\n", "a,b,c\n1,2,3", "\"q\"\"uote\",x\n", "a\r\nb\r\n", "\n\na\n\n", ",,\n", "\"multi\nline\",z\n", "a,\"b\n",
      "a;b;c\n", "x\"y,z\n", "\"a\" ,b\n", "", "single", "a,b\n1\n1,2,3\n", " a , b \n", "\"\"\n", "a,b\r\n1,2\r\n"
    ]
    for (const doc of csvDocs) {
      add("csv.decode", JSON.stringify(doc), doc, await runChannel([doc], Csv.decodeString()))
    }
    for (const rows of [[["a", "b"], ["x,y", "2"]], [["q\"uote", "line\nbreak"]], [[""], ["", ""]], [[" lead", "trail "]], [["semi;colon"]]]) {
      add("csv.encode", JSON.stringify(rows), rows, (await runChannel(rows, Csv.encodeString())).join(""))
    }
    const ndDocs = ["{\"a\":1}\n[2]\n", "1\n2\n3", "\n\n{\"x\":true}\n\n", "{bad}\n", "\"s\"\r\nnull\r\n", "", "  {\"a\": 1}  \n"]
    for (const doc of ndDocs) {
      add("ndjson.decode", JSON.stringify(doc), doc, await runChannel([doc], Nd.decodeString()))
    }
    for (const vals of [[{ a: 1 }, [2], "s", null], [], [{ nested: { x: [1, 2] } }]]) {
      add("ndjson.encode", JSON.stringify(vals), vals, (await runChannel(vals, Nd.encodeString())).join(""))
    }

    // ---- SSE
    const sseStreams = [
      "event: x\ndata: 1\ndata: 2\nid: 7\n\nretry: 50\n\n", "data: hello\n\n", "data:no-space\n\n", ": comment\ndata: a\n\n",
      "data: a\r\n\r\ndata: b\r\rdata: c\n\n", "id: 1\nevent: e\n\n", "data\n\n", "data: x\n", "retry: abc\n\nretry: 10\n\n",
      "id: a\u0000b\ndata: x\n\n", "event: only\ndata:\n\n", "data:  two spaces\n\n", "unknown: f\ndata: y\n\n",
      "data: 1\n\ndata: 2\nid\n\ndata: 3\n\n"
    ]
    const sseJson = (e) => e._tag === "Retry"
      ? { retry: D.toMillis(e.duration), lastEventId: e.lastEventId ?? null }
      : { event: e.event, id: e.id ?? null, data: e.data }
    for (const s of sseStreams) {
      for (const size of [0, 1, 3]) {
        const events = []
        const parser = Sse.makeParser((e) => events.push(sseJson(e)))
        const chunks = size === 0 ? [s] : s.match(new RegExp(`[\\s\\S]{1,${size}}`, "g")) ?? []
        for (const c of chunks) parser.feed(c)
        add("sse.parse", `${JSON.stringify(s)}|${size}`, [s, size], events)
      }
    }
    const sseEvents = [
      { event: "message", id: undefined, data: "hello" }, { event: "x", id: "7", data: "1\n2" }, { event: "message", id: undefined, data: "" },
      { event: "e", id: "", data: "a\r\nb" }
    ]
    for (const e of sseEvents) {
      add("sse.encode", JSON.stringify(e), { event: e.event, id: e.id ?? null, data: e.data },
        Sse.encoder.write({ _tag: "Event", event: e.event, id: e.id, data: e.data }))
    }
    for (const ms of [0, 50, 1500]) {
      add("sse.encodeRetry", String(ms), ms, Sse.encoder.write(new Sse.Retry({ duration: D.millis(ms) })))
    }

    // ---- XML
    const xmlEventJson = (e) => {
      switch (e._tag) {
        case "Declaration":
          return { _tag: "Declaration", version: e.version, encoding: e.encoding ?? null, standalone: e.standalone ?? null }
        case "Doctype":
          return { _tag: "Doctype", name: e.name, publicId: e.publicId ?? null, systemId: e.systemId ?? null }
        case "StartElement":
          return { _tag: "StartElement", name: e.name, attributes: e.attributes }
        case "EndElement":
          return { _tag: "EndElement", name: e.name }
        case "Text":
          return { _tag: "Text", text: e.text }
        case "Comment":
          return { _tag: "Comment", text: e.text }
        case "ProcessingInstruction":
          return { _tag: "ProcessingInstruction", target: e.target, data: e.data }
        default:
          return e
      }
    }
    const xmlDocs = [
      "<a/>",
      "<a></a>",
      "<root a=\"1\" b='two'>hello</root>",
      "<r>&amp;&lt;&gt;&quot;&apos;&#65;&#x42;&#x1F600;</r>",
      "<r>a<![CDATA[<b>&c</b>]]>d</r>",
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?><root><!-- hi --><?pi val?><x/></root>",
      "<?xml version=\"1.0\" standalone=\"yes\"?><r/>",
      "<r><a/><b x=\"1\">t</b><c/></r>",
      "<日本語 属性=\"値\">テキスト😀</日本語>",
      "<r a=\"x&amp;y\" b=\"1&lt;2\"/>",
      "<r>  spaces  \n  lines  </r>",
      "<!-- leading --><r/><!-- trailing -->",
      "<unclosed>",
      "<a></b>",
      "<a x=\"1\" x=\"2\"/>",
      "<a x=\"a<b\"/>",
      "<r>&unknown;</r>",
      "<r>a&b</r>",
      "<r><!-- bad -- comment --></r>",
      "<r>]]>bad</r>",
      ""
    ]
    for (const doc of xmlDocs) {
      const evs = await runChannel([doc], Xml.decodeString())
      add("xml.decode", JSON.stringify(doc), doc, Array.isArray(evs) ? evs.map(xmlEventJson) : evs)
    }
    const xmlEncodeCases = [
      [{ _tag: "StartElement", name: "a", attributes: {} }, { _tag: "EndElement", name: "a" }],
      [{ _tag: "StartElement", name: "root", attributes: { x: "1", y: "a&b<c>\"d" } }, { _tag: "Text", text: "hi <there> & all" }, { _tag: "EndElement", name: "root" }],
      [{ _tag: "Declaration", version: "1.0", encoding: "UTF-8", standalone: null }, { _tag: "StartElement", name: "doc", attributes: {} }, { _tag: "Comment", text: " note " }, { _tag: "ProcessingInstruction", target: "pi", data: "k=v" }, { _tag: "EndElement", name: "doc" }],
      [{ _tag: "StartElement", name: "p", attributes: {} }, { _tag: "StartElement", name: "b", attributes: {} }, { _tag: "Text", text: "bold" }, { _tag: "EndElement", name: "b" }, { _tag: "EndElement", name: "p" }]
    ]
    for (const evs of xmlEncodeCases) {
      const effEvs = evs.map((e) => {
        if (e._tag === "Declaration") {
          const d = { _tag: "Declaration", version: e.version }
          if (e.encoding !== null) d.encoding = e.encoding
          if (e.standalone !== null) d.standalone = e.standalone
          return d
        }
        return e
      })
      const encoded = await runChannel(effEvs, Xml.encodeString())
      add("xml.encode", JSON.stringify(evs), evs, Array.isArray(encoded) ? encoded.join("") : encoded)
    }

    return out
  }
}