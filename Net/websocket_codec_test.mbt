///|
fn ws_hex(s : String) -> Bytes {
  let out = FixedArray::make(s.length() / 2, b'\x00')
  let nib = (c : Int32) => {
    if c >= 97 {
      c - 87
    } else if c >= 65 {
      c - 55
    } else {
      c - 48
    }
  }
  for i in 0..<(s.length() / 2) {
    out[i] = (nib(s[2 * i].to_int()) * 16 + nib(s[2 * i + 1].to_int())).to_byte()
  }
  Bytes::from_array(out[:])
}

///|
/// The RFC 6455 section 5.7 masking key.
let ws_key : Bytes = b"\x37\xfa\x21\x3d"

///|
/// Feed `input` to a fresh decoder (optionally one byte at a time) and collect
/// events until it needs more bytes; the first violation becomes Err.
fn ws_decode(
  input : Bytes,
  role~ : @Net.WebSocketRole = Server,
  chop~ : Bool = false,
  max_frame_size~ : Int32 = 16777216,
  max_message_size~ : Int32 = 16777216,
) -> Result[Array[@Net.WebSocketEvent], (Int32, String)] {
  let d = @Net.WebSocketDecoder::new(
    role~,
    max_frame_size=Some(max_frame_size),
    max_message_size=Some(max_message_size),
  )
  let events : Array[@Net.WebSocketEvent] = []
  let step = if chop { 1 } else { input.length() }
  let mut off = 0
  while off < input.length() || off == 0 {
    let n = if off + step > input.length() {
      input.length() - off
    } else {
      step
    }
    d.feed(input[off:off + n])
    off = off + n
    for ;; {
      let next = d.next() catch {
        @Net.WebSocketProtocolError(code~, reason~) =>
          return Err((code, reason))
      }
      match next {
        Some(e) => events.push(e)
        None => break
      }
    }
    if input.length() == 0 {
      break
    }
  }
  Ok(events)
}

///|
fn ws_next(d : @Net.WebSocketDecoder) -> Result[@Net.WebSocketEvent?, Int32] {
  Ok(d.next()) catch {
    @Net.WebSocketProtocolError(code~, ..) => Err(code)
  }
}

///|
/// Client-to-server frame (masked with the RFC key).
fn ws_c(
  opcode : @Net.WebSocketOpcode,
  payload : Bytes,
  fin~ : Bool = true,
  rsv~ : Int32 = 0,
) -> Bytes {
  @Net.WebSocketFrame::{ fin, rsv, opcode, payload, }.encode(mask_key=ws_key)
}

///|
fn ws_cat(parts : Array[Bytes]) -> Bytes {
  let out : Array[Byte] = []
  for p in parts {
    for b in p {
      out.push(b)
    }
  }
  Bytes::from_array(out[:])
}

///|
fn ws_code(r : Result[Array[@Net.WebSocketEvent], (Int32, String)]) -> Int32 {
  match r {
    Ok(_) => 0
    Err((code, _)) => code
  }
}

///|
test "WebSocket codec: RFC 6455 section 5.7 example frames" {
  // single-frame unmasked text
  let hello = @Net.WebSocketFrame::new(Text, b"Hello")
  assert_eq(hello.encode(), ws_hex("810548656c6c6f"))
  assert_eq(
    ws_decode(ws_hex("810548656c6c6f"), role=Client),
    Ok([Message(Text("Hello"))]),
  )
  // single-frame masked text
  assert_eq(hello.encode(mask_key=ws_key), ws_hex("818537fa213d7f9f4d5158"))
  assert_eq(
    ws_decode(ws_hex("818537fa213d7f9f4d5158")),
    Ok([Message(Text("Hello"))]),
  )
  // fragmented unmasked text
  assert_eq(
    ws_decode(ws_hex("010348656c80026c6f"), role=Client),
    Ok([Message(Text("Hello"))]),
  )
  // unmasked ping, masked pong
  assert_eq(
    @Net.WebSocketFrame::new(Ping, b"Hello").encode(),
    ws_hex("890548656c6c6f"),
  )
  assert_eq(
    ws_decode(ws_hex("890548656c6c6f"), role=Client),
    Ok([Ping(b"Hello")]),
  )
  assert_eq(
    @Net.WebSocketFrame::new(Pong, b"Hello").encode(mask_key=ws_key),
    ws_hex("8a8537fa213d7f9f4d5158"),
  )
  assert_eq(ws_decode(ws_hex("8a8537fa213d7f9f4d5158")), Ok([Pong(b"Hello")]))
  // 256 bytes and 64 KiB binary messages in one unmasked frame
  let b256 = Bytes::make(256, b'\xab')
  assert_eq(
    @Net.WebSocketFrame::new(Binary, b256).encode()[0:4].to_owned(),
    ws_hex("827e0100"),
  )
  let b64k = Bytes::make(65536, b'\x01')
  let enc = @Net.WebSocketFrame::new(Binary, b64k).encode()
  assert_eq(enc[0:10].to_owned(), ws_hex("827f0000000000010000"))
  assert_eq(ws_decode(enc, role=Client), Ok([Message(Binary(b64k))]))
}

