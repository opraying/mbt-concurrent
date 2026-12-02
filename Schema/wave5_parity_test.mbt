///|
#derive(Eq, @debug.Debug)
priv struct DbConfig {
  host : String
  port : Int32
  ssl : Bool
}

///|
test "Wave5 Config.schema: decodes scalars, structs, arrays, and records" {
  let provider = @Config.ConfigProvider::from_map(
    Map([
      ("PORT", "8080"),
      ("DEBUG", "true"),
      ("TIMEOUT", "5s"),
      ("db.host", "localhost"),
      ("db.port", "5432"),
      ("ports", "80, 443, 8443"),
      ("limits.read", "100"),
      ("limits.write", "250"),
    ]),
  )

  let port_cfg = @Schema.schema(@Schema.Schema::port(), path="PORT")
  assert_eq(provider.load(port_cfg), Ok(8080))

  let debug_cfg = @Schema.schema(@Schema.Schema::bool(), path="DEBUG")
  assert_eq(provider.load(debug_cfg), Ok(true))

  let timeout_cfg = @Schema.schema(@Schema.Schema::duration(), path="TIMEOUT")
  assert_eq(provider.load(timeout_cfg), Ok(@Concurrent.Duration::seconds(5L)))

  let db_schema : @Schema.Schema[DbConfig] = @Schema.Schema::struct3(
    @Schema.Field::required("host", @Schema.Schema::non_empty_string()),
    @Schema.Field::required("port", @Schema.Schema::port()),
    @Schema.Field::with_default("ssl", @Schema.Schema::bool(), false),
    build=(host, port, ssl) => { host, port, ssl, },
    deconstruct=c => (c.host, c.port, c.ssl),
  )
  let db_cfg = @Schema.schema(db_schema, path="db")
  assert_eq(
    provider.load(db_cfg),
    Ok({ host: "localhost", port: 5432, ssl: false, }),
  )

  let ports_cfg = @Schema.schema(
    @Schema.Schema::array(@Schema.Schema::int()),
    path="ports",
  )
  assert_eq(provider.load(ports_cfg), Ok([80, 443, 8443]))

  let limits_cfg = @Schema.schema(
    @Schema.Schema::record(@Schema.Schema::int()),
    path="limits",
  )
  match provider.load(limits_cfg) {
    Ok(m) => {
      assert_eq(m.get("read"), Some(100))
      assert_eq(m.get("write"), Some(250))
    }
    Err(e) => fail("expected Ok record, got \{e.pretty()}")
  }

  // Root-level struct schema without path + JSON provider
  let json_provider = @Config.ConfigProvider::from_json(
    @json.Json::object(
      Map([
        ("host", @json.Json::string("db.internal")),
        ("port", @json.Json::number(5433.0)),
        ("ssl", @json.Json::boolean(true)),
      ]),
    ),
  )
  assert_eq(
    json_provider.load(@Schema.schema(db_schema)),
    Ok({ host: "db.internal", port: 5433, ssl: true, }),
  )
}

///|
test "Wave5 Config.schema: reports Missing and InvalidData cleanly" {
  let provider = @Config.ConfigProvider::from_map(
    Map([("PORT", "99999"), ("BAD_INT", "not-a-number")]),
  )

  match provider.load(@Schema.schema(@Schema.Schema::port(), path="MISSING")) {
    Err(@Config.Missing(path, _)) => assert_eq(path, ["MISSING"])
    other => fail("expected Missing, got \{@debug.to_string(other)}")
  }

  // Optional fallback works on Missing
  let opt_cfg = @Schema.schema(@Schema.Schema::port(), path="MISSING").with_default(
    3000,
  )
  assert_eq(provider.load(opt_cfg), Ok(3000))

  // Out-of-range check failure converts to InvalidData
  match provider.load(@Schema.schema(@Schema.Schema::port(), path="PORT")) {
    Err(@Config.InvalidData(path, msg)) => {
      assert_eq(path, ["PORT"])
      assert_true(msg.contains("65535"))
    }
    other => fail("expected InvalidData, got \{@debug.to_string(other)}")
  }

  // Parse failure converts to InvalidData
  match provider.load(@Schema.schema(@Schema.Schema::int(), path="BAD_INT")) {
    Err(@Config.InvalidData(path, _)) => assert_eq(path, ["BAD_INT"])
    other => fail("expected InvalidData, got \{@debug.to_string(other)}")
  }
}

