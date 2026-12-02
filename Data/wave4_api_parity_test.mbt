///|
test "Match: value matcher with when, short-circuit, and finalizers" {
  let mut side_effects = 0
  let out : String = @Data.Match::value(42)
    .with_return_type()
    .when(n => n < 0, _ => "neg")
    .when(n => n == 42, n => "answer:\{n}")
    .when(
      _ => {
        side_effects += 1
        true
      },
      _ => "unreachable",
    )
    .or_else(_ => "fallback")
  assert_eq(out, "answer:42")
  assert_eq(side_effects, 0)

  let opt : String? = @Data.Match::value(7)
    .when(n => n > 10, _ => "big")
    .option()
  assert_eq(opt, None)

  let res : Result[String, Int32] = @Data.Match::value(7)
    .when(n => n > 10, _ => "big")
    .result()
  assert_eq(res, Err(7))

  let ok_res : Result[String, Int32] = @Data.Match::value(12)
    .when(n => n > 10, _ => "big")
    .result()
  assert_eq(ok_res, Ok("big"))

  let ex : String = @Data.Match::value(1)
    .when(@Data.Match::any, n => "any:\{n}")
    .exhaustive()
  assert_eq(ex, "any:1")

  let absurd : String = @Data.Match::value(2)
    .when(n => n == 2, _ => "two")
    .or_else_absurd()
  assert_eq(absurd, "two")
}

///|
test "Match: type_ reusable matcher with when_or, when_and, not, is_, branching" {
  let base : @Data.Matcher[Int32, String] = @Data.Match::type_()
    .with_return_type()
    .when(@Data.Match::is_([0, 1]), n => "bit:\{n}")
    .when_or([n => n == 2, n => n == 3], n => "small:\{n}")
    .when_and([n => n >= 10, n => n % 2 == 0], n => "even10+:\{n}")

  let classify = base.not(n => n < 0, n => "nonneg:\{n}").or_else(_ => "neg")
  let classify_opt = base.option()

  assert_eq(classify(0), "bit:0")
  assert_eq(classify(1), "bit:1")
  assert_eq(classify(3), "small:3")
  assert_eq(classify(14), "even10+:14")
  assert_eq(classify(15), "nonneg:15")
  assert_eq(classify(-5), "neg")
  // Branching `base` did not mutate it
  assert_eq(classify_opt(15), None)
  assert_eq(classify_opt(14), Some("even10+:14"))
}

///|
test "Match: fn_ projection matcher" {
  let inner : @Data.Matcher[String, String] = @Data.Match::type_()
    .when(@Data.Match::is_(["ok"]), _ => "OK")
    .when(@Data.Match::is_(["err"]), _ => "ERR")
  let projected = @Data.Match::fn_((pair : (Int32, String)) => pair.1, inner).or_else(pair => {
      "OTHER:\{pair.0}"
    },
  )
  assert_eq(projected((1, "ok")), "OK")
  assert_eq(projected((2, "err")), "ERR")
  assert_eq(projected((3, "wait")), "OTHER:3")
}

///|
test "Match: Json type guards (string, non_empty_string, number, boolean, null_, defined, record)" {
  let describe = @Data.Match::type_()
    .when(@Data.Match::null_, _ => "null")
    .when(@Data.Match::non_empty_string, _ => "non-empty-string")
    .when(@Data.Match::string, _ => "empty-string")
    .when(@Data.Match::number, _ => "number")
    .when(@Data.Match::boolean, _ => "boolean")
    .when(@Data.Match::record, _ => "record")
    .when(@Data.Match::defined, _ => "defined-other")
    .exhaustive()

  assert_eq(describe(Json::null()), "null")
  assert_eq(describe(Json::string("hi")), "non-empty-string")
  assert_eq(describe(Json::string("")), "empty-string")
  assert_eq(describe(Json::number(3.5)), "number")
  assert_eq(describe(Json::boolean(true)), "boolean")
  assert_eq(describe(Json::boolean(false)), "boolean")
  assert_eq(describe(Json::object({ "a": Json::number(1.0) })), "record")
  assert_eq(describe(Json::array([])), "defined-other")
  assert_false(@Data.Match::defined(Json::null()))
  assert_true(@Data.Match::defined(Json::array([])))
}