///|
test "WebSocket codec: opcodes and roles" {
  for v in [0, 1, 2, 8, 9, 10] {
    assert_eq(@Net.WebSocketOpcode::from_int(v).map(o => o.to_int()), Some(v))
  }
  for v in [3, 4, 5, 6, 7, 11, 12, 13, 14, 15] {
    assert_eq(@Net.WebSocketOpcode::from_int(v), None)
  }
  assert_true(@Net.WebSocketOpcode::Ping.is_control())
  assert_false(@Net.WebSocketOpcode::Continuation.is_control())
  // masking rule (RFC 6455 section 5.1)
  assert_eq(
    ws_code(ws_decode(@Net.WebSocketFrame::new(Text, b"x").encode())),
    1002,
  )
  assert_eq(ws_code(ws_decode(ws_c(Text, b"x"), role=Client)), 1002)
}

///|
test "WebSocket codec: Sec-WebSocket-Accept matches the Node crypto oracle" {
  for v in ws_accept_vectors {
    assert_eq(@Net.WebSocketHandshake::accept_key(v.0), v.1)
  }
}

///|
test "WebSocket codec: UTF-8 validation matches the Node TextDecoder oracle, whole and fragmented" {
  for v in ws_utf8_vectors {
    let bytes = ws_hex(v.0)
    assert_eq(
      @Net.WebSocketDecoder::is_valid_utf8(bytes[:]),
      v.1,
      msg="utf8 \{v.0}",
    )
    // as one text frame, then split into 1-byte fragments, fed byte by byte
    let whole = ws_decode(ws_c(Text, bytes))
    assert_eq(whole is Ok(_), v.1, msg="frame \{v.0}")
    if !v.1 {
      assert_eq(ws_code(whole), 1007)
    }
    let parts : Array[Bytes] = []
    for i in 0..<bytes.length() {
      let opcode : @Net.WebSocketOpcode = if i == 0 {
        Text
      } else {
        Continuation
      }
      parts.push(
        ws_c(opcode, bytes[i:i + 1].to_owned(), fin=i == bytes.length() - 1),
      )
    }
    let split = ws_decode(ws_cat(parts), chop=true)
    assert_eq(split is Ok(_), v.1, msg="fragments \{v.0}")
    if v.1 {
      assert_eq(split, whole)
    }
  }
}

///|
test "WebSocket codec: Autobahn 6.4 invalid UTF-8 fails fast, before the frame completes" {
  // a text frame whose 13th payload byte breaks UTF-8 (ED A0: the U+D800
  // surrogate); the violation is raised as soon as that byte arrives
  let payload = ws_hex("cebae1bdb9cf83cebcceb5eda080656469746564")
  let frame = ws_c(Text, payload)
  let d = @Net.WebSocketDecoder::new(role=Server)
  d.feed(frame[0:6 + 12])
  assert_eq(ws_next(d), Ok(None))
  d.feed(frame[6 + 12:6 + 13])
  assert_eq(ws_next(d), Err(1007))
  // the violation is sticky and later input is ignored
  d.feed(frame[6 + 13:])
  assert_true(ws_next(d) is Err(_))
}

