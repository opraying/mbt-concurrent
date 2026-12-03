///|
// IDNA (domain to ASCII, RFC 3492 Punycode) and empty-but-present
// query/fragment tests for Url. Expected values were generated with Node
// v26 (`punycode.encode`, `url.domainToASCII`, `new URL(...).href`).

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
    assert_eq(@Http.punycode_encode(decoded), Some(encoded), msg=name)
  }
}

///|
test "punycode_decode: RFC 3492 section 7.1 samples" {
  for sample in idna_rfc3492_samples {
    let (name, decoded, encoded) = sample
    assert_eq(@Http.punycode_decode(encoded), Some(decoded), msg=name)
  }
}

///|
test "punycode_decode: digits are case-insensitive (RFC mixed-case annotation)" {
  // (I) Russian as printed in RFC 3492, with its mixed-case annotation
  assert_eq(
    @Http.punycode_decode("b1abfaaepdrnnbgefbaDotcwatmq2g4l"),
    @Http.punycode_decode("b1abfaaepdrnnbgefbadotcwatmq2g4l"),
  )
  assert_eq(@Http.punycode_decode("BCHER-KVA"), Some("BüCHER"))
  assert_eq(@Http.punycode_decode("bcher-kva"), Some("bücher"))
}

///|
test "punycode_decode: malformed input" {
  // invalid digit, truncated sequence, overflow, non-ASCII basic code point
  assert_eq(@Http.punycode_decode("a!"), None)
  assert_eq(@Http.punycode_decode("-abc"), None)
  assert_eq(@Http.punycode_decode("kva-"), Some("kva"))
  assert_eq(@Http.punycode_decode("bcher-kv"), None)
  assert_eq(@Http.punycode_decode("99999999999999"), None)
  assert_eq(@Http.punycode_decode("ü-kva"), None)
  // the first non-basic code point is U+0080
  assert_eq(@Http.punycode_decode("a"), Some("\u{80}"))
}

///|
test "punycode round trip" {
  for
    s in [
      "bücher", "münchen", "例え", "ß", "ς", "😀😀x", "a-b-ü-c", "Ελλάδα",
    ] {
    let enc = @Http.punycode_encode(s).unwrap()
    assert_eq(@Http.punycode_decode(enc), Some(s), msg=s)
  }
}

