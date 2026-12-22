/// - **Overlay**: raii-async — XML namespace bindings for `Xml::elements_ns`, `Xml::attribute`, and `Xml::resolve_qname` (Effect #11406 / `d9fe5d64`, merged after 4.2.0; the 4.2.0 equivalent is `Xml.decodeString` with `namespaces: "strict"` plus Clark-notation `Xml.elements` paths, which `elements_ns` matches, oracle `xml_namespaces`).

///|
let xml_namespace_uri : String = "http://www.w3.org/XML/1998/namespace"

///|
let xmlns_namespace_uri : String = "http://www.w3.org/2000/xmlns/"

///|
/// Namespace bindings in scope at a collected XML element (Effect `Xml.Namespaces`).
///
/// `declarations` maps prefixes to namespace URIs (`""` denotes the default
/// namespace; an empty URI clears it). `parent` links to inherited bindings,
/// including those declared on ancestors outside the collected subtree.
/// The reserved `xml` prefix is always bound implicitly and omitted here.
#derive(Eq, @debug.Debug)
pub(all) struct XmlNamespaces {
  declarations : Map[String, String]
  parent : XmlNamespaces?
}

///|
pub impl Show for XmlNamespaces with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend XmlNamespaces with Show::{output}

///|
/// Resolved qualified name returned by `Xml::resolve_qname`, with
/// `namespace_uri: ""` when no namespace applies (Effect `Xml.QName`).
#derive(Eq, @debug.Debug)
pub(all) struct XmlQName {
  namespace_uri : String
  local_name : String
}

///|
pub impl Show for XmlQName with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend XmlQName with Show::{output}

///|
/// Child node of a namespace-aware `XmlElement`.
#derive(Eq, @debug.Debug)
pub(all) enum XmlElementChild {
  ChildElement(XmlElement)
  ChildText(String)
}

///|
pub impl Show for XmlElementChild with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend XmlElementChild with Show::{output}

///|
/// Collected XML element carrying resolved `namespace_uri`, `local_name`, and
/// inherited `namespaces` bindings (Effect `Xml.Element` with `namespaces: "strict"`).
#derive(Eq, @debug.Debug)
pub(all) struct XmlElement {
  name : String
  namespace_uri : String?
  local_name : String?
  namespaces : XmlNamespaces?
  attributes : Array[(String, String)]
  children : Array[XmlElementChild]
}

///|
pub impl Show for XmlElement with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend XmlElement with Show::{output}

///|
fn empty_xml_namespaces() -> XmlNamespaces {
  { declarations: Map([]), parent: None, }
}

///|
fn lookup_xml_namespace(namespaces : XmlNamespaces, prefix : String) -> String? {
  if prefix == "xml" {
    return Some(xml_namespace_uri)
  }
  let mut cur : XmlNamespaces? = Some(namespaces)
  while cur is Some(scope) {
    if scope.declarations.get(prefix) is Some(uri) {
      return Some(uri)
    }
    cur = scope.parent
  }
  None
}

///|
fn declare_xml_namespaces(
  parent : XmlNamespaces?,
  attributes : ArrayView[(String, String)],
) -> XmlNamespaces? {
  let mut decls : Map[String, String]? = None
  for pair in attributes {
    let (name, value) = pair
    let prefix : String? = if name == "xmlns" {
      Some("")
    } else if name.has_prefix("xmlns:") {
      let p = name.clamped_view(start=6).to_owned()
      if p.is_empty() {
        None
      } else {
        Some(p)
      }
    } else {
      None
    }
    match prefix {
      Some(p) if p != "xml" && p != "xmlns" => {
        let map = match decls {
          Some(m) => m
          None => {
            let m : Map[String, String] = Map([])
            decls = Some(m)
            m
          }
        }
        map[p] = value
      }
      _ => ()
    }
  }
  match decls {
    Some(declarations) => Some({ declarations, parent, })
    None => parent
  }
}

///|
/// Return the index of `:` in a valid QName, `-1` when unprefixed, or `-2` when invalid.
fn xml_qname_colon(name : String) -> Int32 {
  let chars = name.to_array()
  let mut colon = -1
  for i, ch in chars {
    if ch == ':' {
      if colon != -1 {
        return -2
      }
      colon = i
    }
  }
  if colon == -1 {
    return -1
  }
  if colon == 0 ||
    colon == chars.length() - 1 ||
    !is_xml_name_start(chars[colon + 1]) {
    return -2
  }
  colon
}

///|
fn xml_namespaces_of(element : XmlElement) -> XmlNamespaces raise XmlError {
  match element.namespaces {
    Some(ns) => ns
    None =>
      raise XmlError(
        kind=InvalidEvent,
        message="Xml: element <\{element.name}> has no namespaces: collect with Xml::elements_ns",
        line=None,
        column=None,
      )
  }
}