///|
test "WebSocket codec: Autobahn 1.x payload lengths round-trip, whole and byte by byte" {
  for len in [0, 1, 125, 126, 127, 128, 65535, 65536] {
    let text = String::make(len, '*')
    let bin = Bytes::make(len, b'\xfe')
    for chop in [false, true] {
      if chop && len > 1000 {
        continue
      }
      assert_eq(
        ws_decode(ws_c(Text, @utf8.encode(text)), chop~),
        Ok([Message(Text(text))]),
      )
      assert_eq(ws_decode(ws_c(Binary, bin), chop~), Ok([Message(Binary(bin))]))
    }
  }
}

///|
test "WebSocket codec: Autobahn 2.x pings and pongs" {
  assert_eq(ws_decode(ws_c(Ping, b"")), Ok([Ping(b"")]))
  let p125 = Bytes::make(125, b'\xfe')
  assert_eq(ws_decode(ws_c(Ping, p125)), Ok([Ping(p125)]))
  // 126-byte control frame
  assert_eq(ws_code(ws_decode(ws_c(Ping, Bytes::make(126, b'\x00')))), 1002)
  // unsolicited pong, then ping
  assert_eq(
    ws_decode(ws_cat([ws_c(Pong, b"unsolicited"), ws_c(Ping, b"p")])),
    Ok([Pong(b"unsolicited"), Ping(b"p")]),
  )
  // 10 pings in one burst, chopped
  let burst = ws_cat(Array::makei(10, i => ws_c(Ping, @utf8.encode("p\{i}"))))
  match ws_decode(burst, chop=true) {
    Ok(events) => assert_eq(events.length(), 10)
    Err(e) => fail(@debug.to_string(e))
  }
}

///|
test "WebSocket codec: Autobahn 3.x reserved bits and 4.x reserved opcodes fail with 1002" {
  for rsv in 1..<8 {
    assert_eq(ws_code(ws_decode(ws_c(Text, b"x", rsv~))), 1002)
    assert_eq(ws_code(ws_decode(ws_c(Binary, b"x", rsv~))), 1002)
    assert_eq(ws_code(ws_decode(ws_c(Ping, b"x", rsv~))), 1002)
  }
  // a valid message first is still delivered before the violation
  for op in [3, 4, 5, 6, 7, 11, 12, 13, 14, 15] {
    let raw = ws_hex(
      "8" + "0123456789abcdef"[op:op + 1].to_owned() + "8037fa213d",
    )
    assert_eq(ws_code(ws_decode(raw)), 1002)
  }
  let d = @Net.WebSocketDecoder::new(role=Server)
  d.feed(ws_cat([ws_c(Text, b"ok"), ws_hex("838037fa213d")])[:])
  assert_eq(ws_next(d), Ok(Some(Message(Text("ok")))))
  assert_true(ws_next(d) is Err(_))
}

///|
test "WebSocket codec: Autobahn 5.x fragmentation" {
  // fragmented control frames are invalid
  assert_eq(ws_code(ws_decode(ws_c(Ping, b"a", fin=false))), 1002)
  assert_eq(ws_code(ws_decode(ws_c(Pong, b"a", fin=false))), 1002)
  // a ping between fragments is delivered first
  let mixed = ws_cat([
    ws_c(Text, b"frag", fin=false),
    ws_c(Ping, b"in-between"),
    ws_c(Continuation, b"ment", fin=false),
    ws_c(Continuation, b"ed"),
  ])
  for chop in [false, true] {
    assert_eq(
      ws_decode(mixed, chop~),
      Ok([Ping(b"in-between"), Message(Text("fragmented"))]),
    )
  }
  // continuation without a message, and a new message inside a fragmented one
  assert_eq(ws_code(ws_decode(ws_c(Continuation, b"x"))), 1002)
  assert_eq(ws_code(ws_decode(ws_c(Continuation, b"x", fin=false))), 1002)
  assert_eq(
    ws_code(ws_decode(ws_cat([ws_c(Text, b"a", fin=false), ws_c(Text, b"b")]))),
    1002,
  )
  assert_eq(
    ws_code(
      ws_decode(ws_cat([ws_c(Binary, b"a", fin=false), ws_c(Binary, b"b")])),
    ),
    1002,
  )
  // empty fragments and many one-byte fragments
  let parts = [ws_c(Binary, b"", fin=false)]
  for i in 0..<100 {
    parts.push(ws_c(Continuation, Bytes::make(1, i.to_byte()), fin=false))
  }
  parts.push(ws_c(Continuation, b""))
  match ws_decode(ws_cat(parts)) {
    Ok([Message(Binary(b))]) => {
      assert_eq(b.length(), 100)
      assert_eq(b[99], (99).to_byte())
    }
    other => fail(@debug.to_string(other))
  }
}

