/// - **Overlay**: higher-order — Pure-sync bridge from `Schema[A]` to `@Config.Config[A]` via `to_codec_string_tree`.

///|
fn is_scalar_ast(ast : Ast) -> Bool {
  match ast {
    AString
    | ANumber
    | AInteger
    | ABoolean
    | ANull
    | AUnknown
    | ALiteral(_)
    | ADeclare(_) => true
    AArray(_) | ATuple(_) | ARecord(_, _) | AObject(_) | ASuspend(_) => false
    AUnion(members, _) => {
      for m in members {
        if !is_scalar_ast(m.ast) {
          return false
        }
      }
      true
    }
  }
}

///|
fn config_from_node(node : Node) -> @Config.Config[@json.Json] {
  match node.ast {
    AString
    | ANumber
    | AInteger
    | ABoolean
    | ANull
    | AUnknown
    | ALiteral(_)
    | ADeclare(_) => @Config.Config::string("").map(s => Json::string(s))
    AArray(elem) =>
      @Config.Config::array_of("", config_from_node(elem)).map(xs => {
        Json::array(xs)
      })
    ATuple(elems) => {
      let elem_cfgs : Array[@Config.Config[@json.Json]] = []
      for i in 0..<elems.length() {
        elem_cfgs.push(config_from_node(elems[i]).nested(i.to_string()))
      }
      let indexed = @Config.Config::all(elem_cfgs[:]).map(xs => Json::array(xs))
      let delimited = @Config.Config::string_array("").map(xs => {
        Json::array(xs.map(s => Json::string(s)))
      })
      indexed.or_else(delimited)
    }
    ARecord(val_node, _) =>
      @Config.Config::record_of("", config_from_node(val_node)).map(m => {
        Json::object(m)
      })
    AObject(props) => {
      let field_cfgs : Array[@Config.Config[(String, @json.Json)?]] = []
      for p in props {
        let key = p.key
        let child = config_from_node(p.node).nested(key)
        if p.required {
          field_cfgs.push(child.map(v => Some((key, v))))
        } else {
          field_cfgs.push(child.option().map(opt => opt.map(v => (key, v))))
        }
      }
      @Config.Config::all(field_cfgs[:]).map(entries => {
        let out : Map[String, @json.Json] = Map([])
        for entry in entries {
          if entry is Some((k, v)) {
            out[k] = v
          }
        }
        Json::object(out)
      })
    }
    AUnion(members, _) => {
      if members.length() == 0 {
        return @Config.Config::fail(
          @Config.ConfigError::InvalidData([], "empty union schema"),
        )
      }
      if is_scalar_ast(node.ast) {
        return @Config.Config::string("").map(s => Json::string(s))
      }
      let mut acc = config_from_node(members[0])
      for i in 1..<members.length() {
        acc = acc.or_else(config_from_node(members[i]))
      }
      acc
    }
    ASuspend(cell) =>
      @Config.Config::succeed(()).flat_map(_ => config_from_node(cell.force()))
  }
}

///|
/// Build a `@Config.Config[A]` that reads configuration data from a `@Config.ConfigProvider`,
/// optionally scoped under `path`, and decodes it through `codec.to_codec_string_tree()`
/// (Effect `Config.schema`). Schema validation failures are converted into
/// `@Config.ConfigError::InvalidData` carrying the formatted `Issue`.
pub fn[A] schema(codec : Schema[A], path? : String) -> @Config.Config[A] {
  let string_tree_codec = codec.to_codec_string_tree()
  let base_raw = config_from_node(string_tree_codec.node)
  let scoped_raw = match path {
    Some(p) if !p.is_empty() => base_raw.nested(p)
    _ => base_raw
  }
  scoped_raw.map_or_fail(json => {
    try string_tree_codec.decode_unknown(json) catch {
      SchemaError(issue) => Err(issue.format())
    } noraise {
      value => Ok(value)
    }
  })
}
