/// RFC 8949 Appendix A official test vectors (83 vectors)

///|
fn hex_nibble(c : Int32) -> Int32 {
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 97 && c <= 102 {
    c - 97 + 10
  } else if c >= 65 && c <= 70 {
    c - 65 + 10
  } else {
    abort("invalid hex char")
  }
}

///|
fn hex_to_bytes(hex : String) -> Bytes {
  let b = @utf8.encode(hex)
  let buf = Buffer()
  let mut i = 0
  while i + 1 < b.length() {
    let hi = hex_nibble(b[i].to_int())
    let lo = hex_nibble(b[i + 1].to_int())
    buf.write_byte(((hi << 4) | lo).to_byte())
    i += 2
  }
  buf.to_bytes()
}

///|
fn nibble_to_hex(n : Int32) -> Byte {
  if n < 10 {
    (48 + n).to_byte()
  } else {
    (97 + n - 10).to_byte()
  }
}

///|
fn bytes_to_hex(b : Bytes) -> String {
  let buf = Buffer()
  let mut i = 0
  while i < b.length() {
    let v = b[i].to_int()
    buf.write_byte(nibble_to_hex((v >> 4) & 15))
    buf.write_byte(nibble_to_hex(v & 15))
    i += 1
  }
  @utf8.decode_lossy(buf.to_bytes()[:])
}

///|
fn assert_vec_roundtrip(hex : String, expected : @Cbor.CborValue) -> Unit raise {
  let raw = hex_to_bytes(hex)
  let decoded = @Cbor.decode_default(raw) catch {
    e => abort("decode failed for \{hex}: \{e.message()}")
  }
  if !@Cbor.cbor_equals(decoded, expected) {
    fail(
      "decode mismatch for \{hex}: got \{@Cbor.to_diagnostic(decoded)}, " +
      "want \{@Cbor.to_diagnostic(expected)}",
    )
  }
  let reencoded = @Cbor.encode_default(expected) catch {
    e => abort("encode failed for \{hex}: \{e.message()}")
  }
  assert_eq(bytes_to_hex(reencoded), hex)
}

///|
fn assert_vec_decode_only(
  hex : String,
  expected : @Cbor.CborValue,
) -> Unit raise {
  let raw = hex_to_bytes(hex)
  let decoded = @Cbor.decode_default(raw) catch {
    e => abort("decode failed for \{hex}: \{e.message()}")
  }
  if !@Cbor.cbor_equals(decoded, expected) {
    fail(
      "decode mismatch for \{hex}: got \{@Cbor.to_diagnostic(decoded)}, " +
      "want \{@Cbor.to_diagnostic(expected)}",
    )
  }
}

///|
fn assert_vec_diag(
  hex : String,
  expected_diag : String,
  roundtrip : Bool,
) -> Unit raise {
  let raw = hex_to_bytes(hex)
  let decoded = @Cbor.decode_default(raw) catch {
    e => abort("decode failed for \{hex}: \{e.message()}")
  }
  assert_eq(@Cbor.to_diagnostic(decoded), expected_diag)
  if roundtrip {
    let reencoded = @Cbor.encode_default(decoded) catch {
      e => abort("re-encode failed for \{hex}: \{e.message()}")
    }
    assert_eq(bytes_to_hex(reencoded), hex)
  }
}

///|
test "appendix_a_01_uint_0" {
  assert_vec_roundtrip("00", @Cbor.CborValue::Unsigned(0UL))
}

///|
test "appendix_a_02_uint_1" {
  assert_vec_roundtrip("01", @Cbor.CborValue::Unsigned(1UL))
}

///|
test "appendix_a_03_uint_10" {
  assert_vec_roundtrip("0a", @Cbor.CborValue::Unsigned(10UL))
}

///|
test "appendix_a_04_uint_23" {
  assert_vec_roundtrip("17", @Cbor.CborValue::Unsigned(23UL))
}

///|
test "appendix_a_05_uint_24" {
  assert_vec_roundtrip("1818", @Cbor.CborValue::Unsigned(24UL))
}

