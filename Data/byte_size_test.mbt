///|
fn[A : @debug.Debug] byte_size_must_pass(
  report : @Testing.CheckReport[A],
) -> Unit raise {
  if !report.is_passed() {
    fail(Show::to_string(report))
  }
}

///|
fn byte_size_from_string_fails(input : String) -> Bool {
  try {
    ignore(@Data.ByteSize::from_string(input))
    false
  } catch {
    _ => true
  }
}

///|
fn byte_size_from_string_opt(input : String) -> @Data.ByteSize? {
  Some(@Data.ByteSize::from_string(input)) catch {
    _ => None
  }
}

///|
let byte_size_test_max : Int64 = 9223372036854775807L

///|
test "ByteSize Effect-named unit constructors and the larger units" {
  assert_eq(@Data.ByteSize::kilobytes(3L), @Data.ByteSize::kb(3L))
  assert_eq(@Data.ByteSize::megabytes(2L), @Data.ByteSize::mb(2L))
  assert_eq(@Data.ByteSize::gigabytes(2L), @Data.ByteSize::gb(2L))
  assert_eq(@Data.ByteSize::terabytes(2L), @Data.ByteSize::tb(2L))
  assert_eq(@Data.ByteSize::kibibytes(3L), @Data.ByteSize::kib(3L))
  assert_eq(@Data.ByteSize::mebibytes(2L), @Data.ByteSize::mib(2L))
  assert_eq(@Data.ByteSize::gibibytes(2L), @Data.ByteSize::gib(2L))
  assert_eq(@Data.ByteSize::tebibytes(2L), @Data.ByteSize::tib(2L))
  assert_eq(@Data.ByteSize::pb(2L).to_bytes(), 2_000_000_000_000_000L)
  assert_eq(@Data.ByteSize::petabytes(2L), @Data.ByteSize::pb(2L))
  assert_eq(@Data.ByteSize::eb(9L).to_bytes(), 9_000_000_000_000_000_000L)
  assert_eq(@Data.ByteSize::exabytes(1L), @Data.ByteSize::eb(1L))
  assert_eq(@Data.ByteSize::pib(1L).to_bytes(), 1125899906842624L)
  assert_eq(@Data.ByteSize::pebibytes(3L), @Data.ByteSize::pib(3L))
  assert_eq(@Data.ByteSize::eib(7L).to_bytes(), 8070450532247928832L)
  assert_eq(@Data.ByteSize::exbibytes(7L), @Data.ByteSize::eib(7L))
  // Saturation and negative clamping are consistent with the smaller units.
  assert_eq(@Data.ByteSize::eb(10L).to_bytes(), byte_size_test_max)
  assert_eq(@Data.ByteSize::eib(8L).to_bytes(), byte_size_test_max)
  assert_eq(@Data.ByteSize::pb(-1L), @Data.ByteSize::zero())
  assert_eq(@Data.ByteSize::eib(-1L), @Data.ByteSize::zero())
  assert_eq(@Data.ByteSize::pib(1024L), @Data.ByteSize::eib(1L))
}

///|
test "ByteSizeUnit symbols, names and parsing" {
  assert_eq(@Data.ByteSizeUnit::KB.symbol(), "kB")
  assert_eq(@Data.ByteSizeUnit::KiB.symbol(), "KiB")
  assert_eq(@Data.ByteSizeUnit::QB.symbol(), "QB")
  assert_eq(@Data.ByteSizeUnit::B.name(), "byte")
  assert_eq(@Data.ByteSizeUnit::YiB.name(), "yobibyte")
  assert_eq("\{@Data.ByteSizeUnit::MiB}", "MiB")
  assert_true(@Data.ByteSizeUnit::EiB.is_binary())
  assert_false(@Data.ByteSizeUnit::EB.is_binary())
  assert_false(@Data.ByteSizeUnit::B.is_binary())
  assert_eq(@Data.ByteSizeUnit::from_string("kB"), Some(@Data.ByteSizeUnit::KB))
  assert_eq(
    @Data.ByteSizeUnit::from_string("mebibytes"),
    Some(@Data.ByteSizeUnit::MiB),
  )
  assert_eq(
    @Data.ByteSizeUnit::from_string("ronnabyte"),
    Some(@Data.ByteSizeUnit::RB),
  )
  assert_eq(
    @Data.ByteSizeUnit::from_string("bytes"),
    Some(@Data.ByteSizeUnit::B),
  )
  // Symbols are case-sensitive, names are lowercase only.
  assert_eq(@Data.ByteSizeUnit::from_string("kb"), None)
  assert_eq(@Data.ByteSizeUnit::from_string("KB"), None)
  assert_eq(@Data.ByteSizeUnit::from_string("Kilobyte"), None)
  assert_eq(@Data.ByteSizeUnit::from_string(""), None)
  assert_eq("\{@Data.ByteSizeSystem::Decimal}", "decimal")
  assert_eq("\{@Data.ByteSizeSystem::Binary}", "binary")
}

