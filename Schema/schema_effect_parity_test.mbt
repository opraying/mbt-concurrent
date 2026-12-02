///|
test "from_json_schema_document: primitives, multi-type arrays, and boolean schemas" {
  let s_true = @Schema.Schema::from_json_schema_document({
    schema: Json::boolean(true),
    definitions: Map([]),
  })
  assert_eq(s_true.decode_unknown(Json::string("hi")), Json::string("hi"))
  assert_eq(s_true.decode_unknown(Json::number(42.0)), Json::number(42.0))

  let s_false = @Schema.Schema::from_json_schema_document({
    schema: Json::boolean(false),
    definitions: Map([]),
  })
  assert_true(s_false.decode_unknown_result(Json::null()) is Err(_))
  assert_true(s_false.decode_unknown_result(Json::string("a")) is Err(_))

  let s_int = @Schema.Schema::from_json_schema_document({
    schema: { "type": "integer" },
    definitions: Map([]),
  })
  assert_eq(s_int.decode_unknown(Json::number(7.0)), Json::number(7.0))
  assert_true(s_int.decode_unknown_result(Json::number(7.5)) is Err(_))
  assert_true(s_int.decode_unknown_result(Json::string("7")) is Err(_))

  let s_bool = @Schema.Schema::from_json_schema_document({
    schema: { "type": "boolean" },
    definitions: Map([]),
  })
  assert_eq(s_bool.decode_unknown(Json::boolean(true)), Json::boolean(true))
  assert_true(s_bool.decode_unknown_result(Json::number(1.0)) is Err(_))

  let s_null = @Schema.Schema::from_json_schema_document({
    schema: { "type": "null" },
    definitions: Map([]),
  })
  assert_eq(s_null.decode_unknown(Json::null()), Json::null())
  assert_true(s_null.decode_unknown_result(Json::boolean(false)) is Err(_))

  // Multi-type union `["string", "null"]`
  let s_opt_str = @Schema.Schema::from_json_schema_document({
    schema: { "type": ["string", "null"] },
    definitions: Map([]),
  })
  assert_eq(s_opt_str.decode_unknown(Json::string("ok")), Json::string("ok"))
  assert_eq(s_opt_str.decode_unknown(Json::null()), Json::null())
  assert_true(s_opt_str.decode_unknown_result(Json::number(1.0)) is Err(_))
}

///|
test "from_json_schema_document: not empty object compiles to never, plus general not" {
  let never_doc = @Schema.Schema::from_json_schema_document({
    schema: { "not": {} },
    definitions: Map([]),
  })
  assert_true(never_doc.decode_unknown_result(Json::null()) is Err(_))
  assert_true(never_doc.decode_unknown_result(Json::string("x")) is Err(_))
  assert_true(never_doc.decode_unknown_result(Json::number(0.0)) is Err(_))
  assert_eq(never_doc.to_json_schema_document().schema, Json::boolean(false))

  // General `not`: accept non-strings, reject strings
  let not_str = @Schema.Schema::from_json_schema_document({
    schema: { "not": { "type": "string" } },
    definitions: Map([]),
  })
  assert_eq(not_str.decode_unknown(Json::number(1.0)), Json::number(1.0))
  assert_true(not_str.decode_unknown_result(Json::string("nope")) is Err(_))
}

///|
test "from_json_schema_document: optional never properties round-trip (Effect #8137)" {
  let doc : @Schema.JsonSchemaDocument = {
    schema: {
      "type": "object",
      "properties": { "a": { "not": {} }, "b": { "type": "string" } },
      "required": ["b"],
      "additionalProperties": false,
    },
    definitions: Map([]),
  }
  let s = @Schema.Schema::from_json_schema_document(doc)
  // Absent optional `never` key succeeds
  assert_eq(s.decode_unknown({ "b": "ok" }), { "b": "ok" })
  // Present `never` key fails even with null
  assert_true(s.decode_unknown_result({ "a": null, "b": "ok" }) is Err(_))
  assert_true(s.decode_unknown_result({ "a": 1, "b": "ok" }) is Err(_))
  // Re-exported JSON Schema keeps `"a": false`
  match s.to_json_schema_document().schema {
    Object(root) =>
      match root.get("properties") {
        Some(Object(props)) =>
          assert_eq(props.get("a"), Some(Json::boolean(false)))
        _ => abort("expected properties")
      }
    _ => abort("expected object schema")
  }
}

