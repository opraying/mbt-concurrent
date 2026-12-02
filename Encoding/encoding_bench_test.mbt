///|
/// ~1 MB JSON document: an array of records with strings, numbers and nesting.
fn bench_json_doc(count : Int32) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i in 0..<count {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(
      "{\"id\":\{i},\"name\":\"user-\{i} \\u00e9\\n\",\"score\":\{i}.25,\"active\":true,\"tags\":[\"a\",\"bb\",\"ccc\"],\"meta\":{\"x\":null,\"y\":[1,2,3]}}",
    )
  }
  sb.write_char(']')
  sb.to_string()
}

///|
fn bench_yaml_doc(count : Int32) -> String {
  let sb = StringBuilder()
  for i in 0..<count {
    sb.write_string(
      "- id: \{i}\n  name: user-\{i}\n  score: \{i}.25\n  active: true\n  tags: [a, bb, ccc]\n  meta:\n    x: null\n    y:\n      - 1\n      - 2\n",
    )
  }
  sb.to_string()
}

///|
priv struct BenchRecord {
  id : Int32
  name : String
  score : Double
  active : Bool
  tags : Array[String]
}

///|
fn bench_record_schema() -> @Schema.Schema[BenchRecord] {
  @Schema.Schema::struct5(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("score", @Schema.Schema::number()),
    @Schema.Field::required("active", @Schema.Schema::bool()),
    @Schema.Field::required(
      "tags",
      @Schema.Schema::array(@Schema.Schema::string()),
    ),
    build=(id, name, score, active, tags) => { id, name, score, active, tags, },
    deconstruct=r => (r.id, r.name, r.score, r.active, r.tags),
  )
}

///|
test "bench Json parse+stringify ~1MB (core @json)" (it : @bench.T) {
  let doc = bench_json_doc(8_000)
  it.bench(name="json parse \{doc.length()} chars", fn() {
    it.keep(@json.parse(doc) catch { _ => panic() })
  })
  let value = @json.parse(doc) catch { _ => panic() }
  it.bench(name="json stringify", fn() { it.keep(value.stringify()) })
}

///|
test "bench Jsonc/Json5 parse ~1MB" (it : @bench.T) {
  let doc = bench_json_doc(8_000)
  it.bench(name="jsonc parse", fn() {
    it.keep(@Encoding.Jsonc::parse(doc) catch { _ => panic() })
  })
  it.bench(name="json5 parse", fn() {
    it.keep(@Encoding.Json5::parse(doc) catch { _ => panic() })
  })
}

///|
test "bench Yaml parse+stringify (~1MB)" (it : @bench.T) {
  let doc = bench_yaml_doc(8_000)
  it.bench(name="yaml parse \{doc.length()} chars", fn() {
    it.keep(@Encoding.Yaml::parse(doc) catch { _ => panic() })
  })
  let value = @Encoding.Yaml::parse(doc) catch { _ => panic() }
  it.bench(name="yaml stringify", fn() {
    it.keep(@Encoding.Yaml::stringify(value) catch { _ => panic() })
  })
}

///|
test "bench Base64 encode+decode 1MB" (it : @bench.T) {
  let bytes = Bytes::makei(1 << 20, i => (i * 31 % 256).to_byte())
  let text = @Encoding.Base64::encode(bytes)
  it.bench(name="base64 encode 1MiB", fn() {
    it.keep(@Encoding.Base64::encode(bytes))
  })
  it.bench(name="base64 decode 1MiB", fn() {
    it.keep(@Encoding.Base64::decode(text) catch { _ => panic() })
  })
  let hex = @Encoding.Hex::encode(bytes)
  it.bench(name="hex decode 1MiB", fn() {
    it.keep(@Encoding.Hex::decode(hex) catch { _ => panic() })
  })
}

///|
test "bench Schema decode 10k records" (it : @bench.T) {
  let schema = @Schema.Schema::array(bench_record_schema())
  let doc = @json.parse(bench_json_doc(10_000)) catch { _ => panic() }
  it.bench(name="schema decode 10k", fn() {
    it.keep(schema.decode(doc) catch { _ => panic() })
  })
  let decoded = schema.decode(doc) catch { _ => panic() }
  it.bench(name="schema encode 10k", fn() {
    it.keep(schema.encode(decoded) catch { _ => panic() })
  })
  // Every record invalid: exercises issue/path building.
  let bad = @json.parse(
    bench_json_doc(10_000).replace_all(
      old="\"active\":true",
      new="\"active\":1",
    ),
  ) catch {
    _ => panic()
  }
  it.bench(name="schema decode 10k all-invalid (errors=All)", fn() {
    it.keep(schema.decode_result(bad))
  })
}
