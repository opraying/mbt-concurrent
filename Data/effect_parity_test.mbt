///|
test "DateTime::add applies time, then days, then months, then years (Effect order)" {
  // Effect 4.1.7 (checked against the real implementation): months clamp first,
  // then years clamp again, so 2023-01-31 + 1y1m == 2023-02-28 + 1y == 2024-02-28.
  let jan31_2023 = @Data.DateTime::make("2023-01-31T12:00:00Z")
  assert_eq(
    jan31_2023.add(years=1L, months=1L).format_iso(),
    "2024-02-28T12:00:00.000Z",
  )

  // Days before months: 2023-01-30 + 2d == 2023-02-01, + 1m == 2023-03-01
  let jan30_2023 = @Data.DateTime::make("2023-01-30T00:00:00Z")
  assert_eq(
    jan30_2023.add(months=1L, days=2L).format_iso(),
    "2023-03-01T00:00:00.000Z",
  )

  // Subtract: 2025-03-31 - 1m == 2025-02-28, - 1y == 2024-02-28
  let mar31_2025 = @Data.DateTime::make("2025-03-31T09:15:00Z")
  assert_eq(
    mar31_2025.subtract(years=1L, months=1L).format_iso(),
    "2024-02-28T09:15:00.000Z",
  )
}

///|
test "DateTime::add and subtract handle leap days and negative amounts" {
  let feb29 = @Data.DateTime::make("2024-02-29T00:00:00Z")
  assert_eq(feb29.add(years=1L).format_iso(), "2025-02-28T00:00:00.000Z")
  assert_eq(feb29.add(years=4L).format_iso(), "2028-02-29T00:00:00.000Z")
  assert_eq(feb29.add(months=-1L).format_iso(), "2024-01-29T00:00:00.000Z")
  assert_eq(
    feb29.add(days=1L, hours=-1L).format_iso(),
    "2024-02-29T23:00:00.000Z",
  )
}

///|
test "DateTime ISO week helpers and format tokens across year boundaries" {
  // 2019-12-30 (Monday) belongs to ISO week 2020-W01.
  let d1 = @Data.DateTime::make("2019-12-30T00:00:00Z")
  assert_eq(d1.iso_week_year(), 2020)
  assert_eq(d1.iso_week(), 1)
  assert_eq(d1.format("YYYY-'W'ww (YY/w)"), "2020-W01 (20/1)")

  // 2020-12-31 (Thursday) and 2021-01-01 (Friday) belong to ISO week 2020-W53.
  let d2 = @Data.DateTime::make("2020-12-31T12:00:00Z")
  assert_eq(d2.iso_week_year(), 2020)
  assert_eq(d2.iso_week(), 53)
  assert_eq(d2.format("YYYY-'W'ww"), "2020-W53")

  let d3 = @Data.DateTime::make("2021-01-01T12:00:00Z")
  assert_eq(d3.iso_week_year(), 2020)
  assert_eq(d3.iso_week(), 53)
  assert_eq(d3.format("yyyy-MM-dd / YYYY-'W'ww"), "2021-01-01 / 2020-W53")

  // 2021-01-04 (Monday) starts 2021-W01.
  let d4 = @Data.DateTime::make("2021-01-04T00:00:00Z")
  assert_eq(d4.iso_week_year(), 2021)
  assert_eq(d4.iso_week(), 1)

  // 2024-12-30 (Monday) belongs to 2025-W01.
  let d5 = @Data.DateTime::make("2024-12-30T00:00:00Z")
  assert_eq(d5.iso_week_year(), 2025)
  assert_eq(d5.iso_week(), 1)
  assert_eq(d5.format("YYYY-'W'ww"), "2025-W01")
}

