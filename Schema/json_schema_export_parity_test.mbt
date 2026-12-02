///|
// JSON Schema export rules shared with Effect's `Schema.toJsonSchemaDocument`:
// excess-property policy, the Number JSON codec, string length units, bound
// merging, tuples and union layout.

///|
fn[A] jsx_schema(
  schema : @Schema.Schema[A],
  on_excess_property? : @Schema.OnExcessProperty,
) -> Json {
  schema.to_json_schema_document(on_excess_property?).schema
}

///|
priv struct JsxPoint {
  x : String
}

///|
fn jsx_point() -> @Schema.Schema[JsxPoint] {
  @Schema.Schema::struct1(
    @Schema.Field::required("x", @Schema.Schema::string()),
    build=x => { x, },
    deconstruct=p => p.x,
  )
}

///|
test "JSON Schema export: struct additionalProperties follows on_excess_property" {
  let point = jsx_point()
  // The decoder ignores undeclared keys by default, so the export is open
  assert_true(point.decode_unknown_result({ "x": "a", "y": 1 }) is Ok(_))
  assert_eq(jsx_schema(point), {
    "type": "object",
    "properties": { "x": { "type": "string" } },
    "required": ["x"],
    "additionalProperties": true,
  })
  // `Reject` makes the decoder fail on them, and the export closed
  assert_true(
    point.decode_unknown_result({ "x": "a", "y": 1 }, on_excess_property=Reject)
    is Err(_),
  )
  assert_eq(jsx_schema(point, on_excess_property=Reject), {
    "type": "object",
    "properties": { "x": { "type": "string" } },
    "required": ["x"],
    "additionalProperties": false,
  })
  // Nested objects follow the same option; `to_json_schema` takes it too
  let nested = jsx_point().array()
  assert_eq(jsx_schema(nested, on_excess_property=Reject), {
    "type": "array",
    "items": {
      "type": "object",
      "properties": { "x": { "type": "string" } },
      "required": ["x"],
      "additionalProperties": false,
    },
  })
  guard nested.to_json_schema(on_excess_property=Reject)
    is Object({ "items": Object(items), .. }) else {
    fail("expected an array schema")
  }
  assert_eq(items.get("additionalProperties"), Some(Json::boolean(false)))
}

///|
test "JSON Schema export: Number checks follow Effect's JSON codec for Number" {
  let encoding : Json = {
    "anyOf": [
      { "type": "number" },
      { "type": "string", "enum": ["Infinity", "-Infinity", "NaN"] },
    ],
  }
  // Checks on the number-or-non-finite-string encoding are not exported
  assert_eq(
    jsx_schema(@Schema.Schema::number().check(@Schema.is_greater_than(0.0))),
    encoding,
  )
  assert_eq(
    jsx_schema(
      @Schema.Schema::number().check(
        @Schema.is_between(minimum=1.0, maximum=10.0),
      ),
    ),
    encoding,
  )
  assert_eq(
    jsx_schema(@Schema.Schema::number().check(@Schema.is_multiple_of(3.0))),
    encoding,
  )
  // ... while the decoder still runs them
  let positive = @Schema.Schema::number().check(@Schema.is_greater_than(0.0))
  assert_true(positive.decode_unknown_result(Json::number(0.0)) is Err(_))
  assert_true(positive.decode_unknown_result(Json::string("Infinity")) is Ok(_))
  // Annotations are kept
  assert_eq(
    jsx_schema(
      @Schema.Schema::number()
      .check(@Schema.is_greater_than(0.0))
      .annotate(description="positive"),
    ),
    {
      "anyOf": [
        { "type": "number" },
        { "type": "string", "enum": ["Infinity", "-Infinity", "NaN"] },
      ],
      "description": "positive",
    },
  )
  // A finite or integer check rules out the non-finite strings: a plain
  // number with the checks
  assert_eq(jsx_schema(@Schema.Schema::number().check(@Schema.is_finite())), {
    "type": "number",
  })
  assert_eq(
    jsx_schema(
      @Schema.Schema::number()
      .check(@Schema.is_greater_than(0.0))
      .check(@Schema.is_finite()),
    ),
    { "type": "number", "exclusiveMinimum": 0 },
  )
  assert_eq(
    jsx_schema(
      @Schema.Schema::number()
      .check(@Schema.is_int())
      .check(@Schema.is_between(minimum=1.0, maximum=10.0)),
    ),
    { "type": "integer", "minimum": 1, "maximum": 10 },
  )
  assert_eq(
    jsx_schema(@Schema.Schema::finite().check(@Schema.is_greater_than(0.0))),
    { "type": "number", "exclusiveMinimum": 0 },
  )
  // Inside containers too
  assert_eq(
    jsx_schema(
      @Schema.Schema::number().check(@Schema.is_greater_than(0.0)).array(),
    ),
    { "type": "array", "items": encoding },
  )
}