///|
test "Match: literals and literals_exhaustive" {
  let status_code = @Data.Match::type_()
    .literals({ "ok": _ => 200, "created": _ => 201 })
    .or_else(_ => 500)
  assert_eq(status_code("ok"), 200)
  assert_eq(status_code("created"), 201)
  assert_eq(status_code("unknown"), 500)

  let exact = @Data.Match::type_().literals_exhaustive({
    1: _ => "one",
    2: _ => "two",
  })
  assert_eq(exact(1), "one")
  assert_eq(exact(2), "two")

  assert_eq(
    @Data.Match::value("draft").literals_exhaustive({
      "draft": _ => true,
      "published": _ => false,
    }),
    true,
  )
}

///|
test "Match: Json tag, tag_starts_with, tags, tags_exhaustive, value_tags, type_tags" {
  let ev_fetch = Json::object({ "_tag": Json::string("Fetch") })
  let ev_err_net = Json::object({
    "_tag": Json::string("Err.Network"),
    "msg": Json::string("down"),
  })
  let ev_cancel = Json::object({ "_tag": Json::string("Cancel") })
  let ev_other = Json::object({ "_tag": Json::string("Unknown") })

  let handle = @Data.Match::type_()
    .tag(["Fetch", "Success"], _ => "ok")
    .tag_starts_with("Err.", _ => "error")
    .tags({ "Cancel": _ => "cancelled" })
    .or_else(_ => "other")

  assert_eq(handle(ev_fetch), "ok")
  assert_eq(handle(ev_err_net), "error")
  assert_eq(handle(ev_cancel), "cancelled")
  assert_eq(handle(ev_other), "other")

  let by_type_tags = @Data.Match::type_tags({
    "Fetch": _ => 1,
    "Cancel": _ => 2,
  })
  assert_eq(by_type_tags(ev_fetch), 1)
  assert_eq(by_type_tags(ev_cancel), 2)

  assert_eq(
    @Data.Match::value_tags(ev_cancel, { "Fetch": _ => "f", "Cancel": _ => "c" }),
    "c",
  )

  let val_tag_prefix = @Data.Match::value(ev_err_net)
    .tag_starts_with("Err.", _ => "matched-err")
    .or_else(_ => "no")
  assert_eq(val_tag_prefix, "matched-err")
}

///|
test "Match: discriminator, discriminator_starts_with, discriminators, discriminators_exhaustive" {
  let a = Json::object({ "kind": Json::string("A.1") })
  let b = Json::object({ "kind": Json::string("B") })
  let c = Json::object({ "kind": Json::string("C") })
  let none_obj = Json::object({ "other": Json::string("B") })

  let matcher = @Data.Match::type_()
    .discriminator("kind", ["B"], _ => "got-B")
    .discriminator_starts_with("kind", "A.", _ => "got-A-prefix")
    .discriminators("kind", { "C": _ => "got-C" })
    .result()

  assert_eq(matcher(a), Ok("got-A-prefix"))
  assert_eq(matcher(b), Ok("got-B"))
  assert_eq(matcher(c), Ok("got-C"))
  assert_eq(matcher(none_obj), Err(none_obj))

  let exh = @Data.Match::type_().discriminators_exhaustive("kind", {
    "B": _ => 10,
    "C": _ => 20,
  })
  assert_eq(exh(b), 10)
  assert_eq(exh(c), 20)

  let val_disc = @Data.Match::value(b).discriminators_exhaustive("kind", {
    "B": _ => "bee",
  })
  assert_eq(val_disc, "bee")
}

