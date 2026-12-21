///|
fn model_test_user(
  clock : @Concurrent.Clock,
  next_uuid : Ref[Int32],
) -> (
  @Schema.Model,
  @Schema.VariantField[Int32],
  @Schema.VariantField[String],
  @Schema.VariantField[String],
  @Schema.VariantField[@Data.DateTime],
  @Schema.VariantField[@Data.DateTime],
) {
  let id = @Schema.Model::generated_by_db("id", @Schema.Schema::int())
  let uuid = @Schema.Model::uuid_v4_insert("uuid", generate=() => {
    next_uuid.val += 1
    "00000000-0000-4000-8000-00000000000\{next_uuid.val}"
  })
  let name = @Schema.VariantField::new("name", @Schema.Schema::string())
  let created = @Schema.Model::date_time_insert("createdAt", clock~)
  let updated = @Schema.Model::date_time_update("updatedAt", clock~)
  let model = @Schema.Model::class_("User")
    .add(id)
    .add(uuid)
    .add(name)
    .add(created)
    .add(updated)
  (model, id, uuid, name, created, updated)
}

///|
test "Model::make fills clock and generator defaults per variant" {
  let clock = @Concurrent.TestClock::new(start_ms=1_704_067_200_000L)
  let next_uuid = Ref(0)
  let (user, id, uuid, name, created, updated) = model_test_user(
    clock.as_clock(),
    next_uuid,
  )
  let inserted = user.make("insert", @Schema.Record::new().set(name, "ann"))
  assert_eq(inserted.keys(), ["name", "uuid", "createdAt", "updatedAt"])
  assert_eq(inserted.get(uuid), Some("00000000-0000-4000-8000-000000000001"))
  assert_eq(inserted.get(id), None)
  inspect(
    user.insert().encode(inserted).stringify(),
    content=(
      #|{"uuid":"00000000-0000-4000-8000-000000000001","name":"ann","createdAt":"2024-01-01T00:00:00.000Z","updatedAt":"2024-01-01T00:00:00.000Z"}
    ),
  )
  // An explicit value overrides the default (Effect Model.Override).
  let fixed = @Data.DateTime::from_epoch_millis(0L)
  let overridden = user.make(
    "insert",
    @Schema.Record::new().set(name, "bo").set(created, fixed),
  )
  assert_eq(overridden.get(created).map(d => d.to_epoch_millis()), Some(0L))
  // update has no createdAt, and updatedAt follows the clock.
  ignore(clock.adjust(1000L))
  let changed = user.make(
    "update",
    @Schema.Record::new()
    .set(uuid, "00000000-0000-4000-8000-0000000000aa")
    .set(name, "cy"),
  )
  inspect(
    user.update().encode(changed).stringify(),
    content=(
      #|{"uuid":"00000000-0000-4000-8000-0000000000aa","name":"cy","updatedAt":"2024-01-01T00:00:01.000Z"}
    ),
  )
  // A missing value without a default fails like Effect's make.
  let missing : Result[@Schema.Record, Error] = Ok(
    user.make("insert", @Schema.Record::new()),
  ) catch {
    e => Err(e)
  }
  guard missing is Err(@Schema.SchemaError(issue)) else {
    fail("expected a SchemaError")
  }
  inspect(
    issue.format(),
    content=(
      #|Missing key
      #|  at ["name"]
    ),
  )
  // Decoding still requires the defaulted keys.
  assert_true(
    user.insert().decode_result({ "uuid": "x", "name": "dee" }) is Err(_),
  )
  let row = user
    .select()
    .decode({
      "id": 7,
      "uuid": "00000000-0000-4000-8000-0000000000bb",
      "name": "dee",
      "createdAt": "2024-02-01T00:00:00.000Z",
      "updatedAt": "2024-02-02T00:00:00.000Z",
    })
  assert_eq(row.get(id), Some(7))
  assert_eq(
    row.get(updated).map(d => d.format_iso()),
    Some("2024-02-02T00:00:00.000Z"),
  )
}

