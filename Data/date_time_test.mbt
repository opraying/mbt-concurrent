///|
fn[A] dt_must_pass(report : @Testing.CheckReport[A]) -> Unit raise {
  if !report.is_passed() {
    fail("property falsified")
  }
}

///|
test "DateTime: leap years, impossible dates, and day_of_year" {
  // 2000 (div by 400) and 2024 (div by 4) are leap years; 1900 (div by 100) and 2023 are not.
  let y2000 = @Data.DateTime::make("2000-02-29T12:00:00Z")
  assert_eq(y2000.format_iso(), "2000-02-29T12:00:00.000Z")
  assert_eq(y2000.day_of_year(), 60)
  assert_eq(@Data.DateTime::make("2000-12-31").day_of_year(), 366)

  let y2024 = @Data.DateTime::make("2024-02-29T00:00:00.000Z")
  assert_eq(y2024.get_part(Year), 2024)
  assert_eq(y2024.get_part(Month), 2)
  assert_eq(y2024.get_part(Day), 29)
  assert_eq(y2024.get_part(WeekDay), 4) // Thursday
  assert_eq(@Data.DateTime::make("2024-12-31").day_of_year(), 366)

  assert_eq(@Data.DateTime::make("1900-12-31").day_of_year(), 365)
  assert_eq(@Data.DateTime::make("2023-12-31").day_of_year(), 365)

  // Like V8's Date (Effect), a day up to 31 rolls over into the next month.
  assert_eq(
    @Data.DateTime::make("1900-02-29").format_iso_date_utc(),
    "1900-03-01",
  )
  assert_eq(
    @Data.DateTime::make("2023-02-30").format_iso_date_utc(),
    "2023-03-02",
  )
  assert_eq(
    @Data.DateTime::make("2024-04-31").format_iso_date_utc(),
    "2024-05-01",
  )
  // Out-of-range fields are rejected.
  let bad_dates = [
    "2024-02-32", "2024-13-01", "2024-00-10", "2024-01-00", "2024-01-01T25:00:00Z",
    "2024-01-01T12:00:00+01", "not-a-date", "",
  ]
  for bad in bad_dates {
    let rejected = try {
      ignore(@Data.DateTime::make(bad))
      false
    } catch {
      @Data.DateTimeError::InvalidInput(_) => true
      _ => false
    }
    assert_true(rejected)
  }

  // DateTime::from_parts carries out-of-range fields like ECMAScript Date.
  let carried = @Data.DateTime::from_parts(year=2024, month=13, day=0)
  assert_eq(carried.format_iso_date_utc(), "2024-12-31")
}

///|
test "DateTime: month-end clamping on add and subtract" {
  let jan31_leap = @Data.DateTime::make("2024-01-31T15:30:45.123Z")
  assert_eq(jan31_leap.add(months=1L).format_iso(), "2024-02-29T15:30:45.123Z")
  assert_eq(jan31_leap.add(months=3L).format_iso(), "2024-04-30T15:30:45.123Z")

  let jan31_non_leap = @Data.DateTime::make("2023-01-31T08:00:00Z")
  assert_eq(
    jan31_non_leap.add(months=1L).format_iso(),
    "2023-02-28T08:00:00.000Z",
  )

  let mar31_leap = @Data.DateTime::make("2024-03-31T10:00:00Z")
  assert_eq(
    mar31_leap.subtract(months=1L).format_iso(),
    "2024-02-29T10:00:00.000Z",
  )

  let feb29 = @Data.DateTime::make("2024-02-29T23:59:59.999Z")
  assert_eq(feb29.add(years=1L).format_iso(), "2025-02-28T23:59:59.999Z")
  assert_eq(feb29.add(years=4L).format_iso(), "2028-02-29T23:59:59.999Z")
  assert_eq(feb29.subtract(years=1L).format_iso(), "2023-02-28T23:59:59.999Z")
  assert_eq(feb29.subtract(years=4L).format_iso(), "2020-02-29T23:59:59.999Z")

  // Combined clock + calendar units.
  let base = @Data.DateTime::make("2024-01-31T23:30:00Z")
  assert_eq(
    base.add(hours=1L, months=1L).format_iso(),
    "2024-03-01T00:30:00.000Z",
  )
  assert_eq(
    base
    .add(weeks=2L, days=1L, minutes=30L, seconds=5L, milliseconds=500L)
    .format_iso(),
    "2024-02-16T00:00:05.500Z",
  )
}