///|
test "ByteSize::from_string parses exactly and rejects everything else" {
  assert_eq(@Data.ByteSize::from_string("1.5 kB").to_bytes(), 1500L)
  assert_eq(@Data.ByteSize::from_string("2MiB").to_bytes(), 2097152L)
  assert_eq(@Data.ByteSize::from_string("10 kilobytes").to_bytes(), 10000L)
  assert_eq(@Data.ByteSize::from_string("1 byte").to_bytes(), 1L)
  assert_eq(@Data.ByteSize::from_string("0.5 KiB").to_bytes(), 512L)
  assert_eq(@Data.ByteSize::from_string("  7 EiB\n"), @Data.ByteSize::eib(7L))
  assert_eq(@Data.ByteSize::from_string("2.01 MB").to_bytes(), 2010000L)
  assert_eq(@Data.ByteSize::from_string("0.000001 MB").to_bytes(), 1L)
  assert_eq(@Data.ByteSize::from_string("007 B").to_bytes(), 7L)
  assert_eq(
    @Data.ByteSize::from_string("9223372036854775807 B").to_bytes(),
    byte_size_test_max,
  )
  // A zero quantity of an out-of-range unit is still exact.
  assert_eq(@Data.ByteSize::from_string("0 QB"), @Data.ByteSize::zero())
  assert_eq(
    @Data.ByteSize::from_string("0.0 yobibytes"),
    @Data.ByteSize::zero(),
  )
  for
    bad in [
      "", " ", "1", "512", "B", "-1 B", "+1 B", "1. B", ".5 kB", "1e3 B", "1 k B",
      "1 kb", "1 KB", "1 Kilobyte", "1 XB", "1 B extra", "1,5 kB", "0x10 B", "1 B2",
      // not an integral number of bytes
       "0.5 B", "1.0001 kB", "0.3 KiB",
      // beyond Int64
       "9223372036854775808 B", "1 ZB", "8 EiB", "10 EB", "0.001 QB", "1 yobibyte",
    ] {
    assert_true(byte_size_from_string_fails(bad), msg="should fail: " + bad)
  }
  let message = try {
    ignore(@Data.ByteSize::from_string("1 XB"))
    ""
  } catch {
    @Data.ByteSizeError::InvalidByteSize(_) as err => err.to_string()
  }
  assert_true(message.has_prefix("Invalid ByteSize: unsupported unit"))
  let integral = try {
    ignore(@Data.ByteSize::from_string("0.5 B"))
    ""
  } catch {
    @Data.ByteSizeError::InvalidByteSize(m) => m
  }
  assert_true(integral.contains("integral number of bytes"))
}

///|
test "ByteSize::parse stays lenient and understands the new units" {
  assert_eq(@Data.ByteSize::parse("1 PB"), Some(@Data.ByteSize::pb(1L)))
  assert_eq(@Data.ByteSize::parse("2 eib"), Some(@Data.ByteSize::eib(2L)))
  assert_eq(@Data.ByteSize::parse("3 EB"), Some(@Data.ByteSize::eb(3L)))
  assert_eq(@Data.ByteSize::parse("1.5 PiB"), Some(@Data.ByteSize::tib(1536L)))
  assert_eq(@Data.ByteSize::parse("3 kilobytes"), Some(@Data.ByteSize::kb(3L)))
  assert_eq(@Data.ByteSize::parse("1 Mebibyte"), Some(@Data.ByteSize::mib(1L)))
  assert_eq(@Data.ByteSize::parse("42 bytes"), Some(@Data.ByteSize::bytes(42L)))
  assert_eq(@Data.ByteSize::parse("42"), Some(@Data.ByteSize::bytes(42L)))
  // Units beyond Int64 saturate (like every other overflow in parse), zero stays zero.
  assert_eq(
    @Data.ByteSize::parse("1 ZB"),
    Some(@Data.ByteSize::bytes(byte_size_test_max)),
  )
  assert_eq(
    @Data.ByteSize::parse("0.5 yib"),
    Some(@Data.ByteSize::bytes(byte_size_test_max)),
  )
  assert_eq(@Data.ByteSize::parse("0 QB"), Some(@Data.ByteSize::zero()))
  assert_eq(
    @Data.ByteSize::parse("100 EiB"),
    Some(@Data.ByteSize::bytes(byte_size_test_max)),
  )
  assert_eq(@Data.ByteSize::parse("1 XB"), None)
  assert_eq(@Data.ByteSize::parse("1 kilo"), None)
}

