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
/// A CRUD repository for one table (Effect `SqlModel.makeRepository`), built on a
/// `@Schema.Model`: inserts encode the model's `insert` variant, updates its `update`
/// variant, and every row read back decodes as the class schema (the `select`
/// variant). `Id` is the value type of the id field.
pub struct Repository[Id] {
  priv client : SqlClient
  priv model : @Schema.Schema[@Schema.Record]
  priv insert_schema : @Schema.Schema[@Schema.Record]
  priv update_schema : @Schema.Schema[@Schema.Record]
  priv id_schema : @Schema.Schema[Id]
  priv table : String
  priv id_column : String
  priv soft_delete : String?
}

///|
/// The id column and schema of a model's id field: its key, and its schema in the
/// `select` variant (Effect `Model.fields[idColumn]`).
fn[Id] model_id(id : @Schema.VariantField[Id]) -> (String, @Schema.Schema[Id]) {
  let schema = match id.schema("select") {
    Some(s) => s
    None => @Schema.Schema::never()
  }
  (id.key(), schema)
}

///|
/// Builds a repository for `model` (Effect `SqlModel.makeRepository`); `id` is the
/// model's id field (its key is the id column, and it must be in the `select` and
/// `update` variants). With `soft_delete_column`, rows whose column is not null are
/// hidden and `delete` sets it to `CURRENT_TIMESTAMP`.
pub fn[Id] make_repository(
  client : SqlClient,
  model : @Schema.Model,
  id~ : @Schema.VariantField[Id],
  table_name~ : String,
  soft_delete_column? : String,
) -> Repository[Id] {
  let (id_column, id_schema) = model_id(id)
  {
    client,
    model: model.schema(),
    insert_schema: model.insert(),
    update_schema: model.update(),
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
/// Inserts a value of the model's `insert` variant (missing values with a constructor
/// default, such as `Model::date_time_insert`, are filled) and returns the row as stored (`RETURNING *`; on MySQL a follow-up select
/// of `LAST_INSERT_ID()` on the same connection).
pub async fn[Id] Repository::insert(
  self : Repository[Id],
  value : @Schema.Record,
) -> @Concurrent.Outcome[@Schema.Record, SqlSchemaError] noraise {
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
pub async fn[Id] Repository::insert_void(
  self : Repository[Id],
  value : @Schema.Record,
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
fn[Id] Repository::update_statement(
  self : Repository[Id],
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
/// Updates the row with the id of `value` (a value of the model's `update` variant) and
/// returns it as stored.
pub async fn[Id] Repository::update(
  self : Repository[Id],
  value : @Schema.Record,
) -> @Concurrent.Outcome[@Schema.Record, SqlSchemaError] noraise {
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
pub async fn[Id] Repository::update_void(
  self : Repository[Id],
  value : @Schema.Record,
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
pub async fn[Id] Repository::find_by_id(
  self : Repository[Id],
  id : Id,
) -> @Concurrent.Outcome[@Schema.Record, SqlSchemaError] noraise {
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
pub async fn[Id] Repository::delete(
  self : Repository[Id],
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
/// Batched resolvers for a model's table (Effect `SqlModel.makeResolvers`).
pub(all) struct RepositoryResolvers[Id] {
  insert : @Resilience.RequestResolver[
    @Schema.Record,
    @Schema.Record,
    SqlSchemaError,
  ]
  insert_void : @Resilience.RequestResolver[
    @Schema.Record,
    Unit,
    SqlSchemaError,
  ]
  find_by_id : @Resilience.RequestResolver[Id, @Schema.Record, SqlSchemaError]
  delete : @Resilience.RequestResolver[Id, Unit, SqlSchemaError]
}

///|
/// Builds batched resolvers for `model` (Effect `SqlModel.makeResolvers`): inserts
/// (of the `insert` variant) batch into one multi-row `INSERT ... RETURNING *` (MySQL:
/// one insert-and-select per row), lookups into one `IN` query, deletes into one `IN`
/// delete. Rows decode as the class schema (`select`).
pub fn[Id : Eq + Hash] make_resolvers(
  client : SqlClient,
  model : @Schema.Model,
  id~ : @Schema.VariantField[Id],
  table_name~ : String,
  soft_delete_column? : String,
  batch_window_ms~ : Int32 = 0,
) -> RepositoryResolvers[Id] {
  let (id_column, id_schema) = model_id(id)
  let insert_schema = model.insert()
  let model_schema = model.schema()
  let sql = client
  let table = identifier(table_name)
  let insert_resolver = ordered(
    request=insert_schema,
    result=model_schema,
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
    result=model_schema,
    result_id=(a, _) => a.get(id).unwrap(),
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
