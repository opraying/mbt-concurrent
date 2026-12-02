///|
test "Brand::nominal creates unchecked constructor with all methods" {
  let user_id = @Schema.Brand::nominal(tag="UserId")
  assert_eq(user_id.tag(), "UserId")
  assert_eq(user_id.checks().length(), 0)

  let b1 = user_id.make_unsafe(42)
  assert_eq(b1.value(), 42)
  assert_eq(b1.tag(), "UserId")
  assert_eq(b1.to_string(), "42")

  assert_eq(user_id.is_valid(-1), true)
  assert_eq(user_id.option(7).map(b => b.value()), Some(7))
  match user_id.result(99) {
    Ok(b) => assert_eq(b.value(), 99)
    Err(_) => abort("expected Ok")
  }
}

///|
test "Brand::make validates predicate with custom message and dynamic on_fail" {
  let int_brand = @Schema.Brand::make(
    (n : Double) => n == n.floor(),
    tag="Int",
    on_fail=n => "Expected \{n} to be an integer",
  )

  assert_eq(int_brand.make_unsafe(1.0).value(), 1.0)
  assert_eq(int_brand.is_valid(1.0), true)
  assert_eq(int_brand.is_valid(1.5), false)
  assert_eq(int_brand.option(1.5), None)
  assert_eq(int_brand.option(-2.0).map(b => b.value()), Some(-2.0))

  match int_brand.result(1.5) {
    Ok(_) => abort("expected BrandError")
    Err(err) => {
      assert_eq(err.message(), "Expected 1.5 to be an integer")
      assert_eq(err.to_string(), "BrandError(Expected 1.5 to be an integer)")
    }
  }

  let non_empty = @Schema.Brand::make(
    (s : String) => s.length() > 0,
    tag="NonEmpty",
    message="must not be empty",
  )
  match non_empty.result("") {
    Ok(_) => abort("expected BrandError")
    Err(err) => assert_eq(err.to_string(), "BrandError(must not be empty)")
  }
}

///|
test "Brand::check validates single schema check and formats BrandError" {
  let int_brand = @Schema.Brand::check([@Schema.is_int()][:], tag="Int")
  assert_eq(int_brand.checks().length(), 1)
  assert_eq(int_brand.make_unsafe(10.0).value(), 10.0)
  assert_eq(int_brand.is_valid(1.1), false)
  assert_eq(int_brand.option(1.1), None)

  match int_brand.result(1.1) {
    Ok(_) => abort("expected BrandError")
    Err(err) => {
      assert_eq(err.message(), "Expected an integer")
      assert_eq(err.to_string(), "BrandError(Expected an integer)")
    }
  }

  let threw = try {
    ignore(int_brand.make_unsafe(1.1))
    false
  } catch {
    @Schema.BrandError(_) => true
  }
  assert_eq(threw, true)
}

///|
test "Brand::check accumulates multiple failures and respects Check::abort" {
  let pos_int = @Schema.Brand::check(
    [@Schema.is_int(), @Schema.is_greater_than(0.0)][:],
    tag="PositiveInt",
  )
  assert_eq(pos_int.is_valid(1.0), true)
  match pos_int.result(-1.1) {
    Ok(_) => abort("expected BrandError")
    Err(err) =>
      assert_eq(
        err.message(),
        "Expected an integer\nExpected a value greater than 0",
      )
  }

  let pos_int_abort = @Schema.Brand::check(
    [@Schema.is_int().abort(), @Schema.is_greater_than(0.0)][:],
    tag="PositiveIntAbort",
  )
  match pos_int_abort.result(-1.1) {
    Ok(_) => abort("expected BrandError")
    Err(err) => assert_eq(err.message(), "Expected an integer")
  }
}

