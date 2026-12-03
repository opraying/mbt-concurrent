///|
test "Data 4.2.0: DateTime::end_of clamps before forward time zone gaps (da11bcfa)" {
  // Synthetic zone that jumps forward by 1 hour at 2025-03-31T04:30:00Z
  // (local 23:30 at UTC-05:00 becomes 00:30 the next day at UTC-04:00),
  // skipping local 2025-03-30 23:30:00.000 .. 23:59:59.999.
  let jump_utc = @Data.DateTime::make("2025-03-31T04:30:00.000Z").to_epoch_millis()
  let minus_5h = -5L * 3_600_000L
  let minus_4h = -4L * 3_600_000L
  let gap_zone = @Data.TimeZone::custom("Test/MidnightGap", ms => {
    if ms < jump_utc {
      minus_5h
    } else {
      minus_4h
    }
  })
  let noon = @Data.DateTime::make("2025-03-30T17:00:00.000Z").set_zone(gap_zone)
  assert_eq(noon.end_of(Day).format_iso(), "2025-03-31T04:29:59.999Z")
  let last_hour = @Data.DateTime::make("2025-03-31T04:15:00.000Z").set_zone(
    gap_zone,
  )
  assert_eq(last_hour.end_of(Hour).format_iso(), "2025-03-31T04:29:59.999Z")
}
