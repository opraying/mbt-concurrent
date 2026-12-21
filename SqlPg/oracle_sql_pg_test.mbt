///|
/// Differential oracle tests for SqlPg against live @effect/sql-pg 4.2.0.

///|
fn pg_hex_digit(n : Int32) -> Char {
  if n < 10 {
    Int32::unsafe_to_char(48 + n)
  } else {
    Int32::unsafe_to_char(87 + n)
  }
}

///|
fn pg_to_hex(b : Bytes) -> String {
  let sb = StringBuilder()
  for i in 0..<b.length() {
    let v = b[i].to_int()
    sb.write_char(pg_hex_digit((v >> 4) & 0xF))
    sb.write_char(pg_hex_digit(v & 0xF))
  }
  sb.to_string()
}

///|
fn pg_from_hex_nibble(c : Int32) -> Int32 raise {
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 97 && c <= 102 {
    c - 87
  } else if c >= 65 && c <= 70 {
    c - 55
  } else {
    fail("bad hex char")
  }
}

///|
fn pg_from_hex(s : String) -> Bytes raise {
  let n = s.length()
  if n % 2 != 0 {
    fail("odd hex length")
  }
  let out = FixedArray::make(n / 2, b'\x00')
  for i in 0..<(n / 2) {
    let hi = pg_from_hex_nibble(s.code_unit_at(i * 2).to_int())
    let lo = pg_from_hex_nibble(s.code_unit_at(i * 2 + 1).to_int())
    out[i] = ((hi << 4) | lo).to_byte()
  }
  Bytes::from_array(out[:])
}

///|
fn pg_jstr(m : Map[String, Json], k : String) -> String raise {
  match m.get(k) {
    Some(String(s)) => s
    _ => fail("expected string " + k)
  }
}

///|
fn pg_jint(m : Map[String, Json], k : String) -> Int32 raise {
  match m.get(k) {
    Some(Number(n, ..)) => n.to_int()
    _ => fail("expected int " + k)
  }
}

///|
fn pg_jbool(m : Map[String, Json], k : String) -> Bool raise {
  match m.get(k) {
    Some(True) => true
    Some(False) => false
    _ => fail("expected bool " + k)
  }
}

///|
fn pg_long_field_name(code : String) -> String {
  match code {
    "S" => "severity"
    "V" => "severityUnlocalized"
    "C" => "code"
    "M" => "message"
    "D" => "detail"
    "H" => "hint"
    "P" => "position"
    "p" => "internalPosition"
    "q" => "internalQuery"
    "W" => "where"
    "s" => "schema"
    "t" => "table"
    "c" => "column"
    "d" => "dataType"
    "n" => "constraint"
    "F" => "file"
    "L" => "line"
    "R" => "routine"
    other => other
  }
}