///|
test "DateTime ISO week respects zoned wall-clock offset vs UTC" {
  // 2020-12-31T23:30:00Z in +02:00 is 2021-01-01T01:30:00 (still 2020-W53),
  // while 2021-01-03T23:30:00Z in +02:00 is 2021-01-04T01:30:00 (2021-W01 vs UTC 2020-W53).
  let dt = @Data.DateTime::make("2021-01-03T23:30:00Z").set_zone_offset(
    7_200_000L,
  )
  assert_eq(dt.iso_week_utc(), 53)
  assert_eq(dt.iso_week_year_utc(), 2020)
  assert_eq(dt.iso_week(), 1)
  assert_eq(dt.iso_week_year(), 2021)
  assert_eq(dt.format("YYYY-'W'ww"), "2021-W01")
  assert_eq(dt.format_utc("YYYY-'W'ww"), "2020-W53")
}

///|
test "TimeZone preserves sub-minute seconds in offset rendering and formatting" {
  let pos = @Data.TimeZone::make_offset(3_630_000L) // +01:00:30
  assert_eq(pos.to_string(), "+01:00:30")

  let neg = @Data.TimeZone::make_offset(-3_645_000L) // -01:00:45
  assert_eq(neg.to_string(), "-01:00:45")

  let sub_only = @Data.TimeZone::make_offset(45_000L) // +00:00:45
  assert_eq(sub_only.to_string(), "+00:00:45")

  let whole = @Data.TimeZone::make_offset(5_400_000L) // +01:30
  assert_eq(whole.to_string(), "+01:30")

  let dt = @Data.DateTime::make("2024-06-01T12:00:00Z").set_zone(pos)
  assert_eq(dt.zoned_offset_iso(), "+01:00:30")
  assert_eq(dt.format_iso_offset(), "2024-06-01T13:00:30.000+01:00:30")
  assert_eq(dt.format("HH:mm:ss XXX xx"), "13:00:30 +01:00:30 +010030")
}

///|
test "TimeZone::from_string reads offsets like Effect's zoneFromString" {
  // Effect's /([+-])(\d{2}):?(\d{2})$/ does not range-check hours or minutes.
  let off = (s : String) => {
    @Data.TimeZone::from_string(s).map(z => z.to_string())
  }
  assert_eq(off("+01:99"), Some("+02:39"))
  assert_eq(off("-01:60"), Some("-02:00"))
  assert_eq(off("+24:00"), Some("+24:00"))
  assert_eq(off("-24:00"), Some("-24:00"))
  assert_eq(off("+25:00"), Some("+25:00"))
  assert_eq(off("GMT+24:00"), Some("+24:00"))
  assert_eq(off("+abc+05:30"), Some("+05:30"))
  // Seconds and hour-only offsets have no `±HH[:]MM` suffix.
  assert_eq(@Data.TimeZone::from_string("+01:00:60"), None)
  assert_eq(@Data.TimeZone::from_string("+01:00:30"), None)
  assert_eq(@Data.TimeZone::from_string("-010045"), None)
  assert_eq(@Data.TimeZone::from_string("-12"), None)
  assert_eq(
    @Data.TimeZone::from_string("+23:59"),
    Some(@Data.TimeZone::make_offset((23L * 60L + 59L) * 60_000L)),
  )

  // DateTime::make also rejects out-of-range offset suffixes.
  let bad_iso = try {
    ignore(@Data.DateTime::make("2024-01-01T00:00:00+01:99"))
    false
  } catch {
    _ => true
  }
  assert_true(bad_iso)
  let bad_hour = try {
    ignore(@Data.DateTime::make("2024-01-01T00:00:00+25"))
    false
  } catch {
    _ => true
  }
  assert_true(bad_hour)

  // Like Effect's parseOffset, make_zoned_from_string has no seconds offsets.
  let sub_minute = try {
    ignore(
      @Data.DateTime::make_zoned_from_string("2024-06-01T13:00:30.000+01:00:30"),
    )
    false
  } catch {
    _ => true
  }
  assert_true(sub_minute)
  let rt = @Data.DateTime::make_zoned_from_string(
    "2024-06-01T13:00:30.000+01:00",
  )
  assert_eq(rt.zoned_offset(), 3_600_000L)
  assert_eq(rt.format_iso(), "2024-06-01T12:00:30.000Z")
}

