///|
#derive(Eq, @debug.Debug)
struct FuzzLeaf1 {
  label : String
}

///|
#derive(Eq, @debug.Debug)
struct FuzzPair2 {
  id : Int32
  flag : Bool
}

///|
#derive(Eq, @debug.Debug)
struct FuzzNode3 {
  pair : FuzzPair2
  opt_note : String?
  retries : Int32
}

///|
#derive(Eq, @debug.Debug)
struct FuzzRecord4 {
  leaf : FuzzLeaf1
  node : FuzzNode3
  opt_null : Int32?
  tags : Array[String]
}

///|
#derive(Eq, @debug.Debug)
struct FuzzEnvelope5 {
  rec : FuzzRecord4
  score : Double
  count : Int64
  active : Bool
  fallback_name : String
}

///|
#derive(Eq, @debug.Debug)
struct FuzzDeep6 {
  env : FuzzEnvelope5
  leaf : FuzzLeaf1
  opt_pair : FuzzPair2?
  label_default : String
  weight : Double
  code : Int32
}

///|
#derive(Eq, @debug.Debug)
enum FuzzTaggedEvent {
  Ping(Int32)
  Message(String, Bool)
  Metric(String, Double, Array[Int32])
}

///|
#derive(Eq, @debug.Debug)
enum FuzzOneOfShape {
  ExactA(String, Int32)
  ExactB(String, Bool)
  ExactC(String, Array[String])
}

///|
fn[A : Eq] fuzz_verify_schema_roundtrip(
  schema : @Schema.Schema[A],
  seed : UInt64,
  runs~ : Int32 = 160,
  check_differential~ : Bool = true,
) -> Unit raise {
  let compiled = @Schema.Schema::from_json_schema_document(
    schema.to_json_schema_document(),
  )
  let seed_gen = @Testing.Gen::int64_between(1L, 1_000_000L)
  let report = @Testing.check(
    seed_gen,
    s => {
      let rng = @Concurrent.SimRng::make(s.reinterpret_as_uint64())
      let size = (s % 12L).to_int() + 1
      let v = schema.generate(rng, size~) catch { _ => return false }
      if !schema.is_valid(v) {
        return false
      }
      let encoded = schema.encode(v) catch { _ => return false }
      let decoded = schema.decode_unknown(encoded, on_excess_property=Reject) catch {
        _ => return false
      }
      if decoded != v {
        return false
      }
      if check_differential {
        if compiled.decode_unknown_result(encoded) is Err(_) {
          return false
        }
      }
      true
    },
    runs~,
    seed~,
  )
  assert_true(report.is_passed())
}

///|
fn fuzz_deep_struct6_schema() -> @Schema.Schema[FuzzDeep6] {
  let leaf1 = @Schema.Schema::struct1(
    @Schema.Field::required("label", @Schema.Schema::non_empty_string()),
    build=label => { label, },
    deconstruct=v => v.label,
  )
  let pair2 = @Schema.Schema::struct2(
    @Schema.Field::required(
      "id",
      @Schema.Schema::int().check(@Schema.is_between(minimum=-500, maximum=500)),
    ),
    @Schema.Field::required("flag", @Schema.Schema::bool()),
    build=(id, flag) => { id, flag, },
    deconstruct=v => (v.id, v.flag),
  )
  let node3 = @Schema.Schema::struct3(
    @Schema.Field::required("pair", pair2),
    @Schema.Field::optional(
      "opt_note",
      @Schema.Schema::string().check(@Schema.is_max_length(16)),
    ),
    @Schema.Field::with_default(
      "retries",
      @Schema.Schema::int().check(@Schema.is_between(minimum=0, maximum=10)),
      3,
    ),
    build=(pair, opt_note, retries) => { pair, opt_note, retries, },
    deconstruct=v => (v.pair, v.opt_note, v.retries),
  )
  let rec4 = @Schema.Schema::struct4(
    @Schema.Field::required("leaf", leaf1),
    @Schema.Field::required("node", node3),
    @Schema.Field::optional_or_null("opt_null", @Schema.Schema::natural()),
    @Schema.Field::with_default_fn(
      "tags",
      @Schema.Schema::string()
      .check(@Schema.is_between_length(1, 8))
      .array()
      .check(@Schema.is_max_length(4)),
      () => ["default"],
    ),
    build=(leaf, node, opt_null, tags) => { leaf, node, opt_null, tags, },
    deconstruct=v => (v.leaf, v.node, v.opt_null, v.tags),
  )
  let env5 = @Schema.Schema::struct5(
    @Schema.Field::required("rec", rec4),
    @Schema.Field::required(
      "score",
      @Schema.Schema::double().check(
        @Schema.is_between(minimum=-100.0, maximum=100.0),
      ),
    ),
    @Schema.Field::required("count", @Schema.Schema::int64()),
    @Schema.Field::required("active", @Schema.Schema::bool()),
    @Schema.Field::with_default(
      "fallback_name",
      @Schema.Schema::trimmed(),
      "anon",
    ),
    build=(rec, score, count, active, fallback_name) => {
      rec,
      score,
      count,
      active,
      fallback_name,
    },
    deconstruct=v => (v.rec, v.score, v.count, v.active, v.fallback_name),
  )
  @Schema.Schema::struct6(
    @Schema.Field::required("env", env5),
    @Schema.Field::required("leaf", leaf1),
    @Schema.Field::optional("opt_pair", pair2),
    @Schema.Field::with_default(
      "label_default",
      @Schema.Schema::string().check(@Schema.is_between_length(1, 12)),
      "v1",
    ),
    @Schema.Field::required(
      "weight",
      @Schema.Schema::double().check(@Schema.is_non_negative()),
    ),
    @Schema.Field::required("code", @Schema.Schema::port()),
    build=(env, leaf, opt_pair, label_default, weight, code) => {
      env,
      leaf,
      opt_pair,
      label_default,
      weight,
      code,
    },
    deconstruct=v => {
      (v.env, v.leaf, v.opt_pair, v.label_default, v.weight, v.code)
    },
  )
}

