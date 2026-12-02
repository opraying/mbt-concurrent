///|
fn parse_test_json(s : String) -> Json raise {
  @json.parse(s)
}

///|
test "JsonSchema: sanitize, get_reference_key, rewrite_refs" {
  assert_eq(
    @Schema.sanitize_open_api_components_schemas_key("User.Profile-1_v2"),
    "User.Profile-1_v2",
  )
  assert_eq(
    @Schema.sanitize_open_api_components_schemas_key("User Profile/v1"),
    "User_Profile_v1",
  )
  assert_eq(@Schema.sanitize_open_api_components_schemas_key(""), "_")

  assert_eq(@Schema.get_reference_key("#/$defs/User"), Some("User"))
  assert_eq(@Schema.get_reference_key("#/$defs/a~1b~0c"), Some("a/b~c"))
  assert_eq(@Schema.get_reference_key("#/definitions/User"), None)
  assert_eq(@Schema.get_reference_key("#/$defs/User/properties/name"), None)
  assert_eq(@Schema.get_reference_key("https://example.com/user.json"), None)

  let raw = parse_test_json(
    (
      #|{"type":"object","properties":{"u":{"$ref":"#/$defs/User"},"list":{"type":"array","items":{"$dynamicRef":"#/$defs/Item"}}}}
    ),
  )
  let rewritten = @Schema.rewrite_refs(raw, r => {
    if r.has_prefix("#/$defs/") {
      "#/components/schemas/" + (r.to_array()[8:] |> String::from_array)
    } else {
      r
    }
  })
  assert_eq(
    rewritten.stringify(),
    (
      #|{"type":"object","properties":{"u":{"$ref":"#/components/schemas/User"},"list":{"type":"array","items":{"$dynamicRef":"#/components/schemas/Item"}}}}
    ),
  )
}

///|
test "JsonSchema: from_schema_draft2020_12 and from_schema_draft07" {
  let raw2020 = parse_test_json(
    (
      #|{"type":"number","minimum":0,"$defs":{"Pos":{"type":"integer","minimum":1}}}
    ),
  )
  let doc2020 = @Schema.JsonSchemaDocument::from_schema_draft2020_12(raw2020)
  assert_eq(doc2020.schema.stringify(), "{\"type\":\"number\",\"minimum\":0}")
  assert_true(doc2020.definitions.contains("Pos"))

  let raw07 = parse_test_json(
    (
      #|{"$schema":"http://json-schema.org/draft-07/schema#","$id":"https://example.com/s#root","type":"array","items":[{"type":"string"},{"$ref":"#/definitions/Age"}],"additionalItems":{"type":"boolean"},"dependencies":{"a":["b"],"c":{"type":"object"}},"definitions":{"Age":{"type":"integer"}}}
    ),
  )
  let doc07 = @Schema.JsonSchemaDocument::from_schema_draft07(raw07)
  assert_true(doc07.definitions.contains("Age"))
  match doc07.schema {
    Object(m) => {
      assert_eq(m.get("$schema"), Some(Json::string(@Schema.draft_2020_12_uri)))
      assert_eq(m.get("$id"), Some(Json::string("https://example.com/s")))
      assert_eq(m.get("$anchor"), Some(Json::string("root")))
      assert_true(m.contains("prefixItems"))
      assert_eq(m.get("items"), Some(parse_test_json("{\"type\":\"boolean\"}")))
      assert_true(m.contains("dependentRequired"))
      assert_true(m.contains("dependentSchemas"))
      match m.get("prefixItems") {
        Some(Array(xs)) =>
          assert_eq(xs[1].stringify(), "{\"$ref\":\"#/$defs/Age\"}")
        _ => fail("expected prefixItems array")
      }
    }
    _ => fail("expected object schema")
  }
}

