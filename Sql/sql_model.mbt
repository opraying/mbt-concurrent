/// - **Overlay**: higher-order — Effect-v4 `SqlModel`: a Schema-typed CRUD repository over one table (insert, update, find_by_id, delete, optional soft delete) and its batched resolvers.

///|
/// The record (column, value pairs) of an encoded JSON object; other JSON gives no
/// columns. Nested arrays and objects bind as JSON values.
pub fn record_from_json(json : Json) -> Array[(String, SqlValue)] {
  match json {
    Object(obj) => {
      let out : Array[(String, SqlValue)] = []
      for k, v in obj {
        out.push((k, SqlValue::from_json(v)))
      }
      out
    }
    _ => []
  }
}

///|
/// A CRUD repository for one table (Effect `SqlModel.makeRepository`). `A` is the
/// row type (`model`), `I` the insert payload, `U` the update payload (it must encode
/// the id column), `Id` the id.
pub struct Repository[A, I, U, Id] {
  priv client : SqlClient
  priv model : @Schema.Schema[A]
  priv insert_schema : @Schema.Schema[I]
  priv update_schema : @Schema.Schema[U]
  priv id_schema : @Schema.Schema[Id]
  priv table : String
  priv id_column : String
  priv soft_delete : String?
}

///|
/// Builds a repository (Effect `SqlModel.makeRepository`). With `soft_delete_column`,
/// rows whose column is not null are hidden and `delete` sets it to
/// `CURRENT_TIMESTAMP`.
pub fn[A, I, U, Id] make_repository(
  client : SqlClient,
  model~ : @Schema.Schema[A],
  insert_schema~ : @Schema.Schema[I],
  update_schema~ : @Schema.Schema[U],
  id_schema~ : @Schema.Schema[Id],
  table_name~ : String,
  id_column~ : String,
  soft_delete_column? : String,
) -> Repository[A, I, U, Id] {
  {
    client,
    model,
    insert_schema,
    update_schema,
    id_schema,
    table: table_name,
    id_column,
    soft_delete: soft_delete_column,
  }
}

///|
fn soft_filter(soft : String?, where_ : Fragment) -> Fragment {
  match soft {
    Some(col) => and_([where_, identifier(col) + literal(" is null")])
    None => where_
  }
}

///|
fn id_equals(column : String, value : SqlValue) -> Fragment {
  identifier(column) + literal(" = ") + parameter(value)
}

///|
fn record_get(rec : Array[(String, SqlValue)], key : String) -> SqlValue {
  for p in rec {
    if p.0 == key {
      return p.1
    }
  }
  Null
}

///|
fn[A] no_such_element_dies(
  o : @Concurrent.Outcome[A, SqlSchemaError],
  label : String,
) -> @Concurrent.Outcome[A, SqlSchemaError] {
  match o {
    Failure(NoSuchElement) =>
      Defect({
        message: label + ": the statement returned no row",
        location: label,
      })
    other => other
  }
}

///|
/// Inserts a row and returns it as stored (`RETURNING *`; on MySQL a follow-up select
/// of `LAST_INSERT_ID()` on the same connection).
pub async fn[A, I, U, Id] Repository::insert(
  self : Repository[A, I, U, Id],
  value : I,
) -> @Concurrent.Outcome[A, SqlSchemaError] noraise {
  let sql = self.client
  let run = find_one(request=self.insert_schema, result=self.model, execute=encoded => {
    let rec = record_from_json(encoded)
    let table = identifier(self.table)
    if sql.dialect() == Mysql {
      sql
      .batch([
        sql.statement(
          literal("insert into ") + table + literal(" ") + insert([rec]),
        ),
        sql.statement(
          literal("select * from ") +
          table +
          literal(" where ") +
          soft_filter(
            self.soft_delete,
            identifier(self.id_column) + literal(" = LAST_INSERT_ID()"),
          ),
        ),
      ])
      .map(results => results[1])
    } else {
      sql
      .statement(
        literal("insert into ") +
        table +
        literal(" ") +
        insert([rec]).returning("*"),
      )
      .execute()
    }
  })
  no_such_element_dies(run(value), "Repository::insert")
}