///|
fn fuzz_gen_arbitrary_json(
  rng : @Concurrent.SimRng,
  depth : Int32,
) -> @json.Json {
  let max_choice = if depth <= 0 { 5 } else { 7 }
  match rng.next_int(max_choice) {
    0 => @json.Json::null()
    1 => @json.Json::boolean(rng.next_int(2) == 1)
    2 => @json.Json::number((rng.next_int(2001) - 1000).to_double())
    3 => @json.Json::number((rng.next_int(200) - 100).to_double() / 4.0 + 0.125)
    4 => {
      let pool = [
        "", "a", "true", "false", "null", "NaN", "Infinity", "-Infinity", "42", "-3.14",
        "ping", "msg", "metric", "extra", "😀=1",
      ]
      @json.Json::string(pool[rng.next_int(pool.length())])
    }
    5 => {
      let n = rng.next_int(5)
      let arr : Array[@json.Json] = []
      for _ in 0..<n {
        arr.push(fuzz_gen_arbitrary_json(rng, depth - 1))
      }
      @json.Json::array(arr)
    }
    _ => {
      let keys = [
        "_tag", "label", "id", "flag", "pair", "opt_note", "retries", "leaf", "node",
        "opt_null", "tags", "rec", "score", "count", "active", "env", "weight", "code",
        "unknown_extra", "extra_nested",
      ]
      let n = rng.next_int(6)
      let obj : Map[String, @json.Json] = Map([])
      for _ in 0..<n {
        let k = keys[rng.next_int(keys.length())]
        obj[k] = fuzz_gen_arbitrary_json(rng, depth - 1)
      }
      @json.Json::object(obj)
    }
  }
}

///|
test "fuzz: deep nested struct1..struct6 with optional/default fields roundtrip + differential JSON Schema" {
  let deep_schema = fuzz_deep_struct6_schema()
  fuzz_verify_schema_roundtrip(deep_schema, 101UL, runs=160)
}