///|
test "JsonSchema: from_schema_open_api3_1 and from_schema_open_api3_0" {
  let raw31 = parse_test_json(
    (
      #|{"$schema":"https://spec.openapis.org/oas/3.1/dialect/base","type":"object","example":{"x":1},"examples":[{"x":2}],"properties":{"u":{"$ref":"#/components/schemas/User"},"embedded":{"$id":"https://other.test/a","properties":{"r":{"$ref":"#/components/schemas/Local"}}}}}
    ),
  )
  let doc31 = @Schema.JsonSchemaDocument::from_schema_open_api3_1(raw31)
  match doc31.schema {
    Object(m) => {
      assert_eq(m.get("$schema"), Some(Json::string(@Schema.draft_2020_12_uri)))
      assert_false(m.contains("example"))
      assert_eq(
        m.get("examples"),
        Some(parse_test_json("[{\"x\":1},{\"x\":2}]")),
      )
      match m.get("properties") {
        Some(Object(props)) => {
          assert_eq(
            props.get("u"),
            Some(parse_test_json("{\"$ref\":\"#/$defs/User\"}")),
          )
          // Embedded `$id` resource must keep its own component ref untouched.
          match props.get("embedded") {
            Some(Object(emb)) =>
              match emb.get("properties") {
                Some(Object(ep)) =>
                  assert_eq(
                    ep.get("r"),
                    Some(
                      parse_test_json(
                        "{\"$ref\":\"#/components/schemas/Local\"}",
                      ),
                    ),
                  )
                _ => fail("expected embedded properties")
              }
            _ => fail("expected embedded object")
          }
        }
        _ => fail("expected properties")
      }
    }
    _ => fail("expected object schema")
  }

  let raw30 = parse_test_json(
    (
      #|{"type":"object","properties":{"name":{"type":"string","nullable":true,"example":"Alice"},"score":{"type":"number","minimum":0,"exclusiveMinimum":true,"maximum":10,"exclusiveMaximum":false},"ref":{"nullable":true,"allOf":[{"$ref":"#/components/schemas/Ref"}]}}}
    ),
  )
  let doc30 = @Schema.JsonSchemaDocument::from_schema_open_api3_0(raw30)
  match doc30.schema {
    Object(m) =>
      match m.get("properties") {
        Some(Object(props)) => {
          assert_eq(
            props.get("name"),
            Some(
              parse_test_json(
                "{\"type\":[\"string\",\"null\"],\"examples\":[\"Alice\"]}",
              ),
            ),
          )
          assert_eq(
            props.get("score"),
            Some(
              parse_test_json(
                "{\"type\":\"number\",\"exclusiveMinimum\":0,\"maximum\":10}",
              ),
            ),
          )
          assert_eq(
            props.get("ref"),
            Some(
              parse_test_json(
                "{\"anyOf\":[{\"$ref\":\"#/$defs/Ref\"},{\"type\":\"null\"}]}",
              ),
            ),
          )
        }
        _ => fail("expected properties")
      }
    _ => fail("expected object")
  }
}

