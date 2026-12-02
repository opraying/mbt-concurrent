///|
fn fuzz_query_char_gen() -> @Testing.Gen[Char] {
  let pool : Array[Char] = [
    'a', 'b', 'z', '0', '9', '-', '_', '.', '~', '*', ' ', '+', '&', '=', '%', '?',
    '#', '/', ':', '@', '!', '\'', '(', ')', ';', ',',
  ]
  @Testing.Gen::one_of(pool[:])
}

///|
fn fuzz_cookie_name_gen() -> @Testing.Gen[String] {
  let name_chars : Array[Char] = [
    'a', 'b', 'c', 'x', 'Z', '0', '1', '9', '-', '_', '.', '~', '!', '$', '&', '\'',
    '*', '+', '^', '`', '|',
  ]
  @Testing.Gen::non_empty_array_of(
    @Testing.Gen::one_of(name_chars[:]),
    max_len=12,
  ).map(chars => String::from_array(chars[:]))
}

///|
fn fuzz_cookie_value_gen() -> @Testing.Gen[String] {
  let val_chars : Array[Char] = [
    'a', 'b', 'Z', '0', '9', ' ', '=', ';', ',', '"', '%', '+', '/', ':', '@', '?',
    '#', '&', '-', '_', '.', '~', '!', '*',
  ]
  @Testing.Gen::string_of(@Testing.Gen::one_of(val_chars[:]), max_len=24)
}

///|
fn fuzz_multipart_boundary_gen() -> @Testing.Gen[String] {
  let bchars : Array[Char] = ['a', 'b', 'c', 'x', '0', '1', '9', '-', '_']
  @Testing.Gen::non_empty_array_of(@Testing.Gen::one_of(bchars[:]), max_len=10).map(chars => {
      String::from_array(chars[:])
    },
  )
}

///|
fn fuzz_parse_multipart_chunked(
  boundary : String,
  wire : Bytes,
  chunk_size : Int32,
) -> (
  Array[(String, String?, String, Bytes)],
  Array[@Http.MultipartParseError],
  Bool,
) {
  let out : Array[(String, String?, String, Bytes)] = []
  let errors : Array[@Http.MultipartParseError] = []
  let done : Ref[Bool] = { val: false, }
  let headers = @Http.Headers::from_input(
    [("content-type", "multipart/form-data; boundary=\{boundary}")][:],
  )
  let parser = @Http.MultipartParser::make(
    headers~,
    on_field=(info, bytes) => {
      out.push((info.name, info.filename, info.content_type, bytes))
    },
    on_file=info => {
      let buf : Array[Byte] = []
      fn(chunk : Bytes?) {
        match chunk {
          Some(c) =>
            for b in c {
              buf.push(b)
            }
          None =>
            out.push(
              (
                info.name,
                info.filename,
                info.content_type,
                Bytes::from_array(buf[:]),
              ),
            )
        }
      }
    },
    on_error=err => errors.push(err),
    on_done=() => done.val = true,
  )
  let n = wire.length()
  let mut i = 0
  while i < n {
    let end = if i + chunk_size < n { i + chunk_size } else { n }
    parser.write(wire[i:end])
    i = end
  }
  parser.end()
  (out, errors, done.val)
}

///|
test "Http/fuzz UrlParams from_string/to_string roundtrip (200 runs)" {
  let pair_gen = @Testing.Gen::zip(
    @Testing.Gen::string_of(fuzz_query_char_gen(), max_len=12),
    @Testing.Gen::string_of(fuzz_query_char_gen(), max_len=16),
  )
  let pairs_gen = @Testing.Gen::array_of(pair_gen, max_len=10)
  let report = @Testing.check(
    pairs_gen,
    pairs => {
      let original = @Http.UrlParams::make(pairs[:])
      let encoded = @Http.UrlParams::to_string(original)
      let decoded = @Http.UrlParams::from_string(encoded)
      let decoded_with_q = @Http.UrlParams::from_string("?" + encoded)
      decoded == original && decoded_with_q == original
    },
    runs=200,
    seed=0x51A0_0001UL,
  )
  assert_true(report.is_passed())
}