///|
test "JSON Schema export: string length units" {
  // Length checks count UTF-16 code units: "😀" is one code point but two
  // units, so is_min_length(2) accepts it and the export (code points) must too
  let min2 = @Schema.Schema::string().check(@Schema.is_min_length(2))
  assert_true(min2.decode_unknown_result(Json::string("😀")) is Ok(_))
  assert_eq(jsx_schema(min2), { "type": "string", "minLength": 1 })
  let cases : Array[(Int32, Int32)] = [(0, 0), (1, 1), (2, 1), (3, 2), (5, 3)]
  for case in cases {
    let (n, expected) = case
    assert_eq(
      jsx_schema(@Schema.Schema::string().check(@Schema.is_min_length(n))),
      { "type": "string", "minLength": Json::number(expected.to_double()) },
    )
  }
  assert_eq(
    jsx_schema(@Schema.Schema::string().check(@Schema.is_max_length(3))),
    { "type": "string", "maxLength": 3 },
  )
  assert_eq(
    jsx_schema(@Schema.Schema::string().check(@Schema.is_between_length(2, 4))),
    { "type": "string", "minLength": 1, "maxLength": 4 },
  )
  // Array lengths are exact
  assert_eq(
    jsx_schema(@Schema.Schema::string().array().check(@Schema.is_min_length(3))),
    { "type": "array", "items": { "type": "string" }, "minItems": 3 },
  )
  // Code-point checks use JSON Schema's unit and export their bounds as is
  assert_eq(
    jsx_schema(@Schema.Schema::string().check(@Schema.is_min_code_points(3))),
    { "type": "string", "minLength": 3 },
  )
  assert_eq(
    jsx_schema(@Schema.Schema::string().check(@Schema.is_max_code_points(3))),
    { "type": "string", "maxLength": 3 },
  )
  assert_eq(
    jsx_schema(
      @Schema.Schema::string().check(@Schema.is_between_code_points(2, 4)),
    ),
    { "type": "string", "minLength": 2, "maxLength": 4 },
  )
  // An imported JSON Schema keeps its code-point bounds on re-export
  let imported = @Schema.Schema::from_json_schema_document(
    @Schema.JsonSchemaDocument::from_schema_draft2020_12({
      "type": "string",
      "minLength": 4,
      "maxLength": 6,
    }),
  )
  assert_eq(jsx_schema(imported), {
    "type": "string",
    "minLength": 4,
    "maxLength": 6,
  })
}

///|
test "JSON Schema export: repeated bounds merge like Effect's inline checks" {
  let finite = @Schema.Schema::finite()
  assert_eq(
    jsx_schema(
      finite
      .check(@Schema.is_greater_than_or_equal_to(1.0))
      .check(@Schema.is_greater_than(1.0)),
    ),
    { "type": "number", "exclusiveMinimum": 1 },
  )
  assert_eq(
    jsx_schema(
      finite
      .check(@Schema.is_between(minimum=1.0, maximum=10.0))
      .check(@Schema.is_greater_than(0.0)),
    ),
    { "type": "number", "minimum": 1, "maximum": 10 },
  )
  assert_eq(
    jsx_schema(
      finite
      .check(@Schema.is_greater_than(5.0))
      .check(@Schema.is_between(minimum=1.0, maximum=10.0)),
    ),
    { "type": "number", "exclusiveMinimum": 5, "maximum": 10 },
  )
  assert_eq(
    jsx_schema(
      @Schema.Schema::string()
      .array()
      .check(@Schema.is_max_length(5))
      .check(@Schema.is_max_length(3)),
    ),
    { "type": "array", "items": { "type": "string" }, "maxItems": 3 },
  )
  // Other repeated keywords go to allOf
  assert_eq(
    jsx_schema(
      finite
      .check(@Schema.is_multiple_of(2.0))
      .check(@Schema.is_multiple_of(3.0)),
    ),
    { "type": "number", "multipleOf": 2, "allOf": [{ "multipleOf": 3 }] },
  )
}

///|
test "JSON Schema export: tuples and union layout" {
  assert_eq(
    jsx_schema(
      @Schema.Schema::tuple2(@Schema.Schema::string(), @Schema.Schema::finite()),
    ),
    {
      "type": "array",
      "prefixItems": [{ "type": "string" }, { "type": "number" }],
      "minItems": 2,
      "maxItems": 2,
    },
  )
  // A member that is only an anyOf is spliced in
  assert_eq(jsx_schema(@Schema.Schema::number().nullable()), {
    "anyOf": [
      { "type": "number" },
      { "type": "string", "enum": ["Infinity", "-Infinity", "NaN"] },
      { "type": "null" },
    ],
  })
  // Enums of one JSON type merge; repeated values or mixed types do not
  assert_eq(
    jsx_schema(
      @Schema.Schema::union([
        @Schema.Schema::literal("a"),
        @Schema.Schema::literal("b"),
      ]),
    ),
    { "type": "string", "enum": ["a", "b"] },
  )
  assert_eq(
    jsx_schema(
      @Schema.Schema::union([
        @Schema.Schema::literal("a"),
        @Schema.Schema::literal("a"),
      ]),
    ),
    {
      "anyOf": [
        { "type": "string", "enum": ["a"] },
        { "type": "string", "enum": ["a"] },
      ],
    },
  )
  // oneOf members are kept as they are
  assert_eq(
    jsx_schema(
      @Schema.Schema::union(
        [@Schema.Schema::number(), @Schema.Schema::number()],
        mode=OneOf,
      ),
    ),
    {
      "oneOf": [
        {
          "anyOf": [
            { "type": "number" },
            { "type": "string", "enum": ["Infinity", "-Infinity", "NaN"] },
          ],
        },
        {
          "anyOf": [
            { "type": "number" },
            { "type": "string", "enum": ["Infinity", "-Infinity", "NaN"] },
          ],
        },
      ],
    },
  )
}