///|
test "from_json_schema_document: objects, required, additionalProperties, propertyNames, min/maxProperties" {
  let closed = @Schema.Schema::from_json_schema_document({
    schema: {
      "type": "object",
      "properties": {
        "name": { "type": "string", "minLength": 1 },
        "age": { "type": "integer", "minimum": 0 },
      },
      "required": ["name"],
      "additionalProperties": false,
    },
    definitions: Map([]),
  })
  assert_eq(closed.decode_unknown({ "name": "Ada" }), { "name": "Ada" })
  assert_eq(closed.decode_unknown({ "name": "Ada", "age": 36 }), {
    "name": "Ada",
    "age": 36,
  })
  assert_true(closed.decode_unknown_result({}) is Err(_))
  assert_true(
    closed.decode_unknown_result({ "name": "Ada", "extra": 1 }) is Err(_),
  )

  // `additionalProperties` schema also validates required-only names
  let req_add = @Schema.Schema::from_json_schema_document({
    schema: {
      "type": "object",
      "required": ["score"],
      "additionalProperties": { "type": "number", "minimum": 0 },
      "propertyNames": { "type": "string", "minLength": 2 },
      "minProperties": 1,
      "maxProperties": 2,
    },
    definitions: Map([]),
  })
  assert_eq(req_add.decode_unknown({ "score": 10 }), { "score": 10 })
  assert_true(req_add.decode_unknown_result({ "score": -1 }) is Err(_))
  assert_true(req_add.decode_unknown_result({ "score": 1, "x": 2 }) is Err(_))
  assert_true(
    req_add.decode_unknown_result({ "score": 1, "aa": 2, "bb": 3 }) is Err(_),
  )
}

///|
test "from_json_schema_document: arrays with items, items: false, minItems, maxItems, uniqueItems" {
  let s = @Schema.Schema::from_json_schema_document({
    schema: {
      "type": "array",
      "items": { "type": "integer", "minimum": 1 },
      "minItems": 1,
      "maxItems": 3,
      "uniqueItems": true,
    },
    definitions: Map([]),
  })
  assert_eq(s.decode_unknown([1, 2]), [1, 2])
  assert_true(s.decode_unknown_result([]) is Err(_))
  assert_true(s.decode_unknown_result([1, 2, 3, 4]) is Err(_))
  assert_true(s.decode_unknown_result([1, 1]) is Err(_))
  assert_true(s.decode_unknown_result([0]) is Err(_))

  // Empty-only array (`items: false`)
  let empty_only = @Schema.Schema::from_json_schema_document({
    schema: { "type": "array", "items": false },
    definitions: Map([]),
  })
  assert_eq(empty_only.decode_unknown([]), [])
  assert_true(empty_only.decode_unknown_result([1]) is Err(_))
}

///|
test "from_json_schema_document: Draft 2020-12 prefixItems and Draft-07 tuple items/additionalItems" {
  // Draft 2020-12 closed tuple
  let tup_2020 = @Schema.Schema::from_json_schema_document({
    schema: {
      "type": "array",
      "prefixItems": [{ "type": "string" }, { "type": "integer" }],
      "items": false,
      "minItems": 2,
      "maxItems": 2,
    },
    definitions: Map([]),
  })
  assert_eq(tup_2020.decode_unknown(["a", 1]), ["a", 1])
  assert_true(tup_2020.decode_unknown_result(["a"]) is Err(_))
  assert_true(tup_2020.decode_unknown_result(["a", 1, true]) is Err(_))
  assert_true(tup_2020.decode_unknown_result([1, "a"]) is Err(_))

  // Draft-07 tuple with typed `additionalItems`
  let draft07_doc = @Schema.JsonSchemaDocument::from_schema_draft07({
    "type": "array",
    "items": [{ "type": "string" }],
    "additionalItems": { "type": "boolean" },
    "minItems": 1,
  })
  let tup_07 = @Schema.Schema::from_json_schema_document(draft07_doc)
  assert_eq(tup_07.decode_unknown(["head"]), ["head"])
  assert_eq(tup_07.decode_unknown(["head", true, false]), ["head", true, false])
  assert_true(tup_07.decode_unknown_result(["head", 99]) is Err(_))
}

///|
test "from_json_schema_document: const and enum with sibling constraints" {
  let c = @Schema.Schema::from_json_schema_document({
    schema: { "const": "hello" },
    definitions: Map([]),
  })
  assert_eq(c.decode_unknown(Json::string("hello")), Json::string("hello"))
  assert_true(c.decode_unknown_result(Json::string("world")) is Err(_))

  // `const` conjoined with contradictory sibling `minLength`
  let bad_c = @Schema.Schema::from_json_schema_document({
    schema: { "const": "a", "minLength": 2 },
    definitions: Map([]),
  })
  assert_true(bad_c.decode_unknown_result(Json::string("a")) is Err(_))

  // `enum` with mixed values including null + sibling constraint
  let e = @Schema.Schema::from_json_schema_document({
    schema: { "enum": ["a", "long", null], "minLength": 2 },
    definitions: Map([]),
  })
  assert_eq(e.decode_unknown(Json::string("long")), Json::string("long"))
  assert_eq(e.decode_unknown(Json::null()), Json::null())
  assert_true(e.decode_unknown_result(Json::string("a")) is Err(_))
}

