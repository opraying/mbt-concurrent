///|
/// Expected compiler output generated from Effect v4.1.7 (effect/sql Statement,
/// @effect/sql-pg and @effect/sql-mysql2 compilers): key -> (sql, params JSON, sql without transform).
fn compile_oracle() -> Map[String, (String, String, String)] {
  Map::from_array([
    (
      "pg/basic",
      (
        "SELECT * FROM \"users\" WHERE id = $1 AND name = $2", "[1,\"a\"]", "SELECT * FROM \"users\" WHERE id = $1 AND name = $2",
      ),
    ),
    (
      "pg/in_list",
      (
        "SELECT * FROM t WHERE id IN ($1,$2,$3)", "[1,2,3]", "SELECT * FROM t WHERE id IN ($1,$2,$3)",
      ),
    ),
    (
      "pg/in_empty",
      (
        "SELECT * FROM t WHERE id = ANY('{}')", "[]", "SELECT * FROM t WHERE id = ANY('{}')",
      ),
    ),
    (
      "pg/not_in_empty",
      (
        "SELECT * FROM t WHERE id <> ALL('{}')", "[]", "SELECT * FROM t WHERE id <> ALL('{}')",
      ),
    ),
    (
      "pg/in_empty_comment",
      (
        "SELECT * FROM t -- IN\nWHERE x = ()", "[]", "SELECT * FROM t -- IN\nWHERE x = ()",
      ),
    ),
    (
      "pg/in_column",
      (
        "SELECT * FROM t WHERE \"id\" IN ($1,$2)", "[1,2]", "SELECT * FROM t WHERE \"id\" IN ($1,$2)",
      ),
    ),
    (
      "pg/in_column_empty",
      ("SELECT * FROM t WHERE 1=0", "[]", "SELECT * FROM t WHERE 1=0"),
    ),
    (
      "pg/insert_one",
      (
        "INSERT INTO \"users\" (\"name\",\"age\") VALUES ($1,$2)", "[\"a\",1]", "INSERT INTO \"users\" (\"name\",\"age\") VALUES ($1,$2)",
      ),
    ),
    (
      "pg/insert_many",
      (
        "INSERT INTO users (\"name\",\"age\") VALUES ($1,$2),($3,$4)", "[\"a\",1,\"b\",2]",
        "INSERT INTO users (\"name\",\"age\") VALUES ($1,$2),($3,$4)",
      ),
    ),
    (
      "pg/insert_returning",
      (
        "INSERT INTO users (\"name\") VALUES ($1) RETURNING *", "[\"a\"]", "INSERT INTO users (\"name\") VALUES ($1) RETURNING *",
      ),
    ),
    (
      "pg/insert_returning_fragment",
      (
        "INSERT INTO users (\"name\") VALUES ($1) RETURNING \"id\", $2 AS seven",
        "[\"a\",7]", "INSERT INTO users (\"name\") VALUES ($1) RETURNING \"id\", $2 AS seven",
      ),
    ),
    (
      "pg/update_single",
      (
        "UPDATE users SET \"name\" = $1, \"age\" = $2 WHERE id = $3", "[\"a\",2,1]",
        "UPDATE users SET \"name\" = $1, \"age\" = $2 WHERE id = $3",
      ),
    ),
    (
      "pg/update_returning",
      (
        "UPDATE users SET \"name\" = $1 RETURNING * WHERE id = $2", "[\"a\",9]",
        "UPDATE users SET \"name\" = $1 RETURNING * WHERE id = $2",
      ),
    ),
    (
      "pg/update_values",
      (
        "UPDATE users SET name = data.name FROM (values ($1,$2),($3,$4)) AS \"data\"(\"id\",\"name\") WHERE users.id = data.id",
        "[1,\"a\",2,\"b\"]", "UPDATE users SET name = data.name FROM (values ($1,$2),($3,$4)) AS \"data\"(\"id\",\"name\") WHERE users.id = data.id",
      ),
    ),
    (
      "pg/update_values_returning",
      (
        "UPDATE users SET name = data.name FROM (values ($1,$2)) AS \"data\"(\"id\",\"name\") RETURNING * WHERE users.id = data.id",
        "[1,\"a\"]", "UPDATE users SET name = data.name FROM (values ($1,$2)) AS \"data\"(\"id\",\"name\") RETURNING * WHERE users.id = data.id",
      ),
    ),
    (
      "pg/and_or",
      (
        "SELECT * FROM t WHERE (a = $1 AND b IS NULL AND (c = $2 OR d = $3))", "[1,2,3]",
        "SELECT * FROM t WHERE (a = $1 AND b IS NULL AND (c = $2 OR d = $3))",
      ),
    ),
    (
      "pg/and_empty",
      ("SELECT * FROM t WHERE 1=1", "[]", "SELECT * FROM t WHERE 1=1"),
    ),
    (
      "pg/and_single",
      ("SELECT * FROM t WHERE a = $1", "[1]", "SELECT * FROM t WHERE a = $1"),
    ),
    (
      "pg/csv_prefix",
      (
        "SELECT * FROM t ORDER BY a,\"b\" DESC", "[]", "SELECT * FROM t ORDER BY a,\"b\" DESC",
      ),
    ),
    ("pg/csv_empty", ("SELECT * FROM t ", "[]", "SELECT * FROM t ")),
    ("pg/csv_plain", ("SELECT a,b FROM t", "[]", "SELECT a,b FROM t")),
    (
      "pg/join_custom",
      (
        "SELECT * FROM t WHERE a = $1 XOR b = $2", "[1,2]", "SELECT * FROM t WHERE a = $1 XOR b = $2",
      ),
    ),
    (
      "pg/ident_escape",
      (
        "SELECT * FROM \"my\".\"ta\"\"ble\"", "[]", "SELECT * FROM \"my\".\"ta\"\"ble\"",
      ),
    ),
    (
      "pg/ident_camel",
      (
        "SELECT \"userName\" FROM \"userTable\" WHERE \"userId\" = $1", "[5]", "SELECT \"userName\" FROM \"userTable\" WHERE \"userId\" = $1",
      ),
    ),
    (
      "pg/insert_camel",
      (
        "INSERT INTO t (\"firstName\") VALUES ($1)", "[\"x\"]", "INSERT INTO t (\"firstName\") VALUES ($1)",
      ),
    ),
    (
      "pg/unsafe_params",
      (
        "SELECT * FROM t WHERE a = $1 OR a = ?", "[5]", "SELECT * FROM t WHERE a = $1 OR a = ?",
      ),
    ),
    ("pg/literal_frag", ("SELECT NOW(), $1", "[1]", "SELECT NOW(), $1")),
    (
      "pg/null_param",
      ("SELECT $1, $2, $3", "[null,true,1.5]", "SELECT $1, $2, $3"),
    ),
    (
      "sqlite/basic",
      (
        "SELECT * FROM \"users\" WHERE id = ? AND name = ?", "[1,\"a\"]", "SELECT * FROM \"users\" WHERE id = ? AND name = ?",
      ),
    ),
    (
      "sqlite/in_list",
      (
        "SELECT * FROM t WHERE id IN (?,?,?)", "[1,2,3]", "SELECT * FROM t WHERE id IN (?,?,?)",
      ),
    ),
    (
      "sqlite/in_empty",
      (
        "SELECT * FROM t WHERE id IN (SELECT NULL WHERE 1=0)", "[]", "SELECT * FROM t WHERE id IN (SELECT NULL WHERE 1=0)",
      ),
    ),
    (
      "sqlite/not_in_empty",
      (
        "SELECT * FROM t WHERE id NOT IN (SELECT NULL WHERE 1=0)", "[]", "SELECT * FROM t WHERE id NOT IN (SELECT NULL WHERE 1=0)",
      ),
    ),
    (
      "sqlite/in_empty_comment",
      (
        "SELECT * FROM t -- IN\nWHERE x = ()", "[]", "SELECT * FROM t -- IN\nWHERE x = ()",
      ),
    ),
    (
      "sqlite/in_column",
      (
        "SELECT * FROM t WHERE \"id\" IN (?,?)", "[1,2]", "SELECT * FROM t WHERE \"id\" IN (?,?)",
      ),
    ),
    (
      "sqlite/in_column_empty",
      ("SELECT * FROM t WHERE 1=0", "[]", "SELECT * FROM t WHERE 1=0"),
    ),
    (
      "sqlite/insert_one",
      (
        "INSERT INTO \"users\" (\"name\",\"age\") VALUES (?,?)", "[\"a\",1]", "INSERT INTO \"users\" (\"name\",\"age\") VALUES (?,?)",
      ),
    ),
    (
      "sqlite/insert_many",
      (
        "INSERT INTO users (\"name\",\"age\") VALUES (?,?),(?,?)", "[\"a\",1,\"b\",2]",
        "INSERT INTO users (\"name\",\"age\") VALUES (?,?),(?,?)",
      ),
    ),
    (
      "sqlite/insert_returning",
      (
        "INSERT INTO users (\"name\") VALUES (?) RETURNING *", "[\"a\"]", "INSERT INTO users (\"name\") VALUES (?) RETURNING *",
      ),
    ),
    (
      "sqlite/insert_returning_fragment",
      (
        "INSERT INTO users (\"name\") VALUES (?) RETURNING \"id\", ? AS seven", "[\"a\",7]",
        "INSERT INTO users (\"name\") VALUES (?) RETURNING \"id\", ? AS seven",
      ),
    ),
    (
      "sqlite/update_single",
      (
        "UPDATE users SET \"name\" = ?, \"age\" = ? WHERE id = ?", "[\"a\",2,1]",
        "UPDATE users SET \"name\" = ?, \"age\" = ? WHERE id = ?",
      ),
    ),
    (
      "sqlite/update_returning",
      (
        "UPDATE users SET \"name\" = ? RETURNING * WHERE id = ?", "[\"a\",9]", "UPDATE users SET \"name\" = ? RETURNING * WHERE id = ?",
      ),
    ),
    (
      "sqlite/update_values",
      (
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id", "[]",
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id",
      ),
    ),
    (
      "sqlite/update_values_returning",
      (
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id", "[]",
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id",
      ),
    ),
    (
      "sqlite/and_or",
      (
        "SELECT * FROM t WHERE (a = ? AND b IS NULL AND (c = ? OR d = ?))", "[1,2,3]",
        "SELECT * FROM t WHERE (a = ? AND b IS NULL AND (c = ? OR d = ?))",
      ),
    ),
    (
      "sqlite/and_empty",
      ("SELECT * FROM t WHERE 1=1", "[]", "SELECT * FROM t WHERE 1=1"),
    ),
    (
      "sqlite/and_single",
      ("SELECT * FROM t WHERE a = ?", "[1]", "SELECT * FROM t WHERE a = ?"),
    ),
    (
      "sqlite/csv_prefix",
      (
        "SELECT * FROM t ORDER BY a,\"b\" DESC", "[]", "SELECT * FROM t ORDER BY a,\"b\" DESC",
      ),
    ),
    ("sqlite/csv_empty", ("SELECT * FROM t ", "[]", "SELECT * FROM t ")),
    ("sqlite/csv_plain", ("SELECT a,b FROM t", "[]", "SELECT a,b FROM t")),
    (
      "sqlite/join_custom",
      (
        "SELECT * FROM t WHERE a = ? XOR b = ?", "[1,2]", "SELECT * FROM t WHERE a = ? XOR b = ?",
      ),
    ),
    (
      "sqlite/ident_escape",
      (
        "SELECT * FROM \"my\".\"ta\"\"ble\"", "[]", "SELECT * FROM \"my\".\"ta\"\"ble\"",
      ),
    ),
    (
      "sqlite/ident_camel",
      (
        "SELECT \"userName\" FROM \"userTable\" WHERE \"userId\" = ?", "[5]", "SELECT \"userName\" FROM \"userTable\" WHERE \"userId\" = ?",
      ),
    ),
    (
      "sqlite/insert_camel",
      (
        "INSERT INTO t (\"firstName\") VALUES (?)", "[\"x\"]", "INSERT INTO t (\"firstName\") VALUES (?)",
      ),
    ),
    (
      "sqlite/unsafe_params",
      (
        "SELECT * FROM t WHERE a = $1 OR a = ?", "[5]", "SELECT * FROM t WHERE a = $1 OR a = ?",
      ),
    ),
    ("sqlite/literal_frag", ("SELECT NOW(), ?", "[1]", "SELECT NOW(), ?")),
    (
      "sqlite/null_param",
      ("SELECT ?, ?, ?", "[null,true,1.5]", "SELECT ?, ?, ?"),
    ),
    (
      "mysql/basic",
      (
        "SELECT * FROM `users` WHERE id = ? AND name = ?", "[1,\"a\"]", "SELECT * FROM `users` WHERE id = ? AND name = ?",
      ),
    ),
    (
      "mysql/in_list",
      (
        "SELECT * FROM t WHERE id IN (?,?,?)", "[1,2,3]", "SELECT * FROM t WHERE id IN (?,?,?)",
      ),
    ),
    (
      "mysql/in_empty",
      (
        "SELECT * FROM t WHERE id IN (SELECT NULL WHERE 1=0)", "[]", "SELECT * FROM t WHERE id IN (SELECT NULL WHERE 1=0)",
      ),
    ),
    (
      "mysql/not_in_empty",
      (
        "SELECT * FROM t WHERE id NOT IN (SELECT NULL WHERE 1=0)", "[]", "SELECT * FROM t WHERE id NOT IN (SELECT NULL WHERE 1=0)",
      ),
    ),
    (
      "mysql/in_empty_comment",
      (
        "SELECT * FROM t -- IN\nWHERE x = ()", "[]", "SELECT * FROM t -- IN\nWHERE x = ()",
      ),
    ),
    (
      "mysql/in_column",
      (
        "SELECT * FROM t WHERE `id` IN (?,?)", "[1,2]", "SELECT * FROM t WHERE `id` IN (?,?)",
      ),
    ),
    (
      "mysql/in_column_empty",
      ("SELECT * FROM t WHERE 1=0", "[]", "SELECT * FROM t WHERE 1=0"),
    ),
    (
      "mysql/insert_one",
      (
        "INSERT INTO `users` (`name`,`age`) VALUES (?,?)", "[\"a\",1]", "INSERT INTO `users` (`name`,`age`) VALUES (?,?)",
      ),
    ),
    (
      "mysql/insert_many",
      (
        "INSERT INTO users (`name`,`age`) VALUES (?,?),(?,?)", "[\"a\",1,\"b\",2]",
        "INSERT INTO users (`name`,`age`) VALUES (?,?),(?,?)",
      ),
    ),
    (
      "mysql/insert_returning",
      (
        "INSERT INTO users (`name`) VALUES (?) RETURNING *", "[\"a\"]", "INSERT INTO users (`name`) VALUES (?) RETURNING *",
      ),
    ),
    (
      "mysql/insert_returning_fragment",
      (
        "INSERT INTO users (`name`) VALUES (?) RETURNING `id`, ? AS seven", "[\"a\",7]",
        "INSERT INTO users (`name`) VALUES (?) RETURNING `id`, ? AS seven",
      ),
    ),
    (
      "mysql/update_single",
      (
        "UPDATE users SET `name` = ?, `age` = ? WHERE id = ?", "[\"a\",2,1]", "UPDATE users SET `name` = ?, `age` = ? WHERE id = ?",
      ),
    ),
    (
      "mysql/update_returning",
      (
        "UPDATE users SET `name` = ? RETURNING * WHERE id = ?", "[\"a\",9]", "UPDATE users SET `name` = ? RETURNING * WHERE id = ?",
      ),
    ),
    (
      "mysql/update_values",
      (
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id", "[]",
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id",
      ),
    ),
    (
      "mysql/update_values_returning",
      (
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id", "[]",
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id",
      ),
    ),
    (
      "mysql/and_or",
      (
        "SELECT * FROM t WHERE (a = ? AND b IS NULL AND (c = ? OR d = ?))", "[1,2,3]",
        "SELECT * FROM t WHERE (a = ? AND b IS NULL AND (c = ? OR d = ?))",
      ),
    ),
    (
      "mysql/and_empty",
      ("SELECT * FROM t WHERE 1=1", "[]", "SELECT * FROM t WHERE 1=1"),
    ),
    (
      "mysql/and_single",
      ("SELECT * FROM t WHERE a = ?", "[1]", "SELECT * FROM t WHERE a = ?"),
    ),
    (
      "mysql/csv_prefix",
      (
        "SELECT * FROM t ORDER BY a,`b` DESC", "[]", "SELECT * FROM t ORDER BY a,`b` DESC",
      ),
    ),
    ("mysql/csv_empty", ("SELECT * FROM t ", "[]", "SELECT * FROM t ")),
    ("mysql/csv_plain", ("SELECT a,b FROM t", "[]", "SELECT a,b FROM t")),
    (
      "mysql/join_custom",
      (
        "SELECT * FROM t WHERE a = ? XOR b = ?", "[1,2]", "SELECT * FROM t WHERE a = ? XOR b = ?",
      ),
    ),
    (
      "mysql/ident_escape",
      ("SELECT * FROM `my`.`ta\"ble`", "[]", "SELECT * FROM `my`.`ta\"ble`"),
    ),
    (
      "mysql/ident_camel",
      (
        "SELECT `userName` FROM `userTable` WHERE `userId` = ?", "[5]", "SELECT `userName` FROM `userTable` WHERE `userId` = ?",
      ),
    ),
    (
      "mysql/insert_camel",
      (
        "INSERT INTO t (`firstName`) VALUES (?)", "[\"x\"]", "INSERT INTO t (`firstName`) VALUES (?)",
      ),
    ),
    (
      "mysql/unsafe_params",
      (
        "SELECT * FROM t WHERE a = $1 OR a = ?", "[5]", "SELECT * FROM t WHERE a = $1 OR a = ?",
      ),
    ),
    ("mysql/literal_frag", ("SELECT NOW(), ?", "[1]", "SELECT NOW(), ?")),
    (
      "mysql/null_param",
      ("SELECT ?, ?, ?", "[null,true,1.5]", "SELECT ?, ?, ?"),
    ),
    (
      "pg_snake/basic",
      (
        "SELECT * FROM \"users\" WHERE id = $1 AND name = $2", "[1,\"a\"]", "SELECT * FROM \"users\" WHERE id = $1 AND name = $2",
      ),
    ),
    (
      "pg_snake/in_list",
      (
        "SELECT * FROM t WHERE id IN ($1,$2,$3)", "[1,2,3]", "SELECT * FROM t WHERE id IN ($1,$2,$3)",
      ),
    ),
    (
      "pg_snake/in_empty",
      (
        "SELECT * FROM t WHERE id = ANY('{}')", "[]", "SELECT * FROM t WHERE id = ANY('{}')",
      ),
    ),
    (
      "pg_snake/not_in_empty",
      (
        "SELECT * FROM t WHERE id <> ALL('{}')", "[]", "SELECT * FROM t WHERE id <> ALL('{}')",
      ),
    ),
    (
      "pg_snake/in_empty_comment",
      (
        "SELECT * FROM t -- IN\nWHERE x = ()", "[]", "SELECT * FROM t -- IN\nWHERE x = ()",
      ),
    ),
    (
      "pg_snake/in_column",
      (
        "SELECT * FROM t WHERE \"id\" IN ($1,$2)", "[1,2]", "SELECT * FROM t WHERE \"id\" IN ($1,$2)",
      ),
    ),
    (
      "pg_snake/in_column_empty",
      ("SELECT * FROM t WHERE 1=0", "[]", "SELECT * FROM t WHERE 1=0"),
    ),
    (
      "pg_snake/insert_one",
      (
        "INSERT INTO \"users\" (\"name\",\"age\") VALUES ($1,$2)", "[\"a\",1]", "INSERT INTO \"users\" (\"name\",\"age\") VALUES ($1,$2)",
      ),
    ),
    (
      "pg_snake/insert_many",
      (
        "INSERT INTO users (\"name\",\"age\") VALUES ($1,$2),($3,$4)", "[\"a\",1,\"b\",2]",
        "INSERT INTO users (\"name\",\"age\") VALUES ($1,$2),($3,$4)",
      ),
    ),
    (
      "pg_snake/insert_returning",
      (
        "INSERT INTO users (\"name\") VALUES ($1) RETURNING *", "[\"a\"]", "INSERT INTO users (\"name\") VALUES ($1) RETURNING *",
      ),
    ),
    (
      "pg_snake/insert_returning_fragment",
      (
        "INSERT INTO users (\"name\") VALUES ($1) RETURNING \"id\", $2 AS seven",
        "[\"a\",7]", "INSERT INTO users (\"name\") VALUES ($1) RETURNING \"id\", $2 AS seven",
      ),
    ),
    (
      "pg_snake/update_single",
      (
        "UPDATE users SET \"name\" = $1, \"age\" = $2 WHERE id = $3", "[\"a\",2,1]",
        "UPDATE users SET \"name\" = $1, \"age\" = $2 WHERE id = $3",
      ),
    ),
    (
      "pg_snake/update_returning",
      (
        "UPDATE users SET \"name\" = $1 RETURNING * WHERE id = $2", "[\"a\",9]",
        "UPDATE users SET \"name\" = $1 RETURNING * WHERE id = $2",
      ),
    ),
    (
      "pg_snake/update_values",
      (
        "UPDATE users SET name = data.name FROM (values ($1,$2),($3,$4)) AS \"data\"(\"id\",\"name\") WHERE users.id = data.id",
        "[1,\"a\",2,\"b\"]", "UPDATE users SET name = data.name FROM (values ($1,$2),($3,$4)) AS \"data\"(\"id\",\"name\") WHERE users.id = data.id",
      ),
    ),
    (
      "pg_snake/update_values_returning",
      (
        "UPDATE users SET name = data.name FROM (values ($1,$2)) AS \"data\"(\"id\",\"name\") RETURNING * WHERE users.id = data.id",
        "[1,\"a\"]", "UPDATE users SET name = data.name FROM (values ($1,$2)) AS \"data\"(\"id\",\"name\") RETURNING * WHERE users.id = data.id",
      ),
    ),
    (
      "pg_snake/and_or",
      (
        "SELECT * FROM t WHERE (a = $1 AND b IS NULL AND (c = $2 OR d = $3))", "[1,2,3]",
        "SELECT * FROM t WHERE (a = $1 AND b IS NULL AND (c = $2 OR d = $3))",
      ),
    ),
    (
      "pg_snake/and_empty",
      ("SELECT * FROM t WHERE 1=1", "[]", "SELECT * FROM t WHERE 1=1"),
    ),
    (
      "pg_snake/and_single",
      ("SELECT * FROM t WHERE a = $1", "[1]", "SELECT * FROM t WHERE a = $1"),
    ),
    (
      "pg_snake/csv_prefix",
      (
        "SELECT * FROM t ORDER BY a,\"b\" DESC", "[]", "SELECT * FROM t ORDER BY a,\"b\" DESC",
      ),
    ),
    ("pg_snake/csv_empty", ("SELECT * FROM t ", "[]", "SELECT * FROM t ")),
    ("pg_snake/csv_plain", ("SELECT a,b FROM t", "[]", "SELECT a,b FROM t")),
    (
      "pg_snake/join_custom",
      (
        "SELECT * FROM t WHERE a = $1 XOR b = $2", "[1,2]", "SELECT * FROM t WHERE a = $1 XOR b = $2",
      ),
    ),
    (
      "pg_snake/ident_escape",
      (
        "SELECT * FROM \"my\".\"ta\"\"ble\"", "[]", "SELECT * FROM \"my\".\"ta\"\"ble\"",
      ),
    ),
    (
      "pg_snake/ident_camel",
      (
        "SELECT \"user_name\" FROM \"user_table\" WHERE \"user_id\" = $1", "[5]",
        "SELECT \"userName\" FROM \"userTable\" WHERE \"userId\" = $1",
      ),
    ),
    (
      "pg_snake/insert_camel",
      (
        "INSERT INTO t (\"first_name\") VALUES ($1)", "[\"x\"]", "INSERT INTO t (\"firstName\") VALUES ($1)",
      ),
    ),
    (
      "pg_snake/unsafe_params",
      (
        "SELECT * FROM t WHERE a = $1 OR a = ?", "[5]", "SELECT * FROM t WHERE a = $1 OR a = ?",
      ),
    ),
    ("pg_snake/literal_frag", ("SELECT NOW(), $1", "[1]", "SELECT NOW(), $1")),
    (
      "pg_snake/null_param",
      ("SELECT $1, $2, $3", "[null,true,1.5]", "SELECT $1, $2, $3"),
    ),
    (
      "sqlite_snake/basic",
      (
        "SELECT * FROM \"users\" WHERE id = ? AND name = ?", "[1,\"a\"]", "SELECT * FROM \"users\" WHERE id = ? AND name = ?",
      ),
    ),
    (
      "sqlite_snake/in_list",
      (
        "SELECT * FROM t WHERE id IN (?,?,?)", "[1,2,3]", "SELECT * FROM t WHERE id IN (?,?,?)",
      ),
    ),
    (
      "sqlite_snake/in_empty",
      (
        "SELECT * FROM t WHERE id IN (SELECT NULL WHERE 1=0)", "[]", "SELECT * FROM t WHERE id IN (SELECT NULL WHERE 1=0)",
      ),
    ),
    (
      "sqlite_snake/not_in_empty",
      (
        "SELECT * FROM t WHERE id NOT IN (SELECT NULL WHERE 1=0)", "[]", "SELECT * FROM t WHERE id NOT IN (SELECT NULL WHERE 1=0)",
      ),
    ),
    (
      "sqlite_snake/in_empty_comment",
      (
        "SELECT * FROM t -- IN\nWHERE x = ()", "[]", "SELECT * FROM t -- IN\nWHERE x = ()",
      ),
    ),
    (
      "sqlite_snake/in_column",
      (
        "SELECT * FROM t WHERE \"id\" IN (?,?)", "[1,2]", "SELECT * FROM t WHERE \"id\" IN (?,?)",
      ),
    ),
    (
      "sqlite_snake/in_column_empty",
      ("SELECT * FROM t WHERE 1=0", "[]", "SELECT * FROM t WHERE 1=0"),
    ),
    (
      "sqlite_snake/insert_one",
      (
        "INSERT INTO \"users\" (\"name\",\"age\") VALUES (?,?)", "[\"a\",1]", "INSERT INTO \"users\" (\"name\",\"age\") VALUES (?,?)",
      ),
    ),
    (
      "sqlite_snake/insert_many",
      (
        "INSERT INTO users (\"name\",\"age\") VALUES (?,?),(?,?)", "[\"a\",1,\"b\",2]",
        "INSERT INTO users (\"name\",\"age\") VALUES (?,?),(?,?)",
      ),
    ),
    (
      "sqlite_snake/insert_returning",
      (
        "INSERT INTO users (\"name\") VALUES (?) RETURNING *", "[\"a\"]", "INSERT INTO users (\"name\") VALUES (?) RETURNING *",
      ),
    ),
    (
      "sqlite_snake/insert_returning_fragment",
      (
        "INSERT INTO users (\"name\") VALUES (?) RETURNING \"id\", ? AS seven", "[\"a\",7]",
        "INSERT INTO users (\"name\") VALUES (?) RETURNING \"id\", ? AS seven",
      ),
    ),
    (
      "sqlite_snake/update_single",
      (
        "UPDATE users SET \"name\" = ?, \"age\" = ? WHERE id = ?", "[\"a\",2,1]",
        "UPDATE users SET \"name\" = ?, \"age\" = ? WHERE id = ?",
      ),
    ),
    (
      "sqlite_snake/update_returning",
      (
        "UPDATE users SET \"name\" = ? RETURNING * WHERE id = ?", "[\"a\",9]", "UPDATE users SET \"name\" = ? RETURNING * WHERE id = ?",
      ),
    ),
    (
      "sqlite_snake/update_values",
      (
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id", "[]",
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id",
      ),
    ),
    (
      "sqlite_snake/update_values_returning",
      (
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id", "[]",
        "UPDATE users SET name = data.name FROM  WHERE users.id = data.id",
      ),
    ),
    (
      "sqlite_snake/and_or",
      (
        "SELECT * FROM t WHERE (a = ? AND b IS NULL AND (c = ? OR d = ?))", "[1,2,3]",
        "SELECT * FROM t WHERE (a = ? AND b IS NULL AND (c = ? OR d = ?))",
      ),
    ),
    (
      "sqlite_snake/and_empty",
      ("SELECT * FROM t WHERE 1=1", "[]", "SELECT * FROM t WHERE 1=1"),
    ),
    (
      "sqlite_snake/and_single",
      ("SELECT * FROM t WHERE a = ?", "[1]", "SELECT * FROM t WHERE a = ?"),
    ),
    (
      "sqlite_snake/csv_prefix",
      (
        "SELECT * FROM t ORDER BY a,\"b\" DESC", "[]", "SELECT * FROM t ORDER BY a,\"b\" DESC",
      ),
    ),
    ("sqlite_snake/csv_empty", ("SELECT * FROM t ", "[]", "SELECT * FROM t ")),
    ("sqlite_snake/csv_plain", ("SELECT a,b FROM t", "[]", "SELECT a,b FROM t")),
    (
      "sqlite_snake/join_custom",
      (
        "SELECT * FROM t WHERE a = ? XOR b = ?", "[1,2]", "SELECT * FROM t WHERE a = ? XOR b = ?",
      ),
    ),
    (
      "sqlite_snake/ident_escape",
      (
        "SELECT * FROM \"my\".\"ta\"\"ble\"", "[]", "SELECT * FROM \"my\".\"ta\"\"ble\"",
      ),
    ),
    (
      "sqlite_snake/ident_camel",
      (
        "SELECT \"user_name\" FROM \"user_table\" WHERE \"user_id\" = ?", "[5]",
        "SELECT \"userName\" FROM \"userTable\" WHERE \"userId\" = ?",
      ),
    ),
    (
      "sqlite_snake/insert_camel",
      (
        "INSERT INTO t (\"first_name\") VALUES (?)", "[\"x\"]", "INSERT INTO t (\"firstName\") VALUES (?)",
      ),
    ),
    (
      "sqlite_snake/unsafe_params",
      (
        "SELECT * FROM t WHERE a = $1 OR a = ?", "[5]", "SELECT * FROM t WHERE a = $1 OR a = ?",
      ),
    ),
    ("sqlite_snake/literal_frag", ("SELECT NOW(), ?", "[1]", "SELECT NOW(), ?")),
    (
      "sqlite_snake/null_param",
      ("SELECT ?, ?, ?", "[null,true,1.5]", "SELECT ?, ?, ?"),
    ),
  ])
}