///|
/// Inserts a row without reading it back.
pub async fn[A, I, U, Id] Repository::insert_void(
  self : Repository[A, I, U, Id],
  value : I,
) -> @Concurrent.Outcome[Unit, SqlSchemaError] noraise {
  let sql = self.client
  let run = void_(request=self.insert_schema, execute=encoded => {
    sql
    .statement(
      literal("insert into ") +
      identifier(self.table) +
      literal(" ") +
      insert([record_from_json(encoded)]),
    )
    .execute()
  })
  run(value)
}

///|
fn[A, I, U, Id] Repository::update_statement(
  self : Repository[A, I, U, Id],
  rec : Array[(String, SqlValue)],
  returning : Bool,
) -> Fragment {
  let where_ = soft_filter(
    self.soft_delete,
    id_equals(self.id_column, record_get(rec, self.id_column)),
  )
  let set = update(rec, omit=[self.id_column])
  let set = if returning && self.client.dialect() == Mssql {
    set.returning("*")
  } else {
    set
  }
  literal("update ") +
  identifier(self.table) +
  literal(" set ") +
  set +
  literal(" where ") +
  where_ +
  (if returning &&
    self.client.dialect() != Mssql &&
    self.client.dialect() != Mysql {
    literal(" returning *")
  } else {
    literal("")
  })
}

///|
/// Updates the row with the payload's id and returns it as stored.
pub async fn[A, I, U, Id] Repository::update(
  self : Repository[A, I, U, Id],
  value : U,
) -> @Concurrent.Outcome[A, SqlSchemaError] noraise {
  let sql = self.client
  let run = find_one(request=self.update_schema, result=self.model, execute=encoded => {
    let rec = record_from_json(encoded)
    if sql.dialect() == Mysql {
      sql
      .batch([
        sql.statement(self.update_statement(rec, false)),
        sql.statement(
          literal("select * from ") +
          identifier(self.table) +
          literal(" where ") +
          soft_filter(
            self.soft_delete,
            id_equals(self.id_column, record_get(rec, self.id_column)),
          ),
        ),
      ])
      .map(results => results[1])
    } else {
      sql.statement(self.update_statement(rec, true)).execute()
    }
  })
  no_such_element_dies(run(value), "Repository::update")
}

///|
/// Updates the row with the payload's id without reading it back.
pub async fn[A, I, U, Id] Repository::update_void(
  self : Repository[A, I, U, Id],
  value : U,
) -> @Concurrent.Outcome[Unit, SqlSchemaError] noraise {
  let sql = self.client
  let run = void_(request=self.update_schema, execute=encoded => {
    sql
    .statement(self.update_statement(record_from_json(encoded), false))
    .execute()
  })
  run(value)
}

///|
/// The row with `id`, or `NoSuchElement`.
pub async fn[A, I, U, Id] Repository::find_by_id(
  self : Repository[A, I, U, Id],
  id : Id,
) -> @Concurrent.Outcome[A, SqlSchemaError] noraise {
  let sql = self.client
  let run = find_one(request=self.id_schema, result=self.model, execute=encoded => {
    sql
    .statement(
      literal("select * from ") +
      identifier(self.table) +
      literal(" where ") +
      soft_filter(
        self.soft_delete,
        id_equals(self.id_column, SqlValue::from_json(encoded)),
      ),
    )
    .execute()
  })
  run(id)
}

///|
fn delete_fragment(
  table : String,
  id_column : String,
  soft : String?,
  where_ : Fragment,
) -> Fragment {
  match soft {
    Some(col) =>
      literal("update ") +
      identifier(table) +
      literal(" set ") +
      identifier(col) +
      literal(" = CURRENT_TIMESTAMP where ") +
      soft_filter(soft, where_)
    None => {
      ignore(id_column)
      literal("delete from ") + identifier(table) + literal(" where ") + where_
    }
  }
}