///|
test "RegExp::escape follows ES2025 specification vectors" {
  assert_eq(@Data.RegExp::escape(""), "")
  // Leading ASCII digit / letter escaped as \xHH, subsequent ones untouched
  assert_eq(@Data.RegExp::escape("0abc"), "\\x30abc")
  assert_eq(@Data.RegExp::escape("abc"), "\\x61bc")
  assert_eq(@Data.RegExp::escape("Z9"), "\\x5a9")
  // Leading underscore is NOT escaped
  assert_eq(@Data.RegExp::escape("_foo"), "_foo")
  // Syntax characters and /
  assert_eq(
    @Data.RegExp::escape("^$.*+?()[]{}|\\/"),
    "\\^\\$\\.\\*\\+\\?\\(\\)\\[\\]\\{\\}\\|\\\\\\/",
  )
  // Control escapes
  assert_eq(@Data.RegExp::escape("\t\n\u{000b}\u{000c}\r"), "\\t\\n\\v\\f\\r")
  // Other punctuators and space
  assert_eq(@Data.RegExp::escape("a b"), "\\x61\\x20b")
  assert_eq(@Data.RegExp::escape(",-=<>"), "\\x2c\\x2d\\x3d\\x3c\\x3e")
  assert_eq(
    @Data.RegExp::escape("#&!%:;@~'`\""),
    "\\x23\\x26\\x21\\x25\\x3a\\x3b\\x40\\x7e\\x27\\x60\\x22",
  )
  // Unicode whitespace and line terminators
  assert_eq(
    @Data.RegExp::escape("\u{00a0}\u{2028}\u{2029}\u{feff}\u{3000}"),
    "\\xa0\\u2028\\u2029\\ufeff\\u3000",
  )
}

///|
test "RegExp: escape round-trip compilation and matching" {
  let samples = [
    "a*b+c? (foo) [0-9]{2}/bar\\baz^$", "0123 leading digit", "hello world, x=1; y-2",
    "line1\nline2\ttab", "_underscore_ok",
  ]
  for s in samples {
    let escaped = @Data.RegExp::escape(s)
    let re = @Data.RegExp::new("^" + escaped + "$")
    assert_true(re.test_(s))
    assert_false(re.test_(s + "!"))
  }
}

///|
test "RegExp: compile, flags, find, find_all, groups, quantifiers, and errors" {
  let re = @Data.RegExp::compile("([a-z]+)=(\\d+)", flags="ig")
  assert_eq(re.source(), "([a-z]+)=(\\d+)")
  assert_eq(re.flags(), "gi")
  assert_true(re.test_("Foo=123"))
  assert_false(re.test_("123=Foo"))

  let first = re.find("x=1, BAR=42, z=9").unwrap()
  assert_eq(first.matched(), "x=1")
  assert_eq(first.start(), 0)
  assert_eq(first.end(), 3)
  assert_eq(first.groups(), [Some("x"), Some("1")])

  let all = re.find_all("x=1, BAR=42, z=9")
  assert_eq(all.length(), 3)
  assert_eq(all[1].matched(), "BAR=42")
  assert_eq(all[1].groups(), [Some("BAR"), Some("42")])

  // Multiline anchors & dotAll
  let multi = @Data.RegExp::new("^bar$", flags="m")
  assert_true(multi.test_("foo\nbar\nbaz"))
  let no_dotall = @Data.RegExp::new("a.b")
  assert_false(no_dotall.test_("a\nb"))
  let dotall = @Data.RegExp::new("a.b", flags="s")
  assert_true(dotall.test_("a\nb"))

  // Lazy quantifier & word boundary & non-capturing group
  let lazy_re = @Data.RegExp::new("<(?:b|i)>(.+?)</(?:b|i)>")
  let m = lazy_re.find("<b>one</b><b>two</b>").unwrap()
  assert_eq(m.matched(), "<b>one</b>")
  assert_eq(m.groups(), [Some("one")])

  let wb = @Data.RegExp::new("\\bcat\\b")
  assert_true(wb.test_("the cat sat"))
  assert_false(wb.test_("concatenate"))

  // Invalid pattern / flags raise RegExpError
  let bad_pat : Result[@Data.RegExp, @Data.RegExpError] = Ok(
    @Data.RegExp::new("(unclosed"),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_pat is Err(@Data.RegExpError::InvalidPattern(_)))
  let bad_flags : Result[@Data.RegExp, @Data.RegExpError] = Ok(
    @Data.RegExp::new("abc", flags="ii"),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_flags is Err(@Data.RegExpError::InvalidFlags(_)))
  let bad_flag_char : Result[@Data.RegExp, @Data.RegExpError] = Ok(
    @Data.RegExp::new("abc", flags="z"),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_flag_char is Err(@Data.RegExpError::InvalidFlags(_)))
}