///|
test "DateTime: negative pre-1970 epochs and floor semantics" {
  let just_before = @Data.DateTime::from_epoch_millis(-1L)
  assert_eq(just_before.format_iso(), "1969-12-31T23:59:59.999Z")
  assert_eq(just_before.to_epoch_seconds(), -1L)
  assert_eq(just_before.get_part_utc(Year), 1969)
  assert_eq(just_before.get_part_utc(Month), 12)
  assert_eq(just_before.get_part_utc(Day), 31)
  assert_eq(just_before.get_part_utc(WeekDay), 3) // Wednesday
  assert_eq(just_before.get_part_utc(Millisecond), 999)

  let pre_1970 = @Data.DateTime::make("1969-07-20T20:17:40.000Z")
  assert_true(pre_1970.to_epoch_millis() < 0L)
  assert_eq(
    @Data.DateTime::from_epoch_millis(pre_1970.to_epoch_millis()).format_iso(),
    "1969-07-20T20:17:40.000Z",
  )

  let y1600 = @Data.DateTime::make("1600-02-29T00:00:00.000Z")
  assert_eq(y1600.format_iso(), "1600-02-29T00:00:00.000Z")
  assert_eq(y1600.day_of_year(), 60)

  // Extended ISO-8601 years (negative and > 9999).
  let neg_year = @Data.DateTime::make("-000044-03-15T12:00:00.000Z")
  assert_eq(neg_year.get_part_utc(Year), -44)
  assert_eq(neg_year.format_iso(), "-000044-03-15T12:00:00.000Z")
  let far_year = @Data.DateTime::make("+012345-06-07T08:09:10.011Z")
  assert_eq(far_year.get_part_utc(Year), 12345)
  assert_eq(far_year.format_iso(), "+012345-06-07T08:09:10.011Z")

  // Saturation at ±8.64e15 ms.
  let max_dt = @Data.DateTime::from_epoch_millis(9_000_000_000_000_000L)
  assert_eq(max_dt.to_epoch_millis(), 8_640_000_000_000_000L)
  let min_dt = @Data.DateTime::from_epoch_millis(-9_000_000_000_000_000L)
  assert_eq(min_dt.to_epoch_millis(), -8_640_000_000_000_000L)
}