///|
test "Brand::all combines validating and nominal brand constructors" {
  let int_brand = @Schema.Brand::check([@Schema.is_int()][:], tag="Int")
  let pos_brand = @Schema.Brand::check(
    [@Schema.is_greater_than(0.0)][:],
    tag="Positive",
  )
  let pos_int = @Schema.Brand::all([int_brand, pos_brand][:])
  assert_eq(pos_int.tag(), "Int&Positive")
  assert_eq(pos_int.checks().length(), 2)
  assert_eq(pos_int.make_unsafe(3.0).value(), 3.0)
  assert_eq(pos_int.is_valid(-1.0), false)
  assert_eq(pos_int.is_valid(1.5), false)
  match pos_int.result(-1.5) {
    Ok(_) => abort("expected BrandError")
    Err(err) =>
      assert_eq(
        err.message(),
        "Expected an integer\nExpected a value greater than 0",
      )
  }

  let nom_a : @Schema.BrandConstructor[String] = @Schema.Brand::nominal(tag="A")
  let nom_b : @Schema.BrandConstructor[String] = @Schema.Brand::nominal(tag="B")
  let nom_ab = @Schema.Brand::all([nom_a, nom_b][:])
  assert_eq(nom_ab.checks().length(), 0)
  assert_eq(nom_ab.tag(), "A&B")
  assert_eq(nom_ab.make_unsafe("ok").value(), "ok")
}

///|
test "Schema::from_brand and BrandConstructor::schema round-trip and validate" {
  let port_brand = @Schema.Brand::check(
    [@Schema.is_between(minimum=1, maximum=65535)][:],
    tag="Port",
  )
  let s1 = @Schema.Schema::int().from_brand(port_brand)
  let s2 = port_brand.schema(@Schema.Schema::int())

  let decoded = s1.decode(Json::number(8080.0))
  assert_eq(decoded.value(), 8080)
  assert_eq(decoded.tag(), "Port")
  assert_eq(s1.encode(decoded), Json::number(8080.0))
  assert_eq(s2.decode(Json::number(443.0)).value(), 443)

  assert_eq(s1.decode_option(Json::number(0.0)), None)
  assert_eq(s1.decode_option(Json::number(70000.0)), None)
  assert_eq(s1.is_valid(decoded), true)

  // Invalid nominal-constructed Brand must fail make/validate/encode
  let fake_port = @Schema.Brand::nominal(tag="Port").make_unsafe(0)
  assert_eq(s1.is_valid(fake_port), false)
  assert_eq(s1.make_option(fake_port), None)
  assert_eq(s1.encode_option(fake_port), None)

  // JSON Schema retains range constraints from brand checks
  let js = s1.to_json_schema().stringify()
  assert_eq(js.contains("\"minimum\":1"), true)
  assert_eq(js.contains("\"maximum\":65535"), true)
}

///|
test "Schema::make_option validates values and respects disable_checks" {
  let positive = @Schema.Schema::int().check(@Schema.is_positive())
  assert_eq(positive.make_option(5), Some(5))
  assert_eq(positive.make_option(0), None)
  assert_eq(positive.make_option(-3), None)
  assert_eq(positive.make_option(-3, disable_checks=true), Some(-3))
}

///|
test "Schema::to_type and Schema::to_encoded separate decoded and encoded sides" {
  let int_str = @Schema.Schema::int_from_string().check(@Schema.is_positive())

  // Type side preserves decoded validation checks
  let ty = int_str.to_type()
  assert_eq(ty.make_option(42), Some(42))
  assert_eq(ty.make_option(-1), None)

  // Encoded side validates JSON string shape without running int parsing
  let enc = int_str.to_encoded()
  assert_eq(enc.decode(Json::string("42")), Json::string("42"))
  assert_eq(
    enc.decode(Json::string("not-a-number")),
    Json::string("not-a-number"),
  )
  assert_eq(enc.decode_option(Json::number(42.0)), None)

  // Pre-transformation encoded checks are preserved on to_encoded, through
  // the exported JSON Schema: code-point bounds as is, a UTF-16 length bound
  // of n as the code-point bound ceil(n / 2)
  let min3 = @Schema.Schema::string()
    .check(@Schema.is_min_code_points(3))
    .transform(decode=s => s.length(), encode=_ => "abc")
  let min3_enc = min3.to_encoded()
  assert_eq(
    min3_enc.decode_option(Json::string("abc")),
    Some(Json::string("abc")),
  )
  assert_eq(min3_enc.decode_option(Json::string("ab")), None)
  let min4_units_enc = @Schema.Schema::string()
    .check(@Schema.is_min_length(4))
    .to_encoded()
  assert_eq(
    min4_units_enc.decode_option(Json::string("ab")),
    Some(Json::string("ab")),
  )
  assert_eq(min4_units_enc.decode_option(Json::string("a")), None)
}

