/// - **Overlay**: builder-values — Effect-v4 `Statement` fragments (literals, identifiers, bound parameters, `in` lists, insert/update helpers, custom segments), clause combinators, and per-dialect `Compiler`s.

///|
/// SQL dialects a `Compiler` can target (Effect `Dialect`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum Dialect {
  Sqlite
  Pg
  Mysql
  Mssql
  Clickhouse
}

///|
/// Effect's name of the dialect: `"sqlite"`, `"pg"`, `"mysql"`, `"mssql"` or `"clickhouse"`.
pub fn Dialect::name(self : Dialect) -> String {
  match self {
    Sqlite => "sqlite"
    Pg => "pg"
    Mysql => "mysql"
    Mssql => "mssql"
    Clickhouse => "clickhouse"
  }
}

///|
pub impl Show for Dialect with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
/// One piece of a statement (Effect `Segment`). Values only ever reach the SQL text
/// as placeholders; `Literal` is the one segment whose text is spliced verbatim.
#derive(Eq, @debug.Debug)
pub(all) enum Segment {
  /// SQL text spliced verbatim, with the values its own placeholders bind.
  Literal(String, params~ : Array[SqlValue])
  /// A table or column name, escaped by the dialect.
  Identifier(String)
  /// A bound value.
  Parameter(SqlValue)
  /// A parenthesized placeholder list for `IN`.
  ArrayHelper(Array[SqlValue])
  /// `(columns) VALUES (...),(...)` from records sharing the first record's columns.
  RecordInsertHelper(Array[Array[(String, SqlValue)]], returning~ : Fragment?)
  /// A dialect-specific multi-row update source aliased as `value_alias`.
  RecordUpdateHelper(
    Array[Array[(String, SqlValue)]],
    value_alias~ : String,
    returning~ : Fragment?,
  )
  /// `column = value, ...` for one record, skipping the columns in `omit`.
  RecordUpdateHelperSingle(
    Array[(String, SqlValue)],
    omit~ : Array[String],
    returning~ : Fragment?,
  )
  /// A segment the dialect compiler interprets by `kind` (Effect `Custom`), such
  /// as PostgreSQL's `"PgJson"`.
  Custom(kind~ : String, value~ : SqlValue)
}

///|
/// A sequence of segments (Effect `Fragment`). Fragments concatenate with `+`.
#derive(Eq, @debug.Debug)
pub(all) struct Fragment {
  segments : Array[Segment]
}

///|
pub impl Add for Fragment with fn add(self, other) {
  { segments: [..self.segments, ..other.segments], }
}

///|
/// A fragment of the given segments (Effect `fragment`).
pub fn fragment(segments : ArrayView[Segment]) -> Fragment {
  { segments: segments.to_owned(), }
}

///|
/// SQL text spliced verbatim (Effect `literal` / `sql.literal`). Never build it from
/// untrusted input; `params` are the values its own placeholders bind
/// (as `sql.unsafe` does).
pub fn literal(sql : String, params~ : ArrayView[SqlValue] = []) -> Fragment {
  { segments: [Literal(sql, params=params.to_owned())], }
}

///|
/// An escaped identifier (Effect `identifier`, the `sql("name")` form). Dots
/// separate qualified parts: `"public.users"` becomes `"public"."users"` in pg.
pub fn identifier(name : String) -> Fragment {
  { segments: [Identifier(name)], }
}

///|
/// A bound value (Effect `parameter`).
pub fn parameter(value : SqlValue) -> Fragment {
  { segments: [Parameter(value)], }
}

///|
/// A bound value of any `ToSqlValue` type.
pub fn[T : ToSqlValue] param(value : T) -> Fragment {
  { segments: [Parameter(value.to_sql_value())], }
}