///|
test "Wave5 Schema::brand validates inner schema and wraps in Brand" {
  let user_id_schema = @Schema.Schema::int()
    .check(@Schema.is_positive())
    .brand("UserId")

  let decoded = user_id_schema.decode_unknown(@json.Json::number(42.0))
  assert_eq(decoded.tag(), "UserId")
  assert_eq(decoded.value(), 42)
  assert_eq(user_id_schema.encode(decoded), @json.Json::number(42.0))

  // Inner check still enforced
  assert_eq(
    user_id_schema.decode_unknown_option(@json.Json::number(-5.0)),
    None,
  )
  let invalid_brand = @Schema.Brand::nominal(tag="UserId").make_unsafe(0)
  assert_false(user_id_schema.is_valid(invalid_brand))
}

///|
test "Wave5 Schema::decode_to and Schema::encode_to" {
  let str_to_int = @Schema.Transformation::make_transformation(
    decode=@Schema.Getter::transform_or_fail((s : String) => {
      @string.parse_int(s) catch {
        _ =>
          raise @Schema.SchemaError(
            @Schema.InvalidValue(
              actual=Some(@json.Json::string(s)),
              message="not an int",
            ),
          )
      }
    }),
    encode=@Schema.Getter::transform(n => n.to_string()),
  )

  // decode_to with transformation: String -> Int (positive)
  let pos_int = @Schema.Schema::int().check(@Schema.is_positive())
  let decoded_schema = @Schema.Schema::string().decode_to(
    pos_int,
    transformation=str_to_int,
  )
  assert_eq(decoded_schema.decode_unknown(@json.Json::string("42")), 42)
  assert_eq(decoded_schema.encode(42), @json.Json::string("42"))
  assert_eq(
    decoded_schema.decode_unknown_option(@json.Json::string("-1")),
    None,
  )
  assert_eq(
    decoded_schema.decode_unknown_option(@json.Json::string("abc")),
    None,
  )

  // decode_to without transformation: trim -> int_from_string
  let trimmed_int = @Schema.Schema::trim().decode_to(
    @Schema.Schema::int_from_string(),
  )
  assert_eq(trimmed_int.decode_unknown(@json.Json::string("  123  ")), 123)
  assert_eq(trimmed_int.encode(123), @json.Json::string("123"))

  // encode_to with transformation (opposite directionality):
  // pos_int.encode_to(Schema::string(), transformation=str_to_int)
  // uses Schema::string() as the encoded schema!
  let encoded_schema = pos_int.encode_to(
    @Schema.Schema::string(),
    transformation=str_to_int,
  )
  assert_eq(encoded_schema.decode_unknown(@json.Json::string("77")), 77)
  assert_eq(encoded_schema.encode(77), @json.Json::string("77"))
  assert_eq(encoded_schema.decode_unknown_option(@json.Json::string("0")), None)
  assert_eq(encoded_schema.encode_option(-3), None)

  // encode_to without transformation
  let encoded_no_tx = @Schema.Schema::int_from_string().encode_to(
    @Schema.Schema::trim(),
  )
  assert_eq(encoded_no_tx.decode_unknown(@json.Json::string(" 99 ")), 99)
}