///|
test "appendix_a_06_uint_25" {
  assert_vec_roundtrip("1819", @Cbor.CborValue::Unsigned(25UL))
}

///|
test "appendix_a_07_uint_100" {
  assert_vec_roundtrip("1864", @Cbor.CborValue::Unsigned(100UL))
}

///|
test "appendix_a_08_uint_1000" {
  assert_vec_roundtrip("1903e8", @Cbor.CborValue::Unsigned(1000UL))
}

///|
test "appendix_a_09_uint_1000000" {
  assert_vec_roundtrip("1a000f4240", @Cbor.CborValue::Unsigned(1000000UL))
}

///|
test "appendix_a_10_uint_1000000000000" {
  assert_vec_roundtrip(
    "1b000000e8d4a51000",
    @Cbor.CborValue::Unsigned(1000000000000UL),
  )
}

///|
test "appendix_a_11_uint_max_u64" {
  assert_vec_roundtrip(
    "1bffffffffffffffff",
    @Cbor.CborValue::Unsigned(18446744073709551615UL),
  )
}

///|
test "appendix_a_12_tag2_bignum_2pow64" {
  assert_vec_roundtrip(
    "c249010000000000000000",
    @Cbor.CborValue::Tag(
      2UL,
      @Cbor.CborValue::Bytes(hex_to_bytes("010000000000000000")),
    ),
  )
}

///|
test "appendix_a_13_negint_min_minus_2pow64" {
  assert_vec_roundtrip(
    "3bffffffffffffffff",
    @Cbor.CborValue::Negative(18446744073709551615UL),
  )
}

///|
test "appendix_a_14_tag3_neg_bignum_minus_2pow64_minus_1" {
  assert_vec_roundtrip(
    "c349010000000000000000",
    @Cbor.CborValue::Tag(
      3UL,
      @Cbor.CborValue::Bytes(hex_to_bytes("010000000000000000")),
    ),
  )
}

///|
test "appendix_a_15_negint_minus_1" {
  assert_vec_roundtrip("20", @Cbor.CborValue::Negative(0UL))
}

///|
test "appendix_a_16_negint_minus_10" {
  assert_vec_roundtrip("29", @Cbor.CborValue::Negative(9UL))
}

///|
test "appendix_a_17_negint_minus_100" {
  assert_vec_roundtrip("3863", @Cbor.CborValue::Negative(99UL))
}

///|
test "appendix_a_18_negint_minus_1000" {
  assert_vec_roundtrip("3903e7", @Cbor.CborValue::Negative(999UL))
}

///|
test "appendix_a_19_float16_pos_zero" {
  assert_vec_roundtrip("f90000", @Cbor.CborValue::Float(0.0))
}

///|
test "appendix_a_20_float16_neg_zero" {
  assert_vec_roundtrip(
    "f98000",
    @Cbor.CborValue::Float(0x8000000000000000L.reinterpret_as_double()),
  )
}

///|
test "appendix_a_21_float16_1_0" {
  assert_vec_roundtrip("f93c00", @Cbor.CborValue::Float(1.0))
}

///|
test "appendix_a_22_float64_1_1" {
  assert_vec_roundtrip("fb3ff199999999999a", @Cbor.CborValue::Float(1.1))
}

///|
test "appendix_a_23_float16_1_5" {
  assert_vec_roundtrip("f93e00", @Cbor.CborValue::Float(1.5))
}

///|
test "appendix_a_24_float16_65504_0" {
  assert_vec_roundtrip("f97bff", @Cbor.CborValue::Float(65504.0))
}

///|
test "appendix_a_25_float32_100000_0" {
  assert_vec_roundtrip("fa47c35000", @Cbor.CborValue::Float(100000.0))
}

///|
test "appendix_a_26_float32_max" {
  assert_vec_roundtrip(
    "fa7f7fffff",
    @Cbor.CborValue::Float(3.4028234663852886e+38),
  )
}