///|
test "JsonSchema: to_document_draft07_with_definitions_path and to_document_draft04" {
  let doc = @Schema.JsonSchemaDocument::from_schema_draft2020_12(
    parse_test_json(
      (
        #|{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"array","prefixItems":[{"$ref":"#/$defs/User"}],"items":false,"$defs":{"User":{"type":"number","const":5,"exclusiveMinimum":0}}}
      ),
    ),
  )
  let d07 = doc.to_document_draft07_with_definitions_path(definitions_path=[
    "components", "schemas",
  ])
  match d07.schema {
    Object(m) => {
      assert_eq(m.get("$schema"), Some(Json::string(@Schema.draft_07_uri)))
      assert_eq(
        m.get("items"),
        Some(parse_test_json("[{\"$ref\":\"#/components/schemas/User\"}]")),
      )
      assert_eq(m.get("additionalItems"), Some(Json::boolean(false)))
    }
    _ => fail("expected object")
  }

  let d04 = doc.to_document_draft04()
  match d04.schema {
    Object(m) => {
      assert_eq(m.get("$schema"), Some(Json::string(@Schema.draft_04_uri)))
      assert_eq(
        m.get("items"),
        Some(parse_test_json("[{\"$ref\":\"#/definitions/User\"}]")),
      )
      // Boolean `false` lowered to `{"not":{}}` in Draft-04
      assert_eq(m.get("additionalItems"), Some(parse_test_json("{\"not\":{}}")))
    }
    _ => fail("expected object")
  }
  match d04.definitions.get("User") {
    Some(Object(um)) => {
      assert_eq(um.get("enum"), Some(parse_test_json("[5]")))
      assert_eq(um.get("minimum"), Some(Json::number(0.0)))
      assert_eq(um.get("exclusiveMinimum"), Some(Json::boolean(true)))
    }
    _ => fail("expected User def")
  }

  // Test `if`/`then`/`else` and `contains` lowering in Draft-04
  let cond_doc = @Schema.JsonSchemaDocument::from_schema_draft2020_12(
    parse_test_json(
      (
        #|{"if":{"type":"string"},"then":{"minLength":1},"else":{"type":"number"},"contains":{"type":"integer"}}
      ),
    ),
  )
  let cond04 = cond_doc.to_document_draft04()
  match cond04.schema {
    Object(m) => {
      assert_false(m.contains("if"))
      assert_false(m.contains("contains"))
      match m.get("allOf") {
        Some(Array(xs)) => assert_eq(xs.length(), 2)
        _ => fail("expected lowered allOf with 2 clauses")
      }
    }
    _ => fail("expected object")
  }
}

///|
test "JsonSchema: to_multi_document_open_api3_1 key sanitization and collision allocation" {
  let defs : Map[String, Json] = Map([])
  defs["User"] = parse_test_json("{\"type\":\"object\"}")
  defs["Bad Key"] = parse_test_json("{\"type\":\"string\"}")
  defs["Bad/Key"] = parse_test_json("{\"type\":\"integer\"}")
  defs["Bad_Key"] = parse_test_json("{\"type\":\"boolean\"}")
  let multi = @Schema.JsonSchemaMultiDocument::make(
    [
      parse_test_json("{\"$ref\":\"#/$defs/User\"}"),
      parse_test_json("{\"$ref\":\"#/$defs/Bad%20Key\"}"),
      parse_test_json("{\"$ref\":\"#/$defs/Bad~1Key\"}"),
      parse_test_json("{\"$ref\":\"https://example.com/ext.json\"}"),
    ],
    definitions=defs,
  )
  let oas = multi.to_multi_document_open_api3_1()
  assert_eq(oas.dialect, "openapi-3.1")
  assert_eq(
    oas.schemas[0].stringify(),
    "{\"$ref\":\"#/components/schemas/User\"}",
  )
  // `Bad_Key` already occupied, so `Bad Key` -> `Bad_Key_1` and `Bad/Key` -> `Bad_Key_2` (sorted order)
  assert_eq(
    oas.schemas[1].stringify(),
    "{\"$ref\":\"#/components/schemas/Bad_Key_1\"}",
  )
  assert_eq(
    oas.schemas[2].stringify(),
    "{\"$ref\":\"#/components/schemas/Bad_Key_2\"}",
  )
  assert_eq(
    oas.schemas[3].stringify(),
    "{\"$ref\":\"https://example.com/ext.json\"}",
  )
  assert_true(oas.definitions.contains("User"))
  assert_true(oas.definitions.contains("Bad_Key"))
  assert_true(oas.definitions.contains("Bad_Key_1"))
  assert_true(oas.definitions.contains("Bad_Key_2"))
  assert_true(oas.to_json().stringify().contains("\"openapi-3.1\""))
}