///|
test "Record values are read back only through the field that wrote them" {
  let a = @Schema.VariantField::new("a", @Schema.Schema::int())
  let a2 = @Schema.VariantField::new("a", @Schema.Schema::string())
  let b = @Schema.VariantField::new("b", @Schema.Schema::string())
  let r = @Schema.Record::new().set(a, 1).set(b, "x")
  assert_eq(r.get(a), Some(1))
  assert_eq(r.get(a2), None)
  assert_eq(r.length(), 2)
  assert_true(r.has("b"))
  inspect(r, content="{a: 1, b: \"x\"}")
  assert_eq(r.set(a, 2).get(a), Some(2))
  assert_eq(r.set(a, 2).keys(), ["a", "b"])
  assert_eq(r.remove("a").keys(), ["b"])
  let other = @Schema.Record::new().set(b, "x").set(a, 1)
  assert_true(r == other)
  assert_eq(Hash::hash(r), Hash::hash(other))
  assert_true(r != r.set(a, 3))
  assert_true(r != r.remove("b"))
  assert_eq(r.merge(@Schema.Record::new().set(b, "y")).get(b), Some("y"))
}

///|
test "VariantField introspection and evolve keep the field identity" {
  let v = @Schema.Model::variant_schema()
  assert_eq(v.variants(), [
    "select", "insert", "update", "json", "jsonCreate", "jsonUpdate",
  ])
  assert_eq(v.default_variant(), "select")
  let pw = @Schema.Model::sensitive("pw", @Schema.Schema::string())
  assert_eq(pw.key(), "pw")
  assert_eq(pw.variants(), Some(["select", "insert", "update"]))
  assert_true(pw.has_variant("update"))
  assert_true(!pw.has_variant("json"))
  assert_true(pw.schema("json") is None)
  let plain = @Schema.VariantField::new("n", @Schema.Schema::int())
  assert_eq(plain.variants(), None)
  let evolved = @Schema.Model::field_evolve(plain, [
    ("json", s => s.check(@Schema.is_less_than(10))),
  ])
  assert_eq(evolved.variants(), Some(v.variants()))
  // Same identity: a record written through plain reads through evolved.
  assert_eq(@Schema.Record::new().set(plain, 3).get(evolved), Some(3))
  let s = @Schema.VariantStruct::new().add(evolved)
  assert_true(s.extract("json").decode_result({ "n": 12 }) is Err(_))
  assert_true(s.extract("select").decode_result({ "n": 12 }) is Ok(_))
  assert_eq(s.fields().map(f => f.key()), ["n"])
  assert_true(s.fields()[0].has_variant("jsonUpdate"))
}

///|
test "Model::field_option is nullable in the database and optional in JSON" {
  let bio = @Schema.Model::field_option(
    @Schema.Model::field_except("bio", ["jsonUpdate"], @Schema.Schema::string()),
  )
  let s = @Schema.VariantStruct::new().add(bio)
  let none = @Schema.Record::new().set(bio, None)
  assert_eq(s.extract("select").encode(none).stringify(), "{\"bio\":null}")
  assert_eq(s.extract("json").encode(none).stringify(), "{}")
  assert_eq(s.extract("json").decode({}).get(bio), Some(None))
  assert_eq(s.extract("json").decode({ "bio": null }).get(bio), Some(None))
  assert_eq(
    s.extract("insert").decode({ "bio": "x" }).get(bio),
    Some(Some("x")),
  )
  assert_true(s.extract("select").decode_result({}) is Err(_))
  assert_eq(s.variant_keys("jsonUpdate"), [])
}