///|
/// (input, node url.domainToASCII output; "" there is None here).
let idna_domain_vectors : Array[(String, String?)] = [
  ("例え.jp", Some("xn--r8jz45g.jp")),
  ("Bücher.de", Some("xn--bcher-kva.de")),
  ("BÜCHER.DE", Some("xn--bcher-kva.de")),
  ("xn--bcher-kva.de", Some("xn--bcher-kva.de")),
  ("XN--BCHER-KVA.de", Some("xn--bcher-kva.de")),
  ("münchen。de", Some("xn--mnchen-3ya.de")),
  ("a．b｡c", Some("a.b.c")),
  ("ＡＢＣ.com", Some("abc.com")),
  ("straße.de", Some("xn--strae-oqa.de")),
  ("faß.de", Some("xn--fa-hia.de")),
  ("ΣΊΣΥΦΟΣ.gr", Some("xn--kxa6akbbkh.gr")),
  ("ς.com", Some("xn--3xa.com")),
  ("мама.рф", Some("xn--80aa8ab.xn--p1ai")),
  ("МАМА.РФ", Some("xn--80aa8ab.xn--p1ai")),
  ("ü.com.", Some("xn--tda.com.")),
  ("a..b", Some("a..b")),
  ("💩.la", Some("xn--ls8h.la")),
  ("a\u{AD}b.com", Some("ab.com")),
  ("a\u{200B}b.com", Some("ab.com")),
  ("a\u{2060}b.com", Some("ab.com")),
  ("ab\u{FE0F}c.com", Some("abc.com")),
  ("İstanbul.tr", Some("xn--istanbul-o0e.tr")),
  ("ǅ.com", Some("xn--d-toa.com")),
  ("Ǆ.com", Some("xn--d-toa.com")),
  ("ǈ.com", Some("lj.com")),
  ("ÀÉÎÕÜ.fr", Some("xn--0casp2a9a.fr")),
  ("ąčęėįšųūž.lt", Some("xn--2daq4ah5ionmc1c6e.lt")),
  ("ĀĒĪŌŪ.lv", Some("xn--yda0b4dqg4f.lv")),
  ("Ελλάδα.gr", Some("xn--hxakic4aa.gr")),
  ("Ἀ.gr", Some("xn--dng.gr")),
  ("Ա.am", Some("xn--y9a.am")),
  ("Ⴀ.ge", Some("xn--rkj.ge")),
  ("ẞ.de", Some("xn--zca.de")),
  ("ŉ.com", Some("xn--n-y6a.com")),
  ("ſ.com", Some("s.com")),
  ("Ÿ.com", Some("xn--wda.com")),
  ("ﬁ.com", Some("fi.com")),
  ("①.com", Some("1.com")),
  ("ⓐ.com", Some("a.com")),
  ("Ⓩ.com", Some("z.com")),
  ("Ⅻ.com", Some("xii.com")),
  ("µ.com", Some("xn--xxa.com")),
  ("Ω.com", Some("xn--bya.com")),
  ("K.com", Some("k.com")),
  ("Å.com", Some("xn--5ca.com")),
  ("日本語。ＪＰ", Some("xn--wgv71a119e.jp")),
  ("中文.中国", Some("xn--fiq228c.xn--fiqs8s")),
  ("한국어.kr", Some("xn--3e0bk47br7k.kr")),
  ("ไทย.th", Some("xn--o3cw4h.th")),
  ("עברית.il", Some("xn--5dbqzzl.il")),
  ("العربية.eg", Some("xn--mgbcd4a2b0d2b.eg")),
  ("a\u{94D}\u{200D}b.in", Some("xn--ab-fsf014u.in")),
  ("क\u{94D}\u{200C}.in", Some("xn--11b6iv14e.in")),
  ("xn--nxasmq6b.com", Some("xn--nxasmq6b.com")),
  ("xn--zca.com", Some("xn--zca.com")),
  ("xn--ls8h.la", Some("xn--ls8h.la")),
  ("xn--mgbh0fb.xn--kgbechtv", Some("xn--mgbh0fb.xn--kgbechtv")),
  ("Xn--Tda.com", Some("xn--tda.com")),
  ("ab--cd.com", Some("ab--cd.com")),
  ("-a.com", Some("-a.com")),
  ("a-.com", Some("a-.com")),
  ("Ṡ.com", Some("xn--tig.com")),
  ("Ꭰ.com", Some("xn--58d.com")),
  ("Ĳ.nl", Some("ij.nl")),
  ("ª.com", Some("a.com")),
  ("ВЕЛИКОБРИТАНИЯ.uk", Some("xn--80abcmpbbmhzhz1a9p.uk")),
  ("Ӂ.com", Some("xn--f5a.com")),
  ("Ԁ.com", Some("xn--76a.com")),
  ("Ჾ.ge", Some("xn--wpd.ge")),
  ("Ⰰ.com", Some("xn--tej.com")),
  ("a\u{200D}b.com", None),
  ("a\u{200C}b.com", None),
  ("\u{301}a.com", None),
  ("\u{3000}.com", None),
  ("a\u{A0}b.com", None),
  ("a\u{200E}b.com", None),
  ("\u{E000}.com", None),
  ("a\u{80}.com", None),
  ("a\u{2028}b", None),
  ("\u{E0041}.com", None),
  ("xn--bü.com", None),
  ("\u{FFFD}.com", None),
  ("\u{2002}.com", None),
  ("", None),
]