///|
test "Getter & Transformation: core combinators, snake_to_camel, split_key_value, tree records" {
  // succeed, omit, passthrough, compose, map
  let g_succ : @Schema.Getter[Int32, String] = @Schema.Getter::succeed(42)
  assert_eq(g_succ.run(None), Some(42))
  assert_eq(g_succ.map(n => n + 1).run(Some("x")), Some(43))

  let g_omit : @Schema.Getter[String, String] = @Schema.Getter::omit()
  assert_eq(g_omit.run(Some("secret")), None)

  let g_pass : @Schema.Getter[String, String] = @Schema.Getter::passthrough()
    .compose(@Schema.Getter::passthrough_supertype())
    .compose(@Schema.Getter::passthrough_subtype())
  assert_eq(g_pass.run(Some("ok")), Some("ok"))
  assert_eq(g_pass.run(None), None)

  // transform_optional
  let skip_empty : @Schema.Getter[String, String] = @Schema.Getter::transform_optional(o => {
      match o {
        Some(s) if s.length() > 0 => Some(s)
        _ => None
      }
    },
  )
  assert_eq(skip_empty.run(Some("")), None)
  assert_eq(skip_empty.run(Some("hi")), Some("hi"))

  // fail, forbidden, forbidden_encoding
  let g_fail : @Schema.Getter[Int32, String] = @Schema.Getter::fail(_ => {
    @Schema.Issue::InvalidValue(actual=None, message="bad")
  })
  let failed = try {
    ignore(g_fail.run(Some("x")))
    false
  } catch {
    @Schema.SchemaError(InvalidValue(message="bad", ..)) => true
    _ => false
  }
  assert_true(failed)

  let g_forb : @Schema.Getter[String, String] = @Schema.Getter::forbidden_encoding()
  let forb_ok = try {
    ignore(g_forb.run(Some("x")))
    false
  } catch {
    @Schema.SchemaError(Forbidden(..)) => true
    _ => false
  }
  assert_true(forb_ok)

  // snake_to_camel / camel_to_snake
  assert_eq(
    @Schema.Getter::snake_to_camel().run(Some("user_first_name")),
    Some("userFirstName"),
  )
  assert_eq(
    @Schema.Getter::camel_to_snake().run(Some("userFirstName")),
    Some("user_first_name"),
  )
  assert_eq(@Schema.Getter::snake_to_camel().run(Some("__")), Some(""))

  // split & split_key_value / join_key_value
  assert_eq(@Schema.Getter::split().run(Some("")), Some([]))
  assert_eq(
    @Schema.Getter::split(separator=";").run(Some("a;b;c")),
    Some(["a", "b", "c"]),
  )

  let kv_t = @Schema.Transformation::split_key_value(
    separator=";",
    key_value_separator=":",
    trim=true,
    keep_empty_values=true,
  )
  let kv_schema = @Schema.Schema::string().with_transformation(kv_t)
  let decoded_kv = kv_schema.decode(
    Json::string(" host : localhost ; empty : ; skip "),
  )
  assert_eq(decoded_kv.get("host"), Some("localhost"))
  assert_eq(decoded_kv.get("empty"), Some(""))
  assert_false(decoded_kv.contains("skip"))

  // Transformation compose & decode_to_with
  let s2c = @Schema.Transformation::snake_to_camel()
  let upper_t = @Schema.Transformation::transform(decode=s => s + "!", encode=s => {
    if s.has_suffix("!") {
      s.to_array()[:s.length() - 1] |> String::from_array
    } else {
      s
    }
  })
  let composed = s2c.compose_transformation(upper_t)
  let target = @Schema.Schema::string().check(@Schema.is_min_length(3))
  let pipeline = @Schema.Schema::string().decode_to_with(target, composed)
  assert_eq(pipeline.decode(Json::string("hello_world")), "helloWorld!")
  assert_eq(pipeline.encode("helloWorld!"), Json::string("hello_world"))
  assert_true(pipeline.decode_result(Json::string("a")) is Err(_))

  // Bracket-path make_tree_record & collect_bracket_path_entries
  let tree = @Schema.Getter::make_tree_record([
    ("user[name]", Json::string("Alice")),
    ("user[tags][]", Json::string("admin")),
    ("user[tags][]", Json::string("editor")),
    ("scores[0]", Json::number(10.0)),
    ("scores[1]", Json::number(20.0)),
  ])
  let flat = @Schema.Getter::collect_bracket_path_entries(tree)
  assert_true(flat.contains(("user[name]", Json::string("Alice"))))
  assert_true(flat.contains(("user[tags]", Json::string("admin"))))
  assert_true(flat.contains(("user[tags]", Json::string("editor"))))
}