///|
test "Wave5 Schema iso and link helpers" {
  let s = @Schema.Schema::int()
  let src_iso = s.to_iso_source()
  assert_eq(src_iso.get(10), 10)
  assert_eq(src_iso.set(20), 20)

  let focus_iso = s.to_iso_focus()
  assert_eq(focus_iso.get(@json.Json::number(5.0)), @json.Json::number(5.0))
  assert_eq(focus_iso.set(@json.Json::string("x")), @json.Json::string("x"))

  // override_to_codec_iso: encode/decode Int via String codec
  let str_iso_tx = @Schema.Transformation::make_transformation(
    decode=@Schema.Getter::transform_or_fail((text : String) => {
      @string.parse_int(text) catch {
        _ =>
          raise @Schema.SchemaError(
            @Schema.InvalidValue(actual=None, message="bad int"),
          )
      }
    }),
    encode=@Schema.Getter::transform(n => n.to_string()),
  )
  let overridden = s.override_to_codec_iso(@Schema.Schema::string(), str_iso_tx)
  assert_eq(overridden.to_codec_iso().encode(42), @json.Json::string("42"))
  assert_eq(
    overridden.to_codec_iso().decode_unknown(@json.Json::string("42")),
    42,
  )
  let optic_iso = overridden.to_iso()
  assert_eq(optic_iso.get(7), @json.Json::string("7"))
  assert_eq(optic_iso.set(@json.Json::string("8")), 8)

  // Schema::link
  let linked = @Schema.Schema::link(
    @Schema.Schema::string(),
    @Schema.Transformation::transform(decode=t => t.length(), encode=n => {
      "a".repeat(n)
    }),
  )
  assert_eq(linked.decode.run(Some(@json.Json::string("hello"))), Some(5))
  assert_eq(linked.decode.run(None), None)
  assert_eq(linked.encode.run(Some(3)), Some(@json.Json::string("aaa")))
  assert_eq(linked.encode.run(None), None)
  let bad_link = try {
    ignore(linked.decode.run(Some(@json.Json::number(1.0))))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad_link)

  // Schema::link_decoding
  let dec_only = @Schema.Schema::link_decoding(
    @Schema.Schema::string(),
    @Schema.Getter::transform(t => t.length()),
  )
  assert_eq(dec_only.decode_unknown(@json.Json::string("abcd")), 4)
  match dec_only.encode_result(4) {
    Err(@Schema.Forbidden(_)) => ()
    other =>
      fail("expected Forbidden on encode, got \{@debug.to_string(other)}")
  }
}

///|
test "Wave5 Schema checks: BigInt bounds and make_is_* order checks" {
  let huge_lo : @bigint.BigInt = 100000000000000000000000000N
  let huge_mid : @bigint.BigInt = 100000000000000000000000005N
  let huge_hi : @bigint.BigInt = 100000000000000000000000010N

  assert_eq(@Schema.is_greater_than_big_int(huge_lo).run(huge_mid), None)
  assert_true(@Schema.is_greater_than_big_int(huge_lo).run(huge_lo) is Some(_))

  assert_eq(
    @Schema.is_greater_than_or_equal_to_big_int(huge_lo).run(huge_lo),
    None,
  )
  assert_true(
    @Schema.is_greater_than_or_equal_to_big_int(huge_mid).run(huge_lo)
    is Some(_),
  )

  assert_eq(@Schema.is_less_than_big_int(huge_hi).run(huge_mid), None)
  assert_true(@Schema.is_less_than_big_int(huge_hi).run(huge_hi) is Some(_))

  assert_eq(
    @Schema.is_less_than_or_equal_to_big_int(huge_hi).run(huge_hi),
    None,
  )
  assert_true(
    @Schema.is_less_than_or_equal_to_big_int(huge_mid).run(huge_hi) is Some(_),
  )

  let between_inc = @Schema.is_between_big_int(minimum=huge_lo, maximum=huge_hi)
  assert_eq(between_inc.run(huge_lo), None)
  assert_eq(between_inc.run(huge_mid), None)
  assert_eq(between_inc.run(huge_hi), None)

  let between_exc = @Schema.is_between_big_int(
    minimum=huge_lo,
    maximum=huge_hi,
    exclusive_minimum=true,
    exclusive_maximum=true,
  )
  assert_true(between_exc.run(huge_lo) is Some(_))
  assert_eq(between_exc.run(huge_mid), None)
  assert_true(between_exc.run(huge_hi) is Some(_))

  // Generic make_is_* checks with default and custom Order
  assert_eq(@Schema.make_is_greater_than(5).run(6), None)
  assert_true(@Schema.make_is_greater_than(5).run(5) is Some(_))
  assert_eq(@Schema.make_is_greater_than_or_equal_to(5).run(5), None)
  assert_eq(@Schema.make_is_less_than(5).run(4), None)
  assert_true(@Schema.make_is_less_than(5).run(5) is Some(_))
  assert_eq(@Schema.make_is_less_than_or_equal_to(5).run(5), None)
  assert_eq(@Schema.make_is_between(minimum=1, maximum=10).run(1), None)
  assert_eq(@Schema.make_is_between(minimum=1, maximum=10).run(10), None)
  assert_true(
    @Schema.make_is_between(minimum=1, maximum=10, exclusive_minimum=true).run(
      1,
    )
    is Some(_),
  )

  // Custom lexical order on String (differs from default length-first Compare)
  let lex = @Schema.make_is_between(
    minimum="a",
    maximum="c",
    order=@Data.Order::string(),
    format=s => "'\{s}'",
  )
  assert_eq(lex.run("ab"), None)
  match lex.run("d") {
    Some(issue) => assert_true(issue.format().contains("'a'"))
    None => fail("expected failure for 'd'")
  }
}