///|
test "from_json_schema_document: anyOf, oneOf multiplicity, allOf, and sibling keywords" {
  let any_s = @Schema.Schema::from_json_schema_document({
    schema: { "anyOf": [{ "type": "string" }, { "type": "integer" }] },
    definitions: Map([]),
  })
  assert_eq(any_s.decode_unknown(Json::string("x")), Json::string("x"))
  assert_eq(any_s.decode_unknown(Json::number(3.0)), Json::number(3.0))
  assert_true(any_s.decode_unknown_result(Json::boolean(true)) is Err(_))

  // `oneOf` rejects when 2 branches match (e.g. 6 is multipleOf 2 AND multipleOf 3)
  let one_s = @Schema.Schema::from_json_schema_document({
    schema: {
      "oneOf": [
        { "type": "integer", "multipleOf": 2 },
        { "type": "integer", "multipleOf": 3 },
      ],
    },
    definitions: Map([]),
  })
  assert_eq(one_s.decode_unknown(Json::number(4.0)), Json::number(4.0))
  assert_eq(one_s.decode_unknown(Json::number(9.0)), Json::number(9.0))
  assert_true(one_s.decode_unknown_result(Json::number(6.0)) is Err(_))
  assert_true(one_s.decode_unknown_result(Json::number(5.0)) is Err(_))

  // `allOf` + sibling constraint
  let all_s = @Schema.Schema::from_json_schema_document({
    schema: {
      "type": "string",
      "allOf": [{ "minLength": 2 }, { "maxLength": 4 }],
    },
    definitions: Map([]),
  })
  assert_eq(all_s.decode_unknown(Json::string("abc")), Json::string("abc"))
  assert_true(all_s.decode_unknown_result(Json::string("a")) is Err(_))
  assert_true(all_s.decode_unknown_result(Json::string("abcde")) is Err(_))
}

///|
test "from_json_schema_document: numeric exclusive bounds, multipleOf, and Unicode code-point string lengths" {
  let num_s = @Schema.Schema::from_json_schema_document({
    schema: {
      "type": "number",
      "exclusiveMinimum": 0,
      "exclusiveMaximum": 10,
      "multipleOf": 2.5,
    },
    definitions: Map([]),
  })
  assert_eq(num_s.decode_unknown(Json::number(2.5)), Json::number(2.5))
  assert_eq(num_s.decode_unknown(Json::number(7.5)), Json::number(7.5))
  assert_true(num_s.decode_unknown_result(Json::number(0.0)) is Err(_))
  assert_true(num_s.decode_unknown_result(Json::number(10.0)) is Err(_))
  assert_true(num_s.decode_unknown_result(Json::number(3.0)) is Err(_))

  // Unicode code point length: "😀" is 1 code point (2 UTF-16 code units)
  let str_s = @Schema.Schema::from_json_schema_document({
    schema: { "type": "string", "minLength": 1, "maxLength": 2 },
    definitions: Map([]),
  })
  assert_eq(str_s.decode_unknown(Json::string("😀")), Json::string("😀"))
  assert_eq(
    str_s.decode_unknown(Json::string("😀😀")),
    Json::string("😀😀"),
  )
  assert_true(
    str_s.decode_unknown_result(Json::string("😀😀😀")) is Err(_),
  )
  assert_true(str_s.decode_unknown_result(Json::string("")) is Err(_))
}

///|
test "from_json_schema_document: recursive $defs/$ref and Draft-07 #/definitions/$ref via Schema::suspend" {
  let list_doc : @Schema.JsonSchemaDocument = {
    schema: { "$ref": "#/$defs/ListNode" },
    definitions: Map([
      (
        "ListNode",
        {
          "type": "object",
          "properties": {
            "value": { "type": "integer" },
            "next": {
              "anyOf": [{ "type": "null" }, { "$ref": "#/$defs/ListNode" }],
            },
          },
          "required": ["value", "next"],
          "additionalProperties": false,
        },
      ),
    ]),
  }
  let s = @Schema.Schema::from_json_schema_document(list_doc)
  let valid : Json = {
    "value": 1,
    "next": { "value": 2, "next": { "value": 3, "next": null } },
  }
  assert_eq(s.decode_unknown(valid), valid)
  let bad : Json = { "value": 1, "next": { "value": "not-int", "next": null } }
  assert_true(s.decode_unknown_result(bad) is Err(_))

  // Re-export preserves `$defs.ListNode`
  let re_doc = s.to_json_schema_document()
  assert_true(re_doc.definitions.contains("ListNode"))

  // Draft-07 `#/definitions/...` directly in schema
  let d07 = @Schema.Schema::from_json_schema_document({
    schema: {
      "$ref": "#/definitions/Tag",
      "definitions": { "Tag": { "type": "string", "minLength": 2 } },
    },
    definitions: Map([]),
  })
  assert_eq(d07.decode_unknown(Json::string("ok")), Json::string("ok"))
  assert_true(d07.decode_unknown_result(Json::string("x")) is Err(_))
}

