///|
fn xml_rejects(doc : String) -> Bool {
  try {
    let _ = @Encoding.Xml::parse_document(doc)
    false
  } catch {
    @Encoding.XmlError(kind=Syntax | Limit, ..) => true
    _ => false
  }
}

///|
test "Xml: entities, char refs, CDATA, comments, PI, namespaces" {
  let doc =
    #|<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    #|<!DOCTYPE note SYSTEM "note.dtd">
    #|<!-- top -->
    #|<n:root xmlns:n="urn:x" n:id="&lt;&amp;&gt;&quot;&apos;">
    #|  <n:a>&#65;&#x42;&#x1F600;</n:a>
    #|  <b><![CDATA[<raw> & ]] stuff]]>tail</b>
    #|  <?render fast?>
    #|  <c/>
    #|</n:root>
  let events = @Encoding.Xml::parse_events(doc)
  assert_eq(
    events[0],
    Declaration(version="1.0", encoding=Some("UTF-8"), standalone=Some(true)),
  )
  assert_eq(
    events[1],
    Doctype(name="note", public_id=None, system_id=Some("note.dtd")),
  )
  assert_eq(events[2], Comment(" top "))
  assert_eq(
    events[3],
    StartElement(name="n:root", attributes=[
      ("xmlns:n", "urn:x"),
      ("n:id", "<&>\"'"),
    ]),
  )
  assert_true(events.contains(Text("AB\u{1F600}")))
  assert_true(events.contains(Text("<raw> & ]] stufftail")))
  assert_true(
    events.contains(ProcessingInstruction(target="render", data="fast")),
  )
  let root = @Encoding.Xml::parse_document(doc)
  match root {
    Element(name~, children~, ..) => {
      assert_eq(name, "n:root")
      let elems = children.filter(c => c is Element(_))
      assert_eq(elems.length(), 3)
    }
    _ => fail("expected element")
  }
}

///|
test "Xml: line-break and attribute-value normalization" {
  let events = @Encoding.Xml::parse_events(
    "<a x='1\r\n2\t3' y='&#10;'>l1\r\nl2\rl3</a>",
  )
  assert_eq(
    events[0],
    StartElement(name="a", attributes=[("x", "1 2 3"), ("y", "\n")]),
  )
  assert_eq(events[1], Text("l1\nl2\nl3"))
  // DOCTYPE internal subsets may contain quoted ']' and '>'.
  let with_subset = @Encoding.Xml::parse_events(
    "<!DOCTYPE r [<!ENTITY e \"a]>b\">]><r/>",
  )
  assert_eq(with_subset[0], Doctype(name="r", public_id=None, system_id=None))
  assert_eq(with_subset[1], StartElement(name="r", attributes=[]))
}

///|
test "Xml: malformed documents are rejected with positions" {
  let bad = [
    "", "<a>", "<a></b>", "<a><b></a></b>", "</a>", "<a/><b/>", "text<a/>", "<a/>tail",
    "<a x='1' x='2'/>", "<a x=1/>", "<a x='<'/>", "<a x='1'y='2'/>", "<a>&unknown;</a>",
    "<a>&amp</a>", "<a>&#0x41;</a>", "<a>&#+65;</a>", "<a>&#1_0;</a>", "<a>&#;</a>",
    "<a>&#x;</a>", "<a>&#1;</a>", "<a>&#xFFFE;</a>", "<a>&#xD800;</a>", "<a>&#99999999999;</a>",
    "<a><![CDATA[x</a>", "<a><!-- x -- y --></a>", "<1a/>", "<a></a >x", "<a b='\u{1}'/>",
  ]
  for doc in bad {
    assert_true(xml_rejects(doc), msg=doc)
  }
  let e = try {
    let _ = @Encoding.Xml::parse_document("<a>\n  <b></c>\n</a>")
    None
  } catch {
    @Encoding.XmlError(_) as e => Some(e)
  }
  let e = e.unwrap()
  assert_eq(e.line(), Some(2))
  assert_true(e.column() is Some(_))
  // Depth limit.
  let deep = StringBuilder()
  for _ in 0..<50 {
    deep.write_string("<a>")
  }
  let limited = try {
    let _ = @Encoding.Xml::parse_events(deep.to_string(), max_depth=10)
    false
  } catch {
    @Encoding.XmlError(kind=Limit, ..) => true
    _ => false
  }
  assert_true(limited)
}

///|
test "Xml: serializer escapes and refuses output that would not be well-formed" {
  let node : @Encoding.XmlNode = Element(
    name="r",
    attributes=[("a", "q\"'<&>\t\n\r")],
    children=[
      Text("x < y & z > w\r]]>"),
      Element(name="e", attributes=[], children=[]),
    ],
  )
  let text = @Encoding.Xml::stringify_node(node)
  assert_eq(@Encoding.Xml::parse_document(text), node)
  let invalid : Array[Array[@Encoding.XmlEvent]] = [
    [ProcessingInstruction(target="pi", data="?><x/>")],
    [ProcessingInstruction(target="xml", data="v")],
    [Comment("a--b")],
    [StartElement(name="a", attributes=[]), EndElement(name="b")],
    [StartElement(name="a", attributes=[])],
    [EndElement(name="a")],
    [StartElement(name="a b", attributes=[])],
    [StartElement(name="a", attributes=[("1x", "v")]), EndElement(name="a")],
    [StartElement(name="a", attributes=[]), Text("\u{0}"), EndElement(name="a")],
    [Doctype(name="d", public_id=Some("p\""), system_id=Some("s"))],
    [Doctype(name="d", public_id=None, system_id=Some("both\"'"))],
  ]
  for evs in invalid {
    let rejected = try {
      let _ = @Encoding.Xml::stringify_events(evs[:])
      false
    } catch {
      @Encoding.XmlError(kind=InvalidEvent, ..) => true
      _ => false
    }
    assert_true(rejected, msg=@debug.to_string(evs))
  }
  assert_eq(
    @Encoding.Xml::stringify_events(
      [
        @Encoding.XmlEvent::Doctype(
          name="d",
          public_id=None,
          system_id=Some("a\"b"),
        ),
      ][:],
    ),
    "<!DOCTYPE d SYSTEM 'a\"b'>",
  )
}

///|
test "Xml: property round trip of generated trees" {
  let text_gen = @Testing.Gen::string_of(
    @Testing.Gen::one_of(
      ['a', '<', '&', '>', '"', '\'', ' ', '\n', '\u{e9}', '\u{1F600}'][:],
    ),
    max_len=8,
  ).filter(s => !s.is_empty())
  let gen = @Testing.Gen::array_of(text_gen.zip(text_gen), max_len=4)
  let r = @Testing.check(
    gen,
    fn(pairs) {
      let children : Array[@Encoding.XmlNode] = []
      for i, p in pairs {
        children.push(
          Element(name="c\{i}", attributes=[("v", p.0)], children=[Text(p.1)]),
        )
      }
      let node : @Encoding.XmlNode = Element(
        name="root",
        attributes=[],
        children~,
      )
      let text = @Encoding.Xml::stringify_node(node) catch { _ => return false }
      // Attribute newlines are written as &#10; so they survive normalization.
      (@Encoding.Xml::parse_document(text) catch { _ => return false }) == node
    },
    runs=100,
    seed=99UL,
  )
  assert_true(r.is_passed())
}