///|
test "Http/fuzz UrlParams::redact_url and Url::from_string never panic on arbitrary strings (200 runs)" {
  let url_char_pool : Array[Char] = [
    'a', 'h', 't', 'p', 's', '0', '9', ':', '/', '\\', '@', '?', '#', '&', '=', '%',
    '+', '[', ']', '.', '-', '_', ' ', '\t', '\r', '\n', ';', '!',
  ]
  let url_gen = @Testing.Gen::string_of(
    @Testing.Gen::one_of(url_char_pool[:]),
    max_len=48,
  )
  let report = @Testing.check(
    url_gen,
    raw => {
      let redacted = @Http.UrlParams::redact_url(raw)
      let custom_redacted = @Http.UrlParams::redact_url(
        raw,
        names=["sig", "token", "a"][:],
      )
      // Also exercise UrlParams::from_string and Url::from_string on arbitrary input.
      let parsed_params = @Http.UrlParams::from_string(raw)
      let _ = @Http.UrlParams::to_string(parsed_params)
      let _ : @Http.Url? = Some(@Http.Url::from_string(raw)) catch { _ => None }
      redacted.length() >= 0 && custom_redacted.length() >= 0
    },
    runs=200,
    seed=0x51A0_0002UL,
  )
  assert_true(report.is_passed())
}

///|
test "Http/fuzz Cookies set/serialize/parse roundtrip and malformed input safety (200 runs)" {
  let same_site_gen : @Testing.Gen[@Http.SameSite?] = @Testing.Gen::one_of(
    [
      None,
      Some(@Http.SameSite::Lax),
      Some(@Http.SameSite::Strict),
      Some(@Http.SameSite::NoRestriction),
    ][:],
  )
  let priority_gen : @Testing.Gen[@Http.CookiePriority?] = @Testing.Gen::one_of(
    [
      None,
      Some(@Http.CookiePriority::Low),
      Some(@Http.CookiePriority::Medium),
      Some(@Http.CookiePriority::High),
    ][:],
  )
  let flags_gen = @Testing.Gen::zip3(
    @Testing.Gen::bool(),
    @Testing.Gen::bool(),
    @Testing.Gen::bool(),
  )
  let entry_gen = @Testing.Gen::zip3(
    @Testing.Gen::zip(fuzz_cookie_name_gen(), fuzz_cookie_value_gen()),
    @Testing.Gen::zip(same_site_gen, priority_gen),
    @Testing.Gen::zip(flags_gen, @Testing.Gen::int_between(0, 3600)),
  )
  let list_gen = @Testing.Gen::array_of(entry_gen, max_len=6)
  let report = @Testing.check(
    list_gen,
    entries => {
      let mut jar = @Http.Cookies::empty()
      for item in entries {
        let (
          (name, value),
          (same_site, priority),
          ((http_only, secure, partitioned), max_age_s),
        ) = item
        let opts = @Http.CookieOptions::new(
          path="/api",
          domain="example.com",
          max_age=@Concurrent.Duration::seconds(max_age_s.to_int64()),
          http_only~,
          secure~,
          partitioned~,
          same_site?,
          priority?,
        )
        let next_opt : @Http.Cookies? = Some(jar.set(name, value, options=opts)) catch {
          _ => None
        }
        match next_opt {
          Some(next) => jar = next
          None => return false
        }
      }
      let headers_opt : Array[String]? = Some(jar.to_set_cookie_headers()) catch {
        _ => None
      }
      let headers = match headers_opt {
        Some(h) => h
        None => return false
      }
      let parsed = @Http.Cookies::from_set_cookie(headers[:])
      if parsed.size() != jar.size() {
        return false
      }
      for orig in jar.to_array() {
        match parsed.get(orig.name) {
          Some(got) =>
            if got.value != orig.value || got.options != orig.options {
              return false
            }
          None => return false
        }
      }
      // Also verify Cookie request header roundtrip for all stored names/values.
      let req_hdr = jar.to_cookie_header()
      let req_map = @Http.Cookies::parse_header(req_hdr)
      for orig in jar.to_array() {
        if req_map.get(orig.name) != Some(orig.value) {
          return false
        }
      }
      true
    },
    runs=200,
    seed=0x51A0_0003UL,
  )
  assert_true(report.is_passed())

  // Arbitrary malformed cookie headers must never panic.
  let raw_report = @Testing.check(
    @Testing.Gen::ascii_string(max_len=64),
    raw => {
      let _ = @Http.Cookie::parse_set_cookie(raw)
      let _ = @Http.Cookies::parse_header(raw)
      true
    },
    runs=150,
    seed=0x51A0_0004UL,
  )
  assert_true(raw_report.is_passed())
}

