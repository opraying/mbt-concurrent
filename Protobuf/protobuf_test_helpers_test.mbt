///|
/// Bytes from hex chunks.
fn hex(parts : Array[String]) -> Bytes {
  let out : Array[Byte] = []
  for part in parts {
    let n = part.length()
    let mut i = 0
    while i + 1 < n {
      out.push((hex_digit(part[i]) * 16 + hex_digit(part[i + 1])).to_byte())
      i += 2
    }
  }
  Bytes::from_array(out)
}

///|
fn hex_digit(c : UInt16) -> Int32 {
  let c = c.to_int()
  if c >= 0x30 && c <= 0x39 {
    c - 0x30
  } else if c >= 0x61 && c <= 0x66 {
    c - 0x61 + 10
  } else {
    c - 0x41 + 10
  }
}

///|
fn to_hex(b : BytesView) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder()
  for x in b {
    let n = x.to_int()
    sb.write_char(digits[n >> 4].unsafe_to_char())
    sb.write_char(digits[n & 15].unsafe_to_char())
  }
  sb.to_string()
}

///|
let golden_registry_cache : Ref[@Protobuf.ProtobufRegistry?] = { val: None, }

///|
fn golden_registry() -> @Protobuf.ProtobufRegistry {
  match golden_registry_cache.val {
    Some(r) => r
    None => {
      let r = @Protobuf.ProtobufRegistry::from_file_descriptor_set(
        golden_set_bytes(),
      ) catch {
        e => abort("golden set: \{e}")
      }
      golden_registry_cache.val = Some(r)
      r
    }
  }
}

///|
fn golden_message(name : String) -> @Protobuf.MessageDescriptor {
  match golden_registry().get_message(name) {
    Some(d) => d
    None => abort("no message \{name}")
  }
}

///|
#callsite(autofill(loc))
fn assert_message_eq(
  actual : @Protobuf.ProtobufMessage,
  expected : @Protobuf.ProtobufMessage,
  loc~ : SourceLoc,
) -> Unit raise {
  if actual != expected {
    fail(
      "messages differ\n  actual:   \{actual}\n  expected: \{expected}",
      loc~,
    )
  }
}

///|
#callsite(autofill(loc))
fn assert_decode_error(
  d : @Protobuf.MessageDescriptor,
  bytes : Bytes,
  message : String,
  path : Array[@Protobuf.ProtobufPathSegment],
  loc~ : SourceLoc,
) -> Unit raise {
  match
    (Ok(@Protobuf.ProtobufMessage::decode(d, bytes)) catch { e => Err(e) }) {
    Ok(m) => fail("expected a decode error, got \{m}", loc~)
    Err(@Protobuf.ProtobufMessageError(message=m, path=p)) => {
      assert_eq(m, message, loc~)
      assert_eq(p, path, loc~)
    }
  }
}

///|
#callsite(autofill(loc))
fn assert_encode_error(
  d : @Protobuf.MessageDescriptor,
  value : @Protobuf.ProtobufMessage,
  message : String,
  loc~ : SourceLoc,
) -> Unit raise {
  match (Ok(value.encode(d)) catch { e => Err(e) }) {
    Ok(b) => fail("expected an encode error, got \{to_hex(b)}", loc~)
    Err(@Protobuf.ProtobufMessageError(message=m, ..)) =>
      assert_eq(m, message, loc~)
  }
}

///|
fn describe_value_type(t : @Protobuf.ValueType) -> String {
  match t {
    Scalar(s) => s.scalar.name() + (if s.validate_utf8 { "" } else { "/lax" })
    Enum(e) =>
      "enum " + e.type_name + (if e.open { "/open" } else { "/closed" })
    Message(m, delimited~) =>
      "message " + m.type_name + (if delimited { "/delimited" } else { "" })
  }
}

///|
fn describe_presence(p : @Protobuf.Presence) -> String {
  match p {
    Implicit => "implicit"
    Explicit => "explicit"
    Required => "required"
  }
}

///|
/// One line per field, extension and method, in the format of the Effect
/// oracle in the golden vectors.
fn describe_registry(reg : @Protobuf.ProtobufRegistry) -> Array[String] {
  let lines = []
  fn walk(m : @Protobuf.MessageDescriptor) {
    for f in m.fields {
      let kind = match f.kind {
        Singular(p) => "singular/" + describe_presence(p)
        List(packed~) => "list/" + (if packed { "packed" } else { "expanded" })
        Map(key~) => "map/" + key.scalar.name()
      }
      let oneof = match f.oneof {
        Some(o) => " oneof " + o.name
        None => ""
      }
      lines.push(
        "\{m.type_name}.\{f.name} = \{f.number} \{kind} \{describe_value_type(f.value_type)}\{oneof}",
      )
    }
    for n in m.messages {
      walk(n)
    }
  }
  for file in reg.files {
    for m in file.messages {
      walk(m)
    }
    for x in file.extensions {
      let kind = match x.field.kind {
        Singular(p) => "singular/" + describe_presence(p)
        List(..) => "list"
        Map(..) => "map"
      }
      lines.push(
        "ext \{x.type_name} -> \{x.extendee.type_name} = \{x.field.number} \{kind}",
      )
    }
    for s in file.services {
      for mm in s.methods {
        let idem = match mm.idempotency {
          Unknown => "unknown"
          NoSideEffects => "noSideEffects"
          Idempotent => "idempotent"
        }
        lines.push(
          "rpc \{s.type_name}.\{mm.name} \{mm.input.type_name} -> \{mm.output.type_name} \{mm.client_streaming} \{mm.server_streaming} \{idem}",
        )
      }
    }
  }
  lines
}