///|
test "fuzz: AnyOf and OneOf tagged unions roundtrip + differential JSON Schema" {
  let ping_s = @Schema.Schema::tagged_struct(
    "ping",
    @Schema.Fields::one(@Schema.Field::required("seq", @Schema.Schema::int())),
  ).variant(seq => Ping(seq), ev => {
    match ev {
      Ping(seq) => Some(seq)
      _ => None
    }
  })
  let msg_s = @Schema.Schema::tagged_struct(
    "msg",
    @Schema.Fields::one(
      @Schema.Field::required("text", @Schema.Schema::string()),
    ).and_field(@Schema.Field::required("urgent", @Schema.Schema::bool())),
  ).variant(p => Message(p.0, p.1), ev => {
    match ev {
      Message(t, u) => Some((t, u))
      _ => None
    }
  })
  let metric_s = @Schema.Schema::tagged_struct(
    "metric",
    @Schema.Fields::one(
      @Schema.Field::required("name", @Schema.Schema::non_empty_string()),
    )
    .and_field(@Schema.Field::required("val", @Schema.Schema::double()))
    .and_field(
      @Schema.Field::required(
        "samples",
        @Schema.Schema::int().array().check(@Schema.is_max_length(5)),
      ),
    ),
  ).variant(p => Metric(p.0.0, p.0.1, p.1), ev => {
    match ev {
      Metric(n, v, xs) => Some(((n, v), xs))
      _ => None
    }
  })

  let any_of_union = @Schema.Schema::union(
    [ping_s, msg_s, metric_s][:],
    mode=AnyOf,
  )
  let one_of_union = @Schema.Schema::union(
    [ping_s, msg_s, metric_s][:],
    mode=OneOf,
  )
  let tagged_union = @Schema.Schema::tagged_union(
    [("ping", ping_s), ("msg", msg_s), ("metric", metric_s)][:],
  )

  fuzz_verify_schema_roundtrip(any_of_union, 202UL, runs=180)
  fuzz_verify_schema_roundtrip(one_of_union, 203UL, runs=180)
  fuzz_verify_schema_roundtrip(tagged_union, 204UL, runs=180)

  // Distinct OneOf tagged shapes with custom tag key
  let shape_a = @Schema.Schema::tagged_struct(
    "A",
    @Schema.Fields::one(
      @Schema.Field::required("id", @Schema.Schema::non_empty_string()),
    ).and_field(@Schema.Field::required("n", @Schema.Schema::int())),
    tag_key="kind",
  ).variant(p => ExactA(p.0, p.1), s => {
    match s {
      ExactA(a, b) => Some((a, b))
      _ => None
    }
  })
  let shape_b = @Schema.Schema::tagged_struct(
    "B",
    @Schema.Fields::one(
      @Schema.Field::required("id", @Schema.Schema::non_empty_string()),
    ).and_field(@Schema.Field::required("ok", @Schema.Schema::bool())),
    tag_key="kind",
  ).variant(p => ExactB(p.0, p.1), s => {
    match s {
      ExactB(a, b) => Some((a, b))
      _ => None
    }
  })
  let shape_c = @Schema.Schema::tagged_struct(
    "C",
    @Schema.Fields::one(
      @Schema.Field::required("id", @Schema.Schema::non_empty_string()),
    ).and_field(
      @Schema.Field::required(
        "items",
        @Schema.Schema::string().unique_array().check(@Schema.is_max_length(4)),
      ),
    ),
    tag_key="kind",
  ).variant(p => ExactC(p.0, p.1), s => {
    match s {
      ExactC(a, b) => Some((a, b))
      _ => None
    }
  })
  let shapes_one_of = @Schema.Schema::union(
    [shape_a, shape_b, shape_c][:],
    mode=OneOf,
  )
  fuzz_verify_schema_roundtrip(shapes_one_of, 205UL, runs=180)
}