///|
test "from_json_schema_document: type-specific keywords without type only apply to matching instances" {
  let s = @Schema.Schema::from_json_schema_document({
    schema: { "minLength": 3, "minimum": 10 },
    definitions: Map([]),
  })
  // Non-string, non-number values pass untouched
  assert_eq(s.decode_unknown(Json::boolean(true)), Json::boolean(true))
  assert_eq(s.decode_unknown(Json::null()), Json::null())
  // String checks apply to strings
  assert_eq(s.decode_unknown(Json::string("abcd")), Json::string("abcd"))
  assert_true(s.decode_unknown_result(Json::string("ab")) is Err(_))
  // Number checks apply to numbers
  assert_eq(s.decode_unknown(Json::number(12.0)), Json::number(12.0))
  assert_true(s.decode_unknown_result(Json::number(5.0)) is Err(_))
}

///|
test "JsBuilder::emit_node preserves non-object suspended schema (never -> false)" {
  let susp_never : @Schema.Schema[Int32] = @Schema.Schema::suspend(
    () => @Schema.Schema::never(),
    identifier="Impossible",
  )
  let doc = susp_never.to_json_schema_document()
  assert_eq(doc.definitions.get("Impossible"), Some(Json::boolean(false)))
  assert_eq(doc.schema, { "$ref": "#/$defs/Impossible" })
  // Compiled back, it still rejects every value
  let compiled = @Schema.Schema::from_json_schema_document(doc)
  assert_true(compiled.decode_unknown_result(Json::number(1.0)) is Err(_))
  assert_true(compiled.decode_unknown_result(Json::null()) is Err(_))
}

///|
test "JsBuilder::emit_node preserves per-site annotations and checks on $ref" {
  // 1. Suspended schema referenced at two sites with distinct annotations and checks
  let base_ref : Ref[@Schema.Schema[String]?] = { val: None, }
  let susp = @Schema.Schema::suspend(
    () => base_ref.val.unwrap(),
    identifier="Label",
  )
  base_ref.val = Some(@Schema.Schema::string())
  let pair = @Schema.Schema::struct2(
    @Schema.Field::required(
      "primary",
      susp.annotate(description="Primary label").check(@Schema.is_min_length(2)),
    ),
    @Schema.Field::required(
      "secondary",
      susp
      .annotate(description="Secondary label")
      .check(@Schema.is_max_length(10)),
    ),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  )
  let doc = pair.to_json_schema_document()
  // Definition stays clean `{ "type": "string" }`
  assert_eq(doc.definitions.get("Label"), Some({ "type": "string" }))
  match doc.schema {
    Object(root) =>
      match root.get("properties") {
        Some(Object(props)) => {
          assert_eq(
            props.get("primary"),
            // is_min_length(2) counts UTF-16 units: ceil(2 / 2) code points
            Some({
              "$ref": "#/$defs/Label",
              "description": "Primary label",
              "minLength": 1,
            }),
          )
          assert_eq(
            props.get("secondary"),
            Some({
              "$ref": "#/$defs/Label",
              "description": "Secondary label",
              "maxLength": 10,
            }),
          )
        }
        _ => abort("expected properties")
      }
    _ => abort("expected object schema")
  }

  // 2. Reused non-suspended named schema preserves per-site annotations on second `$ref`
  let named = @Schema.Schema::string().annotate(identifier="Token")
  let pair2 = @Schema.Schema::struct2(
    @Schema.Field::required("a", named),
    @Schema.Field::required(
      "b",
      named
      .annotate(description="Second token")
      .check(@Schema.is_min_code_points(4)),
    ),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  )
  let doc2 = pair2.to_json_schema_document()
  assert_eq(doc2.definitions.get("Token"), Some({ "type": "string" }))
  match doc2.schema {
    Object(root) =>
      match root.get("properties") {
        Some(Object(props)) => {
          assert_eq(props.get("a"), Some({ "$ref": "#/$defs/Token" }))
          assert_eq(
            props.get("b"),
            Some({
              "$ref": "#/$defs/Token",
              "description": "Second token",
              "minLength": 4,
            }),
          )
        }
        _ => abort("expected properties")
      }
    _ => abort("expected object schema")
  }
}

