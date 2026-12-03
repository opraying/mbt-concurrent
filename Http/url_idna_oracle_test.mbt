///|
// Oracle tests for domain_to_ascii; the data lives in
// url_idna_oracle_data_test.mbt.

///|
test "domain_to_ascii matches Node url.domainToASCII over WPT and UTS #46 inputs" {
  assert_true(idna_node_rows.length() > 6000)
  for row in idna_node_rows {
    let (input, expected) = row
    assert_eq(@Http.domain_to_ascii(input), expected, msg=input.escape())
  }
}

///|
test "domain_to_ascii differs from Node only where Node goes beyond domain to ASCII" {
  for row in idna_node_divergent_rows {
    let (input, expected, node, reason) = row
    assert_true(expected != node, msg=input.escape())
    assert_true(
      ["question", "joiner_bidi", "ipv4"].contains(reason),
      msg=input.escape(),
    )
    assert_eq(@Http.domain_to_ascii(input), expected, msg=input.escape())
  }
}

///|
test "Url::from_string matches WPT urltestdata for IDNA, IPv4 and userinfo hosts" {
  assert_true(whatwg_url_host_rows.length() > 80)
  for row in whatwg_url_host_rows {
    let (input, expected) = row
    let got = Some(@Http.Url::from_string(input).to_string()) catch {
      _ => None
    }
    assert_eq(got, expected, msg=input.escape())
  }
}

///|
test "Url hosts that end in a number are parsed as IPv4" {
  let href = (s : String) => {
    Some(@Http.Url::from_string(s).to_string()) catch {
      _ => None
    }
  }
  assert_eq(href("http://0x7f.1/"), Some("http://127.0.0.1/"))
  assert_eq(href("http://0300.0250.0.01/"), Some("http://192.168.0.1/"))
  assert_eq(href("http://4294967295/"), Some("http://255.255.255.255/"))
  assert_eq(href("http://3232235521."), Some("http://192.168.0.1/"))
  assert_eq(href("http://4294967296/"), None)
  assert_eq(href("http://256.0.0.1/"), None)
  assert_eq(href("http://1.2.3.4.5/"), None)
  assert_eq(href("http://a.0x/"), None)
  assert_eq(href("http://a.09/"), None)
  // not a number: an ordinary domain; non-special schemes are opaque
  assert_eq(href("http://a.0x1g/"), Some("http://a.0x1g/"))
  assert_eq(href("foo://0x7f.1/"), Some("foo://0x7f.1/"))
}

///|
test "domain_to_ascii with check_bidi follows UTS #46 IdnaTestV2" {
  assert_true(idna_uts46_bidi_rows.length() > 900)
  for row in idna_uts46_bidi_rows {
    let (input, expected) = row
    assert_eq(
      @Http.domain_to_ascii(input, check_bidi=true),
      expected,
      msg=input.escape(),
    )
  }
}
