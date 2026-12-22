/// RFC 5280 UTCTime and GeneralizedTime parsing/formatting and Unix
/// timestamp conversion. Ported from AFK-surf/pion-packages `asn1` (MIT).

///|
/// Gregorian leap-year predicate (4/100/400 rule).
pub fn is_leap_year(year : Int32) -> Bool {
  (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

///|
/// Number of days in Gregorian `(year, month)` (`0` if month out of range).
pub fn days_in_month(year : Int32, month : Int32) -> Int32 {
  if month == 1 ||
    month == 3 ||
    month == 5 ||
    month == 7 ||
    month == 8 ||
    month == 10 ||
    month == 12 {
    31
  } else if month == 4 || month == 6 || month == 9 || month == 11 {
    30
  } else if month == 2 {
    if is_leap_year(year) {
      29
    } else {
      28
    }
  } else {
    0
  }
}

///|
/// RFC 5280 §4.1.2.5.1 UTCTime 2-digit year expansion
/// (`50..99 -> 1950..1999`, `0..49 -> 2000..2049`).
pub fn utc_time_expand_year(yy : Int32) -> Int32 {
  if yy >= 50 {
    1900 + yy
  } else {
    2000 + yy
  }
}

///|
/// Validate clock fields `hour in [0, 23]`, `min in [0, 59]`, `sec in [0, 59]`
/// (leap second 60 is rejected per RFC 5280 profile).
pub fn is_valid_hms(hour : Int32, min : Int32, sec : Int32) -> Bool {
  hour >= 0 && hour <= 23 && min >= 0 && min <= 59 && sec >= 0 && sec <= 59
}

///|
/// Howard Hinnant's days-from-civil: days since 1970-01-01.
fn days_from_civil(year : Int32, month : Int32, day : Int32) -> Int64 {
  let y = (if month <= 2 { year - 1 } else { year }).to_int64()
  let era = (if y >= 0L { y } else { y - 399L }) / 400L
  let yoe = y - era * 400L
  let m = month.to_int64()
  let d = day.to_int64()
  let doy = (153L * (if m > 2L { m - 3L } else { m + 9L }) + 2L) / 5L + d - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
/// Inverse of `days_from_civil` (Hinnant): `(year, month, day)` for a
/// days-since-epoch count.
fn civil_from_days(z_in : Int64) -> (Int32, Int32, Int32) {
  let z = z_in + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = (z - era * 146097L).to_int() // [0, 146096]
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe.to_int64() + era * 400L
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = if mp < 10 { mp + 3 } else { mp - 9 }
  let year = if m <= 2 { y + 1L } else { y }
  (year.to_int(), m.to_int(), d.to_int())
}

///|
fn parse_2_digits_bytes(data : Bytes, off : Int32) -> Int32 {
  let c0 = data[off].to_int()
  let c1 = data[off + 1].to_int()
  if c0 < 48 || c0 > 57 || c1 < 48 || c1 > 57 {
    return -1
  }
  (c0 - 48) * 10 + (c1 - 48)
}

///|
fn validate_and_to_unix(
  year : Int32,
  month : Int32,
  day : Int32,
  hour : Int32,
  min : Int32,
  sec : Int32,
  off : Int32,
) -> Int64 raise Asn1Error {
  if month < 1 || month > 12 {
    raise asn1_error_msg(InvalidTime, off, "month out of range")
  }
  let dim = days_in_month(year, month)
  if day < 1 || day > dim {
    raise asn1_error_msg(InvalidTime, off, "day out of range")
  }
  if !is_valid_hms(hour, min, sec) {
    raise asn1_error_msg(InvalidTime, off, "time component out of range")
  }
  let days = days_from_civil(year, month, day)
  days * 86400L +
  hour.to_int64() * 3600L +
  min.to_int64() * 60L +
  sec.to_int64()
}

///|
/// Parse RFC 5280 UTCTime (`YYMMDDHHMMSSZ`) from a byte slice to Unix
/// seconds.
pub fn parse_utc_time_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
) -> Int64 raise Asn1Error {
  if len != 13 {
    raise asn1_error_msg(
      InvalidTime,
      start,
      "UTCTime must be 13 bytes (YYMMDDHHMMSSZ)",
    )
  }
  if data[start + 12].to_int() != 90 {
    raise asn1_error_msg(InvalidTime, start + 12, "UTCTime must end with 'Z'")
  }
  let yy = parse_2_digits_bytes(data, start)
  let mm = parse_2_digits_bytes(data, start + 2)
  let dd = parse_2_digits_bytes(data, start + 4)
  let hh = parse_2_digits_bytes(data, start + 6)
  let mi = parse_2_digits_bytes(data, start + 8)
  let ss = parse_2_digits_bytes(data, start + 10)
  if yy < 0 || mm < 0 || dd < 0 || hh < 0 || mi < 0 || ss < 0 {
    raise asn1_error_msg(InvalidTime, start, "non-digit in UTCTime")
  }
  validate_and_to_unix(utc_time_expand_year(yy), mm, dd, hh, mi, ss, start)
}

///|
/// Parse RFC 5280 GeneralizedTime (`YYYYMMDDHHMMSSZ`) from a byte slice
/// to Unix seconds.
pub fn parse_generalized_time_slice(
  data : Bytes,
  start : Int32,
  len : Int32,
) -> Int64 raise Asn1Error {
  if len != 15 {
    raise asn1_error_msg(
      InvalidTime,
      start,
      "GeneralizedTime must be 15 bytes (YYYYMMDDHHMMSSZ)",
    )
  }
  if data[start + 14].to_int() != 90 {
    raise asn1_error_msg(
      InvalidTime,
      start + 14,
      "GeneralizedTime must end with 'Z'",
    )
  }
  let cc = parse_2_digits_bytes(data, start)
  let yy = parse_2_digits_bytes(data, start + 2)
  let mm = parse_2_digits_bytes(data, start + 4)
  let dd = parse_2_digits_bytes(data, start + 6)
  let hh = parse_2_digits_bytes(data, start + 8)
  let mi = parse_2_digits_bytes(data, start + 10)
  let ss = parse_2_digits_bytes(data, start + 12)
  if cc < 0 || yy < 0 || mm < 0 || dd < 0 || hh < 0 || mi < 0 || ss < 0 {
    raise asn1_error_msg(InvalidTime, start, "non-digit in GeneralizedTime")
  }
  validate_and_to_unix(cc * 100 + yy, mm, dd, hh, mi, ss, start)
}

///|
/// Format Unix seconds as RFC 5280 UTCTime (`YYMMDDHHMMSSZ`); valid for
/// years 1950..2049.
pub fn format_utc_time(unix_sec : Int64) -> String {
  let mut days = unix_sec / 86400L
  let mut rem = unix_sec - days * 86400L
  if rem < 0L {
    days -= 1L
    rem += 86400L
  }
  let (year, month, day) = civil_from_days(days)
  let hour = (rem / 3600L).to_int()
  let min = (rem / 60L % 60L).to_int()
  let sec = (rem % 60L).to_int()
  let yy = year % 100
  "\{pad2(yy)}\{pad2(month)}\{pad2(day)}\{pad2(hour)}\{pad2(min)}\{pad2(sec)}Z"
}

///|
/// Format Unix seconds as RFC 5280 GeneralizedTime (`YYYYMMDDHHMMSSZ`).
pub fn format_generalized_time(unix_sec : Int64) -> String {
  let mut days = unix_sec / 86400L
  let mut rem = unix_sec - days * 86400L
  if rem < 0L {
    days -= 1L
    rem += 86400L
  }
  let (year, month, day) = civil_from_days(days)
  let hour = (rem / 3600L).to_int()
  let min = (rem / 60L % 60L).to_int()
  let sec = (rem % 60L).to_int()
  "\{year}\{pad2(month)}\{pad2(day)}\{pad2(hour)}\{pad2(min)}\{pad2(sec)}Z"
}

///|
fn pad2(n : Int32) -> String {
  if n >= 0 && n < 10 {
    "0\{n}"
  } else {
    "\{n}"
  }
}