///|
test "Schema::union(mode=OneOf) enforces exclusivity in decode, encode, and validate" {
  let even = @Schema.Schema::int().check(@Schema.is_multiple_of(2))
  let mult3 = @Schema.Schema::int().check(@Schema.is_multiple_of(3))
  let one_of = @Schema.Schema::union([even, mult3][:], mode=OneOf)

  // Unique matches succeed in decode, encode, and validate
  assert_eq(one_of.decode_unknown(Json::number(4.0)), 4)
  assert_eq(one_of.encode(4), Json::number(4.0))
  assert_true(one_of.validate_result(4) is Ok(_))
  assert_eq(one_of.decode_unknown(Json::number(9.0)), 9)
  assert_eq(one_of.encode(9), Json::number(9.0))
  assert_true(one_of.validate_result(9) is Ok(_))

  // Ambiguous value `6` matches BOTH branches -> fails with OneOf in decode, encode, AND validate
  assert_true(
    one_of.decode_unknown_result(Json::number(6.0))
    is Err(@Schema.Issue::OneOf(..)),
  )
  assert_true(one_of.encode_result(6) is Err(@Schema.Issue::OneOf(..)))
  assert_true(one_of.validate_result(6) is Err(@Schema.Issue::OneOf(..)))

  // Non-matching value `5` fails with AnyOf in decode, encode, and validate
  assert_true(
    one_of.decode_unknown_result(Json::number(5.0))
    is Err(@Schema.Issue::AnyOf(..)),
  )
  assert_true(one_of.encode_result(5) is Err(@Schema.Issue::AnyOf(..)))
  assert_true(one_of.validate_result(5) is Err(@Schema.Issue::AnyOf(..)))
}

///|
#derive(Eq, @debug.Debug)
enum GoPayload {
  Items(Array[Int32])
  Labels(Map[String, String])
}

///|
test "Schema::to_codec_go_json supports AUnion branches and preserves checks" {
  // 1. Tagged union whose variants contain Go-null slices/maps
  let items_s = @Schema.Schema::struct2(
    @Schema.Field::required("_tag", @Schema.Schema::literal("items")),
    @Schema.Field::required("xs", @Schema.Schema::int().array()),
    build=(_, xs) => GoPayload::Items(xs),
    deconstruct=v => {
      match v {
        Items(xs) => ("items", xs)
        _ => ("", [])
      }
    },
  )
  let labels_s = @Schema.Schema::struct2(
    @Schema.Field::required("_tag", @Schema.Schema::literal("labels")),
    @Schema.Field::required(
      "kv",
      @Schema.Schema::record(@Schema.Schema::string()),
    ),
    build=(_, kv) => GoPayload::Labels(kv),
    deconstruct=v => {
      match v {
        Labels(kv) => ("labels", kv)
        _ => ("", Map([]))
      }
    },
  )
  let union_s = @Schema.Schema::tagged_union(
    [("items", items_s), ("labels", labels_s)][:],
  ).to_codec_go_json()
  assert_eq(
    union_s.decode_unknown({ "_tag": "items", "xs": null }),
    GoPayload::Items([]),
  )
  assert_eq(
    union_s.decode_unknown({ "_tag": "labels", "kv": null }),
    GoPayload::Labels(Map([])),
  )

  // 2. Nullable array stays `None` on `null` (does NOT coerce null to `Some([])`)
  let opt_arr = @Schema.Schema::int().array().nullable().to_codec_go_json()
  assert_eq(opt_arr.decode_unknown(Json::null()), None)
  assert_eq(opt_arr.decode_unknown([1, 2]), Some([1, 2]))

  // 3. Attached checks are preserved on decode, encode, validate, and generate
  let non_empty_arr = @Schema.Schema::int()
    .array()
    .check(@Schema.is_min_length(1))
    .to_codec_go_json()
  // Go `null` normalizes to `[]` which then fails `is_min_length(1)`
  assert_true(non_empty_arr.decode_unknown_result(Json::null()) is Err(_))
  assert_true(non_empty_arr.encode_result([]) is Err(_))
  assert_true(non_empty_arr.validate_result([]) is Err(_))
  let samples = non_empty_arr.sample(seed=3UL, count=10)
  for xs in samples {
    assert_true(xs.length() >= 1)
  }
}

///|
#derive(Eq, @debug.Debug)
enum StVal {
  Auto
  Num(Int32)
}

///|
test "Schema::to_codec_string_tree supports AUnion branches and preserves checks" {
  // 1. Nullable int (AUnion([AInteger, ANull]))
  let opt_int = @Schema.Schema::int().nullable().to_codec_string_tree()
  assert_eq(opt_int.decode_unknown(Json::string("42")), Some(42))
  assert_eq(opt_int.decode_unknown(Json::string("null")), None)
  assert_eq(opt_int.encode(Some(42)), Json::string("42"))
  assert_eq(opt_int.encode(None), Json::string("null"))

  // 2. Union of literal string + int
  let auto_s = @Schema.Schema::literal("auto").variant(_ => StVal::Auto, v => {
    match v {
      Auto => Some("auto")
      _ => None
    }
  })
  let num_s = @Schema.Schema::int().variant(n => StVal::Num(n), v => {
    match v {
      Num(n) => Some(n)
      _ => None
    }
  })
  let union_s = @Schema.Schema::union([auto_s, num_s][:]).to_codec_string_tree()
  assert_eq(union_s.decode_unknown(Json::string("auto")), StVal::Auto)
  assert_eq(union_s.decode_unknown(Json::string("17")), StVal::Num(17))

  // 3. Attached checks are preserved on decode, encode, validate, and generate
  let pos_int = @Schema.Schema::int()
    .check(@Schema.is_greater_than(0))
    .to_codec_string_tree()
  assert_eq(pos_int.decode_unknown(Json::string("5")), 5)
  assert_true(pos_int.decode_unknown_result(Json::string("0")) is Err(_))
  assert_true(pos_int.encode_result(-3) is Err(_))
  assert_true(pos_int.validate_result(0) is Err(_))
  for v in pos_int.sample(seed=5UL, count=10) {
    assert_true(v > 0)
  }
}