///|
test "BigDecimal: equals and ordering predicates" {
  let a = @Data.BigDecimal::from_string("1.50").unwrap()
  let b = @Data.BigDecimal::from_string("1.5").unwrap()
  let c = @Data.BigDecimal::from_string("2.25").unwrap()
  let neg = @Data.BigDecimal::from_string("-0.5").unwrap()

  assert_true(a.equals(b))
  assert_false(a.equals(c))
  assert_true(a.is_less_than(c))
  assert_false(a.is_less_than(b))
  assert_true(a.is_less_than_or_equal_to(b))
  assert_true(a.is_less_than_or_equal_to(c))
  assert_false(c.is_less_than_or_equal_to(a))
  assert_true(c.is_greater_than(a))
  assert_false(a.is_greater_than(b))
  assert_true(a.is_greater_than_or_equal_to(b))
  assert_true(a.is_greater_than_or_equal_to(neg))
  assert_true(neg.is_less_than(a))
}

///|
test "Rational: equals and ordering predicates" {
  let half1 = @Data.Rational::make(1N, 2N)
  let half2 = @Data.Rational::make(2N, 4N)
  let third = @Data.Rational::make(1N, 3N)
  let neg = @Data.Rational::make(-1N, 4N)

  assert_true(half1.equals(half2))
  assert_false(half1.equals(third))
  assert_true(third.is_less_than(half1))
  assert_false(half1.is_less_than(half2))
  assert_true(half1.is_less_than_or_equal_to(half2))
  assert_true(third.is_less_than_or_equal_to(half1))
  assert_true(half1.is_greater_than(third))
  assert_false(half1.is_greater_than(half2))
  assert_true(half1.is_greater_than_or_equal_to(half2))
  assert_true(half1.is_greater_than_or_equal_to(neg))
}

///|
test "ByteSize: from_input and from_input_unsafe" {
  assert_eq(
    @Data.ByteSize::from_input(
      @Data.ByteSizeInput::Size(@Data.ByteSize::kib(2L)),
    ),
    Some(@Data.ByteSize::bytes(2048L)),
  )
  assert_eq(
    @Data.ByteSize::from_input(@Data.ByteSizeInput::Bytes(512L)),
    Some(@Data.ByteSize::bytes(512L)),
  )
  assert_eq(
    @Data.ByteSize::from_input(@Data.ByteSizeInput::BigInt(1024N)),
    Some(@Data.ByteSize::kib(1L)),
  )
  assert_eq(
    @Data.ByteSize::from_input(@Data.ByteSizeInput::Number(4096.0)),
    Some(@Data.ByteSize::kib(4L)),
  )
  assert_eq(
    @Data.ByteSize::from_input(@Data.ByteSizeInput::Text("1.5 KiB")),
    Some(@Data.ByteSize::bytes(1536L)),
  )
  // Invalid inputs return None / raise ByteSizeError
  assert_eq(@Data.ByteSize::from_input(@Data.ByteSizeInput::Bytes(-1L)), None)
  assert_eq(@Data.ByteSize::from_input(@Data.ByteSizeInput::BigInt(-5N)), None)
  assert_eq(@Data.ByteSize::from_input(@Data.ByteSizeInput::Number(1.5)), None)
  assert_eq(@Data.ByteSize::from_input(@Data.ByteSizeInput::Number(-1.0)), None)
  assert_eq(
    @Data.ByteSize::from_input(@Data.ByteSizeInput::Text("0.5 B")),
    None,
  )
  let ok = @Data.ByteSize::from_input_unsafe(@Data.ByteSizeInput::Text("2 MB"))
  assert_eq(ok, @Data.ByteSize::mb(2L))
  let bad : Result[@Data.ByteSize, @Data.ByteSizeError] = Ok(
    @Data.ByteSize::from_input_unsafe(@Data.ByteSizeInput::Bytes(-10L)),
  ) catch {
    e => Err(e)
  }
  assert_true(bad is Err(@Data.ByteSizeError::InvalidByteSize(_)))
}

