///|
/// Deterministic xorshift64* PRNG for the hostile-input fuzz harness.
priv struct HostileRng {
  mut state : UInt64
}

///|
fn HostileRng::new(seed : UInt64) -> HostileRng {
  { state: if seed == 0UL { 0x9E3779B97F4A7C15UL } else { seed }, }
}

///|
fn HostileRng::next(self : HostileRng) -> UInt64 {
  let mut x = self.state
  x = x ^ (x >> 12)
  x = x ^ (x << 25)
  x = x ^ (x >> 27)
  self.state = x
  x * 0x2545F4914F6CDD1DUL
}

///|
fn HostileRng::below(self : HostileRng, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    (self.next() >> 33).to_int() % n
  }
}

///|
let hostile_alphabet : Array[Char] = [
  '[', ']', '{', '}', '"', '\'', ':', ',', '\n', '\r', '\t', '\\', '#', '-', '?',
  '&', '*', '!', '|', '>', '<', '%', '@', '/', '=', '.', '0', '9', 'x', '~', ' ',
  '\u{0}', '\u{1F680}', '\u{FFFF}', 'e', '+', ';', '$', '(', ')', 'a', 'u', 'n',
  't', 'f',
]

///|
/// Apply one random structural mutation to `chars` (in place).
fn hostile_mutate_chars(rng : HostileRng, chars : Array[Char]) -> Unit {
  let n = chars.length()
  match rng.below(7) {
    0 =>
      if n > 0 {
        chars[rng.below(n)] = hostile_alphabet[rng.below(
            hostile_alphabet.length(),
          )]
      }
    1 =>
      chars.insert(
        rng.below(n + 1),
        hostile_alphabet[rng.below(hostile_alphabet.length())],
      )
    2 =>
      if n > 0 {
        let start = rng.below(n)
        let len = rng.below(n - start) + 1
        for _ in 0..<len {
          chars.remove(start) |> ignore
        }
      }
    3 =>
      if n > 0 {
        // duplicate a slice somewhere else (grows nesting / repeats tokens)
        let start = rng.below(n)
        let len = {
          let l = rng.below(n - start) + 1
          if l > 64 {
            64
          } else {
            l
          }
        }
        let slice = chars[start:start + len].to_owned()
        let at = rng.below(chars.length() + 1)
        for i, c in slice {
          chars.insert(at + i, c)
        }
      }
    4 =>
      if n > 0 {
        let cut = rng.below(n)
        while chars.length() > cut {
          chars.pop() |> ignore
        }
      }
    5 =>
      if n > 1 {
        let i = rng.below(n)
        let j = rng.below(n)
        let t = chars[i]
        chars[i] = chars[j]
        chars[j] = t
      }
    _ => {
      // random short garbage
      let at = rng.below(n + 1)
      for i in 0..<rng.below(6) {
        chars.insert(at + i, Int32::unsafe_to_char(rng.below(0x80)))
      }
    }
  }
}

///|
/// Produce `count` mutated variants of `samples` (1-4 mutations each), plus
/// some fully random strings.
fn hostile_text_cases(
  samples : Array[String],
  seed : UInt64,
  count : Int32,
) -> Array[String] {
  let rng = HostileRng::new(seed)
  let out : Array[String] = []
  for s in samples {
    out.push(s)
  }
  for i in 0..<count {
    if i % 10 == 9 {
      let sb = StringBuilder()
      for _ in 0..<rng.below(48) {
        sb.write_char(hostile_alphabet[rng.below(hostile_alphabet.length())])
      }
      out.push(sb.to_string())
      continue
    }
    let chars : Array[Char] = samples[rng.below(samples.length())]
      .iter()
      .collect()
    for _ in 0..<(rng.below(4) + 1) {
      hostile_mutate_chars(rng, chars)
    }
    out.push(String::from_array(chars))
  }
  out
}