///|
fn pg_norm_backend_msg(msg : @SqlPg.BackendMessage) -> Json {
  match msg {
    AuthenticationOk => { "tag": "AuthenticationOk" }
    AuthenticationCleartextPassword =>
      { "tag": "AuthenticationCleartextPassword" }
    AuthenticationMd5Password(salt~) =>
      {
        "tag": "AuthenticationMD5Password",
        "salt": Json::string(pg_to_hex(salt)),
      }
    AuthenticationSasl(mechanisms~) =>
      {
        "tag": "AuthenticationSASL",
        "mechanisms": Json::array(mechanisms.map(Json::string)),
      }
    AuthenticationSaslContinue(data) =>
      {
        "tag": "AuthenticationSASLContinue",
        "data": Json::string(pg_to_hex(data)),
      }
    AuthenticationSaslFinal(data) =>
      {
        "tag": "AuthenticationSASLFinal",
        "data": Json::string(pg_to_hex(data)),
      }
    AuthenticationUnsupported(code) =>
      {
        "tag": "AuthenticationUnsupported",
        "code": Json::number(code.to_double()),
      }
    ParameterStatus(name~, value~) =>
      {
        "tag": "ParameterStatus",
        "name": Json::string(name),
        "value": Json::string(value),
      }
    BackendKeyData(process_id~, secret_key~) => {
      let secret = if secret_key.length() == 4 {
        (secret_key[0].to_int() << 24) |
        (secret_key[1].to_int() << 16) |
        (secret_key[2].to_int() << 8) |
        secret_key[3].to_int()
      } else {
        0
      }
      {
        "tag": "BackendKeyData",
        "pid": Json::number(process_id.to_double()),
        "secret": Json::number(secret.to_double()),
      }
    }
    ReadyForQuery(status~) => {
      let s = Int32::unsafe_to_char(status.to_int()).to_string()
      { "tag": "ReadyForQuery", "status": Json::string(s) }
    }
    RowDescription(fields) => {
      let arr = fields.map(f => {
        let o : Map[String, Json] = Map([
          ("name", Json::string(f.name)),
          ("tableOid", Json::number(f.table_oid.to_double())),
          ("columnId", Json::number(f.column.to_double())),
          ("typeOid", Json::number(f.type_oid.to_double())),
          ("typeSize", Json::number(f.type_size.to_double())),
          ("typeModifier", Json::number(f.type_modifier.to_double())),
          ("format", Json::number(f.format.to_double())),
        ])
        Json::object(o)
      })
      { "tag": "RowDescription", "fields": Json::array(arr) }
    }
    DataRow(fields) => {
      let arr = fields.map(f => {
        match f {
          None => Json::null()
          Some(b) => Json::string(pg_to_hex(b))
        }
      })
      { "tag": "DataRow", "fields": Json::array(arr) }
    }
    CommandComplete(tag~) =>
      { "tag": "CommandComplete", "commandTag": Json::string(tag) }
    EmptyQueryResponse => { "tag": "EmptyQueryResponse" }
    ErrorResponse(fields) => {
      let m : Map[String, Json] = Map([])
      for f in fields {
        m[pg_long_field_name(f.0)] = Json::string(f.1)
      }
      { "tag": "ErrorResponse", "fields": Json::object(m) }
    }
    NoticeResponse(fields) => {
      let m : Map[String, Json] = Map([])
      for f in fields {
        m[pg_long_field_name(f.0)] = Json::string(f.1)
      }
      { "tag": "NoticeResponse", "fields": Json::object(m) }
    }
    ParseComplete => { "tag": "ParseComplete" }
    BindComplete => { "tag": "BindComplete" }
    CloseComplete => { "tag": "CloseComplete" }
    NoData => { "tag": "NoData" }
    PortalSuspended => { "tag": "PortalSuspended" }
    ParameterDescription(types) =>
      {
        "tag": "ParameterDescription",
        "parameterTypes": Json::array(
          types.map(t => Json::number(t.to_double())),
        ),
      }
    NotificationResponse(process_id~, channel~, payload~) =>
      {
        "tag": "NotificationResponse",
        "pid": Json::number(process_id.to_double()),
        "channel": Json::string(channel),
        "payload": Json::string(payload),
      }
    CopyInResponse(format~, columns~) =>
      {
        "tag": "CopyInResponse",
        "format": Json::number(format.to_double()),
        "columnFormats": Json::array(
          columns.map(c => Json::number(c.to_double())),
        ),
      }
    CopyOutResponse(format~, columns~) =>
      {
        "tag": "CopyOutResponse",
        "format": Json::number(format.to_double()),
        "columnFormats": Json::array(
          columns.map(c => Json::number(c.to_double())),
        ),
      }
    CopyBothResponse(format~, columns~) =>
      {
        "tag": "CopyBothResponse",
        "format": Json::number(format.to_double()),
        "columnFormats": Json::array(
          columns.map(c => Json::number(c.to_double())),
        ),
      }
    CopyData(data) =>
      { "tag": "CopyData", "data": Json::string(pg_to_hex(data)) }
    CopyDone => { "tag": "CopyDone" }
    NegotiateProtocolVersion(minor~, unsupported~) =>
      {
        "tag": "NegotiateProtocolVersion",
        "minorVersion": Json::number(minor.to_double()),
        "unrecognizedOptions": Json::array(unsupported.map(Json::string)),
      }
  }
}