///|
test "DateTime: DST transitions, TimeZoneDatabase, and disambiguation" {
  // Synthetic Europe/Paris-like 2024 transitions:
  // Winter: +01:00 (3_600_000 ms)
  // Spring forward: 2024-03-31T01:00:00Z -> +02:00 (02:00 local jumps to 03:00 local)
  // Fall back:      2024-10-27T01:00:00Z -> +01:00 (03:00 local repeats as 02:00 local)
  let spring_utc = @Data.DateTime::make("2024-03-31T01:00:00Z").to_epoch_millis()
  let fall_utc = @Data.DateTime::make("2024-10-27T01:00:00Z").to_epoch_millis()
  let h1 = 3_600_000L
  let h2 = 7_200_000L
  // Pass transitions unsorted to verify TimeZone::from_transitions sorts them.
  let paris = @Data.TimeZone::from_transitions(
    "Europe/Paris",
    initial_offset=h1,
    [(fall_utc, h1), (spring_utc, h2)][:],
  )
  let db = @Data.TimeZoneDatabase::from_array([paris][:])
  assert_eq(db.ids(), ["Europe/Paris"])
  assert_true(
    @Data.TimeZone::make_named("europe/paris", database=db) is Some(_),
  )
  assert_true(@Data.TimeZone::from_string("+05:30") is Some(_))
  assert_true(@Data.TimeZone::from_string("GMT-04:00") is Some(_))
  assert_true(@Data.TimeZone::from_string("+25:00") is Some(_))
  assert_true(@Data.TimeZone::from_string("+5") is None)
  assert_true(@Data.TimeZone::make_named("Unknown/Zone", database=db) is None)

  // Instant conversion across winter and summer.
  let winter = @Data.DateTime::make("2024-01-15T12:00:00Z").set_zone(paris)
  assert_eq(winter.zoned_offset(), h1)
  assert_eq(winter.zoned_offset_iso(), "+01:00")
  assert_eq(
    winter.format_iso_zoned(),
    "2024-01-15T13:00:00.000+01:00[Europe/Paris]",
  )
  let summer = @Data.DateTime::make("2024-06-15T12:00:00Z").set_zone(paris)
  assert_eq(summer.zoned_offset(), h2)
  assert_eq(summer.zoned_offset_iso(), "+02:00")
  assert_eq(
    summer.format_iso_zoned(),
    "2024-06-15T14:00:00.000+02:00[Europe/Paris]",
  )

  // Round-trip make_zoned_from_string with database and fixed offset.
  let parsed_summer = @Data.DateTime::make_zoned_from_string(
    summer.format_iso_zoned(),
    database=db,
  )
  assert_eq(parsed_summer, summer)
  assert_eq(parsed_summer.format_iso_zoned(), summer.format_iso_zoned())
  let parsed_offset = @Data.DateTime::make_zoned_from_string(
    "2024-06-15T14:00:00.000+02:00",
  )
  assert_eq(parsed_offset.zoned_offset(), h2)
  assert_eq(parsed_offset.to_epoch_millis(), summer.to_epoch_millis())

  // Spring-forward gap: 2024-03-31 02:30 local does not exist.
  let gap_compat = @Data.DateTime::make_zoned(
    "2024-03-31T02:30:00",
    time_zone=paris,
    adjust_for_time_zone=true,
    disambiguation=Compatible,
  )
  assert_eq(gap_compat.format_iso_offset(), "2024-03-31T03:30:00.000+02:00")
  let gap_later = @Data.DateTime::make_zoned(
    "2024-03-31T02:30:00",
    time_zone=paris,
    adjust_for_time_zone=true,
    disambiguation=Later,
  )
  assert_eq(gap_later, gap_compat)
  let gap_earlier = @Data.DateTime::make_zoned(
    "2024-03-31T02:30:00",
    time_zone=paris,
    adjust_for_time_zone=true,
    disambiguation=Earlier,
  )
  assert_eq(gap_earlier.format_iso_offset(), "2024-03-31T01:30:00.000+01:00")
  let gap_rejected = try {
    ignore(
      @Data.DateTime::make_zoned(
        "2024-03-31T02:30:00",
        time_zone=paris,
        adjust_for_time_zone=true,
        disambiguation=Reject,
      ),
    )
    false
  } catch {
    @Data.DateTimeError::GapTime(_) => true
    _ => false
  }
  assert_true(gap_rejected)

  // Fall-back overlap: 2024-10-27 02:30 local occurs twice (+02:00 then +01:00).
  let ov_compat = @Data.DateTime::make_zoned(
    "2024-10-27T02:30:00",
    time_zone=paris,
    adjust_for_time_zone=true,
    disambiguation=Compatible,
  )
  assert_eq(ov_compat.format_iso_offset(), "2024-10-27T02:30:00.000+02:00")
  let ov_earlier = @Data.DateTime::make_zoned(
    "2024-10-27T02:30:00",
    time_zone=paris,
    adjust_for_time_zone=true,
    disambiguation=Earlier,
  )
  assert_eq(ov_earlier, ov_compat)
  let ov_later = @Data.DateTime::make_zoned(
    "2024-10-27T02:30:00",
    time_zone=paris,
    adjust_for_time_zone=true,
    disambiguation=Later,
  )
  assert_eq(ov_later.format_iso_offset(), "2024-10-27T02:30:00.000+01:00")
  assert_eq(ov_compat.distance_millis(ov_later), h1)
  let ov_rejected = try {
    ignore(
      @Data.DateTime::make_zoned(
        "2024-10-27T02:30:00",
        time_zone=paris,
        adjust_for_time_zone=true,
        disambiguation=Reject,
      ),
    )
    false
  } catch {
    @Data.DateTimeError::AmbiguousTime(_) => true
    _ => false
  }
  assert_true(ov_rejected)

  // Custom TimeZone closure + set_zone_named + set_zone_offset.
  let half_hour = @Data.TimeZone::custom("Custom/Half", _ => 1_800_000L)
  let custom_dt = @Data.DateTime::make("2024-01-01T00:00:00Z").set_zone(
    half_hour,
  )
  assert_eq(custom_dt.zoned_offset_iso(), "+00:30")
  assert_eq(
    @Data.DateTime::make("2024-01-01T10:00:00Z")
    .set_zone_offset(h2, adjust_for_time_zone=true)
    .format_iso(),
    "2024-01-01T08:00:00.000Z",
  )
  assert_true(
    @Data.DateTime::make("2024-01-01T00:00:00Z").set_zone_named(
      "Europe/Paris",
      database=db,
    )
    is Some(_),
  )
}

