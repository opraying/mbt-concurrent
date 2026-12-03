///|
/// The scripted COPY session whose bytes are captured (live) and replayed (hermetic):
/// COPY FROM STDIN with split chunks, a failing source (CopyFail), COPY TO STDOUT, a
/// COPY TO on a non-COPY statement, raw text values and a pipelined batch.
async fn copy_transcript_scenario(conn : @SqlPg.PgConnection) -> Array[String] {
  let log : Array[String] = []
  let outcome = (label : String, o : @Concurrent.Outcome[String, @Sql.SqlError]) => {
    match o {
      Success(s) => log.push(label + " " + s)
      Failure(e) =>
        log.push(
          label +
          " error \{e.reason().tag()} \{e.reason().info().code.unwrap_or("")}",
        )
      _ => log.push(label + " other")
    }
  }
  outcome(
    "create",
    conn
    .execute(
      "CREATE TEMP TABLE mbt_copy_t (id int, name text)",
      [],
      prepared=false,
    )
    .map(r => r.command),
  )
  outcome(
    "copy_from",
    conn
    .copy_from(
      "COPY mbt_copy_t FROM STDIN",
      @Stream.Stream::from_arrays([
        [b"1\tal", b"pha\n"],
        [@SqlPg.encode_copy_text_row([Int(2L), Null])],
      ]),
    )
    .map(n => n.to_string()),
  )
  let failing : @Stream.Stream[Bytes, @Sql.SqlError] = @Stream.Stream::succeed(
    b"3\tc\n",
  ).concat(@Stream.Stream::fail(@Sql.SqlError::unknown("source failed")))
  outcome(
    "copy_fail",
    conn
    .copy_from("COPY mbt_copy_t FROM STDIN", failing)
    .map(n => n.to_string()),
  )
  outcome(
    "copy_to",
    conn
    .copy_to("COPY mbt_copy_t TO STDOUT")
    .run_collect()
    .map(lines => lines.map(l => @utf8.decode_lossy(l).escape()).join(",")),
  )
  outcome(
    "copy_to_select",
    conn.copy_to("SELECT 1").run_collect().map(l => l.length().to_string()),
  )
  outcome(
    "text_values",
    conn
    .query_text_values("SELECT id, name FROM mbt_copy_t WHERE id = $1", [
      Int(2L),
    ])
    .map(r => @debug.to_string(r.values)),
  )
  outcome(
    "batch",
    conn
    .execute_batch([
      ("INSERT INTO mbt_copy_t VALUES ($1, $2)", [Int(5L), Text("e")]),
      ("SELECT count(*) AS n FROM mbt_copy_t", []),
    ])
    .map(rs => rs.map(r => "\{r.command}:\{r.rows_affected}").join(",")),
  )
  log.push("tx \{conn.transaction_status().to_int()}")
  conn.close()
  log
}

///|
async test "replays the captured postgres:17 COPY session byte for byte" {
  let steps = captured_copy_transcript()
  let log = with_fake_server(
    server => {
      for i, step in steps {
        let bytes = hex_to_bytes(step.1)
        if step.0 == 'S' {
          server.send(bytes)
        } else {
          let got = server.read_exact(bytes.length())
          if got != bytes {
            fail("client bytes differ from the capture at step \{i}")
          }
        }
      }
      assert_true(server.client_closed())
    },
    transport => {
      let conn = match
        @SqlPg.PgConnection::connect(
          transcript_config(),
          transport~,
          random=@Crypto.SecureRandom::deterministic(seed=1UL),
        ) {
        Success(c) => c
        Failure(e) => fail("connect: \{e}")
        _ => fail("connect")
      }
      copy_transcript_scenario(conn)
    },
  )
  assert_eq(log, captured_copy_log())
}