///|
/// A parenthesized placeholder list (Effect `arrayHelper` / `sql.in(values)`). An
/// empty list after `IN` / `NOT IN` compiles to a predicate that is false / true
/// (`= ANY('{}')` / `<> ALL('{}')` in pg, an empty subquery elsewhere).
pub fn array_helper(values : ArrayView[SqlValue]) -> Fragment {
  { segments: [ArrayHelper(values.to_owned())], }
}

///|
/// `IN` list of `values` (Effect `sql.in(values)`).
pub fn[T : ToSqlValue] in_(values : ArrayView[T]) -> Fragment {
  { segments: [ArrayHelper(values.map(v => v.to_sql_value()))], }
}

///|
/// `column IN (...)`, or the always-false `1=0` for no values (Effect
/// `sql.in(column, values)`).
pub fn[T : ToSqlValue] in_column(
  column : String,
  values : ArrayView[T],
) -> Fragment {
  if values.length() == 0 {
    return literal("1=0")
  }
  {
    segments: [
      Identifier(column),
      Literal(" IN ", params=[]),
      ArrayHelper(values.map(v => v.to_sql_value())),
    ],
  }
}

///|
/// Insert helper for records (Effect `recordInsertHelper`). Every record must have
/// the first record's columns, in its order.
pub fn record_insert_helper(
  records : ArrayView[Array[(String, SqlValue)]],
) -> Fragment {
  { segments: [RecordInsertHelper(records.to_owned(), returning=None)], }
}

///|
/// `(columns) VALUES (...)` for one or more records (Effect `sql.insert`).
pub fn insert(records : ArrayView[Array[(String, SqlValue)]]) -> Fragment {
  record_insert_helper(records)
}

///|
/// Multi-row update source (Effect `recordUpdateHelper` / `sql.updateValues`): in
/// pg `(values (...),(...)) AS value_alias(columns)`.
pub fn record_update_helper(
  records : ArrayView[Array[(String, SqlValue)]],
  value_alias : String,
) -> Fragment {
  {
    segments: [
      RecordUpdateHelper(records.to_owned(), value_alias~, returning=None),
    ],
  }
}

///|
/// Effect `sql.updateValues`; see `record_update_helper`.
pub fn update_values(
  records : ArrayView[Array[(String, SqlValue)]],
  value_alias : String,
) -> Fragment {
  record_update_helper(records, value_alias)
}

///|
/// Single-record `SET` list (Effect `recordUpdateHelperSingle`).
pub fn record_update_helper_single(
  record : ArrayView[(String, SqlValue)],
  omit~ : ArrayView[String] = [],
) -> Fragment {
  {
    segments: [
      RecordUpdateHelperSingle(
        record.to_owned(),
        omit=omit.to_owned(),
        returning=None,
      ),
    ],
  }
}

///|
/// `column = value, ...` for `record` without the columns in `omit` (Effect `sql.update`).
pub fn update(
  record : ArrayView[(String, SqlValue)],
  omit~ : ArrayView[String] = [],
) -> Fragment {
  record_update_helper_single(record, omit~)
}

///|
/// A custom segment interpreted by the dialect compiler (Effect `custom`).
pub fn custom(kind : String, value : SqlValue) -> Fragment {
  { segments: [Custom(kind~, value~)], }
}

///|
/// Adds `RETURNING sql` to an insert or update helper fragment (Effect
/// `.returning(sql)`); other fragments are returned unchanged.
pub fn Fragment::returning(self : Fragment, sql : String) -> Fragment {
  self.returning_fragment(literal(sql))
}

///|
/// Adds `RETURNING <fragment>` (compiled with the statement's placeholder numbering)
/// to an insert or update helper fragment.
pub fn Fragment::returning_fragment(
  self : Fragment,
  ret : Fragment,
) -> Fragment {
  let segments = self.segments.map(seg => {
    match seg {
      RecordInsertHelper(rows, ..) =>
        RecordInsertHelper(rows, returning=Some(ret))
      RecordUpdateHelper(rows, value_alias~, ..) =>
        RecordUpdateHelper(rows, value_alias~, returning=Some(ret))
      RecordUpdateHelperSingle(row, omit~, ..) =>
        RecordUpdateHelperSingle(row, omit~, returning=Some(ret))
      other => other
    }
  })
  { segments, }
}