///|
test "DateTime::start_of and end_of handle week_starts_on Sunday vs Monday" {
  // 2024-02-29 is Thursday (weekDay = 4).
  let dt = @Data.DateTime::make("2024-02-29T15:00:00Z")
  assert_eq(dt.start_of(Week).format_iso_date_utc(), "2024-02-25")
  assert_eq(dt.end_of(Week).format_iso_date_utc(), "2024-03-02")
  assert_eq(dt.end_of(Week).get_part_utc(WeekDay), 6)

  assert_eq(
    dt.start_of(Week, week_starts_on=1).format_iso_date_utc(),
    "2024-02-26",
  )
  assert_eq(
    dt.end_of(Week, week_starts_on=1).format_iso_date_utc(),
    "2024-03-03",
  )
  assert_eq(dt.end_of(Week, week_starts_on=1).get_part_utc(WeekDay), 0)
}

///|
test "JsonPatch raises InvalidIndex on '-' in Test, Copy, and Move" {
  let doc : Json = { "a": [1, 2], "b": [] }
  let run_err = (op : @Data.JsonPatchOperation) => {
    try {
      ignore(op.apply(doc))
      None
    } catch {
      e => Some(e)
    }
  }
  assert_eq(
    run_err(Test(path="/a/-", value=1)),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-", "-")),
  )
  assert_eq(
    run_err(Copy(from="/a/-", path="/x")),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-", "-")),
  )
  assert_eq(
    run_err(Move(from="/a/-", path="/x")),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-", "-")),
  )
  assert_eq(
    run_err(Test(path="/a/-/nested", value=1)),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-/nested", "-")),
  )
}

///|
test "JsonPatch allows literal '-' object key in Test, Copy, and Move" {
  let doc : Json = { "o": { "-": 42 } }
  assert_eq(
    @Data.JsonPatchOperation::Test(path="/o/-", value=42).apply(doc),
    doc,
  )
  assert_eq(
    @Data.JsonPatchOperation::Copy(from="/o/-", path="/copied").apply(doc),
    { "o": { "-": 42 }, "copied": 42 },
  )
  assert_eq(
    @Data.JsonPatchOperation::Move(from="/o/-", path="/moved").apply(doc),
    { "o": {}, "moved": 42 },
  )
}

///|
test "JsonPatch::get emits minimal deterministic diffs for root, arrays, and objects" {
  assert_eq(@Data.JsonPatch::get(1, 1).operations(), [])
  assert_eq(@Data.JsonPatch::get([1, 2], { "a": 1 }).operations(), [
    @Data.JsonPatchOperation::Replace(path="", value={ "a": 1 }),
  ])
  // Removing multiple array elements happens in descending index order so applying succeeds.
  let old_arr : Json = [0, 1, 2, 3, 4, 5]
  let new_arr : Json = [0, 1, 3]
  let arr_patch = @Data.JsonPatch::get(old_arr, new_arr)
  assert_eq(arr_patch.apply(old_arr), new_arr)

  // Stable key order on object diffs.
  let old_obj : Json = { "b": 1, "a": 1 }
  let new_obj : Json = { "a": 2, "b": 2 }
  let obj_patch = @Data.JsonPatch::get(old_obj, new_obj)
  assert_eq(obj_patch.operations().map(op => op.path()), ["/a", "/b"])
  assert_eq(obj_patch.apply(old_obj), new_obj)
}