///|
test "Http/fuzz MultipartParser chunk-split invariance across 1/2/3/5-byte chunks with boundary prefixes (180 runs)" {
  let fragment_choice = @Testing.Gen::int_between(0, 7)
  let part_gen = @Testing.Gen::zip3(
    fuzz_cookie_name_gen(),
    @Testing.Gen::bool(),
    @Testing.Gen::array_of(
      @Testing.Gen::zip(fragment_choice, @Testing.Gen::ascii_string(max_len=10)),
      max_len=6,
    ),
  )
  let case_gen = @Testing.Gen::zip(
    fuzz_multipart_boundary_gen(),
    @Testing.Gen::non_empty_array_of(part_gen, max_len=4),
  )
  let report = @Testing.check(
    case_gen,
    input => {
      let (boundary, parts_spec) = input
      let mut form = @Http.FormData::empty()
      let expected : Array[(String, String?, String, Bytes)] = []
      for i = 0; i < parts_spec.length(); i = i + 1 {
        let (name, is_file, frags) = parts_spec[i]
        let sb = StringBuilder()
        for f in frags {
          let (kind, extra) = f
          match kind {
            0 => sb.write_string("\r\n--")
            1 => sb.write_string("--\{boundary}")
            2 => sb.write_string("\r\n--\{boundary}X")
            3 => sb.write_string("\r\n--\{boundary}--Y")
            4 => sb.write_string("\r\n--\{boundary}\r")
            5 => sb.write_string("\r\n")
            6 => sb.write_string("--")
            _ => ()
          }
          sb.write_string(extra)
        }
        let text = sb.to_string()
        let payload_bytes = @utf8.encode(text)
        if is_file {
          let filename = "file_\{i}.bin"
          form = form.append_file(
            name,
            filename,
            payload_bytes,
            content_type="application/octet-stream",
          )
          expected.push(
            (name, Some(filename), "application/octet-stream", payload_bytes),
          )
        } else {
          form = form.append_field(name, text)
          expected.push((name, None, "text/plain", payload_bytes))
        }
      }
      let (_, wire) = form.encode(boundary~)
      let chunk_sizes : Array[Int32] = [wire.length() + 1, 1, 2, 3, 5]
      for sz in chunk_sizes {
        let (parsed, errs, is_done) = fuzz_parse_multipart_chunked(
          boundary, wire, sz,
        )
        if !errs.is_empty() || !is_done || parsed != expected {
          return false
        }
      }
      true
    },
    runs=180,
    seed=0x51A0_0005UL,
  )
  assert_true(report.is_passed())
}

///|
test "Http/fuzz FindMyWay route registration and lookup never panic or hang (150 runs)" {
  let route_chars : Array[Char] = [
    '/', 'a', 'b', ':', '*', '(', ')', '[', ']', '{', '}', '0', '9', ',', '?', '+',
    '-', '\\', '^', '$', '|', '.', ';', '%',
  ]
  let pat_gen = @Testing.Gen::zip(
    @Testing.Gen::string_of(@Testing.Gen::one_of(route_chars[:]), max_len=28),
    @Testing.Gen::string_of(@Testing.Gen::one_of(route_chars[:]), max_len=28),
  )
  let report = @Testing.check(
    pat_gen,
    pair => {
      let (pattern, url) = pair
      let router : @Http.FindMyWay[Int32] = @Http.FindMyWay::make()
      let _ : Unit? = Some(router.on(Get, "/" + pattern, 1)) catch { _ => None }
      let _ = router.find(Get, "/" + url)
      true
    },
    runs=150,
    seed=0x51A0_0006UL,
  )
  assert_true(report.is_passed())
}