///|
test "Model extend, nested structs and unions" {
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let (user, _, _, name, _, _) = model_test_user(clock, Ref(0))
  let level = @Schema.VariantField::new("level", @Schema.Schema::int())
  let renamed = @Schema.VariantField::new(
    "name",
    @Schema.Schema::non_empty_string(),
  )
  let admin = user.extend_("Admin").add(level).add(renamed)
  assert_eq(admin.identifier(), "Admin")
  assert_eq(user.fields().map(f => f.key()), [
    "id", "uuid", "name", "createdAt", "updatedAt",
  ])
  assert_eq(admin.fields().map(f => f.key()), [
    "id", "uuid", "name", "createdAt", "updatedAt", "level",
  ])
  // The parent's field is replaced: a record written through it is not read back.
  let row = admin.json_create().decode({ "name": "x", "level": 2 })
  assert_eq(row.get(renamed), Some("x"))
  assert_eq(row.get(name), None)
  assert_eq(admin.schema().annotations().identifier, Some("Admin"))
  assert_eq(admin.insert().annotations().title, Some("Admin.insert"))
  // Nested struct: each variant nests the matching variant.
  let outer = @Schema.VariantStruct::new().add(
    @Schema.VariantField::nested("user", user.as_struct()),
  )
  let nested = @Schema.Model::extract(outer, "jsonCreate").decode({
    "user": { "name": "n", "extra": 1 },
  })
  assert_eq(nested.keys(), ["user"])
  assert_true(
    @Schema.Model::extract(outer, "select").decode_result({
      "user": { "name": "n" },
    })
    is Err(_),
  )
  // Union of variant structs.
  let kind_a = @Schema.VariantField::new("a", @Schema.Schema::string())
  let kind_b = @Schema.Model::generated_by_db("b", @Schema.Schema::int())
  let union = @Schema.Model::union([
    @Schema.VariantStruct::new().add(kind_a),
    @Schema.VariantStruct::new().add(kind_b),
  ])
  assert_eq(union.members().length(), 2)
  assert_eq(union.variant("insert").decode({ "a": "x" }).get(kind_a), Some("x"))
  assert_eq(union.schema().decode({ "b": 1 }).get(kind_b), Some(1))
  // b is absent from insert, so the second member is an empty struct there.
  assert_eq(union.variant("insert").decode({ "b": 1 }).get(kind_b), None)
}

///|
test "Model helper fields: boolean_sqlite, json_from_string, date and generated ids" {
  let clock = @Concurrent.Clock::fake(start_ms=1_717_243_200_000L)
  let active = @Schema.Model::boolean_sqlite("active")
  let tags = @Schema.Model::json_from_string(
    "tags",
    @Schema.Schema::string().array(),
  )
  let day = @Schema.Model::date_with_now("day", clock~)
  let seen = @Schema.Model::date_time_from_number_with_now("seen", clock~)
  let at = @Schema.Model::date_time_with_now("at", clock~)
  let key = @Schema.Model::uuid_v4_bytes_insert("key", generate=() => {
    b"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f"
  })
  let v7 = @Schema.Model::uuid_v7_insert("v7", generate=() => "x")
  let gen = @Schema.Model::generated_by_app("gen", @Schema.Schema::int())
  let s = @Schema.VariantStruct::new()
    .add(active)
    .add(tags)
    .add(day)
    .add(seen)
    .add(at)
    .add(key)
    .add(gen)
  let made = s.make(
    "insert",
    @Schema.Record::new().set(active, true).set(tags, ["a"]).set(gen, 1),
  )
  inspect(
    s.extract("insert").encode(made).stringify(),
    content=(
      #|{"active":1,"tags":"[\"a\"]","day":"2024-06-01","seen":1717243200000,"at":"2024-06-01T12:00:00.000Z","key":"AAECAwQFBgcICQoLDA0ODw==","gen":1}
    ),
  )
  inspect(
    s.extract("json").encode(made).stringify(),
    content=(
      #|{"active":true,"tags":["a"],"day":"2024-06-01","seen":1717243200000,"at":"2024-06-01T12:00:00.000Z","key":"AAECAwQFBgcICQoLDA0ODw==","gen":1}
    ),
  )
  assert_eq(s.variant_keys("jsonCreate"), [
    "active", "tags", "day", "seen", "at",
  ])
  assert_eq(v7.variants(), Some(["select", "insert", "update", "json"]))
  assert_true(v7.schema("select") is Some(_))
  let generic = @Schema.VariantSchema::make(["a", "b"], default_variant="b")
  let x = @Schema.VariantField::new("x", @Schema.Schema::int())
  let cls = generic.class_("G").add(x)
  assert_eq(cls.variant_schema().default_variant(), "b")
  assert_eq(cls.as_struct().variant_keys("a"), ["x"])
  assert_eq(
    generic.extract(cls.as_struct(), "a").decode({ "x": 1 }).length(),
    1,
  )
  assert_eq(
    cls.merge(@Schema.VariantStruct::new().add(gen)).fields().length(),
    2,
  )
  assert_eq(
    cls.make("b", @Schema.Record::new().set(x, 1), disable_checks=true).length(),
    1,
  )
}