///|
test "Schema::to_equivalence compares values structurally including NaN" {
  let pair_schema = @Schema.Schema::tuple2(
    @Schema.Schema::string(),
    @Schema.Schema::int(),
  )
  let eq = pair_schema.to_equivalence()
  assert_eq(eq.equals(("a", 1), ("a", 1)), true)
  assert_eq(eq.equals(("a", 1), ("a", 2)), false)

  let num_eq = @Schema.Schema::number().to_equivalence()
  assert_eq(num_eq.equals(@double.not_a_number, @double.not_a_number), true)
  assert_eq(num_eq.equals(1.5, 1.5), true)
  assert_eq(num_eq.equals(1.5, 2.5), false)
}

///|
test "Schema::override_to_equivalence installs custom equivalence preserved by combinators" {
  let ci_eq = @Data.Equivalence::make((a : String, b : String) => {
    a.to_lower() == b.to_lower()
  })
  let schema = @Schema.Schema::string()
    .override_to_equivalence(ci_eq)
    .annotate(title="CaseInsensitive")
    .check(@Schema.is_non_empty())
  let eq = schema.to_equivalence()
  assert_eq(eq.equals("Hello", "hello"), true)
  assert_eq(eq.equals("Hello", "world"), false)
}

///|
test "Schema::override_to_formatter and Schema::format_value" {
  let default_s = @Schema.Schema::int()
  assert_eq(default_s.format_value(42), "42")

  let custom_s = @Schema.Schema::int()
    .override_to_formatter(n => "User#\{n}")
    .annotate(description="User id")
  assert_eq(custom_s.format_value(42), "User#42")
}

///|
test "Schema::to_iso and Schema::to_codec_iso round-trip values" {
  let s = @Schema.Schema::int_from_string()
  let iso = s.to_iso()
  assert_eq(iso.get(42), Json::string("42"))
  assert_eq(iso.set(Json::string("99")), 99)
  assert_eq(iso.modify(10, _ => Json::string("25")), 25)
  assert_eq(iso.reverse().get(Json::string("7")), 7)

  let codec = s.to_codec_iso()
  assert_eq(codec.decode(Json::string("123")), 123)
  assert_eq(codec.encode(123), Json::string("123"))
  assert_eq(codec.decode_option(Json::string("bad")), None)
}

///|
test "DateTime range checks: greater/less than (or equal)" {
  let t1 = @Data.DateTime::make("2024-01-01T00:00:00.000Z")
  let t2 = @Data.DateTime::make("2024-06-01T00:00:00.000Z")
  let t3 = @Data.DateTime::make("2024-12-31T00:00:00.000Z")

  assert_eq(@Schema.is_greater_than_date(t2).run(t3) is None, true)
  assert_eq(@Schema.is_greater_than_date(t2).run(t2) is Some(_), true)
  assert_eq(@Schema.is_greater_than_date(t2).run(t1) is Some(_), true)

  assert_eq(@Schema.is_greater_than_or_equal_to_date(t2).run(t3) is None, true)
  assert_eq(@Schema.is_greater_than_or_equal_to_date(t2).run(t2) is None, true)
  assert_eq(
    @Schema.is_greater_than_or_equal_to_date(t2).run(t1) is Some(_),
    true,
  )

  assert_eq(@Schema.is_less_than_date(t2).run(t1) is None, true)
  assert_eq(@Schema.is_less_than_date(t2).run(t2) is Some(_), true)
  assert_eq(@Schema.is_less_than_date(t2).run(t3) is Some(_), true)

  assert_eq(@Schema.is_less_than_or_equal_to_date(t2).run(t1) is None, true)
  assert_eq(@Schema.is_less_than_or_equal_to_date(t2).run(t2) is None, true)
  assert_eq(@Schema.is_less_than_or_equal_to_date(t2).run(t3) is Some(_), true)
}

