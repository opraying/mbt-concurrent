// Xml namespaces: elements collected along a path, with Clark-notation
// segments ({uri}local, {*}local, {}local), and the namespace and local name
// resolved for every collected element, plus decode -> encode -> decode
// roundtrip serialization. Effect decodes with namespaces: "strict" and
// collects with Xml.elements; Encoding/oracle_xml_namespaces_test.mbt runs
// Xml::decode_string, Xml::encode_string and Xml::elements_ns on the same
// documents and paths.

const docs = {
  // ---- core scoping, shadowing, unbinding, sibling isolation
  default_ns: '<r xmlns="urn:a"><x k="1"/><y xmlns="">t</y></r>',
  default_rebind: '<r xmlns="urn:1"><a xmlns="urn:2"><b xmlns=""><c xmlns="urn:3"/></b><d/></a><e/></r>',
  sibling_isolation: '<r><a xmlns="urn:a"><x/></a><b/><c xmlns:p="urn:p"><p:y/></c><d/></r>',
  self_closing_ns: '<r xmlns="urn:r"><a xmlns="urn:a" k="1"/><b xmlns=""/><c xmlns:p="urn:p" p:k="2"/></r>',
  prefixed: '<p:r xmlns:p="urn:p"><p:i a="1" p:b="2">v</p:i><i/></p:r>',
  redeclared: '<r xmlns:a="urn:1"><a:x><a:y xmlns:a="urn:2"><a:z/></a:y><a:w/></a:x><a:x/></r>',
  inherited: '<r xmlns:i="urn:i" xmlns="urn:d"><a i:t="v"><b/><c xmlns=""><d/></c></a></r>',
  multi_prefix_same_uri: '<r xmlns:a="urn:same" xmlns:b="urn:same"><a:item a:id="1"/><b:item b:id="2"/></r>',
  attr_no_default_ns: '<r xmlns="urn:1" xmlns:a="urn:1"><x k="plain" a:k="ns"/></r>',
  attr_default_unprefixed: '<r xmlns="urn:d"><item id="1" name="foo">text</item></r>',
  default_and_prefix_same_uri: '<r xmlns="urn:u" xmlns:u="urn:u"><a/><u:a u:k="1" k="2"/></r>',
  unicode_names_and_uri: '<r xmlns:π="urn:π/α" xmlns="urn:日本語"><π:β π:γ="δ">ε</π:β><子/></r>',

  // ---- xml: and xmlns: reserved prefixes & URIs
  xml_prefix: '<r xml:lang="en"><x xml:space="preserve"> </x></r>',
  xml_explicit_valid: '<r xmlns:xml="http://www.w3.org/XML/1998/namespace" xml:lang="fr"><x xml:id="x1"/></r>',
  xml_element_prefix: '<r><xml:x/></r>',
  xmlns_element_name: '<r><xmlns/></r>',
  reserved_rebind: '<r xmlns:xml="urn:wrong"><x/></r>',
  reserved_xml_empty: '<r xmlns:xml=""><x/></r>',
  reserved_xml_uri_other_prefix: '<r xmlns:p="http://www.w3.org/XML/1998/namespace"><p:x/></r>',
  reserved_xml_uri_default: '<r xmlns="http://www.w3.org/XML/1998/namespace"><x/></r>',
  reserved_xmlns_decl_valid_uri: '<r xmlns:xmlns="http://www.w3.org/2000/xmlns/"><x/></r>',
  reserved_xmlns_decl_other_uri: '<r xmlns:xmlns="urn:x"><x/></r>',
  reserved_xmlns_uri_other_prefix: '<r xmlns:p="http://www.w3.org/2000/xmlns/"><p:x/></r>',
  reserved_xmlns_uri_default: '<r xmlns="http://www.w3.org/2000/xmlns/"><x/></r>',
  xmlns_element_prefix: '<r><xmlns:x/></r>',
  empty_prefix_binding: '<r xmlns:a=""><x/></r>',

  // ---- undeclared prefixes
  undeclared: '<r><q:x/></r>',
  undeclared_root: '<q:r/>',
  undeclared_attr: '<r xmlns:p="urn:p"><x q:a="1"/></r>',
  undeclared_after_scope: '<r><a xmlns:p="urn:p"><p:x/></a><p:y/></r>',
  undeclared_attr_after_scope: '<r><a xmlns:p="urn:p" p:k="1"/><b p:k="2"/></r>',
  undeclared_in_skipped_branch: '<r><a/><b xmlns:p="urn:p"><q:bad/></b></r>',

  // ---- duplicate expanded-name attributes
  duplicate_expanded: '<r xmlns:a="urn:1" xmlns:b="urn:1"><x a:k="1" b:k="2"/></r>',
  duplicate_expanded_inherited: '<r xmlns:a="urn:1"><x xmlns:b="urn:1" a:k="1" b:k="2"/></r>',
  duplicate_same_prefix: '<r xmlns:a="urn:1"><x a:k="1" a:k="2"/></r>',
  duplicate_unprefixed: '<r xmlns="urn:1"><x k="1" k="2"/></r>',

  // ---- QName validation
  qname_multi_colon_el: '<r xmlns:a="urn:1"><a:b:c/></r>',
  qname_multi_colon_attr: '<r xmlns:a="urn:1"><x a:b:c="1"/></r>',
  qname_leading_colon_el: '<r><:x/></r>',
  qname_trailing_colon_el: '<r><x:/></r>',
  qname_leading_colon_attr: '<r><x :a="1"/></r>',
  qname_trailing_colon_attr: '<r><x a:="1"/></r>',
  qname_xmlns_empty_prefix: '<r xmlns:="urn:1"><x/></r>',
  qname_xmlns_colon_prefix: '<r xmlns:a:b="urn:1"><x/></r>',

  // ---- whitespace, mixed content, entities, CDATA, comments, PIs
  whitespace: '<r xmlns="urn:a">\n  <x>1</x>\n  <x>2</x>\n</r>',
  mixed: '<feed xmlns="http://www.w3.org/2005/Atom" xmlns:m="urn:m"><entry><title>A</title><m:meta m:k="v">1</m:meta></entry><m:entry/><entry/></feed>',
  entity_in_ns_uri: '<r xmlns="urn:a&amp;b" xmlns:p="urn:x&lt;y"><x p:k="1&amp;2">hi</x></r>',
  cdata_comment_pi: '<?xml version="1.0" encoding="UTF-8"?><!-- c --><r xmlns="urn:d"><?pi data?><x><![CDATA[<raw>&]]></x><!-- c2 --><y>ok</y></r>',
  deep_nesting: '<a xmlns="urn:1"><b xmlns:p="urn:2"><p:c xmlns="urn:3"><d><p:e xmlns:p="urn:4"><f xmlns=""/></p:e></d></p:c></b></a>'
}