///|
test "domain_to_ascii matches Node url.domainToASCII" {
  for v in idna_domain_vectors {
    let (input, expected) = v
    assert_eq(@Http.domain_to_ascii(input), expected, msg=input)
  }
}

///|
test "domain_to_ascii lower-cases ASCII domains without verifying xn-- labels" {
  // URL Standard / WPT url/toascii.json and Node 26 agree: an ASCII domain
  // is only lower-cased, so these unverifiable labels are kept.
  assert_eq(@Http.domain_to_ascii("xn--"), Some("xn--"))
  assert_eq(@Http.domain_to_ascii("xn--a.com"), Some("xn--a.com"))
  assert_eq(@Http.domain_to_ascii("XN--A-.com"), Some("xn--a-.com"))
  assert_eq(@Http.domain_to_ascii("xn--bcher-kva.de"), Some("xn--bcher-kva.de"))
  assert_eq(@Http.domain_to_ascii("WWW.Example.COM"), Some("www.example.com"))
  assert_eq(@Http.domain_to_ascii("1.2.3.4"), Some("1.2.3.4"))
  // forbidden domain code points fail, as in Node's domainToASCII
  assert_eq(@Http.domain_to_ascii("a b.com"), None)
  assert_eq(@Http.domain_to_ascii("a%b.com"), None)
  assert_eq(@Http.domain_to_ascii("a\u{1}b.com"), None)
  assert_eq(@Http.domain_to_ascii("a_b.com"), Some("a_b.com"))
}

///|
test "domain_to_ascii verifies xn-- labels once the domain is non-ASCII" {
  assert_eq(@Http.domain_to_ascii("xn--a.ß"), None)
  assert_eq(@Http.domain_to_ascii("xn--a.xn--zca"), Some("xn--a.xn--zca"))
  assert_eq(@Http.domain_to_ascii("xn--zca.ß"), Some("xn--zca.xn--zca"))
  // decodes to an upper-case letter: not in mapped form
  assert_eq(
    @Http.domain_to_ascii("xn--" + @Http.punycode_encode("Ü").unwrap() + ".ü"),
    None,
  )
  // decodes to an ASCII-only label; contains a non-ASCII code point
  assert_eq(@Http.domain_to_ascii("xn--abc-.ü"), None)
  assert_eq(@Http.domain_to_ascii("xn--tešla"), None)
}

///|
test "domain_to_ascii normalises to NFC after the UTS #46 mapping" {
  // decomposed input composes before Punycode (Node 26 outputs)
  assert_eq(@Http.domain_to_ascii("bu\u{308}cher.de"), Some("xn--bcher-kva.de"))
  assert_eq(@Http.domain_to_ascii("BU\u{308}CHER.DE"), Some("xn--bcher-kva.de"))
  assert_eq(@Http.domain_to_ascii("a\u{300}.com"), Some("xn--0ca.com"))
  // canonical reordering of combining marks, then composition
  assert_eq(
    @Http.domain_to_ascii("a\u{323}\u{302}.com"),
    @Http.domain_to_ascii("\u{1EAD}.com"),
  )
  assert_eq(@Http.domain_to_ascii("\u{1EAD}.com"), Some("xn--zkg.com"))
  // conjoining Hangul jamo compose to a syllable
  assert_eq(
    @Http.domain_to_ascii("\u{1112}\u{1161}\u{11AB}.kr"),
    Some("xn--6q8b.kr"),
  )
  // compatibility characters map through the full table
  assert_eq(@Http.domain_to_ascii("\u{2474}.com"), Some("(1).com"))
  assert_eq(@Http.domain_to_ascii("\u{3392}.com"), Some("mhz.com"))
  assert_eq(@Http.domain_to_ascii("\u{1D400}\u{1D401}.com"), Some("ab.com"))
  assert_eq(@Http.domain_to_ascii("\u{FB2A}.il"), Some("xn--pdb3f.il"))
}

