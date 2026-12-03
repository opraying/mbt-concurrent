///|
// RFC 3492 Punycode and shared UTS #46 tests for Data/idna.mbt. Expected
// values were generated with Node v26 (`punycode.encode`,
// `url.domainToASCII`).

///|
/// RFC 3492 section 7.1 sample strings (A)-(S) with their encodings (the
/// RFC's mixed-case annotations are lower-cased, as encoders emit them), plus
/// a supplementary-plane code point and the empty string.
let idna_rfc3492_samples : Array[(String, String, String)] = [
  ("A", "ليهمابتكلموشعربي؟", "egbpdaj6bu4bxfgehfvwxn"),
  ("B", "他们为什么不说中文", "ihqwcrb4cv8a8dqg056pqjye"),
  ("C", "他們爲什麽不說中文", "ihqwctvzc91f659drss3x8bo0yb"),
  ("D", "Pročprostěnemluvíčesky", "Proprostnemluvesky-uyb24dma41a"),
  (
    "E", "למההםפשוטלאמדבריםעברית", "4dbcagdahymbxekheh6e0a7fei0b",
  ),
  (
    "F", "यहल\u{94B}गह\u{93F}न\u{94D}द\u{940}क\u{94D}य\u{94B}\u{902}नह\u{940}\u{902}ब\u{94B}लसकत\u{947}ह\u{948}\u{902}",
    "i1baa7eci9glrd9b2ae1bj0hfcgg6iyaf8o0a1dig0cd",
  ),
  (
    "G", "なぜみんな日本語を話してくれないのか", "n8jok5ay5dzabd5bym9f0cm5685rrjetr6pdxa",
  ),
  (
    "H", "세계의모든사람들이한국어를이해한다면얼마나좋을까",
    "989aomsvi5e83db1d2a355cv1e0vak1dwrv93d5xbh15a0dt30a5jpsd879ccm6fea98c",
  ),
  (
    "I", "почемужеонинеговорятпорусски", "b1abfaaepdrnnbgefbadotcwatmq2g4l",
  ),
  (
    "J", "PorquénopuedensimplementehablarenEspañol", "PorqunopuedensimplementehablarenEspaol-fmd56a",
  ),
  (
    "K", "TạisaohọkhôngthểchỉnóitiếngViệt", "TisaohkhngthchnitingVit-kjcr8268qyxafd2f1b9g",
  ),
  ("L", "3年B組金八先生", "3B-ww4c5e180e575a65lsy2b"),
  (
    "M", "安室奈美恵-with-SUPER-MONKEYS", "-with-SUPER-MONKEYS-pc58ag80a8qai00g7n9n",
  ),
  (
    "N", "Hello-Another-Way-それぞれの場所", "Hello-Another-Way--fc4qua05auwb3674vfr0b",
  ),
  ("O", "ひとつ屋根の下2", "2-u9tlzr9756bt3uc0v"),
  ("P", "MajiでKoiする5秒前", "MajiKoi5-783gue6qz075azm5e"),
  ("Q", "パフィーdeルンバ", "de-jg4avhby1noc0d"),
  ("R", "そのスピードで", "d9juau41awczczp"),
  ("S", "-> $1.00 <-", "-> $1.00 <--"),
  ("emoji", "💩", "ls8h"),
  ("empty", "", ""),
]

///|
test "punycode_encode: RFC 3492 section 7.1 samples" {
  for sample in idna_rfc3492_samples {
    let (name, decoded, encoded) = sample
    assert_eq(@Data.punycode_encode(decoded), Some(encoded), msg=name)
  }
}

///|
test "punycode_decode: RFC 3492 section 7.1 samples" {
  for sample in idna_rfc3492_samples {
    let (name, decoded, encoded) = sample
    assert_eq(@Data.punycode_decode(encoded), Some(decoded), msg=name)
  }
}