///|
/// Template arguments of `sql`: a fragment splices its segments, any other value is
/// bound as a parameter (strings included, as in Effect's tagged template).
pub(open) trait SqlArg {
  fn to_fragment(Self) -> Fragment
}

///|
pub impl SqlArg for Fragment with fn to_fragment(self) {
  self
}

///|
pub impl SqlArg for Segment with fn to_fragment(self) {
  { segments: [self], }
}

///|
pub impl SqlArg for SqlValue with fn to_fragment(self) {
  parameter(self)
}

///|
pub impl SqlArg for Int32 with fn to_fragment(self) {
  param(self)
}

///|
pub impl SqlArg for Int64 with fn to_fragment(self) {
  param(self)
}

///|
pub impl SqlArg for Double with fn to_fragment(self) {
  param(self)
}

///|
pub impl SqlArg for Bool with fn to_fragment(self) {
  param(self)
}

///|
pub impl SqlArg for String with fn to_fragment(self) {
  param(self)
}

///|
pub impl SqlArg for Bytes with fn to_fragment(self) {
  param(self)
}

///|
pub impl SqlArg for Json with fn to_fragment(self) {
  param(self)
}

///|
pub impl[T : ToSqlValue] SqlArg for T? with fn to_fragment(self) {
  param(self)
}

///|
pub impl[T : ToSqlValue] SqlArg for Array[T] with fn to_fragment(self) {
  param(self)
}

///|
/// The tagged-template form (Effect `sql` template / `templateSegments`):
/// `parts[i]` is literal text and `args[i]` goes between `parts[i]` and
/// `parts[i + 1]`. Arguments are bound, never interpolated:
/// `sql(["SELECT * FROM ", " WHERE id = ", ""], [identifier("users"), 42])`.
/// Arguments beyond `parts.length() - 1` are appended in order.
pub fn sql(parts : ArrayView[String], args : ArrayView[&SqlArg]) -> Fragment {
  let segments : Array[Segment] = []
  if parts.length() > 0 && parts[0].length() > 0 {
    segments.push(Literal(parts[0], params=[]))
  }
  for i, arg in args {
    segments.push_iter(arg.to_fragment().segments.iter())
    if i + 1 < parts.length() && parts[i + 1].length() > 0 {
      segments.push(Literal(parts[i + 1], params=[]))
    }
  }
  { segments, }
}

///|
/// Joins clauses with `separator` (Effect `join`): no clauses give `fallback`, one
/// clause is returned as is, several are joined and parenthesized when `add_parens`.
pub fn join(
  separator : String,
  add_parens~ : Bool = true,
  fallback~ : String = "",
) -> (ArrayView[Fragment]) -> Fragment {
  clauses => {
    if clauses.length() == 0 {
      return literal(fallback)
    } else if clauses.length() == 1 {
      return clauses[0]
    }
    let segments : Array[Segment] = []
    if add_parens {
      segments.push(Literal("(", params=[]))
    }
    for i, clause in clauses {
      if i > 0 {
        segments.push(Literal(separator, params=[]))
      }
      segments.push_iter(clause.segments.iter())
    }
    if add_parens {
      segments.push(Literal(")", params=[]))
    }
    { segments, }
  }
}

///|
/// `(a AND b ...)`, or `1=1` for no clauses (Effect `and`).
pub fn and_(clauses : ArrayView[Fragment]) -> Fragment {
  join(" AND ", fallback="1=1")(clauses)
}

///|
/// `(a OR b ...)`, or `1=1` for no clauses (Effect `or`).
pub fn or_(clauses : ArrayView[Fragment]) -> Fragment {
  join(" OR ", fallback="1=1")(clauses)
}