///|
/// Produce `count` byte-level mutations of `samples`.
fn hostile_byte_cases(
  samples : Array[Bytes],
  seed : UInt64,
  count : Int32,
) -> Array[Bytes] {
  let rng = HostileRng::new(seed)
  let out : Array[Bytes] = []
  for s in samples {
    out.push(s)
  }
  for _ in 0..<count {
    let buf = samples[rng.below(samples.length())].to_array()
    for _ in 0..<(rng.below(4) + 1) {
      let n = buf.length()
      match rng.below(5) {
        0 =>
          if n > 0 {
            let i = rng.below(n)
            buf[i] = buf[i] ^ (1 << rng.below(8)).to_byte()
          }
        1 => if n > 0 { buf[rng.below(n)] = rng.below(256).to_byte() }
        2 =>
          if n > 0 {
            let cut = rng.below(n)
            while buf.length() > cut {
              buf.pop() |> ignore
            }
          }
        3 => buf.insert(rng.below(n + 1), rng.below(256).to_byte())
        _ =>
          if n > 0 {
            // set a little-endian 16/32-bit field to an extreme value
            let i = rng.below(n)
            let v = if rng.below(2) == 0 { b'\xff' } else { b'\x00' }
            for k in 0..<4 {
              if i + k < buf.length() {
                buf[i + k] = v
              }
            }
          }
      }
    }
    out.push(Bytes::from_array(buf))
  }
  out
}

///|
/// Run `f`, swallowing any raised error: the harness only checks that
/// hostile input never crashes, aborts or overflows the stack.
fn hostile_run(f : () -> Unit raise) -> Unit {
  f() catch {
    _ => ()
  }
}

///|
fn hostile_repeat(s : String, n : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<n {
    sb.write_string(s)
  }
  sb.to_string()
}