///|
test "DateTime is_between_date supports inclusive and exclusive bounds" {
  let lo = @Data.DateTime::make("2024-01-01T00:00:00.000Z")
  let mid = @Data.DateTime::make("2024-06-15T12:00:00.000Z")
  let hi = @Data.DateTime::make("2024-12-31T23:59:59.000Z")

  let inc = @Schema.is_between_date(minimum=lo, maximum=hi)
  assert_eq(inc.run(lo) is None, true)
  assert_eq(inc.run(mid) is None, true)
  assert_eq(inc.run(hi) is None, true)

  let exc = @Schema.is_between_date(
    minimum=lo,
    maximum=hi,
    exclusive_minimum=true,
    exclusive_maximum=true,
  )
  assert_eq(exc.run(lo) is Some(_), true)
  assert_eq(exc.run(mid) is None, true)
  assert_eq(exc.run(hi) is Some(_), true)
}

///|
test "BigDecimal range checks: greater/less than (or equal)" {
  let b1 = @Data.BigDecimal::from_string("1.25").unwrap()
  let b2 = @Data.BigDecimal::from_string("2.50").unwrap()
  let b3 = @Data.BigDecimal::from_string("3.75").unwrap()

  assert_eq(@Schema.is_greater_than_big_decimal(b2).run(b3) is None, true)
  assert_eq(@Schema.is_greater_than_big_decimal(b2).run(b2) is Some(_), true)
  assert_eq(@Schema.is_greater_than_big_decimal(b2).run(b1) is Some(_), true)

  assert_eq(
    @Schema.is_greater_than_or_equal_to_big_decimal(b2).run(b2) is None,
    true,
  )
  assert_eq(
    @Schema.is_greater_than_or_equal_to_big_decimal(b2).run(b1) is Some(_),
    true,
  )

  assert_eq(@Schema.is_less_than_big_decimal(b2).run(b1) is None, true)
  assert_eq(@Schema.is_less_than_big_decimal(b2).run(b2) is Some(_), true)

  assert_eq(
    @Schema.is_less_than_or_equal_to_big_decimal(b2).run(b2) is None,
    true,
  )
  assert_eq(
    @Schema.is_less_than_or_equal_to_big_decimal(b2).run(b3) is Some(_),
    true,
  )
}

///|
test "BigDecimal is_between_big_decimal preserves high precision" {
  let lo = @Data.BigDecimal::from_string("1.00000000000000000000").unwrap()
  let tiny_above = @Data.BigDecimal::from_string("1.00000000000000000001").unwrap()
  let hi = @Data.BigDecimal::from_string("2.00000000000000000000").unwrap()

  let inc = @Schema.is_between_big_decimal(minimum=lo, maximum=hi)
  assert_eq(inc.run(lo) is None, true)
  assert_eq(inc.run(tiny_above) is None, true)
  assert_eq(inc.run(hi) is None, true)

  let exc = @Schema.is_between_big_decimal(
    minimum=lo,
    maximum=hi,
    exclusive_minimum=true,
    exclusive_maximum=true,
  )
  assert_eq(exc.run(lo) is Some(_), true)
  assert_eq(exc.run(tiny_above) is None, true)
  assert_eq(exc.run(hi) is Some(_), true)
}

///|
test "Getter::date_time_utc_from_input parses valid inputs and rejects invalid" {
  let getter = @Schema.Getter::date_time_utc_from_input()
  let ok = getter.run(Some("2024-01-01T02:00:00+02:00"))
  assert_eq(ok.map(dt => dt.format_iso()), Some("2024-01-01T00:00:00.000Z"))
  assert_eq(getter.run(None), None)

  let failed = try {
    ignore(getter.run(Some("not-a-date")))
    false
  } catch {
    @Schema.SchemaError(issue) =>
      issue.format().contains("Invalid DateTime input")
  }
  assert_eq(failed, true)
}

