///|
// Wave 4 audit: the streaming CSV and NDJSON decoders give Effect's results
// (the whole-document fixture of scripts/oracle/suites/encoding.mjs) however
// the input is split into chunks.

///|
fn oenc_chunks(doc : String, size : Int32) -> Array[String] {
  let out : Array[String] = []
  let mut i = 0
  while i < doc.length() {
    let mut end = if i + size < doc.length() { i + size } else { doc.length() }
    // Never split a surrogate pair.
    if end < doc.length() &&
      doc.code_unit_at(end - 1).to_int() >= 0xD800 &&
      doc.code_unit_at(end - 1).to_int() <= 0xDBFF {
      end = end + 1
    }
    out.push(doc.exact_view(start=i, end~).to_owned())
    i = end
  }
  out
}

///|
async test "oracle: streaming Csv and Ndjson decoders match Effect under every chunking" {
  guard @json.parse(oracle_encoding_fixture) is Object(top) &&
    top.get("cases") is Some(Array(cases)) else {
    fail("encoding oracle: malformed fixture")
  }
  let failures : Array[String] = []
  let mut checked = 0
  for case in cases {
    guard case is Object(c) &&
      c.get("op") is Some(String(op)) &&
      c.get("in") is Some(String(doc)) &&
      c.get("out") is Some(expected) else {
      continue
    }
    if op != "csv.decode" && op != "ndjson.decode" {
      continue
    }
    for size in [1, 2, 3, 7] {
      let chunks = oenc_chunks(doc, size)
      let actual : Json = if op == "csv.decode" {
        let source : @Stream.Stream[String, @Encoding.CsvError] = @Stream.Stream::from_array(
          chunks,
        )
        match @Encoding.Csv::decode_stream_string(source).run_collect() {
          Success(rows) =>
            Json::array(rows.map(row => Json::array(row.map(Json::string))))
          _ => { "raised": true }
        }
      } else {
        let source : @Stream.Stream[String, @Encoding.NdjsonError] = @Stream.Stream::from_array(
          chunks,
        )
        match
          source
          .pipe_through_channel(@Encoding.Ndjson::decode_string())
          .run_collect() {
          Success(values) => Json::array(values)
          _ => { "raised": true }
        }
      }
      checked += 1
      if oracle_canon(actual) != expected {
        failures.push(
          "\{op} \{doc.escape()} size=\{size}: effect=\{expected.stringify()} ours=\{actual.stringify()}",
        )
      }
    }
  }
  assert_true(checked > 0)
  if failures.length() > 0 {
    fail(failures.join("\n"))
  }
}
