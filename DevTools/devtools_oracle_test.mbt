// Effect parity for the devtools wire codec: every case of the `devtools`
// oracle suite (scripts/oracle/suites/devtools.mjs) was decoded and re-encoded
// by Effect 4.1.7's `Schema.toCodecJson(DevToolsSchema.Request / Response)`;
// ours must accept and reject the same inputs and re-encode byte for byte.

///|
test "oracle: devtools wire codec matches Effect byte for byte" {
  oracle_check("devtools", oracle_devtools_fixture, oracle_devtools_allowlist, (
    op,
    input,
  ) => {
    match op {
      "request.roundtrip" =>
        Json::string(@DevTools.Request::from_json(input).encode())
      "response.roundtrip" =>
        Json::string(@DevTools.Response::from_json(input).encode())
      _ => fail("unknown op \{op}")
    }
  })
}