///|
test "Getter::decode_url_search_params and encode_url_search_params" {
  let dec = @Schema.Getter::decode_url_search_params()
  let enc = @Schema.Getter::encode_url_search_params()

  let tree = dec
    .run(Some("?user[name]=Alice+Smith&tags[]=a&tags[]=b%20c"))
    .unwrap()
  assert_eq(
    Json::object(tree).stringify(),
    "{\"user\":{\"name\":\"Alice Smith\"},\"tags\":[\"a\",\"b c\"]}",
  )

  let encoded = enc.run(Some(tree)).unwrap()
  let reparsed = dec.run(Some(encoded)).unwrap()
  assert_eq(reparsed, tree)
}

///|
test "Getter::decode_form_data and encode_form_data" {
  let dec = @Schema.Getter::decode_form_data()
  let enc = @Schema.Getter::encode_form_data()

  let entries : Array[(String, Json)] = [
    ("user[name]", Json::string("Alice")),
    ("items[0]", Json::string("x")),
    ("items[1]", Json::string("y")),
  ]
  let tree = dec.run(Some(entries)).unwrap()
  assert_eq(
    Json::object(tree).stringify(),
    "{\"user\":{\"name\":\"Alice\"},\"items\":[\"x\",\"y\"]}",
  )

  let back = enc.run(Some(tree)).unwrap()
  let reparsed = dec.run(Some(back)).unwrap()
  assert_eq(reparsed, tree)
}

///|
test "Transformation::big_decimal_from_string with Schema" {
  let schema = @Schema.Schema::string()
    .with_transformation(@Schema.Transformation::big_decimal_from_string())
    .check(
      @Schema.is_greater_than_big_decimal(
        @Data.BigDecimal::from_string("0").unwrap(),
      ),
    )

  let bd = schema.decode(Json::string("123.450"))
  assert_eq(bd.format(), "123.45")
  assert_eq(schema.encode(bd), Json::string("123.45"))
  assert_eq(schema.decode_option(Json::string("-5.0")), None)
  assert_eq(schema.decode_option(Json::string("abc")), None)
}

///|
test "Transformation::date_time_utc_from_string and date_time_zoned_from_string" {
  let utc_schema = @Schema.Schema::string().with_transformation(
    @Schema.Transformation::date_time_utc_from_string(),
  )
  let dt = utc_schema.decode(Json::string("2024-03-15T10:30:00.000Z"))
  assert_eq(utc_schema.encode(dt), Json::string("2024-03-15T10:30:00.000Z"))
  assert_eq(utc_schema.decode_option(Json::string("invalid")), None)

  let zoned_schema = @Schema.Schema::string().with_transformation(
    @Schema.Transformation::date_time_zoned_from_string(),
  )
  let zdt = zoned_schema.decode(
    Json::string("2024-03-15T12:30:00.000+02:00[+02:00]"),
  )
  assert_eq(
    zoned_schema.encode(zdt),
    Json::string("2024-03-15T12:30:00.000+02:00"),
  )
  assert_eq(zoned_schema.decode_option(Json::string("not-zoned")), None)

  let db = @Data.TimeZoneDatabase::new()
  db.register(@Data.TimeZone::custom("Asia/Tokyo", _ => 32400000L))
  let named_zoned = @Schema.Schema::string().with_transformation(
    @Schema.Transformation::date_time_zoned_from_string(database=db),
  )
  let tz_tokyo = named_zoned.decode(
    Json::string("2024-03-15T19:30:00.000+09:00[Asia/Tokyo]"),
  )
  assert_eq(
    named_zoned.encode(tz_tokyo),
    Json::string("2024-03-15T19:30:00.000+09:00[Asia/Tokyo]"),
  )
}