///|
test "Chunk: non-empty helpers" {
  let c = @Data.Chunk::from_non_empty_array_unsafe([10, 20, 30, 40])
  assert_eq(c.head_non_empty(), 10)
  assert_eq(c.last_non_empty(), 40)
  assert_eq(c.tail_non_empty().to_array(), [20, 30, 40])

  let (left, right) = c.split_non_empty_at(2)
  assert_eq(left.to_array(), [10, 20])
  assert_eq(right.to_array(), [30, 40])

  // index <= 0 clamps to 1 so prefix is always non-empty
  let (first, rest) = c.split_non_empty_at(0)
  assert_eq(first.to_array(), [10])
  assert_eq(rest.to_array(), [20, 30, 40])

  let (all, empty_tail) = c.split_non_empty_at(99)
  assert_eq(all.to_array(), [10, 20, 30, 40])
  assert_true(empty_tail.is_empty())

  let single = @Data.Chunk::from_non_empty_array_unsafe([99])
  assert_eq(single.head_non_empty(), 99)
  assert_eq(single.last_non_empty(), 99)
  assert_true(single.tail_non_empty().is_empty())
}

///|
test "Graph: begin_mutation, end_mutation, and mutate leave original intact" {
  let original : @Data.Graph[String, Int32] = @Data.Graph::directed()
  original.add_node("A")
  original.add_node("B")
  original.add_edge("A", "B", 1)

  let updated = original.mutate(fn(draft) {
    draft.add_node("C")
    draft.add_edge("B", "C", 2)
  })
  assert_eq(original.node_count(), 2)
  assert_eq(original.edge_count(), 1)
  assert_eq(updated.node_count(), 3)
  assert_eq(updated.edge_count(), 2)

  // Manual begin_mutation / end_mutation isolation
  let draft = original.begin_mutation()
  draft.add_node("D")
  let frozen = draft.end_mutation()
  draft.add_node("E")
  assert_eq(original.node_count(), 2)
  assert_eq(frozen.node_count(), 3)
  assert_eq(draft.node_count(), 4)
}

///|
test "SemVer and SemVerRange: from_input and from_input_unsafe" {
  let v1 = @Data.SemVer::make(1, 2, 3)
  assert_eq(@Data.SemVer::from_input(@Data.SemVerInput::Version(v1)), Some(v1))
  assert_eq(
    @Data.SemVer::from_input(@Data.SemVerInput::Text("1.2.3-rc.1+exp")),
    Some(
      @Data.SemVer::make(1, 2, 3, prerelease=["rc", "1"], build_meta=["exp"]),
    ),
  )
  assert_eq(
    @Data.SemVer::from_input(
      @Data.SemVerInput::Parts(
        major=2,
        minor=0,
        patch=1,
        prerelease=["alpha"],
        build_meta=[],
      ),
    ),
    Some(@Data.SemVer::make(2, 0, 1, prerelease=["alpha"])),
  )
  assert_eq(
    @Data.SemVer::from_input(
      @Data.SemVerInput::Parts(major=-1, minor=0, patch=0, prerelease=[], build_meta=[]),
    ),
    None,
  )
  assert_eq(
    @Data.SemVer::from_input(@Data.SemVerInput::Text("not-a-ver")),
    None,
  )
  let bad_sv : Result[@Data.SemVer, @Data.SemVerError] = Ok(
    @Data.SemVer::from_input_unsafe(@Data.SemVerInput::Text("1.2")),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_sv is Err(@Data.SemVerError::InvalidSemVer(_)))

  let r = @Data.SemVerRange::parse("^1.2.0").unwrap()
  assert_eq(
    @Data.SemVerRange::from_input(@Data.SemVerRangeInput::Range(r)),
    Some(r),
  )
  let r_from_text = @Data.SemVerRange::from_input_unsafe(
    @Data.SemVerRangeInput::Text(">=1.0.0 <2.0.0"),
  )
  assert_true(r_from_text.matches(v1))
  assert_eq(
    @Data.SemVerRange::from_input(@Data.SemVerRangeInput::Text("")),
    Some(@Data.SemVerRange::any()),
  )
  let bad_range : Result[@Data.SemVerRange, @Data.SemVerError] = Ok(
    @Data.SemVerRange::from_input_unsafe(@Data.SemVerRangeInput::Text(">>>bad")),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_range is Err(@Data.SemVerError::InvalidSemVer(_)))
}

