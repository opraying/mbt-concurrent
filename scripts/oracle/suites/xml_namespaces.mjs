// Xml namespaces: elements collected along a path, with Clark-notation
// segments ({uri}local, {*}local, {}local), and the namespace and local name
// resolved for every collected element. Effect decodes with
// namespaces: "strict" and collects with Xml.elements;
// Encoding/oracle_xml_namespaces_test.mbt runs Xml::decode_string and
// Xml::elements_ns on the same documents and paths.

const docs = {
  default_ns: '<r xmlns="urn:a"><x k="1"/><y xmlns="">t</y></r>',
  prefixed: '<p:r xmlns:p="urn:p"><p:i a="1" p:b="2">v</p:i><i/></p:r>',
  redeclared: '<r xmlns:a="urn:1"><a:x><a:y xmlns:a="urn:2"><a:z/></a:y></a:x><a:x/></r>',
  inherited: '<r xmlns:i="urn:i" xmlns="urn:d"><a i:t="v"><b/><c xmlns=""><d/></c></a></r>',
  xml_prefix: '<r xml:lang="en"><x xml:space="preserve"> </x></r>',
  whitespace: '<r xmlns="urn:a">\n  <x>1</x>\n  <x>2</x>\n</r>',
  mixed: '<feed xmlns="http://www.w3.org/2005/Atom" xmlns:m="urn:m"><entry><title>A</title><m:meta m:k="v">1</m:meta></entry><m:entry/><entry/></feed>',
  undeclared: '<r><q:x/></r>',
  undeclared_attr: '<r xmlns:p="urn:p"><x q:a="1"/></r>',
  reserved_rebind: '<r xmlns:xml="urn:wrong"><x/></r>',
  duplicate_expanded: '<r xmlns:a="urn:1" xmlns:b="urn:1"><x a:k="1" b:k="2"/></r>'
}

const paths = {
  default_ns: [["{urn:a}r", "{urn:a}x"], ["{urn:a}r", "{}y"], ["{*}r", "*"], ["r", "x"], ["{}r", "*"]],
  prefixed: [["{urn:p}r", "{urn:p}i"], ["{urn:p}r", "{}i"], ["p:r", "p:i"], ["{*}r", "{*}i"], ["{urn:p}r"]],
  redeclared: [["r", "{urn:1}x"], ["r", "{urn:1}x", "{urn:2}y"], ["r", "*", "{*}y", "{urn:2}z"]],
  inherited: [["{urn:d}r", "{urn:d}a"], ["{*}r", "{*}a", "{}c"], ["{*}r", "{*}a", "{urn:d}b"]],
  xml_prefix: [["r", "x"], ["{}r"]],
  whitespace: [["{urn:a}r", "{urn:a}x"], ["{urn:a}r"]],
  mixed: [["{http://www.w3.org/2005/Atom}feed", "{http://www.w3.org/2005/Atom}entry"], ["{*}feed", "{urn:m}entry"], ["{*}feed", "{*}entry"], ["{*}feed", "*", "{urn:m}meta"]],
  undeclared: [["r", "*"]],
  undeclared_attr: [["r", "x"]],
  reserved_rebind: [["r", "x"]],
  duplicate_expanded: [["r", "x"]]
}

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
    return cases
  }
}
