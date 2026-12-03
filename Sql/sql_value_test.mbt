///|
test "date and timestamp helpers round-trip (proleptic Gregorian, BC, offsets)" {
  assert_eq(@Sql.format_date(0), "1970-01-01")
  assert_eq(@Sql.format_date(-719528), "0001-01-01 BC")
  assert_eq(@Sql.parse_date("2000-02-29"), Some(11016))
  assert_eq(@Sql.parse_date("2001-02-29"), None)
  assert_eq(
    @Sql.format_timestamp(951782400123456L, false),
    "2000-02-29T00:00:00.123456",
  )
  assert_eq(@Sql.format_timestamp(0L, true), "1970-01-01T00:00:00Z")
  assert_eq(@Sql.parse_timestamp("1970-01-01 01:00:00+01"), Some(0L))
  assert_eq(@Sql.parse_timestamp("1970-01-01T00:00:00.5Z"), Some(500000L))
  assert_eq(@Sql.parse_time("23:59:59.999999"), Some(86399999999L))
  assert_eq(@Sql.format_time(3723000001L), "01:02:03.000001")
}

///|
test "SqlValue JSON conversions keep integers exact and bytes as base64" {
  assert_eq(@Sql.SqlValue::from_json(Json::number(3.0)), Int(3L))
  assert_eq(@Sql.SqlValue::from_json(Json::number(1.5)), Double(1.5))
  assert_eq(
    @Sql.SqlValue::Int(9007199254740993L).to_json(),
    Json::string("9007199254740993"),
  )
  assert_eq(@Sql.SqlValue::Bytes(b"\x01\x02").to_json(), Json::string("AQI="))
  assert_eq(@Sql.SqlValue::Date(0).to_json(), Json::string("1970-01-01"))
  let row = @Sql.Row::from_pairs([("a", Int(1L)), ("a", Text("dup"))])
  assert_eq(row.get("a"), Some(Text("dup")))
  assert_eq(row.to_json(), { "a": "dup" })
}

///|
test "SqlError classification follows PostgreSQL SQLSTATE classes" {
  let tag = (code : String) => {
    @Sql.classify_sql_state(Some(code), @Sql.SqlErrorInfo::make(code~)).tag()
  }
  assert_eq(
    [
      "08006", "28P01", "42501", "42P01", "23505", "23503", "40P01", "40001", "55P03",
      "57014", "XX000",
    ].map(tag),
    [
      "ConnectionError", "AuthenticationError", "AuthorizationError", "SqlSyntaxError",
      "UniqueViolation", "ConstraintError", "DeadlockError", "SerializationError",
      "LockTimeoutError", "StatementTimeoutError", "UnknownError",
    ],
  )
  assert_true(@Sql.SqlError::connection("reset").is_retryable())
  assert_false(@Sql.SqlError::unknown("x").is_retryable())
  assert_eq(
    @Sql.classify_sqlite_error(code="SQLITE_CONSTRAINT_UNIQUE").tag(),
    "UniqueViolation",
  )
}