///|
/// Comma-separated values, optionally after `prefix` (Effect `csv`); nothing at all
/// when `values` is empty.
pub fn csv(values : ArrayView[Fragment], prefix? : String) -> Fragment {
  if values.length() == 0 {
    return literal("")
  }
  let body = join(",", add_parens=false)(values)
  match prefix {
    Some(p) => literal(p + " ") + body
    None => body
  }
}

///|
/// Escapes identifiers by wrapping them in `quote`, doubling embedded quotes and
/// quoting each dot-separated part (Effect `defaultEscape`).
pub fn default_escape(quote : String) -> (String) -> String {
  let double = quote + quote
  let dot = quote + "." + quote
  s => {
    quote +
    s.replace_all(old=quote, new=double).replace_all(old=".", new=dot) +
    quote
  }
}

///|
/// Compiles fragments to SQL text and parameters for one dialect (Effect `Compiler`).
pub struct Compiler {
  priv dialect : Dialect
  priv placeholder : (Int32) -> String
  priv on_identifier : (String, Bool) -> String
  priv on_record_update : (
    String,
    String,
    String,
    Array[Array[SqlValue]],
    (String, Array[SqlValue])?,
  ) -> (String, Array[SqlValue])
  priv on_custom : (String, SqlValue, (SqlValue) -> String, Bool) -> (
    String,
    Array[SqlValue],
  )
  priv on_insert : ((
    Array[String],
    String,
    Array[Array[SqlValue]],
    (String, Array[SqlValue])?,
  ) -> (String, Array[SqlValue]))?
  priv on_record_update_single : ((
    Array[String],
    Array[SqlValue],
    (String, Array[SqlValue])?,
  ) -> (String, Array[SqlValue]))?
  priv disable_transforms : Bool
}

///|
/// Builds a compiler (Effect `makeCompiler`). `placeholder(n)` renders the n-th
/// (1-based) placeholder; `on_identifier(name, without_transform)` escapes a name;
/// `on_record_update(placeholders, value_alias, columns, values, returning)` renders
/// `RecordUpdateHelper`; `on_custom(kind, value, placeholder, without_transform)`
/// renders custom segments. `on_insert` and `on_record_update_single` override the
/// default insert and `SET` rendering.
pub fn Compiler::make(
  dialect~ : Dialect,
  placeholder~ : (Int32) -> String,
  on_identifier~ : (String, Bool) -> String,
  on_record_update~ : (
    String,
    String,
    String,
    Array[Array[SqlValue]],
    (String, Array[SqlValue])?,
  ) -> (String, Array[SqlValue]),
  on_custom~ : (String, SqlValue, (SqlValue) -> String, Bool) -> (
    String,
    Array[SqlValue],
  ),
  on_insert? : (
    Array[String],
    String,
    Array[Array[SqlValue]],
    (String, Array[SqlValue])?,
  ) -> (String, Array[SqlValue]),
  on_record_update_single? : (
    Array[String],
    Array[SqlValue],
    (String, Array[SqlValue])?,
  ) -> (String, Array[SqlValue]),
) -> Compiler {
  {
    dialect,
    placeholder,
    on_identifier,
    on_record_update,
    on_custom,
    on_insert,
    on_record_update_single,
    disable_transforms: false,
  }
}

///|
/// The compiler's dialect.
pub fn Compiler::dialect(self : Compiler) -> Dialect {
  self.dialect
}

///|
/// This compiler with identifier transforms disabled (Effect `withoutTransform`).
pub fn Compiler::without_transform(self : Compiler) -> Compiler {
  { ..self, disable_transforms: true, }
}

///|
fn transform_identifier(
  escape : (String) -> String,
  transform : ((String) -> String)?,
) -> (String, Bool) -> String {
  match transform {
    Some(f) =>
      (value, without_transform) => {
        if without_transform {
          escape(value)
        } else {
          escape(f(value))
        }
      }
    None => (value, _) => escape(value)
  }
}