///|
test "SchemaIssue: make_composite_at_key, make_single, normalize_filter_output, hooks" {
  let inner = @Schema.Issue::MissingKey
  let comp = @Schema.Issue::make_composite_at_key(
    "User",
    Key("email"),
    inner,
    actual=Json::empty_object(),
  )
  assert_true(comp.format().contains("Missing key"))
  assert_true(comp.format().contains("[\"email\"]"))

  assert_eq(@Schema.Issue::make_single(Pass), None)
  assert_true(
    @Schema.Issue::make_single(Fail, actual=Json::number(1.0)) is Some(_),
  )
  assert_eq(
    @Schema.Issue::make_single(Message("too short")),
    Some(@Schema.Issue::InvalidValue(actual=None, message="too short")),
  )
  let norm_many = @Schema.Issue::normalize_filter_output(
    "Form",
    Many([
      Pass,
      Message("err1"),
      AtPath(
        [Key("pw")],
        @Schema.Issue::InvalidValue(actual=None, message="mismatch"),
      ),
    ]),
  )
  match norm_many {
    Some(Composite(issues~, ..)) => assert_eq(issues.length(), 2)
    _ => fail("expected Composite with 2 issues")
  }

  let f_issue = @Schema.Issue::Filter(
    actual=Some(Json::string("x")),
    expected="min 3",
    issue=@Schema.Issue::InvalidValue(
      actual=Some(Json::string("x")),
      message="custom msg",
    ),
  )
  assert_eq(@Schema.Issue::default_check_hook(f_issue), Some("custom msg"))
  assert_eq(
    @Schema.Issue::default_leaf_hook(@Schema.Issue::MissingKey),
    "Missing key",
  )
  let custom_fmt = f_issue.format_with_hooks(check_hook=_ => Some("OVERRIDDEN"))
  assert_eq(custom_fmt, "OVERRIDDEN")
}

///|
test "Schema: make, declare_constructor, annotate_encoded, flip, encode_keys, extend_to, fields_assign" {
  let pos_int = @Schema.Schema::int().check(@Schema.is_positive())
  assert_eq(pos_int.make(5), 5)
  let bad_make = try {
    ignore(pos_int.make(-1))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad_make)

  let even_schema = @Schema.Schema::declare_constructor(
    decode=j => {
      match j {
        Number(n, ..) => n.to_int()
        _ => fail("not a number")
      }
    },
    encode=n => Json::number(n.to_double()),
    validate=n => if n % 2 != 0 { fail("must be even") },
    expected="even int",
  )
  assert_eq(even_schema.make(4), 4)
  assert_false(even_schema.is_valid(3))

  let ann_enc = @Schema.Schema::int().annotate_encoded(
    title="Age",
    examples=[Json::number(25.0)],
    default=Json::number(18.0),
  )
  assert_eq(ann_enc.annotations().title, Some("Age"))
  assert_eq(ann_enc.annotations().default, Some(Json::number(18.0)))

  // flip on Schema[Json]
  let wrap_json = @Schema.Schema::json().transform(
    decode=j => Json::array([j]),
    encode=j => {
      match j {
        Array(xs) if xs.length() == 1 => xs[0]
        _ => j
      }
    },
  )
  let flipped = wrap_json.flip()
  assert_eq(
    flipped.decode(Json::array([Json::string("hi")])),
    Json::string("hi"),
  )
  assert_eq(
    flipped.encode(Json::string("hi")),
    Json::array([Json::string("hi")]),
  )

  // Field::annotate_key, resolve_annotations_key, tag_default_omit, with_decoding_default_type_key, fields_assign
  let name_field = @Schema.Field::required("name", @Schema.Schema::string()).annotate_key(
    description="User login",
    message_missing_key="Username is required",
  )
  assert_eq(
    name_field.resolve_annotations_key().description,
    Some("User login"),
  )

  let tag_field = @Schema.Field::tag_default_omit("_tag", "User")
  let role_field = @Schema.Field::with_decoding_default_type_key(
    "role",
    @Schema.Schema::string(),
    () => "member",
    omit_on_encode=true,
  )
  let group = @Schema.Fields::one(name_field).fields_assign(
    @Schema.Fields::one(tag_field).and_field(role_field),
  )
  let user_schema = @Schema.Schema::object(group)
    .encode_keys([("name", "full_name")])
    .extend_to(triple => triple.0 + ":" + triple.1.1)

  let dec = user_schema.decode(parse_test_json("{\"full_name\":\"Alice\"}"))
  assert_eq(dec.0.0, "Alice")
  assert_eq(dec.0.1.1, "member")
  assert_eq(dec.1, "Alice:member")
  // On encode: `full_name` renamed back, `_tag` and `role` omitted, derived suffix stripped!
  assert_eq(user_schema.encode(dec).stringify(), "{\"full_name\":\"Alice\"}")

  // Missing key uses custom `message_missing_key`
  match user_schema.decode_result(Json::empty_object()) {
    Err(issue) => assert_true(issue.format().contains("Username is required"))
    Ok(_) => fail("expected missing key error")
  }
}