///|
/// Return an attribute's value on `element` matched by `namespace_uri` and
/// `local_name`, or `None` if absent (Effect `Xml.attribute` from #11406; not exported by Effect 4.2.0).
///
/// Raises `XmlError(kind=InvalidEvent)` if `element.namespaces` is `None`.
pub fn Xml::attribute(
  element : XmlElement,
  namespace_uri : String,
  local_name : String,
) -> String? raise XmlError {
  let namespaces = xml_namespaces_of(element)
  if namespace_uri == xmlns_namespace_uri {
    let target = if local_name == "xmlns" {
      "xmlns"
    } else {
      "xmlns:\{local_name}"
    }
    for pair in element.attributes {
      if pair.0 == target {
        return Some(pair.1)
      }
    }
    return None
  }
  if namespace_uri == "" {
    if local_name == "xmlns" || local_name.contains(":") {
      return None
    }
    for pair in element.attributes {
      if pair.0 == local_name {
        return Some(pair.1)
      }
    }
    return None
  }
  for pair in element.attributes {
    let (name, value) = pair
    let colon = name.length() - local_name.length() - 1
    if colon > 0 &&
      name.code_unit_at(colon) == ':' &&
      name.has_suffix(local_name) {
      let prefix = name.clamped_view(end=colon).to_owned()
      if lookup_xml_namespace(namespaces, prefix) == Some(namespace_uri) {
        return Some(value)
      }
    }
  }
  None
}

///|
/// Resolve a qualified name in a value (such as `"tns:Order"`) against
/// `element`'s in-scope namespace bindings, returning `None` for an invalid
/// name or undeclared prefix (Effect `Xml.resolveQName` from #11406; not exported by Effect 4.2.0).
///
/// Ignores leading and trailing XML whitespace. An unprefixed value uses the
/// default namespace (`""`), unlike unprefixed attributes.
/// Raises `XmlError(kind=InvalidEvent)` if `element.namespaces` is `None`.
pub fn Xml::resolve_qname(
  element : XmlElement,
  value : String,
) -> XmlQName? raise XmlError {
  let namespaces = xml_namespaces_of(element)
  let chars = value.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && is_xml_ws(chars[start]) {
    start += 1
  }
  while end > start && is_xml_ws(chars[end - 1]) {
    end -= 1
  }
  let name = String::from_array(chars[start:end])
  if !xml_is_valid_name(name) {
    return None
  }
  let colon = xml_qname_colon(name)
  if colon == -2 {
    return None
  }
  if colon == -1 {
    let uri = lookup_xml_namespace(namespaces, "").unwrap_or("")
    return Some({ namespace_uri: uri, local_name: name, })
  }
  let name_chars = name.to_array()
  let prefix = String::from_array(name_chars[:colon])
  let local_name = String::from_array(name_chars[colon + 1:])
  match lookup_xml_namespace(namespaces, prefix) {
    Some(uri) => Some({ namespace_uri: uri, local_name, })
    None => None
  }
}

///|
/// Namespaces in XML 1.0 constraints for one start tag, checked against the
/// bindings in scope after its own declarations (\`scope\`): reserved prefixes
/// and namespace names, empty prefix bindings, undeclared prefixes on the
/// element or its attributes, malformed qualified names, and attributes with
/// the same expanded name. Returns the violation, if any (Effect's
/// \`namespaces: "strict"\` decoder fails with a \`Syntax\` error).
fn xml_namespace_violation(
  name : String,
  attributes : ArrayView[(String, String)],
  scope : XmlNamespaces,
) -> String? {
  for pair in attributes {
    let (attr, value) = pair
    if attr.has_prefix("xmlns:") {
      let prefix = attr.clamped_view(start=6).to_owned()
      if prefix.is_empty() ||
        !xml_is_valid_name(prefix) ||
        xml_qname_colon(prefix) != -1 {
        return Some("'\{attr}' is not a valid qualified name")
      }
      if prefix == "xmlns" {
        return Some("the xmlns prefix must not be declared")
      }
      if prefix == "xml" {
        if value != xml_namespace_uri {
          return Some("the xml prefix must be bound to \{xml_namespace_uri}")
        }
        continue
      }
      if value == "" {
        return Some(
          "the prefix '\{prefix}' must not be bound to an empty namespace",
        )
      }
      if value == xml_namespace_uri || value == xmlns_namespace_uri {
        return Some(
          "the reserved namespace \{value} must not be bound to '\{prefix}'",
        )
      }
    } else if attr == "xmlns" {
      if value == xml_namespace_uri || value == xmlns_namespace_uri {
        return Some(
          "the reserved namespace \{value} must not be the default namespace",
        )
      }
    }
  }
  let colon = xml_qname_colon(name)
  if colon == -2 {
    return Some("'\{name}' is not a valid qualified name")
  }
  if colon > 0 {
    let prefix = String::from_array(name.to_array()[:colon])
    if prefix == "xmlns" {
      return Some("element '\{name}' must not use the xmlns prefix")
    }
    if lookup_xml_namespace(scope, prefix) is None {
      return Some(
        "undeclared namespace prefix '\{prefix}' on element '\{name}'",
      )
    }
  }
  let seen : Array[(String, String)] = []
  for pair in attributes {
    let attr = pair.0
    if attr == "xmlns" || attr.has_prefix("xmlns:") {
      continue
    }
    let attr_colon = xml_qname_colon(attr)
    if attr_colon == -2 {
      return Some("'\{attr}' is not a valid qualified name")
    }
    if attr_colon < 0 {
      continue
    }
    let chars = attr.to_array()
    let prefix = String::from_array(chars[:attr_colon])
    let local_name = String::from_array(chars[attr_colon + 1:])
    guard lookup_xml_namespace(scope, prefix) is Some(uri) else {
      return Some(
        "undeclared namespace prefix '\{prefix}' on attribute '\{attr}'",
      )
    }
    if seen.contains((uri, local_name)) {
      return Some(
        "attribute '\{attr}' repeats the expanded name {\{uri}}\{local_name}",
      )
    }
    seen.push((uri, local_name))
  }
  None
}