///|
fn unsupported_update(
  _p : String,
  _a : String,
  _c : String,
  _v : Array[Array[SqlValue]],
  _r : (String, Array[SqlValue])?,
) -> (String, Array[SqlValue]) {
  ("", [])
}

///|
fn unsupported_custom(
  _k : String,
  _v : SqlValue,
  _p : (SqlValue) -> String,
  _w : Bool,
) -> (String, Array[SqlValue]) {
  ("", [])
}

///|
/// SQLite compiler (Effect `makeCompilerSqlite`): `?` placeholders, `"`-quoted
/// identifiers optionally renamed by `transform`; `update_values` renders nothing.
pub fn Compiler::sqlite(transform? : (String) -> String) -> Compiler {
  Compiler::make(
    dialect=Sqlite,
    placeholder=_ => "?",
    on_identifier=transform_identifier(default_escape("\""), transform),
    on_record_update=unsupported_update,
    on_custom=unsupported_custom,
  )
}

///|
/// MySQL compiler (as `@effect/sql-mysql2`): `?` placeholders and backtick-quoted
/// identifiers; `update_values` renders nothing.
pub fn Compiler::mysql(transform? : (String) -> String) -> Compiler {
  Compiler::make(
    dialect=Mysql,
    placeholder=_ => "?",
    on_identifier=transform_identifier(default_escape("`"), transform),
    on_record_update=unsupported_update,
    on_custom=unsupported_custom,
  )
}

///|
/// PostgreSQL compiler (as `@effect/sql-pg`): `$n` placeholders, `"`-quoted
/// identifiers, `(values ...) AS value_alias(columns)` for `update_values`, and the
/// `"PgJson"` custom segment (see `pg_json`), whose object keys `transform` also
/// renames when `transform_json`.
pub fn Compiler::pg(
  transform? : (String) -> String,
  transform_json~ : Bool = true,
) -> Compiler {
  let transform_value = match transform {
    Some(f) if transform_json => Some(default_transforms(f))
    _ => None
  }
  Compiler::make(
    dialect=Pg,
    placeholder=n => "$" + n.to_string(),
    on_identifier=transform_identifier(default_escape("\""), transform),
    on_record_update=(placeholders, value_alias, columns, values, returning) => {
      let flat : Array[SqlValue] = []
      for row in values {
        flat.push_iter(row.iter())
      }
      match returning {
        Some((ret_sql, ret_params)) => {
          flat.push_iter(ret_params.iter())
          (
            "(values " +
            placeholders +
            ") AS " +
            value_alias +
            columns +
            " RETURNING " +
            ret_sql,
            flat,
          )
        }
        None =>
          ("(values " + placeholders + ") AS " + value_alias + columns, flat)
      }
    },
    on_custom=(kind, value, placeholder, without_transform) => {
      guard kind == "PgJson" else { return ("", []) }
      let json = match (value, transform_value) {
        (Json(j), Some(t)) if !without_transform => Json(t.value(j))
        (Json(_), _) => value
        (other, _) => Json(other.to_json())
      }
      (placeholder(json), [json])
    },
  )
}

///|
/// A PostgreSQL `jsonb` parameter (`@effect/sql-pg` `sql.json`), whose keys the pg
/// compiler's transform renames.
pub fn pg_json(value : Json) -> Fragment {
  custom("PgJson", Json(value))
}

///|
fn generate_columns(
  keys : Array[String],
  escape : (String, Bool) -> String,
  without_transform : Bool,
) -> String {
  if keys.length() == 0 {
    return "()"
  }
  let buf = StringBuilder()
  buf.write_char('(')
  for i, k in keys {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(escape(k, without_transform))
  }
  buf.write_char(')')
  buf.to_string()
}

///|
fn is_word_char(c : UInt16) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_'
}

///|
fn is_space(c : UInt16) -> Bool {
  c == ' ' ||
  c == '\t' ||
  c == '\n' ||
  c == '\r' ||
  c == '\u{0b}' ||
  c == '\u{0c}'
}

