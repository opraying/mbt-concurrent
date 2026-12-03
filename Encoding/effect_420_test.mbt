///|
test "Encoding 4.2.0: Ini::parse replaces scalar and array values with matching sections and merges repeated sections (eb384450)" {
  let parsed = @Encoding.Ini::parse(
    "a=1\nempty=1\nitems[]=1\nparent[]=1\n\n[a]\nb=2\n\n[a]\nc=3\n\n[empty]\n\n[items]\nk=v\n\n[parent.child]\nk=v\n",
  )
  assert_eq(
    parsed,
    Json::object({
      "a": Json::object({ "b": Json::string("2"), "c": Json::string("3") }),
      "empty": Json::object({}),
      "items": Json::object({ "k": Json::string("v") }),
      "parent": Json::object({
        "child": Json::object({ "k": Json::string("v") }),
      }),
    }),
  )
}

///|
test "Encoding 4.2.0: SchemaBinary::to_codec validates values on encode (45cbe18e)" {
  let age_schema = @Schema.Schema::int().check(
    @Schema.is_greater_than_or_equal_to(0),
  )
  let codec = @Encoding.SchemaBinary::to_codec(age_schema)
  let ok_res : Result[Bytes, @Encoding.EncodingError] = Ok(codec.encode(42)) catch {
    err => Err(err)
  }
  let bad_res : Result[Bytes, @Encoding.EncodingError] = Ok(codec.encode(-1)) catch {
    err => Err(err)
  }
  assert_true(ok_res is Ok(_))
  assert_true(bad_res is Err(_))
}

///|
async test "Encoding 4.2.0: Xml::elements_ns preserves inherited namespaces for attribute and resolve_qname (d9fe5d64)" {
  let xsi = "http://www.w3.org/2001/XMLSchema-instance"
  let xml = "<r xmlns:i=\"\{xsi}\" xmlns:t=\"urn:t\"><a xmlns=\"urn:d\" i:type=\"t:Order\" xml:lang=\"en\" n=\"1\"><c xmlns=\"\" xmlns:t=\"urn:u\"/><b/></a></r>"
  let collected = @Stream.Stream::succeed(xml)
    .pipe_through_channel(@Encoding.Xml::decode_string())
    .pipe_through_channel(@Encoding.Xml::elements_ns(path=["r", "a"]))
    .run_collect()
  let a = match collected {
    Success(arr) => {
      assert_eq(arr.length(), 1)
      arr[0]
    }
    _ => fail("expected element <a>")
  }
  assert_eq(a.children.length(), 2)
  let c = match a.children[0] {
    ChildElement(el) => el
    _ => fail("expected <c>")
  }
  let b = match a.children[1] {
    ChildElement(el) => el
    _ => fail("expected <b>")
  }
  // Inherit bindings from outside the collected tree
  assert_eq(
    @Encoding.Xml::resolve_qname(b, " t:Item\n"),
    Some({ namespace_uri: "urn:t", local_name: "Item", }),
  )
  assert_eq(
    @Encoding.Xml::resolve_qname(b, "Item"),
    Some({ namespace_uri: "urn:d", local_name: "Item", }),
  )
  assert_eq(
    @Encoding.Xml::resolve_qname(c, "t:Item"),
    Some({ namespace_uri: "urn:u", local_name: "Item", }),
  )
  assert_eq(
    @Encoding.Xml::resolve_qname(c, "Item"),
    Some({ namespace_uri: "", local_name: "Item", }),
  )
  assert_eq(@Encoding.Xml::resolve_qname(b, "p:Item"), None)
  // Match attributes by namespace URI
  assert_eq(@Encoding.Xml::attribute(a, xsi, "type"), Some("t:Order"))
  assert_eq(
    @Encoding.Xml::attribute(a, "http://www.w3.org/XML/1998/namespace", "lang"),
    Some("en"),
  )
  assert_eq(@Encoding.Xml::attribute(a, "", "n"), Some("1"))
  assert_eq(@Encoding.Xml::attribute(a, "urn:d", "n"), None)
  // Read only element-local declarations in the xmlns namespace
  let xmlns = "http://www.w3.org/2000/xmlns/"
  assert_eq(@Encoding.Xml::attribute(a, xmlns, "xmlns"), Some("urn:d"))
  assert_eq(@Encoding.Xml::attribute(c, xmlns, "t"), Some("urn:u"))
  assert_eq(@Encoding.Xml::attribute(a, xmlns, "t"), None)
  // Plain element without namespaces raises XmlError
  let plain : @Encoding.XmlElement = {
    name: "a",
    namespace_uri: None,
    local_name: None,
    namespaces: None,
    attributes: [("n", "1")],
    children: [],
  }
  let attr_res : Result[String?, Error] = Ok(
    @Encoding.Xml::attribute(plain, "", "n"),
  ) catch {
    err => Err(err)
  }
  assert_true(attr_res is Err(_))
  let qn_res : Result[@Encoding.XmlQName?, Error] = Ok(
    @Encoding.Xml::resolve_qname(plain, "a"),
  ) catch {
    err => Err(err)
  }
  assert_true(qn_res is Err(_))
}
