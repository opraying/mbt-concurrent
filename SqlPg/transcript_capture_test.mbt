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
