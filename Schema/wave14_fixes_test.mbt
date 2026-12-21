///|
test "Schema::suspend cycle and depth guard in string_tree and null check" {
  let slot : Ref[@Schema.Schema[Json]?] = Ref(None)
  let rec = @Schema.Schema::suspend(() => {
    match slot.val {
      Some(s) => s
      None => @Schema.Schema::json()
    }
  })
  // Direct self-cycle through union / suspend
  slot.val = Some(
    @Schema.Schema::union([
      rec,
      @Schema.Schema::string().transform(decode=s => Json::string(s), encode=j => {
        j.stringify()
      }),
    ]),
  )
  // to_codec_string_tree must terminate cleanly on cyclic schema
  let codec = rec.to_codec_string_tree()
  assert_eq(codec.decode(Json::string("hello")), Json::string("hello"))
  // Recursive tree schema decodes normal nesting and rejects >128 depth cleanly
  let tree_slot : Ref[@Schema.Schema[Int32]?] = Ref(None)
  let tree = @Schema.Schema::suspend(() => {
    match tree_slot.val {
      Some(s) => s
      None => @Schema.Schema::int()
    }
  })
  let node = @Schema.Schema::union([
    @Schema.Schema::int(),
    @Schema.Schema::struct1(
      @Schema.Field::required("next", tree),
      build=n => n + 1,
      deconstruct=n => n - 1,
    ),
  ])
  tree_slot.val = Some(node)
  let tree_codec = tree.to_codec_string_tree()
  assert_eq(tree_codec.decode({ "next": { "next": "5" } }), 7)
  // Build a 270-deep nested JSON object: must return SchemaError, not stack overflow
  let mut deep : Json = Json::string("1")
  for _ in 0..<270 {
    let m : Map[String, Json] = Map([])
    m["next"] = deep
    deep = Json::object(m)
  }
  let res : Result[Int32, Error] = Ok(tree_codec.decode(deep)) catch {
    e => Err(e)
  }
  assert_true(res is Err(_))
}