///|
/// Effect's `/\b(NOT\s+)?IN\s*$/i`: (match start, has NOT).
fn empty_in_keyword(sql : String) -> (Int32, Bool)? {
  let mut end = sql.length()
  while end > 0 && is_space(sql.code_unit_at(end - 1)) {
    end -= 1
  }
  if end < 2 {
    return None
  }
  let i0 = sql.code_unit_at(end - 2)
  let n0 = sql.code_unit_at(end - 1)
  guard (i0 == 'i' || i0 == 'I') && (n0 == 'n' || n0 == 'N') else {
    return None
  }
  let start = end - 2
  if start > 0 && is_word_char(sql.code_unit_at(start - 1)) {
    return None
  }
  // Optional NOT\s+ before it.
  let mut j = start
  while j > 0 && is_space(sql.code_unit_at(j - 1)) {
    j -= 1
  }
  if j < start && j >= 3 {
    let word = sql.clamped_view(start=j - 3, end=j).to_owned().to_upper()
    if word == "NOT" && (j - 3 == 0 || !is_word_char(sql.code_unit_at(j - 4))) {
      return Some((j - 3, true))
    }
  }
  Some((start, false))
}

///|
/// JavaScript `lastIndexOf(needle, from)`.
fn last_index_of(s : String, needle : String, from : Int32) -> Int32 {
  let mut i = if from + needle.length() > s.length() {
    s.length() - needle.length()
  } else {
    from
  }
  while i >= 0 {
    if s.clamped_view(start=i, end=i + needle.length()) == needle[:] {
      return i
    }
    i -= 1
  }
  -1
}

///|
fn is_in_line_comment(sql : String, index : Int32) -> Bool {
  last_index_of(sql, "--", index) > last_index_of(sql, "\n", index)
}

///|
fn record_keys(row : Array[(String, SqlValue)]) -> Array[String] {
  row.map(p => p.0)
}

///|
fn record_value(row : Array[(String, SqlValue)], key : String) -> SqlValue {
  for p in row {
    if p.0 == key {
      return p.1
    }
  }
  Null
}

///|
/// Compiles `fragment` to SQL text and its parameters (Effect `Compiler.compile`).
/// `without_transform` skips identifier renaming.
pub fn Compiler::compile(
  self : Compiler,
  fragment : Fragment,
  without_transform~ : Bool = false,
) -> (String, Array[SqlValue]) {
  self.compile_with(fragment, without_transform || self.disable_transforms, {
    val: 0,
  })
}