///|
priv enum PathSegment {
  Wildcard
  Literal(String)
  Clark(String?, String) // None namespace = {*}local
}

///|
fn parse_xml_path_segment(seg : String) -> PathSegment? {
  if seg == "*" {
    return Some(Wildcard)
  }
  if xml_is_valid_name(seg) {
    return Some(Literal(seg))
  }
  if seg.has_prefix("{") {
    let mut close = -1
    for i = seg.length() - 1; i >= 1; i = i - 1 {
      if seg.code_unit_at(i) == '}' {
        close = i
        break
      }
    }
    if close > 0 && close + 1 < seg.length() {
      let local_part = seg.clamped_view(start=close + 1).to_owned()
      if xml_is_valid_name(local_part) && !local_part.contains(":") {
        let ns_part = seg.clamped_view(start=1, end=close).to_owned()
        let ns_opt : String? = if ns_part == "*" { None } else { Some(ns_part) }
        return Some(Clark(ns_opt, local_part))
      }
    }
  }
  None
}

///|
fn resolve_element_name(
  name : String,
  scope : XmlNamespaces,
) -> (String, String) {
  let colon = xml_qname_colon(name)
  if colon < 0 {
    (lookup_xml_namespace(scope, "").unwrap_or(""), name)
  } else {
    let chars = name.to_array()
    let prefix = String::from_array(chars[:colon])
    let local_name = String::from_array(chars[colon + 1:])
    (lookup_xml_namespace(scope, prefix).unwrap_or(""), local_name)
  }
}

///|
fn segment_matches(
  seg : PathSegment,
  raw_name : String,
  ns_uri : String,
  local_name : String,
) -> Bool {
  match seg {
    Wildcard => true
    Literal(s) => raw_name == s
    Clark(None, l) => local_name == l
    Clark(Some(ns), l) => ns_uri == ns && local_name == l
  }
}