///|
test "DateTime: is_utc, is_zoned, ordering predicates, zone_make_named_unsafe, match_, with_date, with_date_utc" {
  let utc = @Data.DateTime::from_epoch_millis(1_000_000L)
  let later = @Data.DateTime::from_epoch_millis(2_000_000L)
  let plus_two = @Data.TimeZone::make_offset(7_200_000L)
  let zoned_same = utc.set_zone(plus_two)

  assert_true(utc.is_utc())
  assert_false(utc.is_zoned())
  assert_false(zoned_same.is_utc())
  assert_true(zoned_same.is_zoned())

  // Ordering compares instants regardless of zone
  assert_true(utc.is_less_than(later))
  assert_false(utc.is_less_than(zoned_same))
  assert_true(utc.is_less_than_or_equal_to(zoned_same))
  assert_true(later.is_greater_than(zoned_same))
  assert_false(zoned_same.is_greater_than(utc))
  assert_true(zoned_same.is_greater_than_or_equal_to(utc))

  // zone_make_named_unsafe with built-in UTC and custom database
  let tz_utc = @Data.DateTime::zone_make_named_unsafe("UTC")
  assert_eq(tz_utc.offset_at(0L), 0L)
  let db = @Data.TimeZoneDatabase::from_array([
    @Data.TimeZone::custom("Asia/Tokyo", _ => 32_400_000L),
  ])
  let tz_tokyo = @Data.DateTime::zone_make_named_unsafe(
    "Asia/Tokyo",
    database=db,
  )
  assert_eq(tz_tokyo.offset_at(0L), 32_400_000L)
  let unknown : Result[@Data.TimeZone, @Data.DateTimeError] = Ok(
    @Data.DateTime::zone_make_named_unsafe("Mars/Olympus"),
  ) catch {
    e => Err(e)
  }
  assert_true(unknown is Err(@Data.DateTimeError::InvalidTimeZone(_)))

  // match_ dispatches Utc vs Zoned
  let label_utc = utc.match_(on_utc=dt => "utc:\{dt.to_epoch_millis()}", on_zoned=_ => {
    "zoned"
  })
  let label_zoned = zoned_same.match_(on_utc=_ => "utc", on_zoned=dt => {
    "zoned:\{dt.zoned_offset()}"
  })
  assert_eq(label_utc, "utc:1000000")
  assert_eq(label_zoned, "zoned:7200000")

  // with_date receives wall-clock adjusted millis; with_date_utc receives UTC millis
  assert_eq(zoned_same.with_date(ms => ms), 8_200_000L)
  assert_eq(zoned_same.with_date_utc(ms => ms), 1_000_000L)
  assert_eq(utc.with_date(ms => ms), 1_000_000L)
}

///|
test "Filter: string, number, boolean, tagged, reason" {
  let f_str = @Data.Filter::string()
  let f_num = @Data.Filter::number()
  let f_bool = @Data.Filter::boolean()

  assert_eq(f_str.to_result(Json::string("hi")), Ok("hi"))
  assert_eq(f_str.to_result(Json::number(1.0)), Err(Json::number(1.0)))
  assert_eq(f_num.to_result(Json::number(3.25)), Ok(3.25))
  assert_eq(f_num.to_result(Json::null()), Err(Json::null()))
  assert_eq(f_bool.to_result(Json::boolean(true)), Ok(true))
  assert_eq(f_bool.to_result(Json::boolean(false)), Ok(false))
  assert_eq(f_bool.to_result(Json::string("true")), Err(Json::string("true")))

  let err_obj = Json::object({
    "_tag": Json::string("HttpError"),
    "reason": Json::object({
      "_tag": Json::string("Timeout"),
      "ms": Json::number(500.0),
    }),
  })
  let other_obj = Json::object({
    "_tag": Json::string("HttpError"),
    "reason": Json::object({ "_tag": Json::string("Decode") }),
  })
  let f_http = @Data.Filter::tagged("HttpError")
  assert_eq(f_http.to_result(err_obj), Ok(err_obj))
  assert_eq(f_http.to_result(Json::string("x")), Err(Json::string("x")))

  let f_timeout = @Data.Filter::reason("HttpError", "Timeout")
  assert_eq(
    f_timeout.to_result(err_obj),
    Ok(
      Json::object({
        "_tag": Json::string("Timeout"),
        "ms": Json::number(500.0),
      }),
    ),
  )
  assert_eq(f_timeout.to_result(other_obj), Err(other_obj))
  assert_eq(
    f_timeout.filter_map([err_obj, other_obj, Json::null()]).length(),
    1,
  )
}

