///|
async test "capture transcript" {
  guard @env.get_env_vars().get("MBT_PG_CAPTURE") is Some(_) else { return }
  let conn = match
    @SqlPg.PgConnection::connect(
      transcript_config(),
      random=@Crypto.SecureRandom::deterministic(seed=1UL),
    ) {
    Success(c) => c
    Failure(e) => fail("connect: \{e}")
    _ => fail("connect")
  }
  let log = transcript_scenario(conn)
  println("LOG:" + log.map(s => s.escape()).join("\n"))
}

///|
/// Captures the COPY transcript through a recording proxy listening on
/// MBT_PG_CAPTURE_COPY_PORT.
async test "capture COPY transcript" {
  guard @env.get_env_vars().get("MBT_PG_CAPTURE_COPY_PORT") is Some(port) else {
    return
  }
  let conn = match
    @SqlPg.PgConnection::connect(
      { ..transcript_config(), port: @string.parse_int(port), },
      random=@Crypto.SecureRandom::deterministic(seed=1UL),
    ) {
    Success(c) => c
    Failure(e) => fail("connect: \{e}")
    _ => fail("connect")
  }
  let log = copy_transcript_scenario(conn)
  println("COPYLOG:" + log.map(s => s.escape()).join("\u{1}"))
}