///|
test "JsonPointer escapes/unescapes tilde and slash without double-escaping and round-trips URI fragments" {
  assert_eq(@Data.JsonPointer::escape_token("a~b/c"), "a~0b~1c")
  assert_eq(@Data.JsonPointer::escape_token("a~/b"), "a~0~1b")
  assert_eq(@Data.JsonPointer::escape_token("a/~b"), "a~1~0b")
  assert_eq(@Data.JsonPointer::escape_token("~01"), "~001")
  assert_eq(@Data.JsonPointer::unescape_token("a~0b~1c"), "a~b/c")
  assert_eq(@Data.JsonPointer::unescape_token("~01"), "~1")

  let ptr = @Data.JsonPointer::from_tokens(["a/b", "c~d", "hello world"][:])
  let frag = ptr.format_uri_fragment()
  assert_eq(frag, "#/a~1b/c~0d/hello%20world")
  assert_eq(@Data.JsonPointer::parse_uri_fragment(frag), Some(ptr))
}

///|
test "Optic Prism::to_optional preserves source when prism does not match" {
  let some_opt : @Data.Optional[Int32?, Int32] = @Data.Prism::some().to_optional()
  // Matching case replaces normally.
  assert_eq(some_opt.get_option(Some(1)), Some(1))
  assert_eq(some_opt.replace(Some(1), 42), Some(42))
  assert_eq(some_opt.try_replace(Some(1), 42), Some(42))

  // Non-matching case preserves None on replace and raises on try_replace.
  assert_eq(some_opt.get_option(None), None)
  assert_eq(some_opt.replace(None, 42), None)
  let raised = try {
    ignore(some_opt.try_replace(None, 42))
    false
  } catch {
    @Data.OpticError::Mismatch(_) => true
    _ => false
  }
  assert_true(raised)

  // Predicate prism converted to optional does not overwrite failing inputs.
  let pos_opt = @Data.Prism::from_predicate((n : Int32) => n > 0).to_optional()
  assert_eq(pos_opt.replace(-5, 10), -5)
  assert_eq(pos_opt.replace(5, 10), 10)
}

///|
test "Optic Iso, Lens, Prism, Optional complete 4x4 compose_* helpers" {
  let dbl_iso : @Data.Iso[Int32, Int32] = @Data.Iso::make(n => n * 2, n => n / 2)
  let pair_first : @Data.Lens[(Int32, String), Int32] = @Data.Lens::make(
    p => p.0,
    (p, a) => (a, p.1),
  )
  let swap_iso : @Data.Iso[(String, Int32), (Int32, String)] = @Data.Iso::make(
    p => (p.1, p.0),
    p => (p.1, p.0),
  )

  // Iso::compose_lens + Lens::compose_iso
  let iso_lens = swap_iso.compose_lens(pair_first).compose_iso(dbl_iso)
  assert_eq(iso_lens.get(("x", 5)), 10)
  assert_eq(iso_lens.replace(("x", 5), 20), ("x", 10))

  // Iso::compose_prism + Prism::compose_iso
  let opt_swap : @Data.Iso[Int32?, Int32?] = @Data.Iso::id()
  let iso_prism = opt_swap
    .compose_prism(@Data.Prism::some())
    .compose_iso(dbl_iso)
  assert_eq(iso_prism.get_option(Some(4)), Some(8))
  assert_eq(iso_prism.set(12), Some(6))

  // Iso::compose_optional + Optional::compose_iso
  let map_iso : @Data.Iso[Array[(String, Int32)], Map[String, Int32]] = @Data.Iso::entries().reverse()
  let iso_opt = map_iso
    .compose_optional(@Data.Optional::at("k"))
    .compose_iso(dbl_iso)
  assert_eq(iso_opt.get_option([("k", 7)]), Some(14))
  assert_eq(iso_opt.replace([("k", 7)], 20), [("k", 10)])
  assert_eq(iso_opt.replace([("other", 7)], 20), [("other", 7)])
}

