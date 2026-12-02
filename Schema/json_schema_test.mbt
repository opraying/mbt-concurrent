///|
test "JSON Schema Draft 2020-12: primitives, checks, annotations, structs, tuples, records" {
  let email_s = @Schema.Schema::string()
    .check(@Schema.is_email())
    .check(@Schema.is_between_length(5, 100))
    .annotate(title="Email", description="Primary contact email", examples=[
      "ada@example.org",
    ])
  let age_s = @Schema.Schema::int()
    .check(@Schema.is_between(minimum=0, maximum=150))
    .check(@Schema.is_multiple_of(5))
  let user_s = @Schema.Schema::struct4(
    @Schema.Field::required("email", email_s),
    @Schema.Field::required("age", age_s),
    @Schema.Field::optional("nick", @Schema.Schema::string()),
    @Schema.Field::with_default("active", @Schema.Schema::bool(), true),
    build=(a, b, c, d) => (a, b, c, d),
    deconstruct=t => t,
  ).annotate(title="User", description="User account record")

  let js = user_s.to_json_schema()
  match js {
    Object(root) => {
      assert_eq(
        root.get("$schema"),
        Some(Json::string(@Schema.draft_2020_12_uri)),
      )
      assert_eq(root.get("type"), Some(Json::string("object")))
      assert_eq(root.get("title"), Some(Json::string("User")))
      // The decoder ignores undeclared keys by default
      assert_eq(root.get("additionalProperties"), Some(Json::boolean(true)))
      assert_eq(
        root.get("required"),
        Some(Json::array([Json::string("email"), Json::string("age")])),
      )
      match root.get("properties") {
        Some(Object(props)) => {
          match props.get("email") {
            Some(Object(em)) => {
              assert_eq(em.get("type"), Some(Json::string("string")))
              assert_eq(em.get("format"), Some(Json::string("email")))
              // 5 UTF-16 units: at least ceil(5 / 2) code points
              assert_eq(em.get("minLength"), Some(Json::number(3.0)))
              assert_eq(em.get("maxLength"), Some(Json::number(100.0)))
              assert_eq(em.get("title"), Some(Json::string("Email")))
            }
            _ => abort("missing email schema")
          }
          match props.get("age") {
            Some(Object(ag)) => {
              assert_eq(ag.get("type"), Some(Json::string("integer")))
              assert_eq(ag.get("minimum"), Some(Json::number(0.0)))
              assert_eq(ag.get("maximum"), Some(Json::number(150.0)))
              assert_eq(ag.get("multipleOf"), Some(Json::number(5.0)))
            }
            _ => abort("missing age schema")
          }
          match props.get("active") {
            Some(Object(ac)) =>
              assert_eq(ac.get("default"), Some(Json::boolean(true)))
            _ => abort("missing active schema")
          }
        }
        _ => abort("missing properties")
      }
    }
    _ => abort("expected JSON Schema object")
  }

  // Tuple Draft 2020-12 vs Draft-07
  let pair = @Schema.Schema::tuple2(
    @Schema.Schema::string(),
    @Schema.Schema::int(),
  )
  let doc = pair.to_json_schema_document()
  match doc.to_json() {
    Object(m) => {
      assert_eq(m.get("type"), Some(Json::string("array")))
      assert_true(m.contains("prefixItems"))
      assert_false(m.contains("items"))
      assert_eq(m.get("minItems"), Some(Json::number(2.0)))
      assert_eq(m.get("maxItems"), Some(Json::number(2.0)))
    }
    _ => abort("expected tuple schema")
  }
  match doc.to_json(dialect=Draft07) {
    Object(m) => {
      assert_eq(m.get("$schema"), Some(Json::string(@Schema.draft_07_uri)))
      assert_false(m.contains("prefixItems"))
      assert_true(m.contains("items"))
      assert_false(m.contains("additionalItems"))
    }
    _ => abort("expected Draft-07 tuple schema")
  }

  // Record with propertyNames & minProperties
  let rec = @Schema.Schema::record(
    @Schema.Schema::int(),
    key=@Schema.Schema::string().check(@Schema.is_min_length(2)),
  ).check(@Schema.is_min_properties(1))
  match rec.to_json_schema() {
    Object(m) => {
      assert_eq(m.get("type"), Some(Json::string("object")))
      assert_true(m.contains("additionalProperties"))
      assert_true(m.contains("propertyNames"))
      assert_eq(m.get("minProperties"), Some(Json::number(1.0)))
    }
    _ => abort("expected record schema")
  }
}