///|
test "appendix_a_27_float64_1e300" {
  assert_vec_roundtrip("fb7e37e43c8800759c", @Cbor.CborValue::Float(1.0e+300))
}

///|
test "appendix_a_28_float16_min_subnormal" {
  assert_vec_roundtrip("f90001", @Cbor.CborValue::Float(5.960464477539063e-08))
}

///|
test "appendix_a_29_float16_min_normal" {
  assert_vec_roundtrip("f90400", @Cbor.CborValue::Float(6.103515625e-05))
}

///|
test "appendix_a_30_float16_neg_4_0" {
  assert_vec_roundtrip("f9c400", @Cbor.CborValue::Float(-4.0))
}

///|
test "appendix_a_31_float64_neg_4_1" {
  assert_vec_roundtrip("fbc010666666666666", @Cbor.CborValue::Float(-4.1))
}

///|
test "appendix_a_32_float16_pos_inf" {
  assert_vec_diag("f97c00", "Infinity", true)
}

///|
test "appendix_a_33_float16_nan" {
  assert_vec_diag("f97e00", "NaN", true)
}

///|
test "appendix_a_34_float16_neg_inf" {
  assert_vec_diag("f9fc00", "-Infinity", true)
}

///|
test "appendix_a_35_float32_pos_inf" {
  assert_vec_diag("fa7f800000", "Infinity", false)
}

///|
test "appendix_a_36_float32_nan" {
  assert_vec_diag("fa7fc00000", "NaN", false)
}

///|
test "appendix_a_37_float32_neg_inf" {
  assert_vec_diag("faff800000", "-Infinity", false)
}

///|
test "appendix_a_38_float64_pos_inf" {
  assert_vec_diag("fb7ff0000000000000", "Infinity", false)
}

///|
test "appendix_a_39_float64_nan" {
  assert_vec_diag("fb7ff8000000000000", "NaN", false)
}

///|
test "appendix_a_40_float64_neg_inf" {
  assert_vec_diag("fbfff0000000000000", "-Infinity", false)
}

///|
test "appendix_a_41_simple_false" {
  assert_vec_roundtrip("f4", @Cbor.CborValue::Bool(false))
}

///|
test "appendix_a_42_simple_true" {
  assert_vec_roundtrip("f5", @Cbor.CborValue::Bool(true))
}

///|
test "appendix_a_43_simple_null" {
  assert_vec_roundtrip("f6", @Cbor.CborValue::Null)
}

///|
test "appendix_a_44_simple_undefined" {
  assert_vec_roundtrip("f7", @Cbor.CborValue::Undefined)
}

///|
test "appendix_a_45_simple_16" {
  assert_vec_roundtrip("f0", @Cbor.CborValue::Simple(16))
}

///|
test "appendix_a_46_simple_24_invalid_or_rfc_note" {
  assert_vec_roundtrip("f820", @Cbor.CborValue::Simple(32))
}

///|
test "appendix_a_47_simple_255" {
  assert_vec_roundtrip("f8ff", @Cbor.CborValue::Simple(255))
}

///|
test "appendix_a_48_tag0_datetime_str" {
  assert_vec_roundtrip(
    "c074323031332d30332d32315432303a30343a30305a",
    @Cbor.CborValue::Tag(0UL, @Cbor.CborValue::Text("2013-03-21T20:04:00Z")),
  )
}

///|
test "appendix_a_49_tag1_epoch_int" {
  assert_vec_roundtrip(
    "c11a514b67b0",
    @Cbor.CborValue::Tag(1UL, @Cbor.CborValue::Unsigned(1363896240UL)),
  )
}

///|
test "appendix_a_50_tag1_epoch_float" {
  assert_vec_roundtrip(
    "c1fb41d452d9ec200000",
    @Cbor.CborValue::Tag(1UL, @Cbor.CborValue::Float(1363896240.5)),
  )
}