const paths = {
  default_ns: [
    ["{urn:a}r", "{urn:a}x"],
    ["{urn:a}r", "{}y"],
    ["{*}r", "*"],
    ["r", "x"],
    ["{}r", "*"]
  ],
  default_rebind: [
    ["{urn:1}r", "{urn:2}a", "{}b", "{urn:3}c"],
    ["{urn:1}r", "{urn:2}a", "{urn:2}d"],
    ["{urn:1}r", "{urn:1}e"],
    ["{urn:1}r", "{urn:2}a", "{urn:2}b"],
    ["{*}r", "{*}a", "{*}b", "*"]
  ],
  sibling_isolation: [
    ["{}r", "{urn:a}a", "{urn:a}x"],
    ["{}r", "{}b"],
    ["{}r", "{urn:a}b"],
    ["{}r", "{}c", "{urn:p}y"],
    ["{}r", "{}d"]
  ],
  self_closing_ns: [
    ["{urn:r}r", "{urn:a}a"],
    ["{urn:r}r", "{}b"],
    ["{urn:r}r", "{urn:r}c"],
    ["{urn:r}r", "*"]
  ],
  prefixed: [
    ["{urn:p}r", "{urn:p}i"],
    ["{urn:p}r", "{}i"],
    ["p:r", "p:i"],
    ["{*}r", "{*}i"],
    ["{urn:p}r"]
  ],
  redeclared: [
    ["r", "{urn:1}x"],
    ["r", "{urn:1}x", "{urn:2}y"],
    ["r", "{urn:1}x", "{urn:1}w"],
    ["r", "*", "{*}y", "{urn:2}z"]
  ],
  inherited: [
    ["{urn:d}r", "{urn:d}a"],
    ["{*}r", "{*}a", "{}c"],
    ["{*}r", "{*}a", "{}c", "{}d"],
    ["{*}r", "{*}a", "{urn:d}b"]
  ],
  multi_prefix_same_uri: [
    ["{}r", "{urn:same}item"],
    ["r", "a:item"],
    ["r", "b:item"],
    ["r", "{*}item"]
  ],
  attr_no_default_ns: [
    ["{urn:1}r", "{urn:1}x"]
  ],
  attr_default_unprefixed: [
    ["{urn:d}r", "{urn:d}item"]
  ],
  default_and_prefix_same_uri: [
    ["{urn:u}r", "{urn:u}a"],
    ["{urn:u}r", "a"],
    ["{urn:u}r", "u:a"]
  ],
  unicode_names_and_uri: [
    ["{urn:日本語}r", "{urn:π/α}β"],
    ["{urn:日本語}r", "{urn:日本語}子"],
    ["{*}r", "*"]
  ],

  xml_prefix: [["r", "x"], ["{}r"]],
  xml_explicit_valid: [["{}r", "{}x"], ["{}r"]],
  xml_element_prefix: [["{}r", "{http://www.w3.org/XML/1998/namespace}x"], ["r", "*"]],
  xmlns_element_name: [["{}r", "{}xmlns"]],
  reserved_rebind: [["r", "x"]],
  reserved_xml_empty: [["r", "x"]],
  reserved_xml_uri_other_prefix: [["r", "*"]],
  reserved_xml_uri_default: [["*", "*"]],
  reserved_xmlns_decl_valid_uri: [["r", "x"]],
  reserved_xmlns_decl_other_uri: [["r", "x"]],
  reserved_xmlns_uri_other_prefix: [["r", "*"]],
  reserved_xmlns_uri_default: [["*", "*"]],
  xmlns_element_prefix: [["r", "*"]],
  empty_prefix_binding: [["r", "x"]],

  undeclared: [["r", "*"]],
  undeclared_root: [["*"]],
  undeclared_attr: [["r", "x"]],
  undeclared_after_scope: [["r", "*"]],
  undeclared_attr_after_scope: [["r", "b"]],
  undeclared_in_skipped_branch: [["r", "a"]],

  duplicate_expanded: [["r", "x"]],
  duplicate_expanded_inherited: [["r", "x"]],
  duplicate_same_prefix: [["r", "x"]],
  duplicate_unprefixed: [["{urn:1}r", "{urn:1}x"]],

  qname_multi_colon_el: [["r", "*"]],
  qname_multi_colon_attr: [["r", "x"]],
  qname_leading_colon_el: [["r", "*"]],
  qname_trailing_colon_el: [["r", "*"]],
  qname_leading_colon_attr: [["r", "x"]],
  qname_trailing_colon_attr: [["r", "x"]],
  qname_xmlns_empty_prefix: [["r", "x"]],
  qname_xmlns_colon_prefix: [["r", "x"]],

  whitespace: [["{urn:a}r", "{urn:a}x"], ["{urn:a}r"]],
  mixed: [
    ["{http://www.w3.org/2005/Atom}feed", "{http://www.w3.org/2005/Atom}entry"],
    ["{*}feed", "{urn:m}entry"],
    ["{*}feed", "{*}entry"],
    ["{*}feed", "*", "{urn:m}meta"]
  ],
  entity_in_ns_uri: [
    ["{urn:a&b}r", "{urn:a&b}x"],
    ["{urn:a&amp;b}r", "{urn:a&amp;b}x"]
  ],
  cdata_comment_pi: [
    ["{urn:d}r", "{urn:d}x"],
    ["{urn:d}r", "{urn:d}y"],
    ["{urn:d}r"]
  ],
  deep_nesting: [
    ["{urn:1}a", "{urn:1}b", "{urn:2}c", "{urn:3}d", "{urn:4}e", "{}f"],
    ["{*}a", "{*}b", "{*}c", "{*}d", "{urn:4}e"],
    ["{urn:1}a", "{urn:1}b", "{urn:2}c", "{urn:3}d", "{urn:2}e"]
  ]
}