///|
test "WebSocket codec: Autobahn 7.x close frames" {
  assert_eq(ws_decode(ws_c(Close, b"")), Ok([Close(code=None, reason="")]))
  assert_eq(ws_code(ws_decode(ws_c(Close, b"\x03"))), 1002)
  for
    code in [
      1000, 1001, 1002, 1003, 1007, 1008, 1009, 1010, 1011, 1012, 1013, 1014, 3000,
      3999, 4000, 4999,
    ] {
    assert_eq(
      ws_decode(
        @Net.WebSocketFrame::close(code~, reason="bye").encode(mask_key=ws_key),
      ),
      Ok([Close(code=Some(code), reason="bye")]),
    )
  }
  for
    code in [
      0, 999, 1004, 1005, 1006, 1015, 1016, 1100, 2000, 2999, 5000, 65535,
    ] {
    assert_eq(
      ws_code(
        ws_decode(@Net.WebSocketFrame::close(code~).encode(mask_key=ws_key)),
      ),
      1002,
      msg="code \{code}",
    )
  }
  // 123-byte reason is the maximum; invalid UTF-8 reason is 1007
  let reason = String::make(123, 'r')
  assert_eq(
    ws_decode(
      @Net.WebSocketFrame::close(code=1000, reason~).encode(mask_key=ws_key),
    ),
    Ok([Close(code=Some(1000), reason~)]),
  )
  assert_eq(ws_code(ws_decode(ws_c(Close, ws_hex("03e8eda080")))), 1007)
  // nothing is decoded after Close
  let d = @Net.WebSocketDecoder::new(role=Server)
  d.feed(ws_cat([ws_c(Close, b"\x03\xe8"), ws_c(Text, b"late")])[:])
  assert_eq(ws_next(d), Ok(Some(Close(code=Some(1000), reason=""))))
  assert_true(d.is_closed())
  assert_eq(ws_next(d), Ok(None))
  d.feed(ws_c(Text, b"later")[:])
  assert_eq(d.buffered(), 0)
}

///|
test "WebSocket codec: max_frame_size and max_message_size fail with 1009 from the header" {
  // only the header of a 1 MiB frame: rejected before the payload arrives
  let header = ws_hex("82ff0000000000100000") + ws_key
  assert_eq(ws_code(ws_decode(header, max_frame_size=1000)), 1009)
  assert_eq(ws_code(ws_decode(header, max_message_size=1000)), 1009)
  // a fragmented message crossing the limit
  let parts = ws_cat([
    ws_c(Text, Bytes::make(600, b'a'), fin=false),
    ws_c(Continuation, Bytes::make(600, b'a')),
  ])
  assert_eq(ws_code(ws_decode(parts, max_message_size=1000)), 1009)
  assert_true(ws_decode(parts, max_message_size=1200) is Ok(_))
  // control frames are not counted toward the message limit
  let with_ping = ws_cat([
    ws_c(Text, Bytes::make(10, b'a'), fin=false),
    ws_c(Ping, Bytes::make(100, b'p')),
    ws_c(Continuation, Bytes::make(10, b'a')),
  ])
  assert_true(ws_decode(with_ping, max_message_size=20) is Ok(_))
  // 64-bit length with the most significant bit set
  let huge = ws_hex("82ff8000000000000000") + ws_key
  assert_eq(ws_code(ws_decode(huge)), 1002)
  // without limits the header alone is accepted (payload pending)
  let d = @Net.WebSocketDecoder::new(
    role=Server,
    max_frame_size=None,
    max_message_size=None,
  )
  d.feed(header[:])
  assert_eq(ws_next(d), Ok(None))
}