///|
test "appendix_a_51_tag23_base16_hint" {
  assert_vec_roundtrip(
    "d74401020304",
    @Cbor.CborValue::Tag(23UL, @Cbor.CborValue::Bytes(hex_to_bytes("01020304"))),
  )
}

///|
test "appendix_a_52_tag24_embedded_cbor" {
  assert_vec_roundtrip(
    "d818456449455446",
    @Cbor.CborValue::Tag(
      24UL,
      @Cbor.CborValue::Bytes(hex_to_bytes("6449455446")),
    ),
  )
}

///|
test "appendix_a_53_tag32_uri" {
  assert_vec_roundtrip(
    "d82076687474703a2f2f7777772e6578616d706c652e636f6d",
    @Cbor.CborValue::Tag(32UL, @Cbor.CborValue::Text("http://www.example.com")),
  )
}

///|
test "appendix_a_54_bytes_empty" {
  assert_vec_roundtrip("40", @Cbor.CborValue::Bytes(Bytes::make(0, b'\x00')))
}

///|
test "appendix_a_55_bytes_01020304" {
  assert_vec_roundtrip(
    "4401020304",
    @Cbor.CborValue::Bytes(hex_to_bytes("01020304")),
  )
}

///|
test "appendix_a_56_text_empty" {
  assert_vec_roundtrip("60", @Cbor.CborValue::Text(""))
}

///|
test "appendix_a_57_text_a" {
  assert_vec_roundtrip("6161", @Cbor.CborValue::Text("a"))
}

///|
test "appendix_a_58_text_ietf" {
  assert_vec_roundtrip("6449455446", @Cbor.CborValue::Text("IETF"))
}

///|
test "appendix_a_59_text_quote_backslash" {
  assert_vec_roundtrip("62225c", @Cbor.CborValue::Text("\"\\"))
}

///|
test "appendix_a_60_text_utf8_umlaut" {
  assert_vec_roundtrip("62c3bc", @Cbor.CborValue::Text("ü"))
}

///|
test "appendix_a_61_text_utf8_cjk_water" {
  assert_vec_roundtrip("63e6b0b4", @Cbor.CborValue::Text("水"))
}

///|
test "appendix_a_62_text_utf8_4byte_astral" {
  assert_vec_roundtrip("64f0908591", @Cbor.CborValue::Text("𐅑"))
}

///|
test "appendix_a_63_array_empty" {
  assert_vec_roundtrip("80", @Cbor.CborValue::Array([]))
}

///|
test "appendix_a_64_array_1_2_3" {
  assert_vec_roundtrip(
    "83010203",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Unsigned(2UL),
      @Cbor.CborValue::Unsigned(3UL),
    ]),
  )
}

///|
test "appendix_a_65_array_nested" {
  assert_vec_roundtrip(
    "8301820203820405",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(2UL),
        @Cbor.CborValue::Unsigned(3UL),
      ]),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(4UL),
        @Cbor.CborValue::Unsigned(5UL),
      ]),
    ]),
  )
}

///|
test "appendix_a_66_array_25_items" {
  assert_vec_roundtrip(
    "98190102030405060708090a0b0c0d0e0f101112131415161718181819",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Unsigned(2UL),
      @Cbor.CborValue::Unsigned(3UL),
      @Cbor.CborValue::Unsigned(4UL),
      @Cbor.CborValue::Unsigned(5UL),
      @Cbor.CborValue::Unsigned(6UL),
      @Cbor.CborValue::Unsigned(7UL),
      @Cbor.CborValue::Unsigned(8UL),
      @Cbor.CborValue::Unsigned(9UL),
      @Cbor.CborValue::Unsigned(10UL),
      @Cbor.CborValue::Unsigned(11UL),
      @Cbor.CborValue::Unsigned(12UL),
      @Cbor.CborValue::Unsigned(13UL),
      @Cbor.CborValue::Unsigned(14UL),
      @Cbor.CborValue::Unsigned(15UL),
      @Cbor.CborValue::Unsigned(16UL),
      @Cbor.CborValue::Unsigned(17UL),
      @Cbor.CborValue::Unsigned(18UL),
      @Cbor.CborValue::Unsigned(19UL),
      @Cbor.CborValue::Unsigned(20UL),
      @Cbor.CborValue::Unsigned(21UL),
      @Cbor.CborValue::Unsigned(22UL),
      @Cbor.CborValue::Unsigned(23UL),
      @Cbor.CborValue::Unsigned(24UL),
      @Cbor.CborValue::Unsigned(25UL),
    ]),
  )
}