///|
test "punycode_decode: digits are case-insensitive (RFC mixed-case annotation)" {
  // (I) Russian as printed in RFC 3492, with its mixed-case annotation
  assert_eq(
    @Data.punycode_decode("b1abfaaepdrnnbgefbaDotcwatmq2g4l"),
    @Data.punycode_decode("b1abfaaepdrnnbgefbadotcwatmq2g4l"),
  )
  assert_eq(@Data.punycode_decode("BCHER-KVA"), Some("BüCHER"))
  assert_eq(@Data.punycode_decode("bcher-kva"), Some("bücher"))
}

///|
test "punycode_decode: malformed input" {
  // invalid digit, truncated sequence, overflow, non-ASCII basic code point
  assert_eq(@Data.punycode_decode("a!"), None)
  assert_eq(@Data.punycode_decode("-abc"), None)
  assert_eq(@Data.punycode_decode("kva-"), Some("kva"))
  assert_eq(@Data.punycode_decode("bcher-kv"), None)
  assert_eq(@Data.punycode_decode("99999999999999"), None)
  assert_eq(@Data.punycode_decode("ü-kva"), None)
  // the first non-basic code point is U+0080
  assert_eq(@Data.punycode_decode("a"), Some("\u{80}"))
}

///|
test "punycode round trip" {
  for
    s in [
      "bücher", "münchen", "例え", "ß", "ς", "😀😀x", "a-b-ü-c", "Ελλάδα",
    ] {
    let enc = @Data.punycode_encode(s).unwrap()
    assert_eq(@Data.punycode_decode(enc), Some(s), msg=s)
  }
}

///|
test "idna_to_ascii has no ASCII shortcut: xn-- labels are verified" {
  assert_eq(@Data.idna_to_ascii("XN--ZCA.Example"), Some("xn--zca.example"))
  assert_eq(@Data.idna_to_ascii("Example.COM"), Some("example.com"))
  assert_eq(@Data.idna_to_ascii("xn--a"), None)
  assert_eq(@Data.idna_to_ascii("xn--zca.xn--a"), None)
  // decodes to ASCII only
  assert_eq(@Data.idna_to_ascii("xn--abc-"), None)
  // a non-NFC decoded label is rejected
  let not_nfc = @Data.punycode_encode("e\u{301}").unwrap()
  assert_eq(@Data.idna_to_ascii("xn--" + not_nfc), None)
}

///|
test "idna_to_ascii maps, normalises and keeps empty labels" {
  assert_eq(@Data.idna_to_ascii("Bücher.DE"), Some("xn--bcher-kva.de"))
  // e + COMBINING ACUTE ACCENT is composed to U+00E9 before encoding
  assert_eq(
    @Data.idna_to_ascii("cafe\u{301}.fr"),
    @Data.idna_to_ascii("café.fr"),
  )
  assert_eq(@Data.idna_to_ascii("café.fr"), Some("xn--caf-dma.fr"))
  assert_eq(@Data.idna_to_ascii("a。b．c｡"), Some("a.b.c."))
  assert_eq(@Data.idna_to_ascii("a..ü"), Some("a..xn--tda"))
  assert_eq(@Data.idna_to_ascii(""), Some(""))
  assert_eq(@Data.idna_to_ascii("a\u{E000}"), None)
  // underscores and other ASCII punctuation are valid without STD3 rules
  assert_eq(@Data.idna_to_ascii("_sip._tcp.ü"), Some("_sip._tcp.xn--tda"))
}

///|
test "idna_to_ascii check_bidi covers every label of a Bidi domain" {
  // "1.א": the LTR-less label "1" fails the Bidi Rule only when the
  // whole domain is checked
  assert_eq(@Data.idna_to_ascii("1.\u{5D0}"), Some("1.xn--4db"))
  assert_eq(@Data.idna_to_ascii("1.\u{5D0}", check_bidi=true), None)
  // a label mixing R and L fails either way
  assert_eq(@Data.idna_to_ascii("\u{5D0}a.com"), None)
}