///|
test "Schema: middleware, catch_decoding/encoding, constraints, checks, codecs, xml, differ" {
  let log : Array[String] = []
  let mw_schema = @Schema.Schema::int()
    .middleware_decoding(run => {
      log.push("dec")
      run()
    })
    .middleware_encoding(run => {
      log.push("enc")
      run()
    })
  assert_eq(mw_schema.decode(Json::number(7.0)), 7)
  assert_eq(mw_schema.encode(7), Json::number(7.0))
  assert_eq(log, ["dec", "enc"])

  let caught_dec = @Schema.Schema::int().catch_decoding(_ => 99)
  assert_eq(caught_dec.decode(Json::string("oops")), 99)

  let caught_dec_ctx = @Schema.Schema::int().catch_decoding_with_context((_, j) => {
    match j {
      String(s) => s.length()
      _ => 0
    }
  })
  assert_eq(caught_dec_ctx.decode(Json::string("abcd")), 4)

  let caught_enc = @Schema.Schema::int()
    .check(@Schema.is_positive())
    .catch_encoding(_ => Json::number(0.0))
  assert_eq(caught_enc.encode(-5), Json::number(0.0))

  let caught_enc_ctx = @Schema.Schema::int()
    .check(@Schema.is_positive())
    .catch_encoding_with_context((_, v) => Json::number((-v).to_double()))
  assert_eq(caught_enc_ctx.encode(-5), Json::number(5.0))

  let def_type = @Schema.Schema::int().with_decoding_default_type(() => 123)
  assert_eq(def_type.decode(Json::null()), 123)
  assert_eq(def_type.decode(Json::number(5.0)), 5)

  // with_array_length_constraints
  let bounded = @Schema.Schema::int()
    .array()
    .with_array_length_constraints(minimum=1, maximum=2)
  assert_true(bounded.decode_result(parse_test_json("[1,2]")) is Ok(_))
  assert_true(bounded.decode_result(parse_test_json("[]")) is Err(_))
  assert_true(bounded.decode_result(parse_test_json("[1,2,3]")) is Err(_))

  // is_pattern, is_property_names, is_unique_key
  let pat_schema = @Schema.Schema::string().check(
    @Schema.is_pattern("^[A-Z]+$", matches=s => {
      if s.length() == 0 {
        return false
      }
      for c in s {
        if c < 'A' || c > 'Z' {
          return false
        }
      }
      true
    }),
  )
  assert_true(pat_schema.decode_result(Json::string("ABC")) is Ok(_))
  assert_true(pat_schema.decode_result(Json::string("abc")) is Err(_))
  assert_true(
    pat_schema.to_json_schema().stringify().contains("\"pattern\":\"^[A-Z]+$\""),
  )

  let prop_names = @Schema.Schema::record(@Schema.Schema::int()).check(
    @Schema.is_property_names(
      @Schema.Schema::string().check(@Schema.is_lowercased()),
    ),
  )
  assert_true(prop_names.decode_result(parse_test_json("{\"ok\":1}")) is Ok(_))
  assert_true(
    prop_names.decode_result(parse_test_json("{\"Bad\":1}")) is Err(_),
  )

  let uk_check : @Schema.Check[Array[(String, Int32)]] = @Schema.is_unique_key()
  assert_eq(uk_check.run([("a", 1), ("b", 2)]), None)
  assert_true(uk_check.run([("a", 1), ("a", 2)]) is Some(_))

  // to_codec_json, to_codec_array_from_single, to_codec_go_json, to_codec_string_tree
  let arr_single = @Schema.Schema::string().array().to_codec_array_from_single()
  assert_eq(arr_single.decode(Json::string("one")), ["one"])
  assert_eq(arr_single.decode(parse_test_json("[\"a\",\"b\"]")), ["a", "b"])
  assert_eq(
    arr_single.to_codec_json().encode(["x"]),
    parse_test_json("[\"x\"]"),
  )

  let go_schema = @Schema.Schema::struct3(
    @Schema.Field::required("names", @Schema.Schema::string().array()),
    @Schema.Field::required(
      "labels",
      @Schema.Schema::record(@Schema.Schema::string()),
    ),
    @Schema.Field::optional("status", @Schema.Schema::string()),
    build=(a, b, c) => (a, b, c),
    deconstruct=t => t,
  ).to_codec_go_json()
  let go_val = go_schema.decode(
    parse_test_json("{\"names\":null,\"labels\":null,\"status\":null}"),
  )
  assert_eq(go_val.0, [])
  assert_eq(go_val.1.length(), 0)
  assert_eq(go_val.2, None)

  let st_schema = @Schema.Schema::struct2(
    @Schema.Field::required("count", @Schema.Schema::int()),
    @Schema.Field::required("active", @Schema.Schema::bool()),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  ).to_codec_string_tree()
  assert_eq(
    st_schema.decode(parse_test_json("{\"count\":\"42\",\"active\":\"true\"}")),
    (42, true),
  )
  assert_eq(
    st_schema.encode((42, true)),
    parse_test_json("{\"count\":\"42\",\"active\":\"true\"}"),
  )

  // to_encoder_xml
  let xml_enc = @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("age", @Schema.Schema::int()),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  ).to_encoder_xml(root_name="user", pretty=false)
  assert_eq(
    xml_enc(("A&B", 30)),
    "<user><age>30</age><name>A&amp;B</name></user>",
  )

  // to_differ_json_patch
  let person_schema = @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("age", @Schema.Schema::int()),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  )
  let differ = person_schema.to_differ_json_patch()
  let patch = differ.diff(("Alice", 30), ("Alice", 31))
  assert_false(patch.is_empty())
  assert_eq(differ.patch(patch, ("Alice", 30)), ("Alice", 31))
}

///|
test "TestSchema: assert_decode, assert_encode, assert_make, verify_round_trip, verify_generation" {
  let schema = @Schema.Schema::struct2(
    @Schema.Field::required(
      "id",
      @Schema.Schema::int().check(@Schema.is_positive()),
    ),
    @Schema.Field::required("tag", @Schema.Schema::non_empty_string()),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  )
  let ts = @Schema.TestSchema::make(schema)
  assert_eq(ts.assert_make((1, "ok")), (1, "ok"))
  ignore(ts.assert_make_fail((0, "ok"), expected_message="positive"))
  ts.assert_decode(parse_test_json("{\"id\":7,\"tag\":\"hi\"}"), (7, "hi"))
  ignore(ts.assert_decode_fail(parse_test_json("{\"id\":-2,\"tag\":\"\"}")))
  ts.assert_encode((7, "hi"), parse_test_json("{\"id\":7,\"tag\":\"hi\"}"))
  ignore(ts.assert_encode_fail((-1, "hi")))
  ts.verify_round_trip(seed=42UL, runs=15)
  ts.verify_generation(seed=42UL, runs=15)
}