///|
fn Compiler::compile_with(
  self : Compiler,
  fragment : Fragment,
  without_transform : Bool,
  counter : Ref[Int32],
) -> (String, Array[SqlValue]) {
  let mut sql = ""
  let binds : Array[SqlValue] = []
  let placeholder = (_ : SqlValue) => {
    counter.val += 1
    (self.placeholder)(counter.val)
  }
  let compile_returning = (ret : Fragment?) => {
    match ret {
      Some(f) => Some(self.compile_with(f, without_transform, counter))
      None => None
    }
  }
  for segment in fragment.segments {
    match segment {
      Literal(text, params~) => {
        sql = sql + text
        binds.push_iter(params.iter())
      }
      Identifier(name) =>
        sql = sql + (self.on_identifier)(name, without_transform)
      Parameter(value) => {
        sql = sql + placeholder(value)
        binds.push(value)
      }
      ArrayHelper(values) => {
        if values.length() == 0 {
          match empty_in_keyword(sql) {
            Some((index, _)) if is_in_line_comment(sql, index) =>
              sql = sql + "()"
            None => sql = sql + "()"
            Some((index, negated)) =>
              if self.dialect == Pg {
                sql = sql.clamped_view(end=index).to_owned() +
                  (if negated { "<> ALL('{}')" } else { "= ANY('{}')" })
              } else {
                sql = sql + "(SELECT NULL WHERE 1=0)"
              }
          }
          continue
        }
        let buf = StringBuilder()
        buf.write_char('(')
        for i, v in values {
          if i > 0 {
            buf.write_char(',')
          }
          buf.write_string(placeholder(v))
        }
        buf.write_char(')')
        sql = sql + buf.to_string()
        binds.push_iter(values.iter())
      }
      RecordInsertHelper(rows, returning~) => {
        let keys = if rows.length() > 0 { record_keys(rows[0]) } else { [] }
        let values : Array[Array[SqlValue]] = []
        let buf = StringBuilder()
        for i, row in rows {
          buf.write_string(if i == 0 { "(" } else { ",(" })
          let out : Array[SqlValue] = []
          for j, key in keys {
            let v = record_value(row, key)
            out.push(v)
            if j > 0 {
              buf.write_char(',')
            }
            buf.write_string(placeholder(v))
          }
          buf.write_char(')')
          values.push(out)
        }
        let placeholders = buf.to_string()
        match self.on_insert {
          Some(on_insert) => {
            let (s, b) = on_insert(
              keys.map(k => (self.on_identifier)(k, without_transform)),
              placeholders,
              values,
              compile_returning(returning),
            )
            sql = sql + s
            binds.push_iter(b.iter())
          }
          None => {
            for row in values {
              binds.push_iter(row.iter())
            }
            sql = sql +
              generate_columns(keys, self.on_identifier, without_transform) +
              " VALUES " +
              placeholders
            match compile_returning(returning) {
              Some((s, b)) => {
                sql = sql + " RETURNING " + s
                binds.push_iter(b.iter())
              }
              None => ()
            }
          }
        }
      }
      RecordUpdateHelperSingle(row, omit~, returning~) => {
        let keys = record_keys(row).filter(k => !omit.contains(k))
        match self.on_record_update_single {
          Some(f) => {
            let (s, b) = f(
              keys.map(k => (self.on_identifier)(k, without_transform)),
              keys.map(k => record_value(row, k)),
              compile_returning(returning),
            )
            sql = sql + s
            binds.push_iter(b.iter())
          }
          None => {
            for i, key in keys {
              let column = (self.on_identifier)(key, without_transform)
              let v = record_value(row, key)
              sql = sql +
                (if i == 0 { "" } else { ", " }) +
                column +
                " = " +
                placeholder(v)
              binds.push(v)
            }
            let star = match returning {
              Some({ segments: [Literal("*", params=[])], }) => true
              _ => false
            }
            match compile_returning(returning) {
              Some((s, b)) => {
                if self.dialect == Mssql {
                  sql = sql + " OUTPUT " + (if star { "INSERTED.*" } else { s })
                } else {
                  sql = sql + " RETURNING " + s
                }
                binds.push_iter(b.iter())
              }
              None => ()
            }
          }
        }
      }
      RecordUpdateHelper(rows, value_alias~, returning~) => {
        let keys = if rows.length() > 0 { record_keys(rows[0]) } else { [] }
        let values : Array[Array[SqlValue]] = []
        let buf = StringBuilder()
        for i, row in rows {
          buf.write_string(if i == 0 { "(" } else { ",(" })
          let out : Array[SqlValue] = []
          for j, key in keys {
            let v = record_value(row, key)
            out.push(v)
            if j > 0 {
              buf.write_char(',')
            }
            buf.write_string(placeholder(v))
          }
          buf.write_char(')')
          values.push(out)
        }
        let (s, b) = (self.on_record_update)(
          buf.to_string(),
          (self.on_identifier)(value_alias, true),
          generate_columns(keys, self.on_identifier, without_transform),
          values,
          compile_returning(returning),
        )
        sql = sql + s
        binds.push_iter(b.iter())
      }
      Custom(kind~, value~) => {
        let (s, b) = (self.on_custom)(
          kind, value, placeholder, without_transform,
        )
        sql = sql + s
        binds.push_iter(b.iter())
      }
    }
  }
  (sql, binds)
}