///|
test "Issue::flatten and format_with_hooks do not let outer Filter clobber multi-error Composite leaves" {
  let composite = @Schema.Issue::Composite(expected="Record", actual=None, issues=[
    @Schema.Issue::InvalidValue(actual=None, message="first distinct error").at(
      [@Schema.PathSegment::Key("a")][:],
    ),
    @Schema.Issue::InvalidValue(actual=None, message="second distinct error").at(
      [@Schema.PathSegment::Key("b")][:],
    ),
  ])
  let wrapped = @Schema.Issue::Filter(
    actual=None,
    expected="OuterCheck",
    issue=composite,
  )
  let flat = wrapped.flatten()
  assert_eq(flat.length(), 2)
  assert_eq(flat[0].message, "first distinct error")
  assert_eq(flat[1].message, "second distinct error")

  // Even when a custom check_hook returns an outer message for Filter, multi-error Composite leaves stay distinct
  let formatted = wrapped.format_with_hooks(check_hook=issue => {
    match issue {
      @Schema.Issue::Filter(..) => Some("OUTER OVERRIDE")
      _ => None
    }
  })
  assert_true(formatted.contains("first distinct error"))
  assert_true(formatted.contains("second distinct error"))
  assert_false(formatted.contains("OUTER OVERRIDE"))

  // Single-leaf Filter still honors custom check_hook
  let single = @Schema.Issue::Filter(
    actual=Some(Json::number(-1.0)),
    expected="positive",
    issue=@Schema.Issue::InvalidValue(
      actual=Some(Json::number(-1.0)),
      message="",
    ),
  )
  let single_fmt = single.format_with_hooks(check_hook=_ => Some("custom leaf"))
  assert_eq(single_fmt, "custom leaf")
}

///|
test "SchemaIssue leaf formatting, empty AnyOf, has_input, and formatters" {
  let cases : Array[(@Schema.Issue, String)] = [
    (
      @Schema.Issue::InvalidType(expected="string", actual=None),
      "Expected string",
    ),
    (
      @Schema.Issue::InvalidValue(actual=None, message=""),
      "Expected a valid value",
    ),
    (@Schema.Issue::MissingKey, "Missing key"),
    (
      @Schema.Issue::UnexpectedKey(actual=Json::number(1.0)),
      "Unexpected key with value 1",
    ),
    (@Schema.Issue::Forbidden(message=""), "Forbidden operation"),
    (
      @Schema.Issue::OneOf(expected="A | B", actual=None, successes=["A", "B"]),
      "Expected exactly one member to match",
    ),
  ]
  for pair in cases {
    assert_eq(pair.0.format(), pair.1)
  }

  // Empty AnyOf when no union candidates apply
  let u = @Schema.Schema::union(
    [
      @Schema.Schema::string().variant(s => Json::string(s), j => {
        match j {
          String(s) => Some(s)
          _ => None
        }
      }),
      @Schema.Schema::int().variant(n => Json::number(n.to_double()), j => {
        match j {
          Number(d, ..) => Some(d.to_int())
          _ => None
        }
      }),
    ][:],
  )
  match u.decode_unknown_result(Json::null()) {
    Err(@Schema.Issue::AnyOf(issues~, ..)) => assert_eq(issues.length(), 0)
    _ => abort("expected empty AnyOf")
  }

  // has_input / actual
  assert_false(@Schema.Issue::MissingKey.has_input())
  assert_true(
    @Schema.Issue::InvalidType(expected="string", actual=Some(Json::null())).has_input(),
  )
  assert_eq(
    @Schema.Issue::UnexpectedKey(actual=Json::boolean(true)).actual(),
    Some(Json::boolean(true)),
  )
}