///|
#derive(Eq, @debug.Debug)
enum JsonNode {
  Val(Int32)
  List(Array[JsonNode])
}

///|
test "JSON Schema recursive $defs / $ref and Draft-07 definitions rewrite" {
  let node_ref : Ref[@Schema.Schema[JsonNode]?] = { val: None, }
  let node_s = @Schema.Schema::suspend(
    () => node_ref.val.unwrap(),
    identifier="JsonNode",
  )
  let val_s = @Schema.Schema::int().variant(n => JsonNode::Val(n), x => {
    match x {
      Val(n) => Some(n)
      _ => None
    }
  })
  let list_s = node_s
    .array()
    .variant(xs => JsonNode::List(xs), x => {
      match x {
        List(xs) => Some(xs)
        _ => None
      }
    })
  node_ref.val = Some(@Schema.Schema::union([val_s, list_s]))

  let doc = node_s.to_json_schema_document()
  assert_true(doc.definitions.contains("JsonNode"))
  match doc.to_json() {
    Object(m) => {
      assert_eq(m.get("$ref"), Some(Json::string("#/$defs/JsonNode")))
      assert_true(m.contains("$defs"))
    }
    _ => abort("expected $ref root")
  }
  match doc.to_json(dialect=Draft07) {
    Object(m) => {
      assert_eq(m.get("$ref"), Some(Json::string("#/definitions/JsonNode")))
      assert_true(m.contains("definitions"))
      assert_false(m.contains("$defs"))
    }
    _ => abort("expected Draft-07 definitions")
  }
}

///|
test "JSON Schema literals, enums, uniqueItems, unions (anyOf vs oneOf), named $defs" {
  match @Schema.Schema::literal("only").to_json_schema() {
    Object(m) => {
      // Effect's form for a literal: `{"type": ..., "enum": [...]}`.
      assert_eq(m.get("type"), Some(Json::string("string")))
      assert_eq(m.get("enum"), Some(Json::array([Json::string("only")])))
    }
    _ => abort("expected enum")
  }
  match @Schema.Schema::literals(["a", "b"]).to_json_schema() {
    Object(m) =>
      assert_eq(
        m.get("enum"),
        Some(Json::array([Json::string("a"), Json::string("b")])),
      )
    _ => abort("expected enum")
  }
  match
    @Schema.Schema::string()
    .unique_array()
    .check(@Schema.is_non_empty())
    .to_json_schema() {
    Object(m) => {
      assert_eq(m.get("type"), Some(Json::string("array")))
      assert_eq(m.get("uniqueItems"), Some(Json::boolean(true)))
      assert_eq(m.get("minItems"), Some(Json::number(1.0)))
    }
    _ => abort("expected unique array schema")
  }
  let one_of = @Schema.Schema::union(
    [@Schema.Schema::int(), @Schema.Schema::int().check(@Schema.is_positive())],
    mode=OneOf,
  )
  match one_of.to_json_schema() {
    Object(m) => assert_true(m.contains("oneOf"))
    _ => abort("expected oneOf")
  }
  let named = @Schema.Schema::string()
    .check(@Schema.is_uuid())
    .annotate(identifier="EntityId")
  let holder = @Schema.Schema::struct1(
    @Schema.Field::required("id", named),
    build=x => x,
    deconstruct=x => x,
  )
  let hdoc = holder.to_json_schema_document()
  assert_true(hdoc.definitions.contains("EntityId"))
}