///|
test "fuzz: Brand, BigDecimal, DateTime, SemVer, ByteSize, Chunk, Record, Unique Array roundtrip + differential" {
  // Brand with validation checks
  let user_id_brand = @Schema.Brand::check(
    [@Schema.is_between_length(3, 16), @Schema.is_ascii()][:],
    tag="UserId",
  )
  let brand_schema = @Schema.Schema::string().from_brand(user_id_brand)
  fuzz_verify_schema_roundtrip(brand_schema, 301UL, runs=160)

  // BigDecimal via Transformation::big_decimal_from_string + bounds check
  let bd_min = @Data.BigDecimal::from_string("-100000.00").unwrap()
  let bd_max = @Data.BigDecimal::from_string("100000.00").unwrap()
  let big_decimal_schema = @Schema.Schema::string()
    .with_transformation(@Schema.Transformation::big_decimal_from_string())
    .with_arbitrary((rng, _) => {
      let unscaled = @bigint.BigInt::from_int64(
        (rng.next_int(200_000) - 100_000).to_int64(),
      )
      let scale = rng.next_int(4)
      @Data.BigDecimal::make(unscaled, scale)
    })
    .check(@Schema.is_between_big_decimal(minimum=bd_min, maximum=bd_max))
  fuzz_verify_schema_roundtrip(big_decimal_schema, 302UL, runs=160)

  // DateTime via Transformation::date_time_utc_from_string + bounds check
  let dt_min = @Data.DateTime::from_epoch_millis(0L)
  let dt_max = @Data.DateTime::from_epoch_millis(4_102_444_800_000L)
  let date_time_schema = @Schema.Schema::string()
    .with_transformation(@Schema.Transformation::date_time_utc_from_string())
    .with_arbitrary((rng, _) => {
      let secs = rng.next_int(1_700_000_000).to_int64()
      let ms = rng.next_int(1000).to_int64()
      @Data.DateTime::from_epoch_millis(secs * 1000L + ms)
    })
    .check(@Schema.is_between_date(minimum=dt_min, maximum=dt_max))
  fuzz_verify_schema_roundtrip(date_time_schema, 303UL, runs=160)

  // SemVer, ByteSize (string and int64)
  fuzz_verify_schema_roundtrip(@Schema.Schema::sem_ver(), 304UL, runs=160)
  fuzz_verify_schema_roundtrip(@Schema.Schema::byte_size(), 305UL, runs=160)
  fuzz_verify_schema_roundtrip(
    @Schema.Schema::byte_size_from_int64(),
    306UL,
    runs=160,
  )

  // Chunk of ints
  let chunk_schema = @Schema.Schema::int()
    .check(@Schema.is_between(minimum=-50, maximum=50))
    .chunk()
  fuzz_verify_schema_roundtrip(chunk_schema, 307UL, runs=160)

  // Map (record) with key constraints and size bounds
  let record_schema = @Schema.Schema::record(
    @Schema.Schema::int().check(@Schema.is_non_negative()),
    key=@Schema.Schema::string()
      .check(@Schema.is_between_length(1, 10))
      .check(@Schema.is_ascii()),
  ).check(@Schema.is_between_length(0, 5))
  fuzz_verify_schema_roundtrip(record_schema, 308UL, runs=160)

  // Array with length + unique checks
  let unique_int_arr = @Schema.Schema::int()
    .check(@Schema.is_between(minimum=0, maximum=1000))
    .unique_array()
    .check(@Schema.is_between_length(1, 6))
  fuzz_verify_schema_roundtrip(unique_int_arr, 309UL, runs=160)

  let unique_str_arr = @Schema.Schema::string()
    .check(@Schema.is_between_length(2, 10))
    .check(@Schema.is_ascii())
    .array()
    .check(@Schema.is_unique())
    .check(@Schema.is_between_length(0, 5))
  fuzz_verify_schema_roundtrip(unique_str_arr, 310UL, runs=160)
}

///|
test "fuzz: arbitrary random Json trees into strict schemas never panic and yield well-formed issues" {
  let strict_struct = fuzz_deep_struct6_schema()
  let strict_union = @Schema.Schema::union(
    [
      @Schema.Schema::int().variant(i => Json::number(i.to_double()), _ => None),
      @Schema.Schema::string().variant(s => Json::string(s), _ => None),
    ][:],
    mode=OneOf,
  )
  let compiled_strict = @Schema.Schema::from_json_schema_document(
    strict_struct.to_json_schema_document(),
  )
  let json_gen = @Testing.Gen::make((rng, size) => {
    let depth = if size > 4 { 4 } else if size < 1 { 1 } else { size }
    @Testing.ShrinkTree::singleton(fuzz_gen_arbitrary_json(rng, depth))
  })
  let report = @Testing.check(
    json_gen,
    j => {
      match
        strict_struct.decode_unknown_result(
          j,
          errors=All,
          on_excess_property=Reject,
        ) {
        Ok(v) => if !strict_struct.is_valid(v) { return false }
        Err(issue) => {
          let flat = issue.flatten()
          if flat.length() == 0 {
            return false
          }
          for f in flat {
            if f.message.length() == 0 {
              return false
            }
          }
          if issue.format().length() == 0 ||
            issue.format_flat().length() == 0 ||
            issue.format_tree().length() == 0 {
            return false
          }
        }
      }
      match
        strict_union.decode_unknown_result(
          j,
          errors=All,
          on_excess_property=Reject,
        ) {
        Ok(_) => ()
        Err(issue) =>
          if issue.flatten().length() == 0 || issue.format().length() == 0 {
            return false
          }
      }
      match
        compiled_strict.decode_unknown_result(
          j,
          errors=All,
          on_excess_property=Reject,
        ) {
        Ok(_) => ()
        Err(issue) =>
          if issue.flatten().length() == 0 || issue.format().length() == 0 {
            return false
          }
      }
      true
    },
    runs=200,
    seed=404UL,
  )
  assert_true(report.is_passed())
}

