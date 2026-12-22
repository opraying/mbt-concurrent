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
  attr_before_xmlns_decl: '<r><x p:a="1" xmlns:p="urn:p" q:b="2" xmlns:q="urn:q"/></r>',
  self_declared_element_prefix: '<p:r xmlns:p="urn:p"><q:x q:k="1" xmlns:q="urn:q"><q:y/></q:x><p:z/></p:r>',
  self_rebind_element_prefix: '<p:r xmlns:p="urn:1"><p:x xmlns:p="urn:2" p:a="v"><p:y/></p:x><p:z p:a="w"/></p:r>',
  multi_level_shadow: '<r xmlns="urn:0" xmlns:p="urn:p0"><a xmlns="urn:1" xmlns:p="urn:p1"><b xmlns="" xmlns:p="urn:p2"><p:c/><d/></b><p:e/><f/></a><p:g/><h/></r>',
  default_toggle_chain: '<r xmlns="urn:1"><a xmlns=""><b xmlns="urn:1"><c xmlns=""><d/></c><e/></b><f/></a><g/></r>',
  recursive_same_name: '<a xmlns="urn:1"><a xmlns="urn:2"><a xmlns=""><a/></a><a/></a><a/></a>',
  backtrack_siblings: '<r xmlns="urn:1"><a><b/></a><a><c xmlns="urn:2"/></a><a xmlns="urn:2"><c/></a><a><c/></a></r>',
  nested_default_with_prefixed_attr: '<r xmlns="urn:d" xmlns:p="urn:p"><x p:a="1" a="2"><y xmlns="" p:a="3" a="4"/></x></r>',
  same_uri_different_prefixes_nested: '<a:r xmlns:a="urn:x"><b:item xmlns:b="urn:x" a:k="1" b:m="2"><c:sub xmlns:c="urn:x"/></b:item></a:r>',
  prefix_rebind_to_same_uri: '<r xmlns:a="urn:1"><a:x xmlns:a="urn:1" a:k="1"><a:y/></a:x><a:z/></r>',
  empty_doc_root_only: '<r xmlns="urn:only"/>',
  colon_in_attr_value: '<r xmlns="urn:a"><x k="a:b:c" v="http://example.com/ns"/></r>',

  // ---- xml* non-reserved prefixes & valid local names
  xml_like_prefixes: '<r xmlns:xmlx="urn:x" xmlns:XML="urn:X" xmlns:Xml="urn:Xml"><xmlx:a XML:b="1" Xml:c="2"/></r>',
  xmlns_local_attr_name: '<r xmlns:a="urn:1"><x a:xmlns="1" a:xml="2"/></r>',
  xml_standard_attrs: '<r xmlns="urn:d" xml:lang="en" xml:base="https://example.com/"><x xml:space="preserve" xml:id="id1">  </x></r>',
  xml_explicit_in_child: '<r xmlns="urn:d"><x xmlns:xml="http://www.w3.org/XML/1998/namespace" xml:lang="ja"/></r>',

  // ---- braces, entities, and whitespace in namespace URIs
  braces_in_ns_uri: '<r xmlns="urn:a}b" xmlns:p="urn:{x}y"><x/><p:y p:k="1"/></r>',
  entities_charref_in_ns_uri: '<r xmlns="urn:a&#38;b&#x2F;c" xmlns:p="urn:&quot;q&apos;"><x p:k="&apos;v&quot;">t</x></r>',
  ws_normalized_in_ns_uri: '<r xmlns="urn:a\tb\nc\rd"><x/></r>',
  doctype_with_valid_ns: '<!DOCTYPE r><r xmlns="urn:d" xmlns:p="urn:p"><p:x/></r>',
  doctype_with_undeclared_ns: '<!DOCTYPE r><r><p:x/></r>',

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
  xmlns_nested_element_prefix: '<r xmlns="urn:a"><xmlns:x/></r>',
  empty_prefix_binding: '<r xmlns:a=""><x/></r>',
  empty_prefix_rebind_nested: '<r xmlns:a="urn:1"><x xmlns:a=""><a:y/></x></r>',

  // ---- undeclared prefixes
  undeclared: '<r><q:x/></r>',
  undeclared_root: '<q:r/>',
  undeclared_attr: '<r xmlns:p="urn:p"><x q:a="1"/></r>',
  undeclared_after_scope: '<r><a xmlns:p="urn:p"><p:x/></a><p:y/></r>',
  undeclared_attr_after_scope: '<r><a xmlns:p="urn:p" p:k="1"/><b p:k="2"/></r>',
  undeclared_in_skipped_branch: '<r><a/><b xmlns:p="urn:p"><q:bad/></b></r>',
  undeclared_after_self_closing: '<r><a xmlns:p="urn:p"/><p:b/></r>',
  undeclared_attr_in_skipped_branch: '<r><a/><b q:k="1"/></r>',

  // ---- duplicate expanded-name attributes & duplicate xmlns
  duplicate_expanded: '<r xmlns:a="urn:1" xmlns:b="urn:1"><x a:k="1" b:k="2"/></r>',
  duplicate_expanded_inherited: '<r xmlns:a="urn:1"><x xmlns:b="urn:1" a:k="1" b:k="2"/></r>',
  duplicate_expanded_reverse_order: '<r xmlns:a="urn:1"><x b:k="2" a:k="1" xmlns:b="urn:1"/></r>',
  duplicate_expanded_three_prefixes: '<r xmlns:a="urn:1" xmlns:b="urn:2" xmlns:c="urn:1"><x a:k="1" b:k="2" c:k="3"/></r>',
  duplicate_same_prefix: '<r xmlns:a="urn:1"><x a:k="1" a:k="2"/></r>',
  duplicate_unprefixed: '<r xmlns="urn:1"><x k="1" k="2"/></r>',
  duplicate_xml_attr: '<r xml:lang="en" xml:lang="fr"/>',
  duplicate_xmlns_default: '<r xmlns="urn:1" xmlns="urn:2"/>',
  duplicate_xmlns_prefix: '<r xmlns:a="urn:1" xmlns:a="urn:2"/>',
  non_duplicate_default_vs_prefixed: '<r xmlns="urn:1" xmlns:a="urn:1"><x k="1" a:k="2"/></r>',
  non_duplicate_rebound_prefix: '<r xmlns:a="urn:1" xmlns:b="urn:1"><x xmlns:b="urn:2" a:k="1" b:k="2"/></r>',

  // ---- QName validation & mismatched tags
  qname_multi_colon_el: '<r xmlns:a="urn:1"><a:b:c/></r>',
  qname_multi_colon_attr: '<r xmlns:a="urn:1"><x a:b:c="1"/></r>',
  qname_leading_colon_el: '<r><:x/></r>',
  qname_trailing_colon_el: '<r><x:/></r>',
  qname_leading_colon_attr: '<r><x :a="1"/></r>',
  qname_trailing_colon_attr: '<r><x a:="1"/></r>',
  qname_xmlns_empty_prefix: '<r xmlns:="urn:1"><x/></r>',
  qname_xmlns_colon_prefix: '<r xmlns:a:b="urn:1"><x/></r>',
  qname_digit_local_el: '<r xmlns:a="urn:1"><a:1x/></r>',
  qname_hyphen_local_el: '<r xmlns:a="urn:1"><a:-x/></r>',
  qname_dot_local_el: '<r xmlns:a="urn:1"><a:.x/></r>',
  qname_digit_local_attr: '<r xmlns:a="urn:1"><x a:1k="1"/></r>',
  qname_xmlns_digit_prefix: '<r xmlns:1="urn:1"><x/></r>',
  qname_xmlns_hyphen_prefix: '<r xmlns:-a="urn:1"><x/></r>',
  mismatched_prefix_same_uri: '<r xmlns:a="urn:1" xmlns:b="urn:1"><a:x></b:x></r>',
  unclosed_ns_element: '<r xmlns="urn:1"><x></r>',

  // ---- whitespace, mixed content, entities, CDATA, comments, PIs
  whitespace: '<r xmlns="urn:a">\n  <x>1</x>\n  <x>2</x>\n</r>',
  mixed: '<feed xmlns="http://www.w3.org/2005/Atom" xmlns:m="urn:m"><entry><title>A</title><m:meta m:k="v">1</m:meta></entry><m:entry/><entry/></feed>',
  entity_in_ns_uri: '<r xmlns="urn:a&amp;b" xmlns:p="urn:x&lt;y"><x p:k="1&amp;2">hi</x></r>',
  cdata_comment_pi: '<?xml version="1.0" encoding="UTF-8"?><!-- c --><r xmlns="urn:d"><?pi data?><x><![CDATA[<raw>&]]></x><!-- c2 --><y>ok</y></r>',
  adjacent_text_cdata: '<r xmlns="urn:t"><x>a<![CDATA[b&c]]>d<!-- mid -->e</x></r>',
  mixed_ns_siblings: '<r xmlns="urn:a"><x n="1"/><x xmlns="urn:b" n="2"/><x xmlns="" n="3"/><x n="4"/></r>',
  attr_order_many: '<r xmlns="urn:a" xmlns:p="urn:p" xmlns:q="urn:q" xml:lang="en"><x z="1" p:a="2" m="3" q:b="4" a="5"/></r>',
  valid_name_chars_prefix: '<r xmlns:_a="urn:1" xmlns:a-b.c="urn:2" xmlns:p1="urn:3"><_a:x a-b.c:k="1" p1:m="2"/></r>',
  non_duplicate_diff_uris: '<r xmlns:a="urn:1" xmlns:b="urn:2"><x a:k="1" b:k="2"/></r>',
  dup_after_shadow_rebind: '<r xmlns:a="urn:1"><c xmlns:a="urn:2"><d xmlns:b="urn:2" a:k="1" b:k="2"/></c></r>',
  reserved_xml_trailing_space: '<r xmlns:xml="http://www.w3.org/XML/1998/namespace "><x/></r>',
  reserved_xml_wrong_case: '<r xmlns:xml="HTTP://www.w3.org/XML/1998/namespace"><x/></r>',
  reserved_xmlns_uri_nested: '<r xmlns="urn:a"><x xmlns:p="http://www.w3.org/2000/xmlns/"><p:y/></x></r>',
  reserved_xml_uri_default_nested: '<r xmlns="urn:a"><x xmlns="http://www.w3.org/XML/1998/namespace"><y/></x></r>',
  nested_root_prefixed_attr: '<p:r xmlns:p="urn:1" p:a="0"><p:c p:a="1"><p:g xmlns:p="urn:2" p:a="2"/><p:s p:a="3"/></p:c></p:r>',
  deep_nesting: '<a xmlns="urn:1"><b xmlns:p="urn:2"><p:c xmlns="urn:3"><d><p:e xmlns:p="urn:4"><f xmlns=""/></p:e></d></p:c></b></a>'
}