///|
test "appendix_a_67_map_empty" {
  assert_vec_roundtrip("a0", @Cbor.CborValue::Map([]))
}

///|
test "appendix_a_68_map_int_keys" {
  assert_vec_roundtrip(
    "a201020304",
    @Cbor.CborValue::Map([
      (@Cbor.CborValue::Unsigned(1UL), @Cbor.CborValue::Unsigned(2UL)),
      (@Cbor.CborValue::Unsigned(3UL), @Cbor.CborValue::Unsigned(4UL)),
    ]),
  )
}

///|
test "appendix_a_69_map_str_keys_nested" {
  assert_vec_roundtrip(
    "a26161016162820203",
    @Cbor.CborValue::Map([
      (@Cbor.CborValue::Text("a"), @Cbor.CborValue::Unsigned(1UL)),
      (
        @Cbor.CborValue::Text("b"),
        @Cbor.CborValue::Array([
          @Cbor.CborValue::Unsigned(2UL),
          @Cbor.CborValue::Unsigned(3UL),
        ]),
      ),
    ]),
  )
}

///|
test "appendix_a_70_array_with_map" {
  assert_vec_roundtrip(
    "826161a161626163",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Text("a"),
      @Cbor.CborValue::Map([
        (@Cbor.CborValue::Text("b"), @Cbor.CborValue::Text("c")),
      ]),
    ]),
  )
}

///|
test "appendix_a_71_map_5_entries" {
  assert_vec_roundtrip(
    "a56161614161626142616361436164614461656145",
    @Cbor.CborValue::Map([
      (@Cbor.CborValue::Text("a"), @Cbor.CborValue::Text("A")),
      (@Cbor.CborValue::Text("b"), @Cbor.CborValue::Text("B")),
      (@Cbor.CborValue::Text("c"), @Cbor.CborValue::Text("C")),
      (@Cbor.CborValue::Text("d"), @Cbor.CborValue::Text("D")),
      (@Cbor.CborValue::Text("e"), @Cbor.CborValue::Text("E")),
    ]),
  )
}

///|
test "appendix_a_72_indef_bytes" {
  assert_vec_decode_only(
    "5f42010243030405ff",
    @Cbor.CborValue::Bytes(hex_to_bytes("0102030405")),
  )
}

///|
test "appendix_a_73_indef_text_streaming" {
  assert_vec_decode_only(
    "7f657374726561646d696e67ff",
    @Cbor.CborValue::Text("streaming"),
  )
}

///|
test "appendix_a_74_indef_array_empty" {
  assert_vec_decode_only("9fff", @Cbor.CborValue::Array([]))
}

///|
test "appendix_a_75_indef_array_nested_both" {
  assert_vec_decode_only(
    "9f018202039f0405ffff",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(2UL),
        @Cbor.CborValue::Unsigned(3UL),
      ]),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(4UL),
        @Cbor.CborValue::Unsigned(5UL),
      ]),
    ]),
  )
}

///|
test "appendix_a_76_indef_array_outer_only" {
  assert_vec_decode_only(
    "9f01820203820405ff",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(2UL),
        @Cbor.CborValue::Unsigned(3UL),
      ]),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(4UL),
        @Cbor.CborValue::Unsigned(5UL),
      ]),
    ]),
  )
}

///|
test "appendix_a_77_indef_array_inner_last" {
  assert_vec_decode_only(
    "83018202039f0405ff",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(2UL),
        @Cbor.CborValue::Unsigned(3UL),
      ]),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(4UL),
        @Cbor.CborValue::Unsigned(5UL),
      ]),
    ]),
  )
}