const roundtripDocs = [
  ["default_ns", ["{urn:a}r"]],
  ["default_rebind", ["{urn:1}r"]],
  ["sibling_isolation", ["{}r"]],
  ["prefixed", ["{urn:p}r"]],
  ["redeclared", ["{}r"]],
  ["multi_prefix_same_uri", ["{}r"]],
  ["attr_no_default_ns", ["{urn:1}r"]],
  ["xml_prefix", ["{}r"]],
  ["entity_in_ns_uri", ["{urn:a&b}r"]],
  ["cdata_comment_pi", ["{urn:d}r"]],
  ["deep_nesting", ["{urn:1}a"]],
  ["unicode_names_and_uri", ["{urn:日本語}r"]]
]

const project = (el) => ({
  name: el.name,
  namespace: el.namespace ?? null,
  localName: el.localName ?? null,
  attributes: Object.entries(el.attributes),
  children: el.children.map((c) => (typeof c === "string" ? c : project(c)))
})

export const suite = {
  name: "xml_namespaces",
  pkg: "Encoding",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Stream = await load("Stream")
    const Xml = await load("encoding/Xml")
    const cases = []
    for (const [docName, doc] of Object.entries(docs)) {
      for (const path of paths[docName]) {
        let out
        try {
          const els = await Effect.runPromise(
            Stream.make(doc).pipe(
              Stream.pipeThroughChannel(Xml.decodeString({ namespaces: "strict" })),
              Stream.pipeThroughChannel(Xml.elements(path)),
              Stream.runCollect
            )
          )
          out = Array.from(els, project)
        } catch {
          out = { raised: true }
        }
        cases.push({ id: `${docName}/${path.join("/")}`, op: "elements", in: { doc, path }, out })
      }
    }
    for (const [docName, path] of roundtripDocs) {
      const doc = docs[docName]
      let out
      try {
        const els = await Effect.runPromise(
          Stream.make(doc).pipe(
            Stream.pipeThroughChannel(Xml.decodeString({ namespaces: "strict" })),
            Stream.pipeThroughChannel(Xml.encodeString()),
            Stream.pipeThroughChannel(Xml.decodeString({ namespaces: "strict" })),
            Stream.pipeThroughChannel(Xml.elements(path)),
            Stream.runCollect
          )
        )
        out = Array.from(els, project)
      } catch {
        out = { raised: true }
      }
      cases.push({ id: `roundtrip/${docName}`, op: "roundtrip", in: { doc, path }, out })
    }
    return cases
  }
}