///|
test "SemVer::bump_major, bump_minor, and bump_patch follow npm/Effect pre-release semantics" {
  let v = (s : String) => @Data.SemVer::parse(s).unwrap()
  assert_eq(v("1.2.3+b").bump_major().format(), "2.0.0")
  assert_eq(v("2.0.0-rc.1").bump_major().format(), "2.0.0")
  assert_eq(v("2.1.0-rc.1").bump_major().format(), "3.0.0")
  assert_eq(v("2.0.1-rc.1").bump_major().format(), "3.0.0")

  assert_eq(v("1.2.0-a").bump_minor().format(), "1.2.0")
  assert_eq(v("1.2.3-a").bump_minor().format(), "1.3.0")
  assert_eq(v("1.2.0+b").bump_minor().format(), "1.3.0")

  assert_eq(v("1.2.3-a+b").bump_patch().format(), "1.2.3")
  assert_eq(v("1.2.3+b").bump_patch().format(), "1.2.4")
}

///|
test "SemVer::bump and difference cover all npm release types" {
  let v = (s : String) => @Data.SemVer::parse(s).unwrap()
  assert_eq(v("2.0.0-rc.1").bump(Major).format(), "2.0.0")
  assert_eq(v("1.2.0-a").bump(Minor).format(), "1.2.0")
  assert_eq(v("1.2.3-a+b").bump(Patch).format(), "1.2.3")
  assert_eq(v("1.2.3-a").bump(Preminor, identifier="rc").format(), "1.3.0-rc.0")
  assert_eq(
    v("1.2.4-alpha.1.beta").bump(Prerelease).format(),
    "1.2.4-alpha.2.beta",
  )

  assert_eq(v("0.2.3").difference(v("1.2.3")), Some(Major))
  assert_eq(v("2.0.0-pre").difference(v("1.2.3")), Some(Premajor))
  assert_eq(v("1.0.1").difference(v("1.1.0-pre")), Some(Preminor))
  assert_eq(v("0.0.1").difference(v("0.0.1-pre")), Some(Patch))
  assert_eq(v("1.1.0").difference(v("1.1.0-pre")), Some(Minor))
  assert_eq(v("1.0.0-1").difference(v("1.0.0")), Some(Major))
  assert_eq(v("1.2.3+a").difference(v("1.2.3+b")), None)
}

///|
test "SemVerRange matches npm ranges and computes min/max satisfying" {
  let v = (s : String) => @Data.SemVer::parse(s).unwrap()
  let r = (s : String) => @Data.SemVerRange::parse(s).unwrap()

  assert_true(r("^1.2.3").matches(v("1.9.9")))
  assert_false(r("^1.2.3").matches(v("2.0.0-0")))
  assert_false(r("^1.2.3").matches(v("1.5.0-rc.1")))
  assert_true(r("^0.2.3").matches(v("0.2.9")))
  assert_false(r("^0.2.3").matches(v("0.3.0")))
  assert_true(r(">=1.2.3 <2.0.0 || >=3.0.0").matches(v("1.5.0")))
  assert_true(r(">=1.2.3 <2.0.0 || >=3.0.0").matches(v("3.1.0")))
  assert_false(r(">=1.2.3 <2.0.0 || >=3.0.0").matches(v("2.5.0")))

  let versions = [
    v("1.2.0"),
    v("1.4.1+a"),
    v("2.0.0"),
    v("1.5.0-rc.1"),
    v("1.1.0"),
  ]
  assert_eq(r("^1.2.0").max_satisfying(versions[:]), Some(v("1.4.1+a")))
  assert_eq(r("^1.2.0").min_satisfying(versions[:]), Some(v("1.2.0")))
}