///|
test "appendix_a_78_indef_array_inner_middle" {
  assert_vec_decode_only(
    "83019f0203ff820405",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(2UL),
        @Cbor.CborValue::Unsigned(3UL),
      ]),
      @Cbor.CborValue::Array([
        @Cbor.CborValue::Unsigned(4UL),
        @Cbor.CborValue::Unsigned(5UL),
      ]),
    ]),
  )
}

///|
test "appendix_a_79_indef_array_25_items" {
  assert_vec_decode_only(
    "9f0102030405060708090a0b0c0d0e0f101112131415161718181819ff",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Unsigned(1UL),
      @Cbor.CborValue::Unsigned(2UL),
      @Cbor.CborValue::Unsigned(3UL),
      @Cbor.CborValue::Unsigned(4UL),
      @Cbor.CborValue::Unsigned(5UL),
      @Cbor.CborValue::Unsigned(6UL),
      @Cbor.CborValue::Unsigned(7UL),
      @Cbor.CborValue::Unsigned(8UL),
      @Cbor.CborValue::Unsigned(9UL),
      @Cbor.CborValue::Unsigned(10UL),
      @Cbor.CborValue::Unsigned(11UL),
      @Cbor.CborValue::Unsigned(12UL),
      @Cbor.CborValue::Unsigned(13UL),
      @Cbor.CborValue::Unsigned(14UL),
      @Cbor.CborValue::Unsigned(15UL),
      @Cbor.CborValue::Unsigned(16UL),
      @Cbor.CborValue::Unsigned(17UL),
      @Cbor.CborValue::Unsigned(18UL),
      @Cbor.CborValue::Unsigned(19UL),
      @Cbor.CborValue::Unsigned(20UL),
      @Cbor.CborValue::Unsigned(21UL),
      @Cbor.CborValue::Unsigned(22UL),
      @Cbor.CborValue::Unsigned(23UL),
      @Cbor.CborValue::Unsigned(24UL),
      @Cbor.CborValue::Unsigned(25UL),
    ]),
  )
}

///|
test "appendix_a_80_indef_map_nested" {
  assert_vec_decode_only(
    "bf61610161629f0203ffff",
    @Cbor.CborValue::Map([
      (@Cbor.CborValue::Text("a"), @Cbor.CborValue::Unsigned(1UL)),
      (
        @Cbor.CborValue::Text("b"),
        @Cbor.CborValue::Array([
          @Cbor.CborValue::Unsigned(2UL),
          @Cbor.CborValue::Unsigned(3UL),
        ]),
      ),
    ]),
  )
}

///|
test "appendix_a_81_array_with_indef_map" {
  assert_vec_decode_only(
    "826161bf61626163ff",
    @Cbor.CborValue::Array([
      @Cbor.CborValue::Text("a"),
      @Cbor.CborValue::Map([
        (@Cbor.CborValue::Text("b"), @Cbor.CborValue::Text("c")),
      ]),
    ]),
  )
}

///|
test "appendix_a_82_indef_map_fun_amt" {
  assert_vec_decode_only(
    "bf6346756ef563416d7421ff",
    @Cbor.CborValue::Map([
      (@Cbor.CborValue::Text("Fun"), @Cbor.CborValue::Bool(true)),
      (@Cbor.CborValue::Text("Amt"), @Cbor.CborValue::Negative(1UL)),
    ]),
  )
}

///|
test "appendix_a_83_indef_empty_bytes_and_text_1" {
  assert_vec_decode_only(
    "5fff",
    @Cbor.CborValue::Bytes(Bytes::make(0, b'\x00')),
  )
}

///|
test "appendix_a_83_indef_empty_bytes_and_text_2" {
  assert_vec_decode_only("7fff", @Cbor.CborValue::Text(""))
}

///|
test "appendix_a_83_indef_empty_bytes_and_text_3" {
  assert_vec_decode_only("bfff", @Cbor.CborValue::Map([]))
}