///|
test "Transformation::time_zone_* codecs with offset and named zones" {
  let offset_schema = @Schema.Schema::int64().with_transformation(
    @Schema.Transformation::time_zone_offset_from_number(),
  )
  let tz_off = offset_schema.decode(Json::number(3600000.0))
  assert_eq(tz_off.to_string(), "+01:00")
  assert_eq(offset_schema.encode(tz_off), Json::number(3600000.0))

  let db = @Data.TimeZoneDatabase::new()
  db.register(@Data.TimeZone::custom("Asia/Tokyo", _ => 32400000L))

  let named_schema = @Schema.Schema::string().with_transformation(
    @Schema.Transformation::time_zone_named_from_string(database=db),
  )
  let tokyo = named_schema.decode(Json::string("Asia/Tokyo"))
  assert_eq(named_schema.encode(tokyo), Json::string("Asia/Tokyo"))
  assert_eq(named_schema.decode_option(Json::string("No/SuchZone")), None)
  // Encoding an Offset zone via time_zone_named_from_string fails
  assert_eq(named_schema.encode_option(tz_off), None)

  let any_tz_schema = @Schema.Schema::string().with_transformation(
    @Schema.Transformation::time_zone_from_string(database=db),
  )
  let parsed_named = any_tz_schema.decode(Json::string("Asia/Tokyo"))
  assert_eq(any_tz_schema.encode(parsed_named), Json::string("Asia/Tokyo"))
  let parsed_off = any_tz_schema.decode(Json::string("+05:30"))
  assert_eq(any_tz_schema.encode(parsed_off), Json::string("+05:30"))
  assert_eq(any_tz_schema.decode_option(Json::string("bogus")), None)
}

///|
test "Transformation::date_from_string and date_from_millis" {
  let str_schema = @Schema.Schema::string().with_transformation(
    @Schema.Transformation::date_from_string(),
  )
  let d = str_schema.decode(Json::string("2025-07-04T00:00:00.000Z"))
  assert_eq(str_schema.encode(d), Json::string("2025-07-04T00:00:00.000Z"))
  assert_eq(str_schema.decode_option(Json::string("nope")), None)

  let ms_schema = @Schema.Schema::int64().with_transformation(
    @Schema.Transformation::date_from_millis(),
  )
  let epoch = ms_schema.decode(Json::number(0.0))
  assert_eq(epoch.format_iso(), "1970-01-01T00:00:00.000Z")
  assert_eq(ms_schema.encode(epoch), Json::number(0.0))

  let ts = ms_schema.decode(Json::number(1704067200000.0))
  assert_eq(ts.format_iso(), "2024-01-01T00:00:00.000Z")
  assert_eq(ms_schema.encode(ts), Json::number(1704067200000.0))
}

///|
test "Transformation::defect_from_json round-trips Defect and decodes raw JSON" {
  let schema = @Schema.Schema::json().with_transformation(
    @Schema.Transformation::defect_from_json(),
  )
  let d1 : @Concurrent.Defect = {
    message: "invariant broken",
    location: "worker.mbt:42",
  }
  let enc1 = schema.encode(d1)
  assert_eq(schema.decode(enc1), d1)

  let d2 : @Concurrent.Defect = { message: "panic", location: "", }
  let enc2 = schema.encode(d2)
  assert_eq(schema.decode(enc2), d2)

  assert_eq(schema.decode(Json::string("plain string defect")), {
    message: "plain string defect",
    location: "",
  })
  assert_eq(schema.decode(Json::number(500.0)), {
    message: "500",
    location: "",
  })
}