///|
test "Trie::insert, remove, and modify are persistent" {
  let t0 : @Data.Trie[Int32] = @Data.Trie::empty()
  let t1 = t0.insert("call", 0)
  let t2 = t1.insert("me", 1)
  let t3 = t2.insert("mind", 2)
  let t4 = t3.insert("mid", 3)

  assert_eq(t0.to_array(), [])
  assert_eq(t1.to_array(), [("call", 0)])
  assert_eq(t2.to_array(), [("call", 0), ("me", 1)])
  assert_eq(t3.to_array(), [("call", 0), ("me", 1), ("mind", 2)])
  assert_eq(t4.to_array(), [("call", 0), ("me", 1), ("mid", 3), ("mind", 2)])

  // Overwriting a key does not mutate or grow the original.
  let replaced = t4.insert("mid", 30)
  assert_eq(t4.get("mid"), Some(3))
  assert_eq(replaced.get("mid"), Some(30))
  assert_eq(replaced.size(), 4)

  // Modify and remove leave earlier snapshots intact.
  let modified = t4.modify("me", n => n + 10)
  assert_eq(t4.get("me"), Some(1))
  assert_eq(modified.get("me"), Some(11))

  let removed = t4.remove("mind")
  assert_eq(t4.size(), 4)
  assert_eq(t4.get("mind"), Some(2))
  assert_eq(removed.size(), 3)
  assert_eq(removed.get("mind"), None)
}

///|
test "Trie Eq compares structural entries regardless of history" {
  let a = @Data.Trie::from_array([("ca", 0), ("me", 1)][:])
  let b = @Data.Trie::empty()
    .insert("me", 1)
    .insert("temp", 99)
    .insert("ca", 0)
    .remove("temp")
  let c = @Data.Trie::from_array([("ca", 0), ("me", 2)][:])
  let empty : @Data.Trie[Int32] = @Data.Trie::empty()

  assert_eq(a, b)
  assert_false(a == c)
  assert_false(empty == a)
}

///|
test "Trie::insert_many, remove_many, longest_prefix, and prefix scans preserve immutability" {
  let base = @Data.Trie::from_array(
    [("shells", 0), ("sells", 1), ("she", 2)][:],
  )
  let extended = base.insert_many([("shore", 3), ("she", 20)][:])
  assert_eq(base.get("she"), Some(2))
  assert_eq(base.get("shore"), None)
  assert_eq(extended.get("she"), Some(20))
  assert_eq(extended.keys_with_prefix("sh"), ["she", "shells", "shore"])
  assert_eq(extended.longest_prefix("shellfish"), Some(("she", 20)))

  let trimmed = extended.remove_many(["shells", "shore", "absent"][:])
  assert_eq(extended.size(), 4)
  assert_eq(trimmed.to_array(), [("sells", 1), ("she", 20)])
}

///|
test "BigDecimal equality, normalization, arithmetic, and round_terminal" {
  let bd = (s : String) => @Data.BigDecimal::from_string(s).unwrap()
  assert_eq(bd("0.00012300"), bd("0.000123"))
  assert_eq(bd("5"), bd("5.0"))
  assert_eq(bd("1.23").sum(bd("0.0045678")), bd("1.2345678"))
  assert_eq(bd("123.456").sum(bd("-123.456")), bd("0"))
  assert_eq(@Data.BigDecimal::sum_all([bd("2"), bd("3"), bd("4")][:]), bd("9"))
  assert_eq(@Data.BigDecimal::sum_all([][:]), bd("0"))
  assert_eq(
    @Data.BigDecimal::multiply_all([bd("2"), bd("3"), bd("4")][:]),
    bd("24"),
  )
  assert_eq(@Data.BigDecimal::multiply_all([][:]), bd("1"))
  assert_eq(bd("3").multiply(bd("-2.5")), bd("-7.5"))
  assert_eq(bd("2.1").subtract(bd("1")), bd("1.1"))
  assert_eq(@Data.BigDecimal::round_terminal(4N), 0N)
  assert_eq(@Data.BigDecimal::round_terminal(5N), 1N)
  assert_eq(@Data.BigDecimal::round_terminal(-4N), 0N)
  assert_eq(@Data.BigDecimal::round_terminal(-5N), 1N)
}