///|
test "VariantStruct optional field omits MissingKey on encode/validate and field_evolve preserves optionality" {
  let name = @Schema.VariantField::new("name", @Schema.Schema::string())
  let bio = @Schema.Model::optional_option("bio", @Schema.Schema::string())
  let bio_evolved = @Schema.Model::field_evolve(
    @Schema.Model::optional_option("bio2", @Schema.Schema::string()),
    [
      (
        "select",
        s => {
          s.check(
            @Schema.make_filter(
              opt => {
                match opt {
                  None => true
                  Some(v) => v.length() >= 2
                }
              },
              expected="bio2 length >= 2",
            ),
          )
        },
      ),
    ],
  )
  let s = @Schema.VariantStruct::new().add(name).add(bio).add(bio_evolved)
  // Missing optional keys in Record should encode & validate cleanly without MissingKey
  let rec = @Schema.Record::new().set(name, "Ada")
  let select_s = s.extract("select")
  select_s.validate(rec)
  assert_eq(select_s.encode(rec), { "name": "Ada" })
  // Decoding with bio & bio2 omitted works even after field_evolve
  let decoded = select_s.decode({ "name": "Ada" })
  assert_eq(decoded.get(name), Some("Ada"))
  assert_eq(decoded.get(bio), Some(None))
  assert_eq(decoded.get(bio_evolved), Some(None))
  // Decoding with invalid evolved value fails the evolved check
  let bad : Result[@Schema.Record, Error] = Ok(
    select_s.decode({ "name": "Ada", "bio2": "x" }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad is Err(_))
  // Valid evolved value succeeds
  let ok = select_s.decode({ "name": "Ada", "bio2": "hi" })
  assert_eq(ok.get(bio_evolved), Some(Some("hi")))
}

///|
test "JSON Schema non-root duplicate identifier allocates distinct $defs names" {
  let a = @Schema.Schema::string()
    .check(@Schema.is_min_length(5))
    .annotate(identifier="Item")
  let b = @Schema.Schema::int().annotate(identifier="Item")
  let c = @Schema.Schema::string()
    .check(@Schema.is_max_length(10))
    .annotate(identifier="Item")
  let d = @Schema.Schema::string()
    .check(@Schema.is_min_length(5))
    .annotate(identifier="Item", description="Site desc")
  let root = @Schema.Schema::struct4(
    @Schema.Field::required("a", a),
    @Schema.Field::required("b", b),
    @Schema.Field::required("c", c),
    @Schema.Field::required("d", d),
    build=(x, y, z, w) => (x, y, z, w),
    deconstruct=t => t,
  )
  let js = root.to_json_schema()
  guard js is Object(m) else { fail("expected object") }
  guard m.get("$defs") is Some(Object(defs)) else { fail("expected $defs") }
  // a & d share "Item" (string); b (int) and c (minLength 3) get distinct defs
  assert_true(defs.contains("Item"))
  assert_true(defs.contains("Item_2"))
  assert_true(defs.contains("Item_3"))
  assert_eq(defs.length(), 3)
  guard m.get("properties") is Some(Object(props)) else {
    fail("expected properties")
  }
  assert_eq(props.get("a"), Some({ "$ref": "#/$defs/Item" }))
  assert_eq(props.get("b"), Some({ "$ref": "#/$defs/Item_2" }))
  assert_eq(props.get("c"), Some({ "$ref": "#/$defs/Item_3" }))
  assert_eq(
    props.get("d"),
    Some({ "$ref": "#/$defs/Item", "description": "Site desc" }),
  )
}

///|
test "OpenAPI 3.0 nullable: true handles enum, anyOf, oneOf, and multi-allOf" {
  let enum_doc = @Schema.JsonSchemaDocument::from_schema_open_api3_0({
    "enum": ["a", "b"],
    "nullable": true,
  })
  guard enum_doc.to_json() is Object(em) else { fail("expected object") }
  assert_eq(em.get("enum"), Some(["a", "b", null]))

  let typed_enum_doc = @Schema.JsonSchemaDocument::from_schema_open_api3_0({
    "type": "string",
    "enum": ["a", "b"],
    "nullable": true,
  })
  guard typed_enum_doc.to_json() is Object(te) else { fail("expected object") }
  assert_eq(te.get("type"), Some(["string", "null"]))
  assert_eq(te.get("enum"), Some(["a", "b", null]))

  let any_of_doc = @Schema.JsonSchemaDocument::from_schema_open_api3_0({
    "anyOf": [{ "type": "string" }, { "type": "integer" }],
    "nullable": true,
  })
  guard any_of_doc.to_json() is Object(ao) else { fail("expected object") }
  assert_eq(
    ao.get("anyOf"),
    Some([{ "type": "string" }, { "type": "integer" }, { "type": "null" }]),
  )

  let one_of_doc = @Schema.JsonSchemaDocument::from_schema_open_api3_0({
    "oneOf": [{ "type": "string" }, { "type": "integer" }],
    "nullable": true,
  })
  guard one_of_doc.to_json() is Object(oo) else { fail("expected object") }
  assert_eq(
    oo.get("oneOf"),
    Some([{ "type": "string" }, { "type": "integer" }, { "type": "null" }]),
  )

  let multi_all_of_doc = @Schema.JsonSchemaDocument::from_schema_open_api3_0({
    "allOf": [
      { "type": "object", "required": ["a"] },
      { "type": "object", "required": ["b"] },
    ],
    "nullable": true,
  })
  guard multi_all_of_doc.to_json() is Object(ma) else {
    fail("expected object")
  }
  assert_true(ma.get("allOf") is None)
  assert_true(ma.get("anyOf") is Some(Array(_)))
}

///|
test "Draft-07 and Draft-04 merge colliding dependentRequired and dependentSchemas" {
  let doc = @Schema.JsonSchemaDocument::from_schema_draft2020_12({
    "type": "object",
    "dependentRequired": { "a": ["b"] },
    "dependentSchemas": { "a": { "properties": { "c": { "type": "string" } } } },
  })
  let d07 = doc.to_document_draft07().to_json()
  guard d07 is Object(m07) else { fail("expected object") }
  guard m07.get("dependencies") is Some(Object(deps07)) else {
    fail("expected dependencies")
  }
  assert_eq(
    deps07.get("a"),
    Some({
      "allOf": [
        { "required": ["b"] },
        { "properties": { "c": { "type": "string" } } },
      ],
    }),
  )

  let d04 = doc.to_document_draft04().to_json()
  guard d04 is Object(m04) else { fail("expected object") }
  guard m04.get("dependencies") is Some(Object(deps04)) else {
    fail("expected dependencies")
  }
  assert_eq(
    deps04.get("a"),
    Some({
      "allOf": [
        { "required": ["b"] },
        { "properties": { "c": { "type": "string" } } },
      ],
    }),
  )
}

///|
test "Model date_time_from_number enforces JS Date epoch millis bounds and uuid_v4_bytes_insert enforces 16 bytes" {
  let clock = @Concurrent.Clock::fake(start_ms=1_717_243_200_000L)
  let at = @Schema.Model::date_time_from_number_with_now("at", clock~)
  let at_s = @Schema.VariantStruct::new().add(at).extract("select")
  // Boundary values succeed
  ignore(at_s.decode({ "at": 8_640_000_000_000_000.0 }))
  ignore(at_s.decode({ "at": -8_640_000_000_000_000.0 }))
  // Out-of-range values fail
  let too_big : Result[@Schema.Record, Error] = Ok(
    at_s.decode({ "at": 8_640_000_000_000_001.0 }),
  ) catch {
    e => Err(e)
  }
  assert_true(too_big is Err(_))
  let too_small : Result[@Schema.Record, Error] = Ok(
    at_s.decode({ "at": -8_640_000_000_000_001.0 }),
  ) catch {
    e => Err(e)
  }
  assert_true(too_small is Err(_))

  let id = @Schema.Model::uuid_v4_bytes_insert("id", generate=() => {
    b"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f"
  })
  let id_s = @Schema.VariantStruct::new().add(id).extract("select")
  // 2-byte base64 fails
  let short_res : Result[@Schema.Record, Error] = Ok(
    id_s.decode({ "id": "AQI=" }),
  ) catch {
    e => Err(e)
  }
  assert_true(short_res is Err(_))
  // 16-byte base64 succeeds
  let ok_res = id_s.decode({ "id": "AAECAwQFBgcICQoLDA0ODw==" })
  assert_eq(ok_res.get(id).map(b => b.length()), Some(16))
}