///|
test "WebSocket codec: frame encoding with masks round-trips through the decoder" {
  let frame = @Net.WebSocketFrame::{
    fin: false,
    rsv: 0,
    opcode: Binary,
    payload: b"\x00\x01\x02\x03\x04",
  }
  let enc = frame.encode(mask_key=b"\x01\x02\x03\x04")
  assert_eq(enc, ws_hex("028501020304" + "0103010705"))
  let closing = @Net.WebSocketFrame::close(code=1001, reason="going")
  assert_eq(closing.payload, ws_hex("03e9676f696e67"))
  assert_eq(@Net.WebSocketFrame::close().payload, b"")
}

///|
/// Sec-WebSocket-Accept oracle: Node crypto.createHash("sha1") over key + GUID, base64.
let ws_accept_vectors : Array[(String, String)] = [
  ("dGhlIHNhbXBsZSBub25jZQ==", "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="),
  ("Fig4CJjo+MhYqLiIGGh45A==", "01r0ugL9mh9cdjTF5e2TpLzo9mM="),
  ("RCSEZMSkBOREJIRkYBAAMA==", "6FfY8FGuVBHVo/27tawtDov7OO0="),
  ("oFBAcAiY6PjIWEPuhj6WDg==", "gmuj2T35ZPcKnCYCN+pRv47AUsY="),
  ("wV3JxRAAMKBQQHDgkKiFcA==", "0a7iOBE5jtA7HHCr/+k8IdRN62I="),
  ("4JCAsCDQwPD8fPx8/Hz8fA==", "BbAlPaGL17zE45Rdc7HadeaWVfE="),
  ("/Hz8fJjo+MhYqLiIGGgTSA==", "F7rVaciFT5amr8AsK1C6eBMJlm8="),
  ("2Cg4CJjok/5Wzua59BS01A==", "8Js0fkpLQjqvNElmvRLAs44IVFI="),
  ("dJQ0VPQUtNR0lDRUj0l8/A==", "AyG/X1PNWUm+WZhqeWgo3iuMgus="),
]