///|
test "ByteSize::format precision, trailing zeros, systems and explicit units" {
  let kib15 = @Data.ByteSize::bytes(1536L)
  assert_eq(kib15.format(), "1.5 KiB")
  assert_eq(kib15.format_with(trailing_zeros=true), "1.50 KiB")
  assert_eq(kib15.format_with(precision=0), "2 KiB")
  assert_eq(kib15.format_with(precision=4, trailing_zeros=true), "1.5000 KiB")
  assert_eq(kib15.format_with(system=Decimal), "1.54 kB")
  assert_eq(kib15.format_with(system=Decimal, precision=3), "1.536 kB")
  assert_eq(@Data.ByteSize::bytes(1500L).format_with(system=Decimal), "1.5 kB")
  assert_eq(@Data.ByteSize::bytes(999L).format_with(system=Decimal), "999 B")
  assert_eq(@Data.ByteSize::zero().format_with(system=Decimal), "0 B")
  assert_eq(@Data.ByteSize::zero().format_with(trailing_zeros=true), "0 B")
  // Rounding that reaches the next unit moves up one unit.
  assert_eq(@Data.ByteSize::bytes(1048575L).format(), "1 MiB")
  assert_eq(@Data.ByteSize::bytes(999999L).format_with(system=Decimal), "1 MB")
  assert_eq(@Data.ByteSize::bytes(1023L).format(), "1023 B")
  // Round half up, exactly.
  assert_eq(@Data.ByteSize::bytes(1029L).format(), "1 KiB")
  assert_eq(@Data.ByteSize::bytes(1030L).format(), "1.01 KiB")
  assert_eq(@Data.ByteSize::bytes(1005L).format_with(system=Decimal), "1.01 kB")
  assert_eq(@Data.ByteSize::bytes(1004L).format_with(system=Decimal), "1 kB")
  // Explicit units, including the ones larger than any representable ByteSize.
  assert_eq(@Data.ByteSize::mib(1L).format_with(unit=KiB), "1024 KiB")
  assert_eq(@Data.ByteSize::mib(1L).format_with(unit=B), "1048576 B")
  assert_eq(@Data.ByteSize::bytes(1L).format_with(unit=KiB), "0 KiB")
  assert_eq(
    @Data.ByteSize::bytes(1L).format_with(unit=KiB, precision=4),
    "0.001 KiB",
  )
  assert_eq(
    @Data.ByteSize::bytes(1L).format_with(unit=KiB, precision=20),
    "0.0009765625 KiB",
  )
  assert_eq(
    @Data.ByteSize::gb(1L).format_with(unit=ZB, precision=20),
    "0.000000000001 ZB",
  )
  assert_eq(
    @Data.ByteSize::zero().format_with(unit=MB, trailing_zeros=true),
    "0.00 MB",
  )
  // The whole Int64 range formats without overflow.
  let max = @Data.ByteSize::bytes(byte_size_test_max)
  assert_eq(max.format(), "8 EiB")
  assert_eq(max.format_with(system=Decimal), "9.22 EB")
  assert_eq(max.format_with(unit=B), "9223372036854775807 B")
  assert_eq(max.format_with(precision=5), "8 EiB")
  assert_eq(@Data.ByteSize::eb(1L).format_with(system=Decimal), "1 EB")
  assert_eq(@Data.ByteSize::pib(3L).format(), "3 PiB")
  // Precision is clamped to 0..=20.
  assert_eq(kib15.format_with(precision=-3), kib15.format_with(precision=0))
  assert_eq(
    @Data.ByteSize::bytes(1L).format_with(unit=KiB, precision=99),
    "0.0009765625 KiB",
  )
  assert_eq("\{kib15}", "1.5 KiB")
}