///|
priv struct Wave4SecretToken {
  raw : String
}

///|
impl @Data.Redactable for Wave4SecretToken with fn redact(self) {
  "Token(len=\{self.raw.length()})"
}

///|
test "Redactable: get_redacted matches redact_value" {
  let tok = Wave4SecretToken::{ raw: "super-secret-value", }
  assert_eq(@Data.get_redacted(tok), "Token(len=18)")
  assert_eq(@Data.get_redacted(tok), @Data.redact_value(tok))
}

///|
test "Match: empty when_or/when_and semantics and Matcher::or_else_absurd" {
  let empty_or = @Data.Match::type_()
    .when_or([], (_ : Int32) => "never")
    .or_else(_ => "fallback")
  assert_eq(empty_or(1), "fallback")

  let empty_and = @Data.Match::type_()
    .when_and([], (n : Int32) => "always:\{n}")
    .or_else(_ => "fallback")
  assert_eq(empty_and(5), "always:5")

  let strict = @Data.Match::type_()
    .when((n : Int32) => n > 0, n => n * 2)
    .or_else_absurd()
  assert_eq(strict(21), 42)
}

///|
test "RegExp: character classes, negated classes, bounded quantifiers, zero-length guard" {
  let hex = @Data.RegExp::new("^0x[0-9a-fA-F]{2,4}$")
  assert_true(hex.test_("0xFF"))
  assert_true(hex.test_("0x1a2B"))
  assert_false(hex.test_("0x1"))
  assert_false(hex.test_("0x12345"))

  let non_digits = @Data.RegExp::new("^[^0-9]+$")
  assert_true(non_digits.test_("abc!"))
  assert_false(non_digits.test_("ab3c"))

  // Zero-length match inside * must terminate cleanly
  let zero_rep = @Data.RegExp::new("(a*)*b")
  assert_true(zero_rep.test_("aaab"))
  assert_true(zero_rep.test_("b"))
  assert_false(zero_rep.test_("aaa"))

  // Exact quantifier {n} and open-ended {n,}
  let exact3 = @Data.RegExp::new("^\\d{3}-\\d{2,}$")
  assert_true(exact3.test_("123-45"))
  assert_true(exact3.test_("123-456789"))
  assert_false(exact3.test_("12-45"))
  assert_false(exact3.test_("123-4"))
}

///|
test "DateTime: match_ and with_date error polymorphism with raise" {
  let dt = @Data.DateTime::from_epoch_millis(5000L).set_zone(
    @Data.TimeZone::make_offset(3_600_000L),
  )
  let checked : Result[Int64, @Data.DateTimeError] = Ok(
    dt.with_date(fn(ms) -> Int64 raise @Data.DateTimeError {
      if ms > 1_000_000L {
        raise @Data.DateTimeError::InvalidInput("too large")
      }
      ms
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(checked is Err(@Data.DateTimeError::InvalidInput(_)))

  let handle_dt = fn(d : @Data.DateTime) -> String raise @Data.DateTimeError {
    if d.is_zoned() {
      raise @Data.DateTimeError::InvalidTimeZone("rejected")
    }
    "utc"
  }
  let matched : Result[String, @Data.DateTimeError] = Ok(
    dt.match_(on_utc=handle_dt, on_zoned=handle_dt),
  ) catch {
    e => Err(e)
  }
  assert_true(matched is Err(@Data.DateTimeError::InvalidTimeZone(_)))
}

///|
test "Filter: composition of tagged, string, and number filters" {
  let events : Array[Json] = [
    Json::object({ "_tag": Json::string("Metric"), "v": Json::number(1.0) }),
    Json::object({ "_tag": Json::string("Log"), "v": Json::string("ok") }),
    Json::string("raw"),
    Json::number(42.0),
    Json::boolean(false),
  ]
  let (metrics, non_metrics) = @Data.Filter::tagged("Metric").partition(events)
  assert_eq(metrics.length(), 1)
  assert_eq(non_metrics.length(), 4)
  assert_eq(@Data.Filter::string().filter_map(events), ["raw"])
  assert_eq(@Data.Filter::number().filter_map(events), [42.0])
  assert_eq(@Data.Filter::boolean().filter_map(events), [false])
}