///|
/// UTF-8 validity oracle: Node TextDecoder("utf-8", fatal) over Autobahn 6.x-style edge sequences and 300 seeded random byte strings (hex, valid).
let ws_utf8_vectors : Array[(String, Bool)] = [
  ("cebae1bdb9cf83cebcceb5", true),
  ("f4908080", false),
  ("cebae1bdb9cf83cebcceb5eda080656469746564", false),
  ("00", true),
  ("c280", true),
  ("e0a080", true),
  ("f0908080", true),
  ("7f", true),
  ("dfbf", true),
  ("efbfbf", true),
  ("f48fbfbf", true),
  ("ed9fbf", true),
  ("ee8080", true),
  ("efbfbd", true),
  ("f888808080", false),
  ("fc8480808080", false),
  ("80", false),
  ("bf", false),
  ("80bf", false),
  ("c0", false),
  ("c020", false),
  ("e080", false),
  ("f08080", false),
  ("c0af", false),
  ("e080af", false),
  ("f08080af", false),
  ("c1bf", false),
  ("e09fbf", false),
  ("f08fbfbf", false),
  ("eda080", false),
  ("edbfbf", false),
  ("eda080edb080", false),
  ("efbfbe", true),
  ("efbfbf", true),
  ("fe", false),
  ("ff", false),
  ("fefeffff", false),
  ("efbbbf41", true),
  ("f5808080", false),
  ("e180", false),
  ("e18041", false),
  ("f18080", false),
  ("c2", false),
  ("e282ac", true),
  ("f09f9880", true),
  ("f09f98", false),
  ("0f88a8", false),
  ("98b8f3f8", false),
  ("a84850", false),
  ("a00020", false),
  ("dc88", true),
  ("a0", false),
  ("f010", false),
  ("bb8060", false),
  ("309070d0", false),
  ("0c0c8c8c", false),
  ("8ca8c8a8b4b4", false),
  ("d494", true),
  ("b4f43474", false),
  ("d414d44a229282", false),
  ("e2d202b262ad95", false),
  ("69b0ab", false),
  ("a4", false),
  ("84c4844484", false),
  ("24e4a4a4a464", false),
  ("0444ac2c", false),
  ("d8b898", false),
  ("88e888a8", false),
  ("d8f898a480e09b", false),
  ("5026b6", false),
  ("7a", true),
  ("1198b89838", false),
  ("e8f090", false),
  ("a05cdc9cdc", false),
  ("dc", false),
  ("d8f89878d8b8c4", false),
  ("24", true),
  ("44", true),
  ("64a4e410b090b0", false),
  ("80a040e0c020", false),
  ("b0", false),
  ("88", false),
  ("b858b8d8", false),
  ("c8", false),
  ("3898f898f818", false),
  ("48a888", false),
  ("b43474b410", false),
  ("2808a8", false),
  ("d838", false),
  ("68c8e888e848a8", false),
  ("9878d8b898f898", false),
  ("c8a888a888", false),
  ("b8574edc", false),
  ("1cb7dc88e8e4a4", false),
  ("b090f090b03cbc", false),
  ("fcbcbb", false),
  ("7090b0d0f0", false),
  ("0020404c4c8c", false),
  ("8ca824a4", false),
  ("84440484a080a0", false),
  ("f03cfcbce8", false),
  ("98b8", false),
  ("2808688883", false),
  ("1c", true),
  ("9cdc", false),
  ("9cb71a8aa080", false),
  ("101c9c9c9cdc1c", false),
  ("e4a4a464e4e490", false),
  ("e0", false),
  ("b090", false),
  ("e080", false),
  ("90cb", false),
  ("80d6e6b6c696a6", false),
  ("ee", false),
  ("b19494d414", false),
  ("f4b474a080", false),
  ("90b0908c0c94d4", false),
  ("b4b4ea", false),
  ("ca", false),
  ("22d2c272623e", false),
  ("26d2a8", true),
  ("80a0c0e01b", false),
  ("5494d49454", false),
  ("b4b4b474", false),
  ("54936a9a4a", false),
  ("b473cccc", false),
  ("08a8c8a8", false),
  ("80a0c0", false),
  ("e3bc", false),
  ("bcfcfcbcfb00", false),
  ("3cbc3c97bcbc", false),
  ("bc3cfc3cbcbc", false),
  ("a808", false),
  ("f89838d864a4e4", false),
  ("c444c4", false),
  ("a4", false),
  ("4420", true),
  ("f09030", false),
  ("40e000", false),
  ("d0", false),
  ("7858f898f8", false),
  ("288867cc4cf4", false),
  ("94", false),
  ("cfbcfcbcbb54", false),
  ("b4b4b4f4347434", false),
  ("1454", true),
  ("33cccc", false),
  ("c8848430d0f0", false),
  ("bcbc98f8", false),
  ("2888e888", false),
  ("b81878d838d8", false),
  ("c8e8", false),
  ("1894", false),
  ("a080a02cac2c", false),
  ("6c0868", true),
  ("98b884c4c4", false),
  ("a4b4", false),
  ("f6b26252e8", false),
  ("983898", false),
  ("c844c4", false),
  ("a48020f4", false),
  ("9494549494", false),
  ("b4", false),
  ("9494f09070", false),
  ("8020c008a8", false),
  ("d8f8987858b898", false),
  ("88a8a366b6", false),
  ("fe", false),
  ("a6b686d6a676", false),
  ("be0e9e2ebe", false),
  ("4060ac58b8d8", false),
  ("88280868", false),
  ("58a0802080fb", false),
  ("b0509c9cdc9c", false),
  ("9c5c9c", false),
  ("775a8aba", false),
  ("d2c232a2eda888", false),
  ("7898", false),
  ("08a8c8", false),
  ("b474f4f434", false),
  ("94f0f898", false),
  ("c8", false),
  ("f88444c48404c4", false),
  ("a4e48020", false),
  ("1878", true),
  ("a8d0b090dc5c", false),
  ("5c9c5c9c", false),
  ("dc5c5cdc9c", false),
  ("c8", false),
  ("f898775cd2", false),
  ("cafaaab6a15494", false),
  ("d0b0acec", false),
  ("94", false),
  ("f44fb2a292", false),
  ("8a7aea5a", false),
  ("0d751c9c9c9c1c", false),
  ("dc9cdc9c9cdc9c", false),
  ("dcc8a8c8a888", false),
  ("7898b8848404", false),
  ("a464e4", false),
  ("c4c4a080", false),
  ("9070d03050b0", false),
  ("80a080e080a040", false),
  ("10b050", false),
  ("6080a080a0", false),
  ("8ccccc6888", false),
  ("38", true),
  ("e888", false),
  ("54945494afa7", false),
  ("50b0103090efa6", false),
  ("2ebded949454", false),
  ("34b490b09030", false),
  ("dbb3f898f8", false),
  ("3090b0d0b0d0b0", false),
  ("c0", false),
  ("50b898b8b3", false),
  ("4c8c8ccc", false),
  ("8ccc", false),
  ("cccc8c8c6848", false),
  ("94d454d494", false),
  ("34f4", false),
  ("d494941440", false),
  ("8c8cb8f4f4", false),
  ("9454", false),
  ("b3", false),
  ("df170e5e2e", false),
  ("d414", false),
  ("9c", false),
  ("efa6", false),
  ("2d", true),
  ("b8ceba6a1a", false),
  ("f2229aca", false),
  ("2211ac", false),
  ("5280", false),
  ("d03090b0", false),
  ("80a080e0c0", false),
  ("d0", false),
  ("a08020", false),
  ("708f88a808e8", false),
  ("5838187898", false),
  ("08", true),
  ("f75cdc5c9c", false),
  ("5c5cdcdcdc9cdc", false),
  ("dcdc9c5c9c", false),
  ("9c", false),
  ("9c5cb898a4a4", false),
  ("c020", false),
  ("70", true),
  ("80e09c5c", false),
  ("482808e8", false),
  ("d838982e7e4e", false),
  ("88e8c8", false),
  ("b8", false),
  ("a84740a000a0", false),
  ("0b9030d0f0", false),
  ("00a0", false),
  ("6cec6cecac", false),
  ("ec187858f898b8", false),
  ("a888a88890f0", false),
  ("00a08060b5c8e8", false),
  ("a0c0a080bb40a0", false),
  ("f0", false),
  ("d3", false),
  ("e8c8a8", false),
  ("d8f898949494", false),
  ("b47434f4b4", false),
  ("d46f12ae", false),
  ("c484c470", false),
  ("80a0", false),
  ("ac6cec6c", false),
  ("acacec2c", false),
  ("acc8", false),
  ("93", false),
  ("90b0903090dc", false),
  ("f8d8f818", false),
  ("5070d02f", false),
  ("8afaaa9a", false),
  ("32a292c020", false),
  ("b0", false),
  ("80a040", false),
  ("f89838", false),
  ("688843885494", false),
  ("cf34f43410", false),
  ("a0c0e0", false),
  ("af", false),
  ("74a040e09bf3", false),
  ("48a808e74ccc", false),
  ("8c", false),
  ("a8", false),
  ("d8a4", true),
  ("8484c40444", false),
  ("8c8cc2f2", false),
  ("aada8afa", false),
  ("92", false),
  ("482808", true),
  ("e41030507858", false),
  ("0868c8", false),
  ("3898e45a", false),
  ("8d", false),
  ("80", false),
  ("507090b0ac6c", false),
  ("2c2c", true),
  ("ecececacecec", false),
  ("2c", true),
  ("6cec07002080", false),
  ("9024e4bfd2", false),
  ("6e", true),
  ("16", true),
  ("deeefe", false),
  ("a6f6f2", false),
  ("6a1a8aba", false),
  ("92c19c", false),
  ("88a848", false),
  ("f89878", false),
  ("e890b050", true),
  ("608020", false),
  ("70904bb434f4", false),
  ("7010b050f0", false),
  ("00a040a07f", false),
  ("acac2c2cec2c", false),
  ("c8e88828c8", false),
  ("b89893eb82b2", false),
  ("aa5a8abaaada36", false),
  ("fe8e9e6e86d6e6", false),
  ("9c", false),
  ("5c9c", false),
  ("77b0", false),
  ("003c", true),
  ("bc3c8484", false),
  ("acec", false),
  ("ac98", false),
  ("88a8", false),
  ("58b8987858", false),
  ("f4f474a080", false),
  ("90b06baeaa5a0a", false),
  ("e2d1", false),
  ("3090f010", false),
  ("a0c0a080a080e0", false),
  ("b050f090", false),
  ("9c88", false),
  ("2080", false),
  ("acacd4", false),
  ("b4", false),
  ("14", true),
  ("74b4f4f4b4b4", false),
  ("14d4949494d400", false),
]