///|
test "ByteSize conversions: to_number, to_unit, to_big_int" {
  assert_eq(@Data.ByteSize::bytes(1024L).to_number(), Some(1024.0))
  assert_eq(
    @Data.ByteSize::bytes(9007199254740991L).to_number(),
    Some(9007199254740991.0),
  )
  assert_eq(@Data.ByteSize::bytes(9007199254740992L).to_number(), None)
  assert_eq(@Data.ByteSize::bytes(byte_size_test_max).to_number(), None)
  assert_eq(@Data.ByteSize::kib(1L).to_unit(KiB), 1.0)
  assert_eq(@Data.ByteSize::bytes(1500L).to_unit(KB), 1.5)
  assert_eq(@Data.ByteSize::bytes(512L).to_unit(KiB), 0.5)
  assert_eq(@Data.ByteSize::bytes(7L).to_unit(B), 7.0)
  assert_eq(@Data.ByteSize::eb(1L).to_unit(ZB), 0.001)
  assert_eq(@Data.ByteSize::eib(1L).to_unit(ZiB), 0.0009765625)
  assert_eq(@Data.ByteSize::zero().to_unit(QB), 0.0)
  assert_eq(@Data.ByteSize::kib(1L).to_big_int().to_string(), "1024")
  assert_eq(
    @Data.ByteSize::bytes(byte_size_test_max).to_big_int().to_string(),
    "9223372036854775807",
  )
}

///|
test "ByteSize comparisons, between, clamp and checked arithmetic" {
  let a = @Data.ByteSize::kib(1L)
  let b = @Data.ByteSize::bytes(512L)
  let max = @Data.ByteSize::bytes(byte_size_test_max)
  assert_true(a.equals(@Data.ByteSize::bytes(1024L)))
  assert_false(a.equals(b))
  assert_true(b.is_less_than(a))
  assert_false(a.is_less_than(a))
  assert_true(a.is_less_than_or_equal_to(a))
  assert_false(a.is_less_than_or_equal_to(b))
  assert_true(a.is_greater_than(b))
  assert_false(a.is_greater_than(a))
  assert_true(a.is_greater_than_or_equal_to(a))
  assert_false(b.is_greater_than_or_equal_to(a))
  assert_true(b.between(minimum=b, maximum=a))
  assert_true(a.between(minimum=b, maximum=a))
  assert_false(@Data.ByteSize::bytes(511L).between(minimum=b, maximum=a))
  assert_false(@Data.ByteSize::bytes(1025L).between(minimum=b, maximum=a))
  assert_false(a.between(minimum=a, maximum=b))
  assert_eq(@Data.ByteSize::bytes(1L).clamp(minimum=b, maximum=a), b)
  assert_eq(max.clamp(minimum=b, maximum=a), a)
  assert_eq(
    @Data.ByteSize::bytes(600L).clamp(minimum=b, maximum=a).to_bytes(),
    600L,
  )
  // sum is the Effect name of the (saturating) add.
  assert_eq(a.sum(b).to_bytes(), 1536L)
  assert_eq(max.sum(a), max)
  // subtract is checked, sub clamps.
  assert_eq(a.subtract(b), Some(b))
  assert_eq(a.subtract(a), Some(@Data.ByteSize::zero()))
  assert_eq(b.subtract(a), None)
  assert_eq(b.sub(a), @Data.ByteSize::zero())
  // times is checked, scale saturates.
  assert_eq(a.times(3L), Some(@Data.ByteSize::bytes(3072L)))
  assert_eq(a.times(0L), Some(@Data.ByteSize::zero()))
  assert_eq(
    @Data.ByteSize::zero().times(byte_size_test_max),
    Some(@Data.ByteSize::zero()),
  )
  assert_eq(a.times(-1L), None)
  assert_eq(max.times(2L), None)
  assert_eq(max.times(1L), Some(max))
  assert_eq(@Data.ByteSize::eib(1L).times(7L), Some(@Data.ByteSize::eib(7L)))
  assert_eq(@Data.ByteSize::eib(1L).times(8L), None)
  // divide truncates and rejects non-positive divisors.
  assert_eq(a.divide(3L), Some(@Data.ByteSize::bytes(341L)))
  assert_eq(a.divide(1L), Some(a))
  assert_eq(a.divide(2048L), Some(@Data.ByteSize::zero()))
  assert_eq(a.divide(0L), None)
  assert_eq(a.divide(-2L), None)
  // Hash agrees with Eq.
  assert_eq(Hash::hash(a), Hash::hash(@Data.ByteSize::bytes(1024L)))
}