///|
test "Transformation::url_from_string parses and validates URLs" {
  let schema = @Schema.Schema::string().with_transformation(
    @Schema.Transformation::url_from_string(),
  )
  let u = schema.decode(
    Json::string("HTTPS://Example.COM:8443/api/v1?q=hi#sec"),
  )
  assert_eq(u.protocol, "https:")
  assert_eq(u.host, "example.com")
  assert_eq(u.port, "8443")
  assert_eq(u.pathname, "/api/v1")
  assert_eq(u.search, "?q=hi")
  assert_eq(u.hash, "#sec")
  assert_eq(
    schema.encode(u),
    Json::string("https://example.com:8443/api/v1?q=hi#sec"),
  )

  let root_u = schema.decode(Json::string("https://example.com"))
  assert_eq(root_u.pathname, "/")
  assert_eq(schema.encode(root_u), Json::string("https://example.com/"))

  let ipv6_u = schema.decode(Json::string("http://[::1]:8080/health"))
  assert_eq(ipv6_u.host, "[::1]")
  assert_eq(ipv6_u.port, "8080")

  let mailto_u = schema.decode(Json::string("mailto:dev@example.com"))
  assert_eq(mailto_u.protocol, "mailto:")
  assert_eq(mailto_u.pathname, "dev@example.com")

  assert_eq(schema.decode_option(Json::string("")), None)
  assert_eq(schema.decode_option(Json::string("not a url")), None)
  assert_eq(schema.decode_option(Json::string("://no-scheme")), None)
  assert_eq(schema.decode_option(Json::string("https:///no-host")), None)
  assert_eq(
    schema.decode_option(Json::string("https://example.com:70000/bad-port")),
    None,
  )
}

///|
test "Schema::from_url_search_params and Transformation::from_url_search_params" {
  let filter_schema = @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("limit", @Schema.Schema::int()),
    build=(name, limit) => (name, limit),
    deconstruct=p => p,
  ).to_codec_string_tree()

  let query_schema = @Schema.Schema::from_url_search_params(filter_schema)
  let decoded = query_schema.decode(Json::string("name=Alice&limit=25"))
  assert_eq(decoded, ("Alice", 25))

  let encoded = query_schema.encode(("Bob", 10))
  assert_eq(query_schema.decode(encoded), ("Bob", 10))
  assert_eq(query_schema.decode_option(Json::number(1.0)), None)

  let tx = @Schema.Transformation::from_url_search_params()
  let tx_tree = tx.decode.run(Some("a=1&b[c]=2")).unwrap()
  assert_eq(
    Json::object(tx_tree).stringify(),
    "{\"a\":\"1\",\"b\":{\"c\":\"2\"}}",
  )
}

///|
test "Schema::from_form_data and Transformation::from_form_data" {
  let inner = @Schema.Schema::struct2(
    @Schema.Field::required(
      "user",
      @Schema.Schema::struct1(
        @Schema.Field::required("name", @Schema.Schema::string()),
        build=n => n,
        deconstruct=n => n,
      ),
    ),
    @Schema.Field::required(
      "tags",
      @Schema.Schema::array(@Schema.Schema::string()),
    ),
    build=(user, tags) => (user, tags),
    deconstruct=p => p,
  )
  let form_schema = @Schema.Schema::from_form_data(inner)

  // Decode from array of [key, value] entries
  let entries_json = Json::array([
    Json::array([Json::string("user[name]"), Json::string("Alice")]),
    Json::array([Json::string("tags[]"), Json::string("moon")]),
    Json::array([Json::string("tags[]"), Json::string("bit")]),
  ])
  let decoded = form_schema.decode(entries_json)
  assert_eq(decoded, ("Alice", ["moon", "bit"]))

  // Encode back to entries and decode again
  let encoded = form_schema.encode(decoded)
  assert_eq(form_schema.decode(encoded), decoded)

  // Decode from flat bracket-path JSON object
  let flat_obj = Json::object(
    Map([
      ("user[name]", Json::string("Carol")),
      ("tags[0]", Json::string("sync")),
    ]),
  )
  assert_eq(form_schema.decode(flat_obj), ("Carol", ["sync"]))

  // Reject invalid form input
  assert_eq(form_schema.decode_option(Json::string("invalid")), None)

  let tx = @Schema.Transformation::from_form_data()
  let tree = tx.decode.run(Some([("k[a]", Json::string("v"))])).unwrap()
  let round = tx.encode.run(Some(tree)).unwrap()
  assert_eq(round, [("k[a]", Json::string("v"))])
}