///|
test "Wave5 Issue formatters: default_formatter and make_formatter_default" {
  let issue = @Schema.Issue::InvalidType(
    expected="number",
    actual=Some(@json.Json::string("oops")),
  ).at([@Schema.Key("age")])

  let default_fmt = @Schema.Issue::default_formatter()
  assert_eq(default_fmt(issue), issue.format())
  assert_eq(default_fmt(issue), "Expected number, got \"oops\"\n  at [\"age\"]")

  let custom_fmt = @Schema.Issue::make_formatter_default(
    leaf_hook=i => "CUSTOM: \{@Schema.Issue::default_leaf_hook(i)}",
    check_hook=i => {
      match i {
        @Schema.Filter(expected~, ..) => Some("CHECK_FAILED(\{expected})")
        _ => None
      }
    },
  )
  assert_eq(
    custom_fmt(issue),
    "CUSTOM: Expected number, got \"oops\"\n  at [\"age\"]",
  )

  let filter_issue = @Schema.Issue::Filter(
    actual=Some(@json.Json::number(-1.0)),
    expected="positive",
    issue=@Schema.InvalidValue(
      actual=Some(@json.Json::number(-1.0)),
      message="",
    ),
  )
  assert_eq(custom_fmt(filter_issue), "CHECK_FAILED(positive)")
}