///|
fn pg_norm_sql_value(oid : Int32, v : @Sql.SqlValue) -> Json {
  match v {
    Null => { "kind": "null" }
    Bool(b) => { "kind": "bool", "v": Json::boolean(b) }
    Int(n) =>
      if oid == @SqlPg.OID_INT8 {
        { "kind": "int8", "v": Json::string(n.to_string()) }
      } else {
        { "kind": "int", "v": Json::number(n.to_double()) }
      }
    Double(d) => { "kind": "float", "v": Json::number(d) }
    Numeric(s) => { "kind": "numeric", "v": Json::string(s) }
    Text(s) => { "kind": "text", "v": Json::string(s) }
    Bytes(b) => { "kind": "bytes", "v": Json::string(pg_to_hex(b)) }
    Uuid(s) => { "kind": "uuid", "v": Json::string(s) }
    Json(j) => { "kind": "json", "v": j }
    Date(days) => { "kind": "date", "v": Json::string(@Sql.format_date(days)) }
    Time(us) => { "kind": "time", "v": Json::string(us.to_string()) }
    Timestamp(us) =>
      { "kind": "timestamp", "v": Json::number((us / 1000L).to_double()) }
    Timestamptz(us) =>
      { "kind": "timestamptz", "v": Json::number((us / 1000L).to_double()) }
    Array(xs) => {
      let elem_oid = @SqlPg.array_element_oid(oid).unwrap_or(0)
      let arr = xs.map(x => {
        match x {
          Null => Json::null()
          Bool(b) => Json::boolean(b)
          Int(n) =>
            if elem_oid == @SqlPg.OID_INT8 {
              Json::string(n.to_string())
            } else {
              Json::number(n.to_double())
            }
          Double(d) => Json::number(d)
          Text(s) => Json::string(s)
          Uuid(s) => Json::string(s)
          Numeric(s) => Json::string(s)
          Bytes(b) => Json::string(pg_to_hex(b))
          Json(j) => j
          Date(days) => Json::string(@Sql.format_date(days))
          Timestamp(us) | Timestamptz(us) =>
            Json::number((us / 1000L).to_double())
          _ => Json::null()
        }
      })
      { "kind": "array", "v": Json::array(arr) }
    }
  }
}