///|
test "audit: from_json_schema_document guards direct, mutual, root, and combinator $ref cycles while allowing productive recursion" {
  // 1. Direct self-reference: A -> #/$defs/A
  let direct_doc : @Schema.JsonSchemaDocument = {
    schema: Json::object(Map([("$ref", Json::string("#/$defs/A"))])),
    definitions: Map([
      ("A", Json::object(Map([("$ref", Json::string("#/$defs/A"))]))),
    ]),
  }
  let direct_s = @Schema.Schema::from_json_schema_document(direct_doc)
  match direct_s.decode_unknown_result(Json::string("hello")) {
    Err(issue) => assert_true(issue.format().contains("Cyclic $ref"))
    Ok(_) => fail("expected cyclic $ref error for direct self-ref")
  }
  assert_true(direct_s.encode_result(Json::number(1.0)) is Err(_))
  assert_false(direct_s.is_valid(Json::null()))
  let rng = @Concurrent.SimRng::make(1UL)
  let gen_failed = try {
    ignore(direct_s.generate(rng))
    false
  } catch {
    _ => true
  }
  assert_true(gen_failed)

  // 2. Mutual cycle: A -> B -> A
  let mutual_doc : @Schema.JsonSchemaDocument = {
    schema: Json::object(Map([("$ref", Json::string("#/$defs/A"))])),
    definitions: Map([
      ("A", Json::object(Map([("$ref", Json::string("#/$defs/B"))]))),
      ("B", Json::object(Map([("$ref", Json::string("#/$defs/A"))]))),
    ]),
  }
  let mutual_s = @Schema.Schema::from_json_schema_document(mutual_doc)
  assert_true(mutual_s.decode_unknown_result(Json::number(42.0)) is Err(_))

  // 3. Root self-reference: {"$ref": "#"}
  let root_cycle_doc : @Schema.JsonSchemaDocument = {
    schema: Json::object(Map([("$ref", Json::string("#"))])),
    definitions: Map([]),
  }
  let root_cycle_s = @Schema.Schema::from_json_schema_document(root_cycle_doc)
  match root_cycle_s.decode_unknown_result(Json::boolean(true)) {
    Err(issue) => assert_true(issue.format().contains("Cyclic $ref"))
    Ok(_) => fail("expected cyclic $ref error for root self-ref")
  }

  // 4. Combinator cycle: anyOf with cyclic branch + string branch still succeeds on string, rejects int
  let anyof_cycle_doc : @Schema.JsonSchemaDocument = {
    schema: Json::object(Map([("$ref", Json::string("#/$defs/LoopOrStr"))])),
    definitions: Map([
      (
        "LoopOrStr",
        Json::object(
          Map([
            (
              "anyOf",
              Json::array([
                Json::object(Map([("$ref", Json::string("#/$defs/LoopOrStr"))])),
                Json::object(Map([("type", Json::string("string"))])),
              ]),
            ),
          ]),
        ),
      ),
    ]),
  }
  let anyof_cycle_s = @Schema.Schema::from_json_schema_document(anyof_cycle_doc)
  assert_true(anyof_cycle_s.decode_unknown_result(Json::string("ok")) is Ok(_))
  assert_true(anyof_cycle_s.decode_unknown_result(Json::number(7.0)) is Err(_))

  // 5. Object with self-referencing allOf cycle does NOT infinite-loop
  let allof_cycle_doc : @Schema.JsonSchemaDocument = {
    schema: Json::object(Map([("$ref", Json::string("#/$defs/BadObj"))])),
    definitions: Map([
      (
        "BadObj",
        Json::object(
          Map([
            ("type", Json::string("object")),
            (
              "allOf",
              Json::array([
                Json::object(Map([("$ref", Json::string("#/$defs/BadObj"))])),
              ]),
            ),
          ]),
        ),
      ),
    ]),
  }
  let allof_cycle_s = @Schema.Schema::from_json_schema_document(allof_cycle_doc)
  assert_true(
    allof_cycle_s.decode_unknown_result(Json::empty_object()) is Err(_),
  )

  // 6. Productive recursive schema (linked list of depth 8) STILL succeeds and catches deep type errors!
  let list_doc : @Schema.JsonSchemaDocument = {
    schema: Json::object(Map([("$ref", Json::string("#/$defs/Node"))])),
    definitions: Map([
      (
        "Node",
        Json::object(
          Map([
            ("type", Json::string("object")),
            (
              "properties",
              Json::object(
                Map([
                  (
                    "val",
                    Json::object(Map([("type", Json::string("integer"))])),
                  ),
                  (
                    "next",
                    Json::object(
                      Map([
                        (
                          "anyOf",
                          Json::array([
                            Json::object(
                              Map([("$ref", Json::string("#/$defs/Node"))]),
                            ),
                            Json::object(Map([("type", Json::string("null"))])),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
            ("required", Json::array([Json::string("val")])),
            ("additionalProperties", Json::boolean(false)),
          ]),
        ),
      ),
    ]),
  }
  let list_s = @Schema.Schema::from_json_schema_document(list_doc)
  let mut chain : Json = Json::null()
  for i in 0..<8 {
    chain = Json::object(
      Map([("val", Json::number(i.to_double())), ("next", chain)]),
    )
  }
  assert_true(list_s.decode_unknown_result(chain) is Ok(_))
  // Invalid leaf deep inside recursive list
  let bad_chain = Json::object(
    Map([
      ("val", Json::number(1.0)),
      (
        "next",
        Json::object(
          Map([("val", Json::string("not-an-int")), ("next", Json::null())]),
        ),
      ),
    ]),
  )
  match list_s.decode_unknown_result(bad_chain) {
    Err(issue) => {
      let flat = issue.flatten()
      assert_true(flat.length() >= 1)
      assert_eq(flat[0].path, [Key("next"), Key("val")])
    }
    Ok(_) => fail("expected deep recursive list validation failure")
  }
}

///|
test "audit: NaN/Infinity handling, nested OnExcessProperty::Reject, Errors::All paths, OneOf multi-match, and Getter Unicode/overflow" {
  // 1. NaN / Infinity rejected by finite Schema::double() in decode, encode, validate
  let fin = @Schema.Schema::double()
  assert_true(
    fin.decode_unknown_result(Json::number(@double.not_a_number)) is Err(_),
  )
  assert_true(
    fin.decode_unknown_result(Json::number(@double.infinity)) is Err(_),
  )
  assert_true(
    fin.decode_unknown_result(Json::number(@double.neg_infinity)) is Err(_),
  )
  assert_true(fin.encode_result(@double.not_a_number) is Err(_))
  assert_true(fin.encode_result(@double.infinity) is Err(_))
  assert_false(fin.is_valid(@double.not_a_number))
  assert_false(fin.is_valid(@double.infinity))

  // 2. Schema::number() accepts non-finite values, but numeric order checks MUST reject NaN!
  let num = @Schema.Schema::number()
  assert_true(num.decode_unknown_result(Json::string("NaN")) is Ok(_))
  assert_eq(num.encode(@double.not_a_number), Json::string("NaN"))
  assert_eq(num.encode(@double.infinity), Json::string("Infinity"))
  assert_eq(num.encode(@double.neg_infinity), Json::string("-Infinity"))

  assert_false(num.check(@Schema.is_positive()).is_valid(@double.not_a_number))
  assert_false(num.check(@Schema.is_negative()).is_valid(@double.not_a_number))
  assert_false(
    num.check(@Schema.is_non_negative()).is_valid(@double.not_a_number),
  )
  assert_false(
    num.check(@Schema.is_non_positive()).is_valid(@double.not_a_number),
  )
  assert_false(
    num.check(@Schema.is_greater_than(0.0)).is_valid(@double.not_a_number),
  )
  assert_false(
    num.check(@Schema.is_less_than(0.0)).is_valid(@double.not_a_number),
  )
  assert_false(
    num
    .check(@Schema.is_between(minimum=-100.0, maximum=100.0))
    .is_valid(@double.not_a_number),
  )
  assert_false(
    num.check(@Schema.make_is_greater_than(0.0)).is_valid(@double.not_a_number),
  )
  assert_false(
    num.check(@Schema.is_greater_than(@double.not_a_number)).is_valid(5.0),
  )

  // Non-finite bound should NOT leak NaN/Infinity into exported JSON Schema
  let inf_js = fin
    .check(@Schema.is_less_than(@double.infinity))
    .check(@Schema.is_greater_than(@double.not_a_number))
    .to_json_schema()
  assert_false(inf_js.stringify().contains("Infinity"))
  assert_false(inf_js.stringify().contains("NaN"))
  assert_false(inf_js.stringify().contains("exclusiveMaximum"))
  assert_false(inf_js.stringify().contains("exclusiveMinimum"))

  // 3. Nested OnExcessProperty::Reject + Errors::All accurate issue paths
  let inner = @Schema.Schema::struct2(
    @Schema.Field::required("x", @Schema.Schema::int()),
    @Schema.Field::required("y", @Schema.Schema::string()),
    build=(x, y) => (x, y),
    deconstruct=p => p,
  )
  let middle = @Schema.Schema::struct2(
    @Schema.Field::required("inner", inner),
    @Schema.Field::required("ok", @Schema.Schema::bool()),
    build=(i, ok) => (i, ok),
    deconstruct=p => p,
  )
  let outer = @Schema.Schema::struct1(
    @Schema.Field::required("mid", middle),
    build=m => m,
    deconstruct=m => m,
  )
  let bad_nested = Json::object(
    Map([
      (
        "mid",
        Json::object(
          Map([
            (
              "inner",
              Json::object(
                Map([
                  ("x", Json::string("bad-int")),
                  ("extra_inner", Json::number(99.0)),
                ]),
              ),
            ),
            ("ok", Json::number(1.0)),
            ("extra_mid", Json::boolean(false)),
          ]),
        ),
      ),
      ("extra_root", Json::null()),
    ]),
  )
  match
    outer.decode_unknown_result(
      bad_nested,
      errors=All,
      on_excess_property=Reject,
    ) {
    Err(issue) => {
      let flat = issue.flatten()
      // Expect 5 distinct issues: mid.inner.x (wrong type), mid.inner.y (missing),
      // mid.inner.extra_inner (excess), mid.ok (wrong type), mid.extra_mid (excess),
      // extra_root (excess) => 6 issues!
      assert_eq(flat.length(), 6)
      let paths = flat.map(f => @Schema.PathSegment::format_dotted(f.path[:]))
      assert_true(paths.contains("mid.inner.x"))
      assert_true(paths.contains("mid.inner.y"))
      assert_true(paths.contains("mid.inner.extra_inner"))
      assert_true(paths.contains("mid.ok"))
      assert_true(paths.contains("mid.extra_mid"))
      assert_true(paths.contains("extra_root"))
    }
    Ok(_) => fail("expected Errors::All + OnExcessProperty::Reject failure")
  }

  // 4. OneOf multi-match error reporting
  let int_member = @Schema.Schema::int()
    .annotate(identifier="IntMember")
    .variant(i => i.to_double(), _ => None)
  let double_member = @Schema.Schema::double()
    .annotate(identifier="DoubleMember")
    .variant(d => d, d => Some(d))
  let overlapping_one_of = @Schema.Schema::union(
    [int_member, double_member][:],
    mode=OneOf,
  )
  match overlapping_one_of.decode_unknown_result(Json::number(42.0)) {
    Err(OneOf(successes~, ..) as issue) => {
      assert_eq(successes, ["IntMember", "DoubleMember"])
      assert_true(
        issue.format().contains("Expected exactly one member to match"),
      )
      assert_eq(issue.flatten().length(), 1)
    }
    other =>
      fail("expected OneOf multi-match error, got \{@debug.to_string(other)}")
  }

  // 5. Getter::split_key_value Unicode (non-BMP emoji) safety & bracket-path overflow safety
  let kv = @Schema.Getter::split_key_value()
    .run(Some("😀=alpha,🚀=beta"))
    .unwrap()
  assert_eq(kv.get("😀"), Some("alpha"))
  assert_eq(kv.get("🚀"), Some("beta"))
  let tree = @Schema.Getter::make_tree_record(
    [("a[9999999999]", Json::string("safe"))][:],
  )
  match tree.get("a") {
    Some(Object(m)) =>
      assert_eq(m.get("9999999999"), Some(Json::string("safe")))
    other =>
      fail(
        "expected safe object key for overflowing index, got \{@debug.to_string(other)}",
      )
  }
}