///|
/// Collect namespace-aware `XmlElement` trees along `path` (or at `depth` when
/// `path` is empty), preserving inherited namespace bindings from ancestors
/// outside the collected subtree (Effect `Xml.elements` with `namespaces: "strict"`).
/// As Effect's strict decoder, every start tag of the document must be
/// namespace-well-formed: an undeclared prefix, a rebound `xml`/`xmlns`
/// prefix or namespace, a prefix bound to `""` or two attributes with the
/// same expanded name fail with a `Syntax` `XmlError`.
pub fn Xml::elements_ns(
  path~ : ArrayView[String] = [],
  depth~ : Int32 = 1,
) -> @Stream.Channel[XmlElement, XmlEvent, XmlError, XmlError, Unit, Unit] {
  let segments : Array[PathSegment] = []
  let mut invalid_segment : String? = None
  for seg in path {
    match parse_xml_path_segment(seg) {
      Some(parsed) => segments.push(parsed)
      None => if invalid_segment is None { invalid_segment = Some(seg) }
    }
  }
  let use_path = !segments.is_empty()
  let target_depth = if depth < 1 { 1 } else { depth }
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let stack : Array[
      (
        String,
        String,
        String,
        XmlNamespaces,
        Array[(String, String)],
        Array[XmlElementChild],
      ),
    ] = []
    let scopes : Array[XmlNamespaces?] = []
    let mut matched = 0
    let mut done = false
    async fn() -> @Stream.ChannelStep[XmlElement, XmlError, Unit] noraise {
      if done {
        return Done(())
      }
      if invalid_segment is Some(seg) {
        done = true
        return Halt(
          @Concurrent.Cause::fail(
            XmlError(
              kind=InvalidEvent,
              message="Xml: invalid element name in path: \"\{seg}\"",
              line=None,
              column=None,
            ),
          ),
        )
      }
      while true {
        match upstream.next() {
          Emit(events) => {
            let out : Array[XmlElement] = []
            for ev in events {
              match ev {
                StartElement(name~, attributes~) => {
                  let cur_depth = scopes.length()
                  let parent = if cur_depth > 0 {
                    scopes[cur_depth - 1]
                  } else {
                    None
                  }
                  let collecting = !stack.is_empty()
                  // Every start tag is checked, as Effect's strict decoder
                  // checks the whole document, not only collected subtrees.
                  let checked_scope = declare_xml_namespaces(
                    parent,
                    attributes[:],
                  ).unwrap_or(empty_xml_namespaces())
                  if xml_namespace_violation(name, attributes[:], checked_scope)
                    is Some(message) {
                    done = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        XmlError(kind=Syntax, message~, line=None, column=None),
                      ),
                    )
                  }
                  if use_path {
                    let next_scope = declare_xml_namespaces(
                      parent,
                      attributes[:],
                    )
                    let eff_scope = next_scope.unwrap_or(empty_xml_namespaces())
                    let (ns_uri, local_name) = resolve_element_name(
                      name, eff_scope,
                    )
                    if !collecting &&
                      (
                        matched != cur_depth ||
                        cur_depth >= segments.length() ||
                        !segment_matches(
                          segments[cur_depth],
                          name,
                          ns_uri,
                          local_name,
                        )
                      ) {
                      scopes.push(next_scope)
                      continue
                    }
                    scopes.push(next_scope)
                    if !collecting {
                      matched += 1
                      if matched < segments.length() {
                        continue
                      }
                    }
                    stack.push(
                      (name, ns_uri, local_name, eff_scope, attributes, []),
                    )
                  } else {
                    let next_scope = declare_xml_namespaces(
                      parent,
                      attributes[:],
                    )
                    scopes.push(next_scope)
                    if scopes.length() >= target_depth {
                      let eff_scope = next_scope.unwrap_or(
                        empty_xml_namespaces(),
                      )
                      let (ns_uri, local_name) = resolve_element_name(
                        name, eff_scope,
                      )
                      stack.push(
                        (name, ns_uri, local_name, eff_scope, attributes, []),
                      )
                    }
                  }
                }
                Text(t) =>
                  if !stack.is_empty() {
                    let (_, _, _, _, _, children) = stack[stack.length() - 1]
                    if !children.is_empty() {
                      match children[children.length() - 1] {
                        ChildText(prev) =>
                          children[children.length() - 1] = ChildText(prev + t)
                        _ => children.push(ChildText(t))
                      }
                    } else {
                      children.push(ChildText(t))
                    }
                  }
                EndElement(name~) => {
                  if scopes.is_empty() {
                    done = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        XmlError(
                          kind=InvalidEvent,
                          message="Unexpected EndElement '\{name}'",
                          line=None,
                          column=None,
                        ),
                      ),
                    )
                  }
                  if !stack.is_empty() {
                    match stack.pop() {
                      Some(
                        (
                          open_name,
                          ns_uri,
                          local_name,
                          ns_scope,
                          attrs,
                          children,
                        ),
                      ) => {
                        if open_name != name {
                          done = true
                          return Halt(
                            @Concurrent.Cause::fail(
                              XmlError(
                                kind=InvalidEvent,
                                message="Mismatched EndElement '\{name}' for '\{open_name}'",
                                line=None,
                                column=None,
                              ),
                            ),
                          )
                        }
                        let el : XmlElement = {
                          name: open_name,
                          namespace_uri: Some(ns_uri),
                          local_name: Some(local_name),
                          namespaces: Some(ns_scope),
                          attributes: attrs,
                          children,
                        }
                        if stack.is_empty() {
                          out.push(el)
                        } else {
                          let (_, _, _, _, _, parent_children) = stack[stack.length() -
                            1]
                          parent_children.push(ChildElement(el))
                        }
                      }
                      None => ()
                    }
                  }
                  if use_path && matched == scopes.length() {
                    matched -= 1
                  }
                  ignore(scopes.pop())
                }
                Declaration(..)
                | Doctype(..)
                | Comment(_)
                | ProcessingInstruction(..) => ()
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(_) => {
            done = true
            if !scopes.is_empty() {
              return Halt(
                @Concurrent.Cause::fail(
                  XmlError(
                    kind=InvalidEvent,
                    message="events ended inside an element",
                    line=None,
                    column=None,
                  ),
                ),
              )
            }
            return Done(())
          }
          Halt(c) => {
            done = true
            return Halt(c)
          }
        }
      }
      Done(())
    }
  })
}