///|
fn pg_camel_to_snake(s : String) -> String {
  let sb = StringBuilder()
  let chars = s.to_array()
  for i in 0..<chars.length() {
    let c = chars[i]
    let cp = c.to_int()
    if cp >= 65 && cp <= 90 {
      if i > 0 {
        let prev = chars[i - 1].to_int()
        if (prev >= 97 && prev <= 122) || (prev >= 48 && prev <= 57) {
          sb.write_char('_')
        }
      }
      sb.write_char(Int32::unsafe_to_char(cp + 32))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn pg_norm_compiled_param(v : @Sql.SqlValue) -> Json {
  match v {
    Null => Json::null()
    Bool(b) => Json::boolean(b)
    Int(n) => Json::number(n.to_double())
    Double(d) => Json::number(d)
    Text(s) => Json::string(s)
    Json(j) =>
      { "pgType": Json::number(@SqlPg.OID_JSONB.to_double()), "value": j }
    _ => Json::null()
  }
}

///|
fn pg_run_case(op : String, input : Json) -> Json raise {
  guard input is Object(m) else { fail("expected object input") }
  match op {
    "encode_startup" => {
      guard m.get("params") is Some(Array(arr)) else { fail("missing params") }
      let pairs : Array[(String, String)] = []
      for item in arr {
        guard item is Array([String(k), String(v)]) else { fail("bad param") }
        pairs.push((k, v))
      }
      { "hex": Json::string(pg_to_hex(@SqlPg.encode_startup(pairs[:]))) }
    }
    "encode_ssl_request" =>
      { "hex": Json::string(pg_to_hex(@SqlPg.encode_ssl_request())) }
    "encode_cancel_request" => {
      let pid = pg_jint(m, "pid")
      let secret = pg_from_hex(pg_jstr(m, "secretHex"))
      {
        "hex": Json::string(
          pg_to_hex(@SqlPg.encode_cancel_request(pid, secret[:])),
        ),
      }
    }
    "encode_password" =>
      {
        "hex": Json::string(
          pg_to_hex(@SqlPg.encode_password(pg_jstr(m, "password"))),
        ),
      }
    "encode_sasl_initial" => {
      let mech = pg_jstr(m, "mechanism")
      let data = pg_from_hex(pg_jstr(m, "dataHex"))
      {
        "hex": Json::string(
          pg_to_hex(@SqlPg.encode_sasl_initial(mech, data[:])),
        ),
      }
    }
    "encode_sasl_response" => {
      let data = pg_from_hex(pg_jstr(m, "dataHex"))
      { "hex": Json::string(pg_to_hex(@SqlPg.encode_sasl_response(data[:]))) }
    }
    "encode_parse" => {
      let name = pg_jstr(m, "name")
      let sql = pg_jstr(m, "sql")
      guard m.get("paramTypes") is Some(Array(ts)) else {
        fail("missing paramTypes")
      }
      let oids : Array[Int32] = ts.map(x => {
        match x {
          Number(n, ..) => n.to_int()
          _ => 0
        }
      })
      {
        "hex": Json::string(pg_to_hex(@SqlPg.encode_parse(name, sql, oids[:]))),
      }
    }
    "encode_bind" => {
      let portal = pg_jstr(m, "portal")
      let stmt = pg_jstr(m, "statement")
      guard m.get("params") is Some(Array(ps)) else { fail("missing params") }
      guard m.get("resultFormats") is Some(Array(rfs)) else {
        fail("missing resultFormats")
      }
      let params : Array[Bytes?] = []
      for p in ps {
        match p {
          Null => params.push(None)
          String(h) => params.push(Some(pg_from_hex(h)))
          _ => fail("bad param")
        }
      }
      let fmts : Array[Int32] = rfs.map(x => {
        match x {
          Number(n, ..) => n.to_int()
          _ => 0
        }
      })
      {
        "hex": Json::string(
          pg_to_hex(@SqlPg.encode_bind(portal, stmt, params[:], fmts[:])),
        ),
      }
    }
    "encode_execute" =>
      {
        "hex": Json::string(
          pg_to_hex(
            @SqlPg.encode_execute(pg_jstr(m, "portal"), pg_jint(m, "maxRows")),
          ),
        ),
      }
    "encode_describe" => {
      let kind = pg_jstr(m, "kind").code_unit_at(0).to_int().to_byte()
      {
        "hex": Json::string(
          pg_to_hex(@SqlPg.encode_describe(kind, pg_jstr(m, "name"))),
        ),
      }
    }
    "encode_close" => {
      let kind = pg_jstr(m, "kind").code_unit_at(0).to_int().to_byte()
      {
        "hex": Json::string(
          pg_to_hex(@SqlPg.encode_close(kind, pg_jstr(m, "name"))),
        ),
      }
    }
    "encode_sync" => { "hex": Json::string(pg_to_hex(@SqlPg.encode_sync())) }
    "encode_flush" => { "hex": Json::string(pg_to_hex(@SqlPg.encode_flush())) }
    "encode_terminate" =>
      { "hex": Json::string(pg_to_hex(@SqlPg.encode_terminate())) }
    "parse_stream" => {
      guard m.get("chunks") is Some(Array(chunks)) else {
        fail("missing chunks")
      }
      let reader = match m.get("maxMessageSize") {
        Some(Number(n, ..)) =>
          @SqlPg.MessageReader::new(max_message_size=n.to_int())
        _ => @SqlPg.MessageReader::new()
      }
      let msgs : Array[Json] = []
      let mut ok = true
      for c in chunks {
        guard c is String(h) else { fail("bad chunk") }
        reader.feed(pg_from_hex(h)[:])
        while true {
          let next = reader.next() catch {
            _ => {
              ok = false
              None
            }
          }
          if !ok {
            break
          }
          match next {
            Some(msg) => msgs.push(pg_norm_backend_msg(msg))
            None => break
          }
        }
        if !ok {
          break
        }
      }
      if !ok {
        { "ok": false }
      } else {
        { "ok": true, "messages": Json::array(msgs) }
      }
    }
    "array_element_oid" => {
      let arr_oid = pg_jint(m, "arrayOid")
      match @SqlPg.array_element_oid(arr_oid) {
        Some(e) => { "elementOid": Json::number(e.to_double()) }
        None => { "elementOid": Json::null() }
      }
    }
    "decode_binary" => {
      let oid = pg_jint(m, "oid")
      let bytes = pg_from_hex(pg_jstr(m, "hex"))
      let v = @SqlPg.decode_binary(oid, bytes[:])
      pg_norm_sql_value(oid, v)
    }
    "decode_binary_array" => {
      let arr_oid = pg_jint(m, "arrayOid")
      let bytes = pg_from_hex(pg_jstr(m, "hex"))
      let v = @SqlPg.decode_binary(arr_oid, bytes[:])
      pg_norm_sql_value(arr_oid, v)
    }
    "classify_sqlstate" => {
      let fields : Array[(String, String)] = [("M", "err")]
      if m.get("code") is Some(String(c)) {
        fields.push(("C", c))
      }
      if m.get("constraint") is Some(String(con)) {
        fields.push(("n", con))
      }
      let err = @SqlPg.error_from_fields(fields[:], operation="execute")
      match err.reason() {
        ConnectionError(_) => { "tag": "ConnectionError" }
        AuthenticationError(_) => { "tag": "AuthenticationError" }
        AuthorizationError(_) => { "tag": "AuthorizationError" }
        SqlSyntaxError(_) => { "tag": "SqlSyntaxError" }
        UniqueViolation(_, constraint~) =>
          { "tag": "UniqueViolation", "constraint": Json::string(constraint) }
        ConstraintError(_) => { "tag": "ConstraintError" }
        DeadlockError(_) => { "tag": "DeadlockError" }
        SerializationError(_) => { "tag": "SerializationError" }
        LockTimeoutError(_) => { "tag": "LockTimeoutError" }
        StatementTimeoutError(_) => { "tag": "StatementTimeoutError" }
        UnknownError(_) => { "tag": "UnknownError" }
      }
    }
    "md5_password" => {
      let user = pg_jstr(m, "user")
      let password = pg_jstr(m, "password")
      let salt = pg_from_hex(pg_jstr(m, "saltHex"))
      { "result": Json::string(@SqlPg.md5_password(user, password, salt[:])) }
    }
    "scram_exchange" => {
      let password = pg_jstr(m, "password")
      let nonce = pg_jstr(m, "nonce")
      let server_first = pg_jstr(m, "serverFirst")
      let server_final = pg_jstr(m, "serverFinal")
      let wrong_final = pg_jstr(m, "wrongFinal")
      let scram = @SqlPg.ScramClient::new(password, nonce~)
      let cf = scram.client_first()
      let cfin = scram.client_final(server_first)
      let fin_ok = try {
        scram.verify_server_final(server_final)
        true
      } catch {
        _ => false
      }
      let fin_wrong = try {
        scram.verify_server_final(wrong_final)
        true
      } catch {
        _ => false
      }
      {
        "clientFirst": Json::string(cf),
        "clientFinal": Json::string(cfin),
        "finishOk": Json::boolean(fin_ok),
        "finishWrongOk": Json::boolean(fin_wrong),
      }
    }
    "scram_reject" => {
      let scram = @SqlPg.ScramClient::new(
        pg_jstr(m, "password"),
        nonce=pg_jstr(m, "nonce"),
      )
      let _ = scram.client_first()
      let ok = try {
        let _ = scram.client_final(pg_jstr(m, "serverFirst"))
        true
      } catch {
        _ => false
      }
      { "ok": Json::boolean(ok) }
    }
    "compile" => {
      let name = pg_jstr(m, "name")
      let mode = pg_jstr(m, "mode")
      let without_transform = pg_jbool(m, "withoutTransform")
      let compiler = match mode {
        "default" => @Sql.Compiler::pg()
        "snake_json" =>
          @Sql.Compiler::pg(transform=pg_camel_to_snake, transform_json=true)
        "snake_no_json" =>
          @Sql.Compiler::pg(transform=pg_camel_to_snake, transform_json=false)
        _ => fail("unknown compiler mode")
      }
      let frag : @Sql.Fragment = match name {
        "basic_params" =>
          @Sql.literal("SELECT * FROM ") +
          @Sql.identifier("users") +
          @Sql.literal(" WHERE id = ") +
          @Sql.parameter(@Sql.SqlValue::Int(42L)) +
          @Sql.literal(" AND active = ") +
          @Sql.parameter(@Sql.SqlValue::Bool(true))
        "quote_escape" =>
          @Sql.literal("SELECT ") +
          @Sql.identifier("a\"b") +
          @Sql.literal(" FROM ") +
          @Sql.identifier("my.table")
        "snake_transform" | "snake_without_transform" =>
          @Sql.literal("SELECT ") +
          @Sql.identifier("userId") +
          @Sql.literal(" FROM ") +
          @Sql.identifier("userProfiles")
        "insert_multi" =>
          @Sql.literal("INSERT INTO users ") +
          @Sql.insert([
            [
              ("userId", @Sql.SqlValue::Int(1L)),
              ("firstName", @Sql.SqlValue::Text("Alice")),
            ],
            [
              ("userId", @Sql.SqlValue::Int(2L)),
              ("firstName", @Sql.SqlValue::Text("Bob")),
            ],
          ])
        "update_values" =>
          @Sql.literal("UPDATE users SET first_name = v.first_name FROM ") +
          @Sql.update_values(
            [
              [
                ("userId", @Sql.SqlValue::Int(1L)),
                ("firstName", @Sql.SqlValue::Text("Alice2")),
              ],
              [
                ("userId", @Sql.SqlValue::Int(2L)),
                ("firstName", @Sql.SqlValue::Text("Bob2")),
              ],
            ],
            "v",
          ) +
          @Sql.literal(" WHERE users.user_id = v.user_id")
        "pg_json_transform_on"
        | "pg_json_transform_off"
        | "pg_json_without_transform" =>
          @Sql.literal("INSERT INTO docs (meta) VALUES (") +
          @Sql.pg_json({ "userId": 1, "nestedObj": { "firstName": "Ada" } }) +
          @Sql.literal(")")
        _ => fail("unknown compile case: " + name)
      }
      let (sql, params) = compiler.compile(frag, without_transform~)
      {
        "sql": Json::string(sql),
        "params": Json::array(params.map(pg_norm_compiled_param)),
      }
    }
    _ => fail("unknown op: " + op)
  }
}

///|
test "oracle: sql_pg" {
  oracle_check(
    "sql_pg", oracle_sql_pg_fixture, oracle_sql_pg_allowlist, pg_run_case,
  )
}