///|
/// Key-renaming transforms for result rows and JSON values (Effect
/// `defaultTransforms`), e.g. snake_case columns to camelCase.
pub struct DefaultTransforms {
  priv transformer : (String) -> String
  priv nested : Bool
}

///|
/// Transforms renaming keys with `transformer`; when `nested` (the default), JSON
/// values in rows are renamed too.
pub fn default_transforms(
  transformer : (String) -> String,
  nested~ : Bool = true,
) -> DefaultTransforms {
  { transformer, nested, }
}

///|
/// Renames the keys of a JSON object, recursively through objects and arrays of
/// objects (Effect `transformValue`).
pub fn DefaultTransforms::value(self : DefaultTransforms, json : Json) -> Json {
  match json {
    Object(obj) => self.object(obj)
    Array(xs) =>
      if xs.length() > 0 && xs[0] is Object(_) {
        self.transform_row_array(xs)
      } else {
        json
      }
    _ => json
  }
}

///|
/// Effect `array` over JSON rows: nested arrays recurse, objects have their own
/// keys renamed, and values inside those objects are renamed only when
/// `nested` is set. Other elements are left as they are.
fn DefaultTransforms::transform_row_array(
  self : DefaultTransforms,
  xs : Array[Json],
) -> Json {
  Json::array(
    xs.map(x => {
      match x {
        Array(ys) => self.transform_row_array(ys)
        Object(obj) => {
          let out : Map[String, Json] = Map([])
          for k, v in obj {
            out[(self.transformer)(k)] = if self.nested {
              self.value(v)
            } else {
              v
            }
          }
          Json::object(out)
        }
        other => other
      }
    }),
  )
}

///|
/// Renames the keys of an object, transforming nested values (Effect `transformObject`).
pub fn DefaultTransforms::object(
  self : DefaultTransforms,
  obj : Map[String, Json],
) -> Json {
  let out : Map[String, Json] = Map([])
  for k, v in obj {
    out[(self.transformer)(k)] = self.value(v)
  }
  Json::object(out)
}

///|
/// Renames the columns of rows; when nested, JSON cells are renamed too (Effect
/// `transformArray`).
pub fn DefaultTransforms::array(
  self : DefaultTransforms,
  rows : ArrayView[Row],
) -> Array[Row] {
  rows.map(row => {
    let renamed = row.rename(self.transformer)
    if self.nested {
      Row::make(
        renamed.columns(),
        renamed
        .values()
        .map(v => {
          match v {
            Json(j) => Json(self.value(j))
            other => other
          }
        }),
      )
    } else {
      renamed
    }
  })
}

///|
fn span_attribute(attrs : ArrayView[(String, String)], key : String) -> String? {
  for i = attrs.length() - 1; i >= 0; i = i - 1 {
    if attrs[i].0 == key {
      return Some(attrs[i].1)
    }
  }
  None
}

///|
/// The OpenTelemetry span target of a client's attributes (Effect `spanTarget`):
/// `db.namespace`, else `server.address[:server.port]`; the last value of a key wins.
pub fn span_target(attrs : ArrayView[(String, String)]) -> String? {
  match span_attribute(attrs, "db.namespace") {
    Some(ns) if ns != "" => return Some(ns)
    _ => ()
  }
  match span_attribute(attrs, "server.address") {
    Some(addr) if addr != "" =>
      match span_attribute(attrs, "server.port") {
        Some(port) => Some(addr + ":" + port)
        None => Some(addr)
      }
    _ => None
  }
}

///|
/// The span name for a statement (Effect `spanName`): the span target, else
/// `db.system.name`, else `"sql.execute"`.
pub fn span_name(attrs : ArrayView[(String, String)]) -> String {
  match span_target(attrs) {
    Some(t) => t
    None =>
      match span_attribute(attrs, "db.system.name") {
        Some(s) if s != "" => s
        _ => "sql.execute"
      }
  }
}

///|
pub extend Dialect with Show::{output, to_string}