///|
test "DateTime: rounding, parts, duration, clock, and pattern formatting" {
  let dt = @Data.DateTime::make("2024-05-15T14:35:22.600Z")
  assert_eq(dt.start_of(Year).format_iso(), "2024-01-01T00:00:00.000Z")
  assert_eq(dt.end_of(Year).format_iso(), "2024-12-31T23:59:59.999Z")
  assert_eq(dt.start_of(Month).format_iso(), "2024-05-01T00:00:00.000Z")
  assert_eq(dt.end_of(Month).format_iso(), "2024-05-31T23:59:59.999Z")
  assert_eq(
    dt.start_of(Week, week_starts_on=1).format_iso_date_utc(),
    "2024-05-13",
  )
  assert_eq(
    dt.end_of(Week, week_starts_on=1).format_iso_date_utc(),
    "2024-05-19",
  )
  assert_eq(dt.start_of(Day).format_iso(), "2024-05-15T00:00:00.000Z")
  assert_eq(dt.end_of(Day).format_iso(), "2024-05-15T23:59:59.999Z")
  assert_eq(dt.nearest(Hour).format_iso(), "2024-05-15T15:00:00.000Z")
  assert_eq(dt.nearest(Second).format_iso(), "2024-05-15T14:35:23.000Z")
  assert_eq(dt.remove_time().format_iso(), "2024-05-15T00:00:00.000Z")

  // Duration arithmetic & distance.
  let later = dt.add_duration(@Concurrent.Duration::millis(5_400_000L))
  assert_eq(dt.distance(later), @Concurrent.Duration::millis(5_400_000L))
  assert_eq(later.distance(dt), @Concurrent.Duration::millis(5_400_000L))
  assert_eq(later.distance_millis(dt), -5_400_000L)
  assert_eq(
    later.subtract_duration(@Concurrent.Duration::millis(5_400_000L)),
    dt,
  )

  // Clock integration.
  let clock = @Concurrent.Clock::fake(start_ms=dt.to_epoch_millis())
  assert_eq(@Data.DateTime::now(clock), dt)
  assert_true(later.is_future(clock))
  assert_false(dt.is_future(clock))
  assert_true(dt.subtract(seconds=1L).is_past(clock))

  // Ordering helpers.
  let lo = dt.subtract(days=1L)
  let hi = dt.add(days=1L)
  assert_eq(lo.min(hi), lo)
  assert_eq(lo.max(hi), hi)
  assert_true(dt.between(minimum=lo, maximum=hi))
  assert_eq(lo.subtract(days=5L).clamp(minimum=lo, maximum=hi), lo)
  assert_eq(hi.add(days=5L).clamp(minimum=lo, maximum=hi), hi)

  // set_parts / set_parts_utc / mutate / format.
  let zoned = dt.set_zone(@Data.TimeZone::make_offset(7_200_000L))
  assert_eq(
    zoned.set_parts(hour=9, minute=0).format_iso_offset(),
    "2024-05-15T09:00:22.600+02:00",
  )
  assert_eq(
    zoned.set_parts_utc(hour=9).format_iso(),
    "2024-05-15T09:35:22.600Z",
  )
  let mutated = zoned.mutate(ms => ms + 1000L)
  assert_eq(mutated.to_epoch_millis(), zoned.to_epoch_millis() + 1000L)
  assert_eq(
    zoned.format("yyyy-MM-dd 'at' HH:mm:ss.SSS (hh:mm a) EEE, MMM DDD XXX"),
    "2024-05-15 at 16:35:22.600 (04:35 PM) Wed, May 136 +02:00",
  )
  assert_eq(zoned.format_utc("yyyy/MM/dd HH:mm XXX"), "2024/05/15 14:35 Z")
  assert_eq(zoned.to_utc().zone(), None)
}