///|
test "BigDecimal division, remainder, and rounding modes" {
  let bd = (s : String) => @Data.BigDecimal::from_string(s).unwrap()
  assert_eq(bd("10").divide_option(bd("4")), Some(bd("2.5")))
  assert_eq(bd("10").divide_option(bd("0")), None)
  assert_eq(bd("10").remainder_option(bd("3")), Some(bd("1")))
  assert_eq(bd("10").remainder_option(bd("0")), None)
  assert_eq(bd("2.5").round(scale=0, mode=HalfEven), bd("2"))
  assert_eq(bd("3.5").round(scale=0, mode=HalfEven), bd("4"))
  assert_eq(bd("2.5").round(scale=0, mode=HalfFromZero), bd("3"))
  assert_eq(bd("-2.1").floor(scale=0), bd("-3"))
  assert_eq(bd("2.1").ceil(scale=0), bd("3"))
}

///|
test "Chunk equality, chunks_of, dedupe, difference, and intersection" {
  let c = @Data.Chunk::from_view([1, 2, 3, 4, 5][:])
  assert_eq(c.chunks_of(2).to_array().map(ch => ch.to_array()), [
    [1, 2],
    [3, 4],
    [5],
  ])
  assert_eq(c.chunks_of(1).to_array().map(ch => ch.to_array()), [
    [1],
    [2],
    [3],
    [4],
    [5],
  ])
  assert_eq(c.chunks_of(0).to_array().length(), 0)
  let empty_chunk : @Data.Chunk[Int32] = @Data.Chunk::empty()
  assert_eq(empty_chunk.chunks_of(2).to_array().length(), 0)

  let dups = @Data.Chunk::from_view([1, 1, 2, 2, 2, 1, 3][:])
  assert_eq(dups.dedupe_adjacent().to_array(), [1, 2, 1, 3])
  assert_eq(dups.dedupe().to_array(), [1, 2, 3])

  let a = @Data.Chunk::from_view([1, 2, 3, 4][:])
  let b = @Data.Chunk::from_view([2, 4, 6][:])
  assert_eq(a.difference(b).to_array(), [1, 3])
  assert_eq(a.intersection(b).to_array(), [2, 4])
}

///|
test "Graph BFS/DFS, Dijkstra, Bellman-Ford, A*, and cycle detection" {
  let g : @Data.Graph[String, Double] = @Data.Graph::directed()
  g.add_edge("A", "B", 1.0)
  g.add_edge("B", "C", 2.0)
  g.add_edge("A", "C", 10.0)
  g.add_edge("C", "D", 1.0)

  assert_eq(g.bfs("A"), ["A", "B", "C", "D"])
  assert_eq(g.dijkstra("A", "D", w => w), Some((4.0, ["A", "B", "C", "D"])))
  assert_eq(g.bellman_ford("A", "D", w => w), Some((4.0, ["A", "B", "C", "D"])))
  assert_eq(
    g.astar("A", "D", w => w, (_, _) => 0.0),
    Some((4.0, ["A", "B", "C", "D"])),
  )
  assert_eq(g.find_cycle(), None)

  g.add_edge("D", "B", 1.0)
  assert_true(g.find_cycle() is Some(_))
}

///|
test "Graph connected components, bridges, and articulation points" {
  let g : @Data.Graph[String, Unit] = @Data.Graph::undirected()
  // Two triangles joined by a single bridge C--D.
  g.add_edge("A", "B", ())
  g.add_edge("B", "C", ())
  g.add_edge("C", "A", ())
  g.add_edge("C", "D", ())
  g.add_edge("D", "E", ())
  g.add_edge("E", "F", ())
  g.add_edge("F", "D", ())
  g.add_node("Z")

  assert_eq(g.connected_components().length(), 2)
  assert_eq(g.bridges().length(), 1)
  let aps = g.articulation_points()
  aps.sort()
  assert_eq(aps, ["C", "D"])
}