const paths = {
  default_ns: [
    ["{urn:a}r", "{urn:a}x"],
    ["{urn:a}r", "{}y"],
    ["{*}r", "*"],
    ["r", "x"],
    ["{}r", "*"],
    ["{urn:a}r", "{urn:a}missing"],
    ["{urn:a}r", "{urn:a}x", "{urn:a}deeper"]
  ],
  default_rebind: [
    ["{urn:1}r", "{urn:2}a", "{}b", "{urn:3}c"],
    ["{urn:1}r", "{urn:2}a", "{urn:2}d"],
    ["{urn:1}r", "{urn:1}e"],
    ["{urn:1}r", "{urn:2}a", "{urn:2}b"],
    ["{*}r", "{*}a", "{*}b", "*"],
    ["{urn:1}r", "{urn:2}a", "*"]
  ],
  sibling_isolation: [
    ["{}r", "{urn:a}a", "{urn:a}x"],
    ["{}r", "{}b"],
    ["{}r", "{urn:a}b"],
    ["{}r", "{}c", "{urn:p}y"],
    ["{}r", "{}d"],
    ["{}r", "*"]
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
    ["{urn:p}r"],
    ["r", "i"]
  ],
  redeclared: [
    ["r", "{urn:1}x"],
    ["r", "{urn:1}x", "{urn:2}y"],
    ["r", "{urn:1}x", "{urn:1}w"],
    ["r", "*", "{*}y", "{urn:2}z"],
    ["r", "{urn:2}x"]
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
  attr_no_default_ns: [["{urn:1}r", "{urn:1}x"]],
  attr_default_unprefixed: [["{urn:d}r", "{urn:d}item"]],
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
  attr_before_xmlns_decl: [["{}r", "{}x"], ["{}r"]],
  self_declared_element_prefix: [
    ["{urn:p}r", "{urn:q}x"],
    ["{urn:p}r", "{urn:q}x", "{urn:q}y"],
    ["{urn:p}r", "{urn:p}z"],
    ["{urn:p}r", "*"]
  ],
  self_rebind_element_prefix: [
    ["{urn:1}r", "{urn:2}x"],
    ["{urn:1}r", "{urn:2}x", "{urn:2}y"],
    ["{urn:1}r", "{urn:1}z"],
    ["{urn:1}r", "{urn:1}x"],
    ["{urn:1}r", "{urn:2}z"]
  ],
  multi_level_shadow: [
    ["{urn:0}r", "{urn:1}a", "{}b", "{urn:p2}c"],
    ["{urn:0}r", "{urn:1}a", "{}b", "{}d"],
    ["{urn:0}r", "{urn:1}a", "{urn:p1}e"],
    ["{urn:0}r", "{urn:1}a", "{urn:1}f"],
    ["{urn:0}r", "{urn:p0}g"],
    ["{urn:0}r", "{urn:0}h"],
    ["{urn:0}r", "{urn:1}a", "*"]
  ],
  default_toggle_chain: [
    ["{urn:1}r", "{}a", "{urn:1}b", "{}c", "{}d"],
    ["{urn:1}r", "{}a", "{urn:1}b", "{urn:1}e"],
    ["{urn:1}r", "{}a", "{}f"],
    ["{urn:1}r", "{urn:1}g"]
  ],
  recursive_same_name: [
    ["{urn:1}a"],
    ["{urn:1}a", "{urn:2}a"],
    ["{urn:1}a", "{urn:1}a"],
    ["{urn:1}a", "{urn:2}a", "{}a"],
    ["{urn:1}a", "{urn:2}a", "{urn:2}a"],
    ["{urn:1}a", "{urn:2}a", "{}a", "{}a"],
    ["{*}a", "{*}a"]
  ],
  backtrack_siblings: [
    ["{urn:1}r", "{urn:1}a", "{urn:1}b"],
    ["{urn:1}r", "{urn:1}a", "{urn:2}c"],
    ["{urn:1}r", "{urn:2}a", "{urn:2}c"],
    ["{urn:1}r", "{urn:1}a", "{urn:1}c"],
    ["{urn:1}r", "{*}a", "{*}c"]
  ],
  nested_default_with_prefixed_attr: [
    ["{urn:d}r", "{urn:d}x"],
    ["{urn:d}r", "{urn:d}x", "{}y"]
  ],
  same_uri_different_prefixes_nested: [
    ["{urn:x}r", "{urn:x}item"],
    ["{urn:x}r", "{urn:x}item", "{urn:x}sub"],
    ["a:r", "b:item", "c:sub"]
  ],
  prefix_rebind_to_same_uri: [
    ["{}r", "{urn:1}x"],
    ["{}r", "{urn:1}x", "{urn:1}y"],
    ["{}r", "{urn:1}z"]
  ],
  empty_doc_root_only: [["{urn:only}r"], ["{}r"], ["*"]],
  colon_in_attr_value: [["{urn:a}r", "{urn:a}x"]],

  xml_like_prefixes: [["{}r", "{urn:x}a"], ["{}r", "xmlx:a"]],
  xmlns_local_attr_name: [["{}r", "{}x"]],
  xml_standard_attrs: [["{urn:d}r"], ["{urn:d}r", "{urn:d}x"]],
  xml_explicit_in_child: [["{urn:d}r", "{urn:d}x"]],

  braces_in_ns_uri: [
    ["{urn:a}b}r", "{urn:a}b}x"],
    ["{urn:a}b}r", "{urn:{x}y}y"],
    ["{*}r", "*"]
  ],
  entities_charref_in_ns_uri: [
    ["{urn:a&b/c}r", "{urn:a&b/c}x"],
    ["{urn:a&b/c}r"]
  ],
  ws_normalized_in_ns_uri: [
    ["{urn:a b c d}r", "{urn:a b c d}x"],
    ["{urn:a\tb\nc\rd}r", "{urn:a\tb\nc\rd}x"]
  ],
  doctype_with_valid_ns: [["{urn:d}r", "{urn:p}x"]],
  doctype_with_undeclared_ns: [["r", "*"]],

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
  xmlns_nested_element_prefix: [["{urn:a}r", "*"]],
  empty_prefix_binding: [["r", "x"]],
  empty_prefix_rebind_nested: [["r", "x"]],

  undeclared: [["r", "*"]],
  undeclared_root: [["*"]],
  undeclared_attr: [["r", "x"]],
  undeclared_after_scope: [["r", "*"]],
  undeclared_attr_after_scope: [["r", "b"]],
  undeclared_in_skipped_branch: [["r", "a"]],
  undeclared_after_self_closing: [["r", "*"]],
  undeclared_attr_in_skipped_branch: [["r", "a"]],

  duplicate_expanded: [["r", "x"]],
  duplicate_expanded_inherited: [["r", "x"]],
  duplicate_expanded_reverse_order: [["r", "x"]],
  duplicate_expanded_three_prefixes: [["r", "x"]],
  duplicate_same_prefix: [["r", "x"]],
  duplicate_unprefixed: [["{urn:1}r", "{urn:1}x"]],
  duplicate_xml_attr: [["r"]],
  duplicate_xmlns_default: [["r"]],
  duplicate_xmlns_prefix: [["r"]],
  non_duplicate_default_vs_prefixed: [["{urn:1}r", "{urn:1}x"]],
  non_duplicate_rebound_prefix: [["{}r", "{}x"]],

  qname_multi_colon_el: [["r", "*"]],
  qname_multi_colon_attr: [["r", "x"]],
  qname_leading_colon_el: [["r", "*"]],
  qname_trailing_colon_el: [["r", "*"]],
  qname_leading_colon_attr: [["r", "x"]],
  qname_trailing_colon_attr: [["r", "x"]],
  qname_xmlns_empty_prefix: [["r", "x"]],
  qname_xmlns_colon_prefix: [["r", "x"]],
  qname_digit_local_el: [["r", "*"]],
  qname_hyphen_local_el: [["r", "*"]],
  qname_dot_local_el: [["r", "*"]],
  qname_digit_local_attr: [["r", "x"]],
  qname_xmlns_digit_prefix: [["r", "x"]],
  qname_xmlns_hyphen_prefix: [["r", "x"]],
  mismatched_prefix_same_uri: [["r", "*"]],
  unclosed_ns_element: [["{urn:1}r", "*"]],

  whitespace: [["{urn:a}r", "{urn:a}x"], ["{urn:a}r"]],
  mixed: [
    ["{http://www.w3.org/2005/Atom}feed", "{http://www.w3.org/2005/Atom}entry"],
    ["{*}feed", "{urn:m}entry"],
    ["{*}feed", "{*}entry"],
    ["{*}feed", "*", "{urn:m}meta"],
    ["{http://www.w3.org/2005/Atom}feed", "{http://www.w3.org/2005/Atom}entry", "{http://www.w3.org/2005/Atom}title"]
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
  adjacent_text_cdata: [
    ["{urn:t}r", "{urn:t}x"],
    ["{urn:t}r"]
  ],
  mixed_ns_siblings: [
    ["{urn:a}r", "{urn:a}x"],
    ["{urn:a}r", "{urn:b}x"],
    ["{urn:a}r", "{}x"],
    ["{urn:a}r", "{*}x"],
    ["{urn:a}r", "x"],
    ["{urn:a}r", "*"]
  ],
  attr_order_many: [
    ["{urn:a}r", "{urn:a}x"],
    ["{urn:a}r"]
  ],
  valid_name_chars_prefix: [
    ["{}r", "{urn:1}x"],
    ["{}r", "_a:x"]
  ],
  non_duplicate_diff_uris: [
    ["{}r", "{}x"]
  ],
  dup_after_shadow_rebind: [
    ["r", "c", "d"]
  ],
  reserved_xml_trailing_space: [["r", "x"]],
  reserved_xml_wrong_case: [["r", "x"]],
  reserved_xmlns_uri_nested: [["{urn:a}r", "*"]],
  reserved_xml_uri_default_nested: [["{urn:a}r", "*"]],
  nested_root_prefixed_attr: [
    ["{urn:1}r"],
    ["{urn:1}r", "{urn:1}c", "{urn:2}g"],
    ["{urn:1}r", "{urn:1}c", "{urn:1}s"],
    ["p:r", "{urn:1}c", "*"],
    ["{urn:1}r", "p:c", "p:g"]
  ],
  deep_nesting: [
    ["{urn:1}a", "{urn:1}b", "{urn:2}c", "{urn:3}d", "{urn:4}e", "{}f"],
    ["{*}a", "{*}b", "{*}c", "{*}d", "{urn:4}e"],
    ["{urn:1}a", "{urn:1}b", "{urn:2}c", "{urn:3}d", "{urn:2}e"],
    ["*", "{urn:1}b", "*", "{urn:3}d", "*", "{}f"]
  ]
}

const invalidPaths = [
  ["invalid_empty_local", "default_ns", ["{urn:a}r", "{urn:a}"]],
  ["invalid_colon_in_clark_local", "prefixed", ["{urn:p}r", "{urn:p}p:i"]],
  ["invalid_digit_clark_local", "default_ns", ["{urn:a}r", "{urn:a}1x"]],
  ["invalid_unclosed_brace", "default_ns", ["{urn:a"]],
  ["invalid_empty_braces", "default_ns", ["{}"]],
  ["invalid_space_in_literal", "default_ns", ["r x"]],
  ["invalid_empty_segment", "default_ns", [""]],
  ["invalid_clark_wildcard_local", "default_ns", ["{urn:a}*"]],
  ["invalid_any_ns_empty_local", "default_ns", ["{*}"]],
  ["invalid_any_ns_colon_local", "prefixed", ["{*}p:i"]],
  ["invalid_hyphen_clark_local", "default_ns", ["{urn:a}-x"]],
  ["invalid_dot_clark_local", "default_ns", ["{urn:a}.x"]],
  ["invalid_digit_literal", "default_ns", ["1root"]],
  ["valid_colon_literal_not_found", "default_ns", ["a:b:c"]],
  ["valid_leading_colon_literal_not_found", "default_ns", [":colon"]]
]

const roundtripDocs = [
  ["default_ns", ["{urn:a}r"]],
  ["default_rebind", ["{urn:1}r"]],
  ["sibling_isolation", ["{}r"]],
  ["self_closing_ns", ["{urn:r}r"]],
  ["prefixed", ["{urn:p}r"]],
  ["redeclared", ["{}r"]],
  ["inherited", ["{urn:d}r"]],
  ["multi_prefix_same_uri", ["{}r"]],
  ["attr_no_default_ns", ["{urn:1}r"]],
  ["attr_default_unprefixed", ["{urn:d}r"]],
  ["default_and_prefix_same_uri", ["{urn:u}r"]],
  ["xml_prefix", ["{}r"]],
  ["xml_explicit_valid", ["{}r"]],
  ["xml_like_prefixes", ["{}r"]],
  ["xmlns_local_attr_name", ["{}r"]],
  ["xml_standard_attrs", ["{urn:d}r"]],
  ["attr_before_xmlns_decl", ["{}r"]],
  ["self_declared_element_prefix", ["{urn:p}r"]],
  ["self_rebind_element_prefix", ["{urn:1}r"]],
  ["multi_level_shadow", ["{urn:0}r"]],
  ["default_toggle_chain", ["{urn:1}r"]],
  ["recursive_same_name", ["{urn:1}a"]],
  ["backtrack_siblings", ["{urn:1}r"]],
  ["nested_default_with_prefixed_attr", ["{urn:d}r"]],
  ["same_uri_different_prefixes_nested", ["{urn:x}r"]],
  ["braces_in_ns_uri", ["{urn:a}b}r"]],
  ["entities_charref_in_ns_uri", ["{urn:a&b/c}r"]],
  ["ws_normalized_in_ns_uri", ["{urn:a b c d}r"]],
  ["entity_in_ns_uri", ["{urn:a&b}r"]],
  ["cdata_comment_pi", ["{urn:d}r"]],
  ["adjacent_text_cdata", ["{urn:t}r"]],
  ["mixed", ["{http://www.w3.org/2005/Atom}feed"]],
  ["deep_nesting", ["{urn:1}a"]],
  ["unicode_names_and_uri", ["{urn:日本語}r"]],
  ["empty_doc_root_only", ["{urn:only}r"]],
  ["mixed_ns_siblings", ["{urn:a}r"]],
  ["attr_order_many", ["{urn:a}r"]],
  ["valid_name_chars_prefix", ["{}r"]],
  ["non_duplicate_diff_uris", ["{}r"]],
  ["nested_root_prefixed_attr", ["{urn:1}r"]]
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
        cases.push({ id: docName + "/" + path.join("/"), op: "elements", in: { doc, path }, out })
      }
    }
    for (const [id, docName, path] of invalidPaths) {
      const doc = docs[docName]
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
      cases.push({ id: "invalid_path/" + id, op: "elements", in: { doc, path }, out })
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
      cases.push({ id: "roundtrip/" + docName, op: "roundtrip", in: { doc, path }, out })
    }
    return cases
  }
}