///|
test "domain_to_ascii applies CONTEXTJ and the Bidi Rule" {
  // ZWNJ between joining letters (RFC 5892 A.1), after a virama, or neither
  assert_eq(
    @Http.domain_to_ascii("\u{628}\u{200C}\u{628}"),
    Some("xn--ngba799q"),
  )
  assert_eq(
    @Http.domain_to_ascii("\u{915}\u{94D}\u{200C}"),
    Some("xn--11b6iv14e"),
  )
  assert_eq(@Http.domain_to_ascii("a\u{200C}b"), None)
  // a label mixing LTR and RTL fails; an LTR label next to an RTL one only
  // fails with check_bidi (UTS #46 whole-domain rule)
  assert_eq(@Http.domain_to_ascii("a\u{5D0}"), None)
  assert_eq(@Http.domain_to_ascii("0a.\u{5D0}"), Some("0a.xn--4db"))
  assert_eq(@Http.domain_to_ascii("0a.\u{5D0}", check_bidi=true), None)
  assert_eq(
    @Http.domain_to_ascii("a.\u{5D0}", check_bidi=true),
    Some("a.xn--4db"),
  )
  assert_eq(
    @Http.domain_to_ascii("\u{5D0}1", check_bidi=true),
    Some("xn--1-zhc"),
  )
  assert_eq(@Http.domain_to_ascii("\u{5D0}\u{661}1"), None)
}

///|
/// (host, new URL("https://" + host + ":8080/p?q#f").href or a parse failure).
let idna_url_vectors : Array[(String, String?)] = [
  ("例え.jp", Some("https://xn--r8jz45g.jp:8080/p?q#f")),
  ("Bücher.DE", Some("https://xn--bcher-kva.de:8080/p?q#f")),
  ("%C3%BC.com", Some("https://xn--tda.com:8080/p?q#f")),
  ("%E4%BE%8B%E3%81%88.jp", Some("https://xn--r8jz45g.jp:8080/p?q#f")),
  ("faß.de", Some("https://xn--fa-hia.de:8080/p?q#f")),
  ("xn--nxasmq6b.com", Some("https://xn--nxasmq6b.com:8080/p?q#f")),
  ("a\u{200D}b.com", None),
  ("a%E2%80%8Db.com", None),
  ("%EF%BF%BD.com", None),
  ("💩.la", Some("https://xn--ls8h.la:8080/p?q#f")),
]

///|
test "Url::from_string converts special-scheme hosts to ASCII like WHATWG URL" {
  for v in idna_url_vectors {
    let (host, expected) = v
    let got = Some(
      @Http.Url::from_string("https://\{host}:8080/p?q#f").to_string(),
    ) catch {
      _ => None
    }
    assert_eq(got, expected, msg=host)
  }
  let ws = @Http.Url::from_string("ws://Bücher.de/x")
  assert_eq(ws.hostname, "xn--bcher-kva.de")
  assert_eq(
    @Http.Url::from_string("file://Bücher.de/x").to_string(),
    "file://xn--bcher-kva.de/x",
  )
  let jp = @Http.Url::from_string("https://例え.jp/")
  assert_eq(jp.to_string(), "https://xn--r8jz45g.jp/")
  assert_eq(jp.host(), "xn--r8jz45g.jp")
  assert_eq(jp.origin(), "https://xn--r8jz45g.jp")
}

///|
test "Url host setters convert to ASCII" {
  let u = @Http.Url::from_string("https://例え.jp/")
  assert_eq(
    u.set_hostname("Bücher.DE").to_string(),
    "https://xn--bcher-kva.de/",
  )
  // invalid hosts leave the URL unchanged, as the WHATWG setter does
  assert_eq(u.set_hostname("a b").to_string(), "https://xn--r8jz45g.jp/")
  assert_eq(u.set_hostname("a\u{200D}b").to_string(), "https://xn--r8jz45g.jp/")
  assert_eq(u.set_hostname("").to_string(), "https://xn--r8jz45g.jp/")
  assert_eq(u.set_hostname("c.d:81").to_string(), "https://xn--r8jz45g.jp/")
  assert_eq(u.set_host("ü.com:81").to_string(), "https://xn--tda.com:81/")
}

