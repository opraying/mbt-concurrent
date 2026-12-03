///|
fn snake(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      buf.write_char('_')
      buf.write_char((c.to_int() + 32).unsafe_to_char())
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
fn rec(
  pairs : ArrayView[(String, @Sql.SqlValue)],
) -> Array[(String, @Sql.SqlValue)] {
  pairs.to_owned()
}

///|
fn oracle_fragments() -> Array[(String, @Sql.Fragment)] {
  let s = @Sql.sql
  [
    (
      "basic",
      s(["SELECT * FROM ", " WHERE id = ", " AND name = ", ""], [
        @Sql.identifier("users"),
        1,
        "a",
      ]),
    ),
    ("in_list", s(["SELECT * FROM t WHERE id IN ", ""], [@Sql.in_([1, 2, 3])])),
    (
      "in_empty",
      s(["SELECT * FROM t WHERE id IN ", ""], [@Sql.in_(([] : Array[Int32]))]),
    ),
    (
      "not_in_empty",
      s(["SELECT * FROM t WHERE id NOT IN ", ""], [
        @Sql.in_(([] : Array[Int32])),
      ]),
    ),
    (
      "in_empty_comment",
      s(["SELECT * FROM t -- IN\nWHERE x = ", ""], [
        @Sql.in_(([] : Array[Int32])),
      ]),
    ),
    (
      "in_column",
      s(["SELECT * FROM t WHERE ", ""], [@Sql.in_column("id", [1, 2])]),
    ),
    (
      "in_column_empty",
      s(["SELECT * FROM t WHERE ", ""], [
        @Sql.in_column("id", ([] : Array[Int32])),
      ]),
    ),
    (
      "insert_one",
      s(["INSERT INTO ", " ", ""], [
        @Sql.identifier("users"),
        @Sql.insert([rec([("name", Text("a")), ("age", Int(1))])]),
      ]),
    ),
    (
      "insert_many",
      s(["INSERT INTO users ", ""], [
        @Sql.insert([
          rec([("name", Text("a")), ("age", Int(1))]),
          rec([("name", Text("b")), ("age", Int(2))]),
        ]),
      ]),
    ),
    (
      "insert_returning",
      s(["INSERT INTO users ", ""], [
        @Sql.insert([rec([("name", Text("a"))])]).returning("*"),
      ]),
    ),
    (
      "insert_returning_fragment",
      s(["INSERT INTO users ", ""], [
        @Sql.insert([rec([("name", Text("a"))])]).returning_fragment(
          s(["", ", ", " AS seven"], [@Sql.identifier("id"), 7]),
        ),
      ]),
    ),
    (
      "update_single",
      s(["UPDATE users SET ", " WHERE id = ", ""], [
        @Sql.update([("id", Int(1)), ("name", Text("a")), ("age", Int(2))], omit=[
          "id",
        ]),
        1,
      ]),
    ),
    (
      "update_returning",
      s(["UPDATE users SET ", " WHERE id = ", ""], [
        @Sql.update([("name", Text("a"))]).returning("*"),
        9,
      ]),
    ),
    (
      "update_values",
      s(
        ["UPDATE users SET name = data.name FROM ", " WHERE users.id = data.id"],
        [
          @Sql.update_values(
            [
              rec([("id", Int(1)), ("name", Text("a"))]),
              rec([("id", Int(2)), ("name", Text("b"))]),
            ],
            "data",
          ),
        ],
      ),
    ),
    (
      "update_values_returning",
      s(
        ["UPDATE users SET name = data.name FROM ", " WHERE users.id = data.id"],
        [
          @Sql.update_values(
            [rec([("id", Int(1)), ("name", Text("a"))])],
            "data",
          ).returning("*"),
        ],
      ),
    ),
    (
      "and_or",
      s(["SELECT * FROM t WHERE ", ""], [
        @Sql.and_([
          s(["a = ", ""], [1]),
          @Sql.literal("b IS NULL"),
          @Sql.or_([s(["c = ", ""], [2]), s(["d = ", ""], [3])]),
        ]),
      ]),
    ),
    ("and_empty", s(["SELECT * FROM t WHERE ", ""], [@Sql.and_([])])),
    (
      "and_single",
      s(["SELECT * FROM t WHERE ", ""], [@Sql.and_([s(["a = ", ""], [1])])]),
    ),
    (
      "csv_prefix",
      s(["SELECT * FROM t ", ""], [
        @Sql.csv(
          [@Sql.literal("a"), s(["", " DESC"], [@Sql.identifier("b")])],
          prefix="ORDER BY",
        ),
      ]),
    ),
    (
      "csv_empty",
      s(["SELECT * FROM t ", ""], [@Sql.csv([], prefix="ORDER BY")]),
    ),
    (
      "csv_plain",
      s(["SELECT ", " FROM t"], [
        @Sql.csv([@Sql.literal("a"), @Sql.literal("b")]),
      ]),
    ),
    (
      "join_custom",
      s(["SELECT * FROM t WHERE ", ""], [
        @Sql.join(" XOR ", add_parens=false, fallback="TRUE")([
          s(["a = ", ""], [1]),
          s(["b = ", ""], [2]),
        ]),
      ]),
    ),
    ("ident_escape", s(["SELECT * FROM ", ""], [@Sql.identifier("my.ta\"ble")])),
    (
      "ident_camel",
      s(["SELECT ", " FROM ", " WHERE ", " = ", ""], [
        @Sql.identifier("userName"),
        @Sql.identifier("userTable"),
        @Sql.identifier("userId"),
        5,
      ]),
    ),
    (
      "insert_camel",
      s(["INSERT INTO t ", ""], [@Sql.insert([rec([("firstName", Text("x"))])])]),
    ),
    (
      "unsafe_params",
      @Sql.literal("SELECT * FROM t WHERE a = $1 OR a = ?", params=[Int(5)]),
    ),
    ("literal_frag", s(["SELECT ", ", ", ""], [@Sql.literal("NOW()"), 1])),
    (
      "null_param",
      s(["SELECT ", ", ", ", ", ""], [@Sql.SqlValue::Null, true, 1.5]),
    ),
  ]
}

///|
test "Statement compilers match Effect v4 (pg, sqlite, mysql, transforms)" {
  let compilers = [
    ("pg", @Sql.Compiler::pg()),
    ("sqlite", @Sql.Compiler::sqlite()),
    ("mysql", @Sql.Compiler::mysql()),
    ("pg_snake", @Sql.Compiler::pg(transform=snake, transform_json=false)),
    ("sqlite_snake", @Sql.Compiler::sqlite(transform=snake)),
  ]
  let oracle = compile_oracle()
  let mut checked = 0
  for entry in compilers {
    let (name, compiler) = entry
    for case_ in oracle_fragments() {
      let key = name + "/" + case_.0
      guard oracle.get(key) is Some((want_sql, want_params, want_nt)) else {
        fail("missing oracle case " + key)
      }
      let (got_sql, got_params) = compiler.compile(case_.1)
      let (got_nt, _) = compiler.compile(case_.1, without_transform=true)
      assert_eq(key + ": " + got_sql, key + ": " + want_sql)
      assert_eq(
        key + ": " + Json::array(got_params.map(p => p.to_json())).stringify(),
        key + ": " + want_params,
      )
      assert_eq(key + ": " + got_nt, key + ": " + want_nt)
      checked += 1
    }
  }
  assert_eq(checked, oracle.length())
}