///|
test "DateTime (property): ISO parse/format round-trip across pre-1970, leap, and modern epochs" {
  // Span roughly years 1600..2400 in milliseconds (covers negative pre-1970 epochs & leap centuries).
  let min_ms : Int64 = -11_676_096_000_000L // ~1600-01-01
  let max_ms : Int64 = 13_569_465_600_000L // ~2400-01-01
  let gen_ms = @Testing.Gen::int64_between(min_ms, max_ms)
  dt_must_pass(
    @Testing.check_result(
      gen_ms,
      ms => {
        let dt = @Data.DateTime::from_epoch_millis(ms)
        let iso = dt.format_iso()
        let parsed = @Data.DateTime::make(iso) catch {
          err => return Err("parse failed for \{iso}: \{err.to_string()}")
        }
        if parsed != dt || parsed.to_epoch_millis() != ms {
          return Err(
            "round-trip mismatch: \{ms} -> \{iso} -> \{parsed.to_epoch_millis()}",
          )
        }
        if parsed.format_iso() != iso {
          return Err("format not canonical: \{iso} vs \{parsed.format_iso()}")
        }
        // Parts round-trip via from_parts.
        let p = dt.to_parts_utc()
        let rebuilt = @Data.DateTime::from_parts(
          year=p.year,
          month=p.month,
          day=p.day,
          hour=p.hour,
          minute=p.minute,
          second=p.second,
          millisecond=p.millisecond,
        )
        if rebuilt != dt {
          return Err("from_parts mismatch for \{iso}")
        }
        Ok(())
      },
      runs=500,
      seed=71UL,
    ),
  )

  // Fixed-offset zoned round-trip via format_iso_zoned / make_zoned_from_string.
  let gen_offset_mins = @Testing.Gen::int_between(-14 * 60, 14 * 60)
  dt_must_pass(
    @Testing.check_result(
      gen_ms.zip(gen_offset_mins),
      pair => {
        let (ms, mins) = pair
        let offset = mins.to_int64() * 60_000L
        let zoned = @Data.DateTime::from_epoch_millis(ms).set_zone_offset(
          offset,
        )
        let text = zoned.format_iso_zoned()
        let parsed = @Data.DateTime::make_zoned_from_string(text) catch {
          err =>
            return Err("zoned parse failed for \{text}: \{err.to_string()}")
        }
        if parsed.to_epoch_millis() != ms || parsed.zoned_offset() != offset {
          return Err("zoned round-trip mismatch for \{text}")
        }
        Ok(())
      },
      runs=300,
      seed=73UL,
    ),
  )
}