///|
test "Url keeps an empty-but-present query and fragment" {
  let q = @Http.Url::from_string("https://a.b?")
  assert_eq(q.to_string(), "https://a.b/?")
  assert_eq(q.search, "")
  assert_eq(q.query(), Some(""))
  assert_eq(q.fragment(), None)
  let h = @Http.Url::from_string("https://a.b#")
  assert_eq(h.to_string(), "https://a.b/#")
  assert_eq(h.hash, "")
  assert_eq(h.fragment(), Some(""))
  assert_eq(h.query(), None)
  let both = @Http.Url::from_string("https://a.b/?#")
  assert_eq(both.to_string(), "https://a.b/?#")
  assert_eq((both.query(), both.fragment()), (Some(""), Some("")))
  let plain = @Http.Url::from_string("https://a.b/")
  assert_eq((plain.query(), plain.fragment()), (None, None))
  assert_true(plain != q)
  assert_true(plain != h)
  let full = @Http.Url::from_string("https://a.b/?x=1#y")
  assert_eq((full.query(), full.fragment()), (Some("x=1"), Some("y")))
  assert_eq(@Http.Url::from_string("mailto:x?").to_string(), "mailto:x?")
  assert_eq(@Http.Url::from_string("mailto:x#").to_string(), "mailto:x#")
}

///|
test "relative references keep or set an empty query/fragment like WHATWG URL" {
  let base = @Http.Url::from_string("https://a.b/c?d=e#f")
  assert_eq(@Http.Url::from_string("?", base~).to_string(), "https://a.b/c?")
  assert_eq(
    @Http.Url::from_string("#", base~).to_string(),
    "https://a.b/c?d=e#",
  )
  let empty_q = @Http.Url::from_string("https://a.b/c?#")
  assert_eq(
    @Http.Url::from_string("", base=empty_q).to_string(),
    "https://a.b/c?",
  )
  assert_eq(
    @Http.Url::from_string("#g", base=empty_q).to_string(),
    "https://a.b/c?#g",
  )
  assert_eq(
    @Http.Url::from_string("x?", base=empty_q).to_string(),
    "https://a.b/x?",
  )
  assert_eq(
    @Http.Url::from_string("x", base=empty_q).to_string(),
    "https://a.b/x",
  )
}

///|
test "search/hash setters and url params with an empty query/fragment" {
  let u = @Http.Url::from_string("https://a.b/x")
  assert_eq(u.set_search("?").to_string(), "https://a.b/x?")
  assert_eq(u.set_hash("#").to_string(), "https://a.b/x#")
  assert_eq(u.set_search("?").set_search("").to_string(), "https://a.b/x")
  assert_eq(u.set_hash("#").set_hash("").to_string(), "https://a.b/x")
  assert_eq(u.set_search("?").set_search("a").to_string(), "https://a.b/x?a")
  assert_eq(u.set_hash("#").set_hash("b").to_string(), "https://a.b/x#b")
  let e = @Http.Url::from_string("https://a.b/x?#")
  assert_eq(e.set_pathname("/y").to_string(), "https://a.b/y?#")
  assert_eq(e.set_host("c.d").to_string(), "https://c.d/x?#")
  assert_eq(e.url_params().is_empty(), true)
  assert_eq(
    e.modify_url_params(p => p.append("k", "v")).to_string(),
    "https://a.b/x?k=v#",
  )
  assert_eq(
    e.set_url_params(@Http.UrlParams::from_string("")).to_string(),
    "https://a.b/x#",
  )
  assert_eq(
    @Http.Url::make("https://a.b/x?", hash="").to_string(),
    "https://a.b/x?",
  )
}