///|
test "Wave5 Transformation: error_from_json_error, byte_size_from_*, option_from_*" {
  // error_from_json_error
  let err_tx = @Schema.Transformation::error_from_json_error()
  let defect : @Concurrent.Defect = {
    message: "boom",
    location: "main.mbt:10",
  }
  let enc_err = err_tx.encode.run(Some(defect))
  assert_true(enc_err is Some(_))
  let dec_err = err_tx.decode.run(enc_err)
  assert_eq(dec_err, Some(defect))

  let bad_err = try {
    ignore(err_tx.decode.run(Some(@json.Json::string("not-an-object"))))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad_err)

  // byte_size_from_big_int
  let bs_bi = @Schema.Transformation::byte_size_from_big_int()
  let bs = bs_bi.decode.run(Some(4096N))
  assert_eq(bs, Some(@Data.ByteSize::bytes(4096L)))
  assert_eq(bs_bi.encode.run(bs), Some(4096N))
  let neg_bi = try {
    ignore(bs_bi.decode.run(Some(-1N)))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(neg_bi)

  // byte_size_from_number
  let bs_num = @Schema.Transformation::byte_size_from_number()
  let bs2 = bs_num.decode.run(Some(2048.0))
  assert_eq(bs2, Some(@Data.ByteSize::bytes(2048L)))
  assert_eq(bs_num.encode.run(bs2), Some(2048.0))
  let frac_num = try {
    ignore(bs_num.decode.run(Some(1.5)))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(frac_num)
  let huge_enc = try {
    ignore(bs_num.encode.run(Some(@Data.ByteSize::bytes(9223372036854775807L))))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(huge_enc)

  // option_from_optional (Getter[A?, A])
  let opt_g : @Schema.Getter[Int32?, Int32] = @Schema.Transformation::option_from_optional()
  assert_eq(opt_g.run(None), Some(None))
  assert_eq(opt_g.run(Some(7)), Some(Some(7)))

  // option_from_optional_key (Transformation[A?, A])
  let opt_key : @Schema.Transformation[Int32?, Int32] = @Schema.Transformation::option_from_optional_key()
  assert_eq(opt_key.decode.run(None), Some(None))
  assert_eq(opt_key.decode.run(Some(7)), Some(Some(7)))
  assert_eq(opt_key.encode.run(Some(None)), None)
  assert_eq(opt_key.encode.run(Some(Some(7))), Some(7))
  assert_eq(opt_key.encode.run(None), None)
}

///|
test "Wave5 Getter: base64, base64url, hex, uri_component, json, with_default, required" {
  let raw_bytes : Bytes = b"hello?"
  // Base64
  let b64 = @Schema.Getter::encode_base64().run(Some(raw_bytes))
  assert_eq(b64, Some("aGVsbG8/"))
  assert_eq(@Schema.Getter::decode_base64().run(b64), Some(raw_bytes))
  assert_eq(@Schema.Getter::decode_base64_string().run(b64), Some("hello?"))
  assert_eq(@Schema.Getter::decode_base64().run(None), None)

  let bad_b64 = try {
    ignore(@Schema.Getter::decode_base64().run(Some("!!!not-b64!!!")))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad_b64)

  // Base64Url (unpadded & padded)
  let bytes_pad : Bytes = b"hi?"
  let b64url_nopad = @Schema.Getter::encode_base64_url().run(Some(b"a"))
  assert_eq(b64url_nopad, Some("YQ"))
  let b64url_pad = @Schema.Getter::encode_base64_url(padding=true).run(
    Some(b"a"),
  )
  assert_eq(b64url_pad, Some("YQ=="))
  assert_eq(@Schema.Getter::decode_base64_url().run(b64url_nopad), Some(b"a"))
  assert_eq(@Schema.Getter::decode_base64_url().run(b64url_pad), Some(b"a"))
  assert_eq(
    @Schema.Getter::decode_base64_url_string().run(b64url_nopad),
    Some("a"),
  )
  let b64url_slash = @Schema.Getter::encode_base64_url().run(Some(bytes_pad))
  assert_eq(
    @Schema.Getter::decode_base64_url_string().run(b64url_slash),
    Some("hi?"),
  )

  // Hex
  let hex_str = @Schema.Getter::encode_hex().run(Some(b"AB"))
  assert_eq(hex_str, Some("4142"))
  assert_eq(@Schema.Getter::decode_hex().run(hex_str), Some(b"AB"))
  assert_eq(@Schema.Getter::decode_hex_string().run(hex_str), Some("AB"))
  let bad_hex = try {
    ignore(@Schema.Getter::decode_hex().run(Some("xyz")))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad_hex)

  // URI component
  let uri = @Schema.Getter::encode_uri_component().run(Some("hello world&a=1"))
  assert_eq(uri, Some("hello%20world%26a%3D1"))
  assert_eq(
    @Schema.Getter::decode_uri_component().run(uri),
    Some("hello world&a=1"),
  )
  let bad_uri = try {
    ignore(@Schema.Getter::decode_uri_component().run(Some("%ZZ")))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad_uri)

  // JSON parse & stringify
  let parsed = @Schema.Getter::parse_json().run(Some("{\"k\":1}"))
  assert_eq(
    parsed,
    Some(@json.Json::object(Map([("k", @json.Json::number(1.0))]))),
  )
  let compact = @Schema.Getter::stringify_json().run(parsed)
  assert_eq(compact, Some("{\"k\":1}"))
  let pretty = @Schema.Getter::stringify_json(indent=2).run(parsed)
  assert_true(pretty.unwrap_or("").contains("\n"))
  let bad_json = try {
    ignore(@Schema.Getter::parse_json().run(Some("{invalid")))
    false
  } catch {
    @Schema.SchemaError(_) => true
  }
  assert_true(bad_json)

  // with_default
  let def_g = @Schema.Getter::with_default(() => 99)
  assert_eq(def_g.run(None), Some(99))
  assert_eq(def_g.run(Some(42)), Some(42))

  // required
  let req_g : @Schema.Getter[Int32, Int32] = @Schema.Getter::required()
  assert_eq(req_g.run(Some(5)), Some(5))
  let req_missing = try {
    ignore(req_g.run(None))
    false
  } catch {
    @Schema.SchemaError(@Schema.MissingKey) => true
    _ => false
  }
  assert_true(req_missing)

  let req_exp : @Schema.Getter[Int32, Int32] = @Schema.Getter::required(
    expected="port",
  )
  let req_exp_err = try {
    ignore(req_exp.run(None))
    ""
  } catch {
    @Schema.SchemaError(issue) => issue.format()
  }
  assert_eq(req_exp_err, "Expected port")
}
