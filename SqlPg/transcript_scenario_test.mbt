///|
/// The configuration of the captured transcript (the server was postgres:17 with
/// password "test"; host and port are irrelevant on replay).
fn transcript_config() -> @SqlPg.PgConfig raise {
  {
    ..@SqlPg.PgConfig::from_url(
      "postgres://postgres:test@127.0.0.1:55433/postgres?sslmode=disable",
    ),
    stream_batch_rows: 2,
  }
}

///|
/// The scripted session whose bytes are captured (live) and replayed (hermetic).
async fn transcript_scenario(conn : @SqlPg.PgConnection) -> Array[String] {
  let log : Array[String] = []
  let show = (o : @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError]) => {
    match o {
      Success(r) =>
        log.push(
          "\{r.command} \{r.rows_affected} [" +
          r.rows.map(row => row.to_string()).join(", ") +
          "]",
        )
      Failure(e) =>
        log.push(
          "error \{e.reason().tag()} \{e.reason().info().code.unwrap_or("")}",
        )
      _ => log.push("other")
    }
  }
  show(
    conn.execute("SELECT $1::int4 + 1 AS n, $2::text AS t", [
      Int(41L),
      Text("x"),
    ]),
  )
  show(conn.execute("SELECT $1::int4 + 1 AS n, $2::text AS t", [Int(1L), Null]))
  show(conn.execute("SELECT * FROM mbt_missing_table", []))
  show(
    conn.execute(
      "SET application_name = 'mbt'; SELECT 1 AS one",
      [],
      prepared=false,
    ),
  )
  match conn.stream("SELECT g FROM generate_series(1, 5) g", []).run_collect() {
    Success(rows) =>
      log.push("stream [" + rows.map(row => row.to_string()).join(", ") + "]")
    _ => log.push("stream failed")
  }
  show(
    conn.execute(
      "SELECT '{1,NULL}'::int4[] AS a, '\\xff'::bytea AS b, 2.5::numeric AS c, '2024-01-02'::date AS d",
      [],
    ),
  )
  show(
    conn.execute("INSERT INTO mbt_missing_table VALUES (1)", [], prepared=false),
  )
  log.push("tx \{conn.transaction_status().to_int()}")
  conn.close()
  log
}