///|
test "TestSchema::verify_round_trip handles NaN equality and checks Encoded -> A -> Encoded" {
  // 1. NaN round-trip succeeds when schema encodes/decodes NaN losslessly
  let nan_schema : @Schema.Schema[Double] = @Schema.Schema::declare_(
    decode=j => {
      match j {
        String("NaN") => @double.not_a_number
        Number(d, ..) => d
        _ => fail("expected number or NaN")
      }
    },
    encode=d => if d.is_nan() { Json::string("NaN") } else { Json::number(d) },
    expected="double-or-nan",
    arbitrary=(rng, _size) => {
      if rng.next_int(2) == 0 {
        @double.not_a_number
      } else {
        rng.next_int(100).to_double()
      }
    },
  )
  @Schema.TestSchema::make(nan_schema).verify_round_trip(seed=7UL, runs=20)

  // 2. Lossy A -> Encoded -> A fails
  let lossy_val = @Schema.Schema::int().transform(decode=n => n, encode=_ => 0)
  let failed_val = try {
    @Schema.TestSchema::make(lossy_val).verify_round_trip(seed=1UL, runs=20)
    false
  } catch {
    _ => true
  }
  assert_true(failed_val)

  // 3. Lossy Encoded -> A -> Encoded fails even when A -> Encoded -> A matches!
  // Encodes `n` as `[n, 1]` on first call, or let's construct a deterministic codec where
  // `encode` emits `{ "n": n, "v": 1 }` on odd encode vs `{ "n": n, "v": 2 }` on re-encode
  let encode_calls : Ref[Int32] = { val: 0, }
  let unstable_enc : @Schema.Schema[Int32] = @Schema.Schema::declare_(
    decode=j => {
      match j {
        Object(m) =>
          match m.get("n") {
            Some(Number(d, ..)) => d.to_int()
            _ => fail("missing n")
          }
        _ => fail("expected object")
      }
    },
    encode=n => {
      encode_calls.val += 1
      { "n": n, "call": encode_calls.val }
    },
    expected="unstable",
    arbitrary=(rng, _size) => rng.next_int(10),
  )
  let failed_reenc = try {
    @Schema.TestSchema::make(unstable_enc).verify_round_trip(seed=1UL, runs=5)
    false
  } catch {
    _ => true
  }
  assert_true(failed_reenc)
}

///|
test "gen_double honors exclusive Minimum and Maximum across open, narrow, integral, and multipleOf bounds" {
  // Open unit interval (0.0, 1.0): no integers exist strictly between 0 and 1!
  let open_unit = @Schema.Schema::double()
    .check(@Schema.is_greater_than(0.0))
    .check(@Schema.is_less_than(1.0))
  for v in open_unit.sample(seed=11UL, count=40) {
    assert_true(v > 0.0 && v < 1.0)
  }

  // Narrow open interval (0.0, 0.01)
  let narrow = @Schema.Schema::double().check(
    @Schema.is_between(
      minimum=0.0,
      maximum=0.01,
      exclusive_minimum=true,
      exclusive_maximum=true,
    ),
  )
  for v in narrow.sample(seed=17UL, count=30) {
    assert_true(v > 0.0 && v < 0.01)
  }

  // Exclusive integral bounds (0.0, 5.0) -> only 1, 2, 3, 4
  let excl_int = @Schema.Schema::double()
    .check(@Schema.is_int())
    .check(@Schema.is_greater_than(0.0))
    .check(@Schema.is_less_than(5.0))
  for v in excl_int.sample(seed=23UL, count=30) {
    assert_true(v == v.floor() && v > 0.0 && v < 5.0)
  }

  // Exclusive multipleOf bounds (0.0, 10.0) with multipleOf 2.0 -> 2, 4, 6, 8
  let excl_mult = @Schema.Schema::double()
    .check(@Schema.is_greater_than(0.0))
    .check(@Schema.is_less_than(10.0))
    .check(
      @Schema.make_is_multiple_of(2.0, remainder=(a, b) => a % b, zero=0.0),
    )
  for v in excl_mult.sample(seed=29UL, count=30) {
    assert_true(v > 0.0 && v < 10.0 && v % 2.0 == 0.0)
  }
}

///|
test "SchemaGetter parity: compose, map, transform_or_fail, transform_optional, passthrough, omit, forbidden" {
  let parse_pos = @Schema.Getter::transform_or_fail((s : String) => {
    let n = @string.parse_int(s)
    if n <= 0 {
      fail("must be positive")
    }
    n
  })
  let doubled = parse_pos.map(n => n * 2)
  assert_eq(doubled.run(Some("21")), Some(42))
  assert_eq(doubled.run(None), None)
  let bad = try {
    ignore(doubled.run(Some("-5")))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad)

  // compose snake_to_camel -> camel_to_snake
  let round = @Schema.Getter::snake_to_camel().compose(
    @Schema.Getter::camel_to_snake(),
  )
  assert_eq(round.run(Some("first_name")), Some("first_name"))

  // omit and forbidden
  let omit_g : @Schema.Getter[Int32, Int32] = @Schema.Getter::omit()
  assert_eq(omit_g.run(Some(99)), None)
  let forb_g : @Schema.Getter[Int32, Int32] = @Schema.Getter::forbidden(_ => {
    "not allowed"
  })
  let forb_failed = try {
    ignore(forb_g.run(Some(1)))
    false
  } catch {
    @Schema.SchemaError(@Schema.Issue::Forbidden(message="not allowed")) => true
    _ => false
  }
  assert_true(forb_failed)
}