///|
/// Deletes (or soft-deletes) the row with `id`.
pub async fn[A, I, U, Id] Repository::delete(
  self : Repository[A, I, U, Id],
  id : Id,
) -> @Concurrent.Outcome[Unit, SqlSchemaError] noraise {
  let sql = self.client
  let run = void_(request=self.id_schema, execute=encoded => {
    sql
    .statement(
      delete_fragment(
        self.table,
        self.id_column,
        self.soft_delete,
        id_equals(self.id_column, SqlValue::from_json(encoded)),
      ),
    )
    .execute()
  })
  run(id)
}

///|
/// Batched resolvers for a table (Effect `SqlModel.makeResolvers`).
pub(all) struct RepositoryResolvers[A, I, Id] {
  insert : @Resilience.RequestResolver[I, A, SqlSchemaError]
  insert_void : @Resilience.RequestResolver[I, Unit, SqlSchemaError]
  find_by_id : @Resilience.RequestResolver[Id, A, SqlSchemaError]
  delete : @Resilience.RequestResolver[Id, Unit, SqlSchemaError]
}

///|
/// Builds batched resolvers for a table (Effect `SqlModel.makeResolvers`): inserts
/// batch into one multi-row `INSERT ... RETURNING *` (MySQL: one insert-and-select per
/// row), lookups into one `IN` query, deletes into one `IN` delete.
pub fn[A, I : Eq + Hash, Id : Eq + Hash] make_resolvers(
  client : SqlClient,
  model~ : @Schema.Schema[A],
  insert_schema~ : @Schema.Schema[I],
  id_schema~ : @Schema.Schema[Id],
  id_of~ : (A) -> Id,
  table_name~ : String,
  id_column~ : String,
  soft_delete_column? : String,
  batch_window_ms~ : Int32 = 0,
) -> RepositoryResolvers[A, I, Id] {
  let sql = client
  let table = identifier(table_name)
  let insert_resolver = ordered(
    request=insert_schema,
    result=model,
    execute=encoded => {
      let records = encoded.map(record_from_json)
      if sql.dialect() == Mysql {
        let out : Array[Row] = []
        for rec in records {
          match
            sql.batch([
              sql.statement(
                literal("insert into ") + table + literal(" ") + insert([rec]),
              ),
              sql.statement(
                literal("select * from ") +
                table +
                literal(" where ") +
                soft_filter(
                  soft_delete_column,
                  identifier(id_column) + literal(" = LAST_INSERT_ID()"),
                ),
              ),
            ]) {
            Success(results) => out.push_iter(results[1].iter())
            other => return relay(other)
          }
        }
        Success(out)
      } else {
        sql
        .statement(
          literal("insert into ") +
          table +
          literal(" ") +
          insert(records).returning("*"),
        )
        .execute()
      }
    },
    batch_window_ms~,
  )
  let insert_void_resolver = void_resolver(
    request=insert_schema,
    execute=encoded => {
      sql
      .statement(
        literal("insert into ") +
        table +
        literal(" ") +
        insert(encoded.map(record_from_json)),
      )
      .execute()
    },
    batch_window_ms~,
  )
  let find_resolver = find_by_id(
    id=id_schema,
    result=model,
    result_id=(a, _) => id_of(a),
    execute=ids => {
      sql
      .statement(
        literal("select * from ") +
        table +
        literal(" where ") +
        soft_filter(
          soft_delete_column,
          in_column(id_column, ids.map(SqlValue::from_json)),
        ),
      )
      .execute()
    },
    batch_window_ms~,
  )
  let delete_resolver = void_resolver(
    request=id_schema,
    execute=ids => {
      sql
      .statement(
        delete_fragment(
          table_name,
          id_column,
          soft_delete_column,
          in_column(id_column, ids.map(SqlValue::from_json)),
        ),
      )
      .execute()
    },
    batch_window_ms~,
  )
  {
    insert: insert_resolver,
    insert_void: insert_void_resolver,
    find_by_id: find_resolver,
    delete: delete_resolver,
  }
}