///|
test "Hostile input: mutated Json5/Jsonc/Yaml/Toml/Ini/Xml documents never crash" {
  let json_like = [
    "{\"a\": [1, 2.5e3, -0, true, null, \"s\\u00e9\\n\"], \"b\": {\"c\": {}}}", "// c\n{a: 'x', b: [0x1F, +Infinity, NaN, .5,], /* d */ \"e\": \"\\\n\"}",
    "[[[[]]], {\"k\": [{}]}]",
  ]
  for s in hostile_text_cases(json_like, 101UL, 1500) {
    hostile_run(fn() raise { @Encoding.Json5::parse(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Jsonc::parse(s) |> ignore })
    hostile_run(fn() raise {
      @Encoding.Jsonc::parse(s, allow_trailing_commas=true) |> ignore
    })
  }
  let yaml = [
    "a: 1\nb:\n  - x\n  - y: [1, {z: 2}]\n  - |\n    lit\n    text\nc: &an {k: v}\nd: *an\n",
    "%YAML 1.2\n---\n- !!str 1\n- >-\n  folded\n  text\n- \"q\\x41\\u263A\"\n- 'it''s'\n...\n",
    "base: &b\n  x: 1\nderived:\n  <<: *b\n  y: [a, b, {c: d}]\nlist:\n- - - deep\n",
  ]
  for s in hostile_text_cases(yaml, 202UL, 2000) {
    hostile_run(fn() raise { @Encoding.Yaml::parse_all(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Yaml::parse(s) |> ignore })
  }
  let toml = [
    "title = \"x\"\n[a.b]\nc = [1, 2, [3]]\nd = { e = 1, f.g = 'h' }\n[[arr]]\nk = 1979-05-27T07:32:00Z\n",
    "s = \"\"\"\nmulti\\\n  line\"\"\"\nl = '''raw'''\nn = 0xDEAD_BEEF\nf = 6.626e-34\ni = inf\n",
  ]
  for s in hostile_text_cases(toml, 303UL, 1500) {
    hostile_run(fn() raise { @Encoding.Toml::parse(s) |> ignore })
  }
  let ini = [
    "; c\n[sec.sub]\nkey = \"v\"\narr[] = 1\narr[] = 2\n[other]\nx=y\n",
  ]
  for s in hostile_text_cases(ini, 404UL, 800) {
    @Encoding.Ini::parse(s) |> ignore
  }
  let xml = [
    "<?xml version=\"1.0\"?><!DOCTYPE r SYSTEM \"x\"><r a=\"1\" b='&amp;'><c>t&#x41;&#65;</c><!-- k --><![CDATA[<x>]]><?pi d?></r>",
    "<a><b><c/></b><d e=\"f\">g</d></a>",
  ]
  for s in hostile_text_cases(xml, 505UL, 1500) {
    hostile_run(fn() raise { @Encoding.Xml::parse_events(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Xml::parse_document(s) |> ignore })
  }
}

///|
test "Hostile input: mutated Csv/Ndjson/JsonArray/Sse/Base64/Hex never crash" {
  let csv = ["a,b,c\r\n1,\"x,\"\"y\"\"\",3\n\"multi\nline\",,\n"]
  for s in hostile_text_cases(csv, 606UL, 1000) {
    hostile_run(fn() raise { @Encoding.Csv::parse_rows(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Csv::parse_objects(s) |> ignore })
  }
  let nd = ["{\"a\":1}\n[1,2]\n\"s\"\n", "[{\"a\":[1,{\"b\":[]}]},2,\"x\"]"]
  for s in hostile_text_cases(nd, 707UL, 1000) {
    hostile_run(fn() raise { @Encoding.Ndjson::parse_all(s) |> ignore })
    hostile_run(fn() raise { @Encoding.JsonArray::parse_string(s) |> ignore })
    hostile_run(fn() raise {
      @Encoding.JsonArray::parse_string(s, pointer="/0/a") |> ignore
    })
  }
  let sse = [
    "event: e\nid: 1\ndata: a\ndata: b\nretry: 100\n\n: comment\r\ndata:x\r\n\r\n",
  ]
  for s in hostile_text_cases(sse, 808UL, 1000) {
    let p = @Encoding.Sse::make_parser(_ => (), max_event_size=256)
    p.feed(s) |> ignore
    hostile_run(fn() raise {
      @Encoding.Sse::event_from_json(@json.parse(s)) |> ignore
    })
  }
  let b64 = ["aGVsbG8gd29ybGQ=", "AAEC/w==", "_-8", "48656c6c6f"]
  for s in hostile_text_cases(b64, 909UL, 1000) {
    hostile_run(fn() raise { @Encoding.Base64::decode(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Base64::decode_lenient(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Base64::decode_string(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Base64Url::decode(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Hex::decode(s) |> ignore })
    hostile_run(fn() raise { @Encoding.Hex::decode_string(s) |> ignore })
  }
}

///|
test "Hostile input: mutated Tar/Zip/SchemaBinary bytes never crash" {
  let tar = @Encoding.Tar::encode_bytes(
    [
      @Encoding.Tar::directory("d"),
      @Encoding.Tar::file_string("d/a.txt", "hello"),
      @Encoding.Tar::file_string(hostile_repeat("long/", 30) + "p.txt", "pax"),
      @Encoding.Tar::symlink("l", "d/a.txt"),
    ][:],
  )
  for b in hostile_byte_cases([tar], 1001UL, 600) {
    hostile_run(fn() raise { @Encoding.Tar::decode_bytes(b) |> ignore })
  }
  let zip = @Encoding.Zip::encode_bytes(
    [
      @Encoding.Zip::directory("d/"),
      @Encoding.Zip::file_string(
        "d/a.txt",
        hostile_repeat("abc", 50),
        zip_method=Deflate,
      ),
      @Encoding.Zip::file_string("b.txt", "stored", zip_method=Store),
    ][:],
  )
  for b in hostile_byte_cases([zip], 1002UL, 800) {
    hostile_run(fn() raise { @Encoding.Zip::decode_bytes(b) |> ignore })
  }
  let schema = @Schema.Schema::tuple2(
    @Schema.Schema::array(@Schema.Schema::string()),
    @Schema.Schema::nullable(@Schema.Schema::record(@Schema.Schema::double())),
  )
  let codec = @Encoding.SchemaBinary::to_codec(schema)
  let strict = @Encoding.SchemaBinary::to_codec_strict(schema)
  let positional = @Encoding.SchemaBinary::to_codec(schema, fingerprint=true)
  let sample = (["a", "bc", "🚀"], Some(Map([("k", 1.5), ("z", -2.0)])))
  let wire = [codec.encode(sample), positional.encode(sample)]
  for b in hostile_byte_cases(wire, 1003UL, 1500) {
    hostile_run(fn() raise { codec.decode(b) |> ignore })
    hostile_run(fn() raise { strict.decode(b) |> ignore })
    hostile_run(fn() raise { positional.decode(b) |> ignore })
    let p = @Encoding.SchemaBinary::parser(schema, max_frame_size=4096)
    hostile_run(fn() raise {
      p.feed(b) |> ignore
      p.end()
    })
  }
}

///|
/// Assert that `f` raises (any error) rather than crashing or succeeding.
fn hostile_must_fail(label : String, f : () -> Unit raise) -> Unit raise {
  let failed = try {
    f()
    false
  } catch {
    _ => true
  }
  if !failed {
    fail("\{label}: expected an error for hostile deep nesting")
  }
}

///|
test "Hostile input: 100k-deep nesting returns an error instead of overflowing" {
  let n = 100_000
  let arr = hostile_repeat("[", n)
  let obj = hostile_repeat("{\"a\":", n)
  let closed = hostile_repeat("[", n) + hostile_repeat("]", n)
  for doc in [arr, obj, closed] {
    hostile_must_fail("Json5", fn() raise {
      @Encoding.Json5::parse(doc) |> ignore
    })
    hostile_must_fail("Jsonc", fn() raise {
      @Encoding.Jsonc::parse(doc) |> ignore
    })
    hostile_must_fail("Yaml flow", fn() raise {
      @Encoding.Yaml::parse(doc) |> ignore
    })
    hostile_must_fail("Yaml flow (all)", fn() raise {
      @Encoding.Yaml::parse_all(doc) |> ignore
    })
    hostile_must_fail("Toml array", fn() raise {
      @Encoding.Toml::parse("a = " + doc) |> ignore
    })
    hostile_must_fail("Ndjson", fn() raise {
      @Encoding.Ndjson::parse_all(doc) |> ignore
    })
    hostile_must_fail("JsonArray", fn() raise {
      @Encoding.JsonArray::parse_string("[" + doc + "]") |> ignore
    })
    hostile_must_fail("JsonArray pointer", fn() raise {
      @Encoding.JsonArray::parse_string(doc, pointer="/0/0") |> ignore
    })
  }
  hostile_must_fail("Yaml dashes", fn() raise {
    @Encoding.Yaml::parse(hostile_repeat("- ", n) + "x") |> ignore
  })
  hostile_must_fail("Yaml flow map", fn() raise {
    @Encoding.Yaml::parse(hostile_repeat("{a: ", n)) |> ignore
  })
  hostile_must_fail("Yaml keys", fn() raise {
    @Encoding.Yaml::parse(hostile_repeat("a: ", n) + "x") |> ignore
  })
  hostile_must_fail("Toml inline table", fn() raise {
    @Encoding.Toml::parse("a = " + hostile_repeat("{k = ", n)) |> ignore
  })
  hostile_must_fail("Toml dotted key", fn() raise {
    @Encoding.Toml::parse(hostile_repeat("a.", n) + "z = 1") |> ignore
  })
  hostile_must_fail("Toml table header", fn() raise {
    @Encoding.Toml::parse("[" + hostile_repeat("a.", n) + "z]\nk = 1") |> ignore
  })
  hostile_must_fail("Xml", fn() raise {
    @Encoding.Xml::parse_document(hostile_repeat("<a>", n)) |> ignore
  })
  hostile_must_fail("Xml events", fn() raise {
    @Encoding.Xml::parse_events(
      hostile_repeat("<a>", n) + hostile_repeat("</a>", n),
    )
    |> ignore
  })
  // Ini has no error channel: a deep dotted section must still terminate.
  @Encoding.Ini::parse("[" + hostile_repeat("a.", n) + "z]\nk = 1\n") |> ignore
  // Indentation-based YAML nesting (2000 levels, ~2 MB of input).
  let sb = StringBuilder()
  for i in 0..<2000 {
    sb.write_string(hostile_repeat(" ", i))
    sb.write_string("k:\n")
  }
  let yaml_block = sb.to_string()
  hostile_must_fail("Yaml block", fn() raise {
    @Encoding.Yaml::parse(yaml_block) |> ignore
  })
}

///|
test "Hostile input: nesting at the default max_depth parses without overflowing" {
  let d = @Encoding.ENCODING_DEFAULT_MAX_DEPTH
  let arr = hostile_repeat("[", d) + "1" + hostile_repeat("]", d)
  let obj = hostile_repeat("{\"a\":", d) + "1" + hostile_repeat("}", d)
  let flow_map = hostile_repeat("{a: ", d) + "1" + hostile_repeat("}", d)
  assert_true(@Encoding.Json5::parse(arr) is Array(_))
  assert_true(@Encoding.Json5::parse(obj) is Object(_))
  assert_true(@Encoding.Jsonc::parse(arr) is Array(_))
  assert_true(@Encoding.Jsonc::parse(obj) is Object(_))
  assert_true(@Encoding.Yaml::parse(arr) is Array(_))
  assert_true(@Encoding.Yaml::parse(flow_map) is Object(_))
  assert_true(@Encoding.Yaml::parse(hostile_repeat("- ", d) + "x") is Array(_))
  assert_true(@Encoding.Toml::parse("a = " + arr) is Object(_))
  assert_true(
    @Encoding.Toml::parse(
      "a = " +
      hostile_repeat("{k = ", d - 1) +
      "{}" +
      hostile_repeat("}", d - 1),
    )
    is Object(_),
  )
  // Block nesting at the limit, and the printer's matching limit.
  let sb = StringBuilder()
  for i in 0..<(d - 1) {
    sb.write_string(hostile_repeat(" ", i))
    sb.write_string("k:\n")
  }
  sb.write_string(hostile_repeat(" ", d - 1))
  sb.write_string("k: 1\n")
  let block = @Encoding.Yaml::parse(sb.to_string())
  assert_true(block is Object(_))
  assert_eq(@Encoding.Yaml::parse(@Encoding.Yaml::stringify(block)), block)
  // One level more fails, and a smaller explicit max_depth is honoured.
  let deeper = "[" + arr + "]"
  hostile_must_fail("Json5 d+1", fn() raise {
    @Encoding.Json5::parse(deeper) |> ignore
  })
  hostile_must_fail("Jsonc d+1", fn() raise {
    @Encoding.Jsonc::parse(deeper) |> ignore
  })
  hostile_must_fail("Yaml d+1", fn() raise {
    @Encoding.Yaml::parse(deeper) |> ignore
  })
  hostile_must_fail("Toml d+1", fn() raise {
    @Encoding.Toml::parse("a = " + deeper) |> ignore
  })
  hostile_must_fail("Json5 max_depth=3", fn() raise {
    @Encoding.Json5::parse("[[[[1]]]]", max_depth=3) |> ignore
  })
  hostile_must_fail("Jsonc max_depth=3", fn() raise {
    @Encoding.Jsonc::parse("[[[[1]]]]", max_depth=3) |> ignore
  })
  hostile_must_fail("Yaml max_depth=3", fn() raise {
    @Encoding.Yaml::parse("a:\n  b:\n    c:\n      d: 1\n", max_depth=3)
    |> ignore
  })
  hostile_must_fail("Toml max_depth=3", fn() raise {
    @Encoding.Toml::parse("a = [[[[1]]]]", max_depth=3) |> ignore
  })
  assert_true(@Encoding.Json5::parse("[[[1]]]", max_depth=3) is Array(_))
  // XML: Effect's default of 1024 nested elements.
  let xml = hostile_repeat("<a>", 1024) + hostile_repeat("</a>", 1024)
  let node = @Encoding.Xml::parse_document(xml)
  assert_eq(
    @Encoding.Xml::parse_document(@Encoding.Xml::stringify_node(node)),
    node,
  )
  hostile_must_fail("Xml 1025", fn() raise {
    @Encoding.Xml::parse_document("<b>" + xml + "</b>") |> ignore
  })
}

///|
test "Hostile input: JSON-based decoders bound nesting at their default depth" {
  // Ndjson and JsonArray use ENCODING_DEFAULT_MAX_DEPTH (1000, as in Effect).
  let d = @Encoding.ENCODING_DEFAULT_MAX_DEPTH
  let ok = hostile_repeat("[", d) + hostile_repeat("]", d)
  let deep = hostile_repeat("[", d + 1) + hostile_repeat("]", d + 1)
  assert_eq(@Encoding.Ndjson::parse_all(ok).length(), 1)
  hostile_must_fail("Ndjson d+1", fn() raise {
    @Encoding.Ndjson::parse_all(deep) |> ignore
  })
  assert_eq(@Encoding.JsonArray::parse_string("[" + ok + "]").length(), 1)
  hostile_must_fail("JsonArray d+1", fn() raise {
    @Encoding.JsonArray::parse_string("[" + deep + "]") |> ignore
  })
  // Schema's JSON string decoding keeps its own 256-level bound.
  let schema_ok = hostile_repeat("[", 256) + hostile_repeat("]", 256)
  let schema_deep = hostile_repeat("[", 257) + hostile_repeat("]", 257)
  let schema = @Schema.Schema::json()
  assert_true(schema.decode_json_string(schema_ok) is Array(_))
  hostile_must_fail("Schema.decode_json_string 257", fn() raise {
    schema.decode_json_string(schema_deep) |> ignore
  })
}

///|
/// Overwrite the little-endian u32 at `at` in `buf`.
fn hostile_put_u32(buf : Array[Byte], at : Int32, v : Int32) -> Unit {
  buf[at] = (v & 0xff).to_byte()
  buf[at + 1] = ((v >> 8) & 0xff).to_byte()
  buf[at + 2] = ((v >> 16) & 0xff).to_byte()
  buf[at + 3] = ((v >> 24) & 0xff).to_byte()
}

///|
test "Hostile input: Zip::decode_bytes rejects a declared bomb under the default limits" {
  // A tiny archive whose headers claim a ~2 GiB uncompressed entry: the
  // default 256 MiB limit must reject it before inflating anything.
  let zip = @Encoding.Zip::encode_bytes(
    [@Encoding.Zip::file_string("bomb.bin", "x", zip_method=Store)][:],
  )
  let buf = zip.to_array()
  for i in 0..<(buf.length() - 4) {
    if buf[i] == b'P' && buf[i + 1] == b'K' {
      if buf[i + 2] == b'\x03' && buf[i + 3] == b'\x04' {
        hostile_put_u32(buf, i + 22, 0x7fff_fff0)
      } else if buf[i + 2] == b'\x01' && buf[i + 3] == b'\x02' {
        hostile_put_u32(buf, i + 24, 0x7fff_fff0)
      }
    }
  }
  let kind = try {
    @Encoding.Zip::decode_bytes(Bytes::from_array(buf)) |> ignore
    None
  } catch {
    e => Some(e.kind())
  }
  assert_eq(kind, Some(@Encoding.ZipErrorKind::LimitExceeded))
  assert_eq(@Encoding.ZIP_DEFAULT_MAX_SIZE, 256 * 1024 * 1024)
}