///|
test "SchemaTransformation parity: transform, compose, flip, passthrough, decode_to_with" {
  let add10 = @Schema.Transformation::transform(decode=(n : Int32) => n + 10, encode=(
    n : Int32,
  ) => n - 10)
  let mul2 = @Schema.Transformation::transform(decode=(n : Int32) => n * 2, encode=(
    n : Int32,
  ) => n / 2)
  let composed = add10.compose_transformation(mul2)
  let s = @Schema.Schema::int().decode_to_with(@Schema.Schema::int(), composed)
  assert_eq(s.decode_unknown(Json::number(5.0)), 30)
  assert_eq(s.encode(30), Json::number(5.0))

  // flip reverses decode and encode
  let flipped = add10.flip()
  let sf = @Schema.Schema::int().decode_to_with(@Schema.Schema::int(), flipped)
  assert_eq(sf.decode_unknown(Json::number(15.0)), 5)
  assert_eq(sf.encode(5), Json::number(15.0))
}

///|
test "SchemaParser parity: errors=First vs All, on_excess_property, disable_checks, decode_exit/encode_exit" {
  let s = @Schema.Schema::struct2(
    @Schema.Field::required(
      "a",
      @Schema.Schema::int().check(@Schema.is_positive()),
    ),
    @Schema.Field::required(
      "b",
      @Schema.Schema::string().check(@Schema.is_min_length(3)),
    ),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  )

  // errors=All collects both field failures; errors=First stops at one
  match s.decode_unknown_result({ "a": -1, "b": "x" }, errors=All) {
    Err(issue) => assert_eq(issue.flatten().length(), 2)
    Ok(_) => abort("expected failure")
  }
  match s.decode_unknown_result({ "a": -1, "b": "x" }, errors=First) {
    Err(issue) => assert_eq(issue.flatten().length(), 1)
    Ok(_) => abort("expected failure")
  }

  // on_excess_property=Ignore vs Reject
  assert_eq(
    s.decode_unknown(
      { "a": 1, "b": "abc", "extra": true },
      on_excess_property=Ignore,
    ),
    (1, "abc"),
  )
  assert_true(
    s.decode_unknown_result(
      { "a": 1, "b": "abc", "extra": true },
      on_excess_property=Reject,
    )
    is Err(_),
  )

  // disable_checks=true bypasses refinement checks
  assert_eq(
    s.decode_unknown({ "a": -1, "b": "x" }, disable_checks=true),
    (-1, "x"),
  )

  // decode_exit / encode_exit
  assert_true(s.decode_exit({ "a": 2, "b": "xyz" }).is_success())
  assert_true(s.decode_exit({ "a": -1, "b": "x" }).is_failure())
  assert_true(s.encode_exit((2, "xyz")).is_success())
  assert_true(s.encode_exit((-1, "xyz")).is_failure())
}

///|
test "JSON Schema round-trip law: Schema -> to_json_schema_document -> from_json_schema_document preserves validation" {
  let user_s = @Schema.Schema::struct3(
    @Schema.Field::required(
      "email",
      @Schema.Schema::string().check(@Schema.is_email()),
    ),
    @Schema.Field::required(
      "age",
      @Schema.Schema::int().check(@Schema.is_between(minimum=0, maximum=120)),
    ),
    @Schema.Field::optional(
      "tags",
      @Schema.Schema::string().unique_array().check(@Schema.is_max_length(3)),
    ),
    build=(a, b, c) => (a, b, c),
    deconstruct=t => t,
  )
  // The cases decode with `Reject`, so the export closes the objects too.
  let imported = @Schema.Schema::from_json_schema_document(
    user_s.to_json_schema_document(on_excess_property=Reject),
  )
  let cases : Array[Json] = [
    { "email": "ada@example.org", "age": 36 },
    { "email": "ada@example.org", "age": 36, "tags": ["a", "b"] },
    { "email": "not-an-email", "age": 36 },
    { "email": "ada@example.org", "age": -1 },
    { "email": "ada@example.org", "age": 36, "tags": ["a", "a"] },
    { "email": "ada@example.org", "age": 36, "tags": ["1", "2", "3", "4"] },
    { "email": "ada@example.org", "age": 36, "extra": true },
    Json::null(),
  ]
  for input in cases {
    let orig_ok = user_s.decode_unknown_result(input, on_excess_property=Reject)
      is Ok(_)
    let imp_ok = imported.decode_unknown_result(input) is Ok(_)
    assert_eq(imp_ok, orig_ok)
  }
}