///|
test "property: ByteSize exact format/from_string round trips" {
  let any_size = @Testing.Gen::frequency(
    [
      (3, @Testing.Gen::int64_between(0L, byte_size_test_max)),
      (2, @Testing.Gen::int64_between(0L, 5_000_000L)),
      (
        1,
        @Testing.Gen::int64_between(
          byte_size_test_max - 4096L,
          byte_size_test_max,
        ),
      ),
    ][:],
  ).map(@Data.ByteSize::bytes)
  // Formatting in bytes is always exact.
  byte_size_must_pass(
    @Testing.check(
      any_size,
      size => byte_size_from_string_opt(size.format_with(unit=B)) == Some(size),
      runs=300,
      seed=11UL,
    ),
  )
  // Decimal formatting with 18 fraction digits is exact for every Int64 byte count.
  byte_size_must_pass(
    @Testing.check(
      any_size,
      size => {
        let text = size.format_with(system=Decimal, precision=18)
        byte_size_from_string_opt(text) == Some(size) &&
        @Data.ByteSize::parse(size.format_with(unit=B)) == Some(size)
      },
      runs=300,
      seed=12UL,
    ),
  )
}

///|
test "property: ByteSize parse(format(x)) for whole unit multiples" {
  // n * 1024^k and n * 1000^k format without a fraction, so both parsers recover them.
  let gen = @Testing.Gen::zip3(
    @Testing.Gen::int64_between(0L, 1023L),
    @Testing.Gen::int_between(0, 6),
    @Testing.Gen::bool(),
  )
  byte_size_must_pass(
    @Testing.check_result(
      gen,
      case => {
        let (n, exponent, binary) = case
        let n = if binary { n } else { n % 1000L }
        let n = if exponent == 6 { n % 8L } else { n }
        let mut size = @Data.ByteSize::bytes(n)
        for _ in 0..<exponent {
          size = size.times(if binary { 1024L } else { 1000L }).unwrap()
        }
        let text = size.format_with(
          system=if binary { Binary } else { Decimal },
        )
        if @Data.ByteSize::parse(text) != Some(size) {
          Err("parse(" + text + ")")
        } else if byte_size_from_string_opt(text) != Some(size) {
          Err("from_string(" + text + ")")
        } else {
          Ok(())
        }
      },
      runs=400,
      seed=13UL,
    ),
  )
}

///|
test "property: ByteSize default format is within half a display unit" {
  // format() keeps 2 fraction digits, so parsing it back is off by at most 0.5% of the unit
  // (plus Double rounding of the lenient parser).
  byte_size_must_pass(
    @Testing.check(
      @Testing.Gen::int64_between(0L, 1_000_000_000_000_000L).map(
        @Data.ByteSize::bytes,
      ),
      size => {
        guard @Data.ByteSize::parse(size.format()) is Some(back) else {
          return false
        }
        let diff = if back > size { back.sub(size) } else { size.sub(back) }
        diff.to_bytes().to_double() <=
        size.to_bytes().to_double() * 0.0051 + 1.0
      },
      runs=300,
      seed=14UL,
    ),
  )
}

///|
test "property: ByteSize checked arithmetic laws" {
  let small = @Testing.Gen::int64_between(0L, 4_000_000_000_000_000_000L).map(
    @Data.ByteSize::bytes,
  )
  byte_size_must_pass(
    @Testing.check(
      small.zip(small),
      pair => {
        let (a, b) = pair
        a.sum(b).subtract(b) == Some(a) &&
        a.sum(b) == b.sum(a) &&
        a.sum(b).is_greater_than_or_equal_to(a) &&
        a.min(b).is_less_than_or_equal_to(a.max(b)) &&
        a.clamp(minimum=a.min(b), maximum=a.max(b)) == a &&
        a.between(minimum=a.min(b), maximum=a.max(b)) &&
        (a.subtract(b) is None) == a.is_less_than(b)
      },
      runs=300,
      seed=15UL,
    ),
  )
  byte_size_must_pass(
    @Testing.check(
      @Testing.Gen::int64_between(0L, 3_000_000_000L).zip(
        @Testing.Gen::int64_between(1L, 3_000_000_000L),
      ),
      pair => {
        let (n, m) = pair
        let size = @Data.ByteSize::bytes(n)
        size.times(m).bind(product => product.divide(m)) == Some(size) &&
        size.divide(m).map(q => q.to_bytes()) == Some(n / m)
      },
      runs=300,
      seed=16UL,
    ),
  )
}
