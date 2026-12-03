/// - **Overlay**: builder-values — RFC 6455 sans-IO WebSocket codec shared by every role: WebSocketOpcode, WebSocketFrame encoding, the incremental WebSocketDecoder (masking policy, fragmentation, control frames, size limits, streaming UTF-8 validation) and close-code rules.

///|
/// Default `max_frame_size` of a WebSocket endpoint: 16 MiB.
pub const WS_DEFAULT_MAX_FRAME_SIZE : Int32 = 16777216

///|
/// RFC 6455 frame opcode (section 5.2). Reserved opcodes are rejected by the
/// decoder and cannot be represented.
#derive(Eq, @debug.Debug)
pub(all) enum WebSocketOpcode {
  /// 0x0: continuation of a fragmented message.
  Continuation
  /// 0x1: first frame of a UTF-8 text message.
  Text
  /// 0x2: first frame of a binary message.
  Binary
  /// 0x8: connection close.
  Close
  /// 0x9: ping.
  Ping
  /// 0xA: pong.
  Pong
}

///|
/// Wire value of this opcode (the low nibble of the first frame byte).
pub fn WebSocketOpcode::to_int(self : WebSocketOpcode) -> Int32 {
  match self {
    Continuation => 0
    Text => 1
    Binary => 2
    Close => 8
    Ping => 9
    Pong => 10
  }
}

///|
/// Opcode for a wire value; `None` for the reserved values 3-7 and 11-15.
pub fn WebSocketOpcode::from_int(value : Int32) -> WebSocketOpcode? {
  match value {
    0 => Some(Continuation)
    1 => Some(Text)
    2 => Some(Binary)
    8 => Some(Close)
    9 => Some(Ping)
    10 => Some(Pong)
    _ => None
  }
}

///|
/// True for the control opcodes Close, Ping and Pong.
pub fn WebSocketOpcode::is_control(self : WebSocketOpcode) -> Bool {
  self is (Close | Ping | Pong)
}

///|
/// Which end of a WebSocket connection an endpoint is. It decides the masking
/// rule (RFC 6455 section 5.1): a client masks every frame it sends and a
/// server never does; each side rejects frames that break the rule with 1002.
#derive(Eq, @debug.Debug)
pub(all) enum WebSocketRole {
  /// The endpoint that opened the connection.
  Client
  /// The endpoint that accepted the connection.
  Server
}

///|
/// A protocol violation found by `WebSocketDecoder`: `code` is the close code
/// the endpoint must fail the connection with (1002 protocol error, 1007
/// invalid payload data, 1009 message too big) and `reason` says why.
#derive(Eq, @debug.Debug)
pub(all) suberror WebSocketProtocolError {
  WebSocketProtocolError(code~ : Int32, reason~ : String)
}

///|
pub impl Show for WebSocketProtocolError with fn output(self, logger) {
  let WebSocketProtocolError(code~, reason~) = self
  logger.write_string("WebSocketProtocolError(\{code}): \{reason}")
}

///|
/// One RFC 6455 frame. `rsv` holds the three reserved bits (RSV1..RSV3 as
/// 0b100..0b001); only RSV1 is ever set, on the first frame of a message
/// compressed with permessage-deflate (RFC 7692).
#derive(Eq, @debug.Debug)
pub(all) struct WebSocketFrame {
  fin : Bool
  rsv : Int32
  opcode : WebSocketOpcode
  payload : Bytes
}

///|
/// A frame with `fin` set (unless given) and no reserved bits.
pub fn WebSocketFrame::new(
  opcode : WebSocketOpcode,
  payload : BytesView,
  fin~ : Bool = true,
) -> WebSocketFrame {
  { fin, rsv: 0, opcode, payload: payload.to_owned(), }
}

///|
/// A Close frame carrying `code` and the UTF-8 `reason` (RFC 6455 section
/// 5.5.1); without `code` the payload is empty (no status code).
pub fn WebSocketFrame::close(
  code? : Int32,
  reason~ : String = "",
) -> WebSocketFrame {
  WebSocketFrame::new(Close, ws_close_payload(code, reason))
}

///|
/// Serialize the frame. A client passes the 4-byte `mask_key` (RFC 6455
/// section 5.3) and the payload is masked with it; a server omits it. The
/// shortest length encoding is used. The frame is not validated, so invalid
/// frames can be built on purpose (for example to test a peer). Aborts when
/// `mask_key` is not 4 bytes long.
pub fn WebSocketFrame::encode(
  self : WebSocketFrame,
  mask_key? : Bytes,
) -> Bytes {
  let len = self.payload.length()
  let ext = if len < 126 { 0 } else if len < 65536 { 2 } else { 8 }
  let key_len = if mask_key is Some(_) { 4 } else { 0 }
  let header_len = 2 + ext + key_len
  let out = FixedArray::make(header_len + len, b'\x00')
  let fin_bit = if self.fin { 0x80 } else { 0 }
  out[0] = (fin_bit | ((self.rsv & 7) << 4) | self.opcode.to_int()).to_byte()
  let mask_bit = if key_len > 0 { 0x80 } else { 0 }
  if ext == 0 {
    out[1] = (mask_bit | len).to_byte()
  } else if ext == 2 {
    out[1] = (mask_bit | 126).to_byte()
    out[2] = ((len >> 8) & 0xFF).to_byte()
    out[3] = (len & 0xFF).to_byte()
  } else {
    out[1] = (mask_bit | 127).to_byte()
    let wide = len.to_int64()
    for i in 0..<8 {
      out[2 + i] = ((wide >> (8 * (7 - i))) & 0xFFL).to_int().to_byte()
    }
  }
  match mask_key {
    Some(key) => {
      guard key.length() == 4 else {
        abort("WebSocketFrame::encode: mask_key must be 4 bytes")
      }
      let base = 2 + ext
      for i in 0..<4 {
        out[base + i] = key[i]
      }
      for i in 0..<len {
        out[header_len + i] = self.payload[i] ^ key[i & 3]
      }
    }
    None => out.blit_from_bytes(header_len, self.payload, 0, len)
  }
  Bytes::from_array(out[:])
}

///|
/// Close payload: big-endian code followed by the UTF-8 reason.
fn ws_close_payload(code : Int32?, reason : String) -> Bytes {
  guard code is Some(c) else { return b"" }
  let reason_bytes = @utf8.encode(reason[:])
  let out = FixedArray::make(2 + reason_bytes.length(), b'\x00')
  out[0] = ((c >> 8) & 0xFF).to_byte()
  out[1] = (c & 0xFF).to_byte()
  out.blit_from_bytes(2, reason_bytes, 0, reason_bytes.length())
  Bytes::from_array(out[:])
}

///|
/// True when `code` may appear in a received Close frame (RFC 6455 section
/// 7.4 and the IANA registry): 1000-1003, 1007-1014 and 3000-4999. 1004-1006
/// and 1015 are reserved and never sent on the wire.
fn ws_close_code_is_valid(code : Int32) -> Bool {
  (code >= 1000 && code <= 1003) ||
  (code >= 1007 && code <= 1014) ||
  (code >= 3000 && code <= 4999)
}

///|
/// Streaming UTF-8 validator (RFC 3629): rejects overlong forms, surrogates
/// and code points above U+10FFFF as soon as the offending byte arrives.
priv struct Utf8Validator {
  /// Continuation bytes still expected for the current code point.
  mut need : Int32
  /// Allowed range of the next continuation byte.
  mut lower : Int32
  mut upper : Int32
}

///|
fn Utf8Validator::new() -> Utf8Validator {
  { need: 0, lower: 0x80, upper: 0xBF, }
}

///|
fn Utf8Validator::reset(self : Utf8Validator) -> Unit {
  self.need = 0
  self.lower = 0x80
  self.upper = 0xBF
}

///|
/// Feed bytes; false as soon as the input can no longer be valid UTF-8.
fn Utf8Validator::feed(self : Utf8Validator, bytes : BytesView) -> Bool {
  for i in 0..<bytes.length() {
    let b = bytes[i].to_int()
    if self.need == 0 {
      if b < 0x80 {
        continue
      } else if b >= 0xC2 && b <= 0xDF {
        self.need = 1
      } else if b == 0xE0 {
        self.need = 2
        self.lower = 0xA0
      } else if b == 0xED {
        self.need = 2
        self.upper = 0x9F
      } else if b >= 0xE1 && b <= 0xEF {
        self.need = 2
      } else if b == 0xF0 {
        self.need = 3
        self.lower = 0x90
      } else if b >= 0xF1 && b <= 0xF3 {
        self.need = 3
      } else if b == 0xF4 {
        self.need = 3
        self.upper = 0x8F
      } else {
        return false
      }
    } else {
      if b < self.lower || b > self.upper {
        return false
      }
      self.need = self.need - 1
      self.lower = 0x80
      self.upper = 0xBF
    }
  }
  true
}

///|
/// True when no code point is left incomplete.
fn Utf8Validator::is_complete(self : Utf8Validator) -> Bool {
  self.need == 0
}

///|
/// Whether `bytes` is well-formed UTF-8 (RFC 3629), the check a WebSocket
/// endpoint applies to text messages and close reasons.
pub fn WebSocketDecoder::is_valid_utf8(bytes : BytesView) -> Bool {
  let v = Utf8Validator::new()
  v.feed(bytes) && v.is_complete()
}

///|
/// Something a WebSocketDecoder read from the wire.
#derive(Eq, @debug.Debug)
pub(all) enum WebSocketEvent {
  /// A complete data message (fragments reassembled, text validated).
  Message(WebSocketMessage)
  /// A ping; the endpoint answers with a pong carrying the same payload.
  Ping(Bytes)
  /// A pong.
  Pong(Bytes)
  /// The peer's Close frame. `code` is `None` when the frame had no payload
  /// (status 1005, "no status received"). Nothing is decoded after it.
  Close(code~ : Int32?, reason~ : String)
}

///|
/// Header of the frame being decoded.
priv struct WsFrameState {
  fin : Bool
  opcode : WebSocketOpcode
  mask_key : FixedArray[Byte]?
  mut remaining : Int64
  /// Offset into `mask_key` of the next payload byte.
  mut mask_pos : Int32
}

///|
/// Incremental RFC 6455 frame decoder ("sans-IO"): `feed` it the bytes read
/// from the transport and pull `WebSocketEvent`s with `next`.
///
/// It enforces everything the protocol leaves to the receiver: the masking
/// rule of the `role`, zero reserved bits, known opcodes, unfragmented control
/// frames of at most 125 bytes, continuation ordering, the 63-bit length
/// limit, `max_frame_size` and `max_message_size` (checked from the frame
/// header, before the payload is buffered), UTF-8 of text messages (checked
/// as each fragment arrives, so invalid text fails fast) and of close reasons,
/// and the close-code ranges. The first violation is raised as a
/// `WebSocketProtocolError` and raised again by every later `next`.
pub struct WebSocketDecoder {
  priv role : WebSocketRole
  priv max_frame_size : Int64?
  priv max_message_size : Int64?
  priv mut buf : FixedArray[Byte]
  priv mut start : Int32
  priv mut end : Int32
  priv mut frame : WsFrameState?
  /// Text or Binary while a data message is being assembled.
  priv mut msg_opcode : WebSocketOpcode?
  priv msg_chunks : Array[Bytes]
  /// Bytes of the message assembled so far (inflated when compressed).
  priv mut msg_len : Int64
  /// Payload bytes of the message read from the wire so far.
  priv mut wire_len : Int64
  /// The message being assembled was sent compressed (RSV1).
  priv mut msg_compressed : Bool
  /// Present when permessage-deflate was negotiated.
  priv inflater : WsInflater?
  priv utf8 : Utf8Validator
  priv mut failure : WebSocketProtocolError?
  priv mut closed : Bool
}

///|
/// A decoder for the frames an endpoint of `role` receives. Limits default
/// to 16 MiB; `None` lifts one. A negative limit is treated as 0.
///
/// With `permessage_deflate` (the parameters negotiated by the handshake,
/// RFC 7692) a data message may set RSV1 on its first frame: its payload is
/// inflated as it arrives, `max_message_size` bounds the inflated size
/// (a decompression bomb fails with 1009 after at most one 16 KiB step past
/// the limit) and invalid compressed data fails with 1007.
pub fn WebSocketDecoder::new(
  role~ : WebSocketRole,
  max_frame_size~ : Int32? = Some(WS_DEFAULT_MAX_FRAME_SIZE),
  max_message_size~ : Int32? = Some(WS_DEFAULT_MAX_MESSAGE_SIZE),
  permessage_deflate? : WebSocketDeflate,
) -> WebSocketDecoder {
  {
    role,
    max_frame_size: ws_clamp_limit(max_frame_size),
    max_message_size: ws_clamp_limit(max_message_size),
    buf: FixedArray::make(0, b'\x00'),
    start: 0,
    end: 0,
    frame: None,
    msg_opcode: None,
    msg_chunks: [],
    msg_len: 0L,
    wire_len: 0L,
    msg_compressed: false,
    inflater: match permessage_deflate {
      Some(p) => Some(WsInflater::for_role(p, role))
      None => None
    },
    utf8: Utf8Validator::new(),
    failure: None,
    closed: false,
  }
}

///|
fn ws_clamp_limit(limit : Int32?) -> Int64? {
  match limit {
    Some(n) if n < 0 => Some(0L)
    Some(n) => Some(n.to_int64())
    None => None
  }
}

///|
/// Append bytes read from the transport. Bytes after a Close frame or a
/// violation are ignored.
pub fn WebSocketDecoder::feed(
  self : WebSocketDecoder,
  bytes : BytesView,
) -> Unit {
  if self.closed || self.failure is Some(_) || bytes.length() == 0 {
    return
  }
  let n = bytes.length()
  let live = self.end - self.start
  if self.end + n > self.buf.length() {
    if live + n <= self.buf.length() {
      // compact in place
      self.buf.blit_to(self.buf, len=live, src_offset=self.start, dst_offset=0)
    } else {
      let mut cap = if self.buf.length() < 256 {
        256
      } else {
        self.buf.length()
      }
      while cap < live + n {
        cap = cap * 2
      }
      let grown = FixedArray::make(cap, b'\x00')
      self.buf.blit_to(grown, len=live, src_offset=self.start, dst_offset=0)
      self.buf = grown
    }
    self.start = 0
    self.end = live
  }
  for i in 0..<n {
    self.buf[self.end + i] = bytes[i]
  }
  self.end = self.end + n
}

///|
/// Bytes fed but not decoded yet (an incomplete frame header or control
/// frame; data payloads are consumed as soon as they arrive).
pub fn WebSocketDecoder::buffered(self : WebSocketDecoder) -> Int32 {
  self.end - self.start
}

///|
/// True once a Close frame has been decoded.
pub fn WebSocketDecoder::is_closed(self : WebSocketDecoder) -> Bool {
  self.closed
}

///|
fn[X] WebSocketDecoder::violation(
  self : WebSocketDecoder,
  code : Int32,
  reason : String,
) -> X raise WebSocketProtocolError {
  let err = WebSocketProtocolError(code~, reason~)
  self.failure = Some(err)
  self.start = 0
  self.end = 0
  raise err
}

///|
/// Decode the next event from the bytes fed so far; `None` when more bytes
/// are needed (or after the Close frame). Raises the first protocol
/// violation, see `WebSocketDecoder`.
pub fn WebSocketDecoder::next(
  self : WebSocketDecoder,
) -> WebSocketEvent? raise WebSocketProtocolError {
  if self.failure is Some(err) {
    raise err
  }
  for ;; {
    if self.closed {
      return None
    }
    match self.frame {
      None => if !self.read_header() { return None }
      Some(frame) =>
        if frame.opcode.is_control() {
          guard (self.end - self.start).to_int64() >= frame.remaining else {
            return None
          }
          return Some(self.finish_control(frame))
        } else {
          match self.consume_data(frame) {
            Some(event) => return Some(event)
            None =>
              if self.frame is Some(_) {
                // payload incomplete: wait for more bytes
                return None
              }
          }
        }
    }
  }
}

///|
/// Parse a frame header when enough bytes are buffered. Returns false when
/// more bytes are needed. Checks that need only the first two bytes run
/// before the rest of the header arrives.
fn WebSocketDecoder::read_header(
  self : WebSocketDecoder,
) -> Bool raise WebSocketProtocolError {
  let avail = self.end - self.start
  if avail < 2 {
    return false
  }
  let b0 = self.buf[self.start].to_int()
  let b1 = self.buf[self.start + 1].to_int()
  let fin = (b0 & 0x80) != 0
  let rsv = (b0 >> 4) & 7
  let opcode = match WebSocketOpcode::from_int(b0 & 0x0F) {
    Some(op) => op
    None => self.violation(1002, "reserved opcode \{b0 & 0x0F}")
  }
  if rsv != 0 {
    // RFC 7692 6.1: only RSV1, only with the extension, only on the first
    // frame of a data message.
    if rsv != 4 || self.inflater is None {
      self.violation(1002, "reserved bits set without a negotiated extension")
    }
    if !(opcode is (Text | Binary)) {
      self.violation(1002, "RSV1 set on a control or continuation frame")
    }
  }
  let masked = (b1 & 0x80) != 0
  let len7 = b1 & 0x7F
  match (self.role, masked) {
    (Server, false) => self.violation(1002, "client frame is not masked")
    (Client, true) => self.violation(1002, "server frame is masked")
    _ => ()
  }
  if opcode.is_control() {
    if !fin {
      self.violation(1002, "fragmented control frame")
    }
    if len7 > 125 {
      self.violation(1002, "control frame payload larger than 125 bytes")
    }
  } else if opcode is Continuation {
    if self.msg_opcode is None {
      self.violation(1002, "continuation frame without a message to continue")
    }
  } else if self.msg_opcode is Some(_) {
    self.violation(1002, "new data frame inside a fragmented message")
  }
  let ext = if len7 == 126 { 2 } else if len7 == 127 { 8 } else { 0 }
  let key_len = if masked { 4 } else { 0 }
  let need = 2 + ext + key_len
  if avail < need {
    return false
  }
  let mut len = len7.to_int64()
  if ext > 0 {
    len = 0L
    for i in 0..<ext {
      len = (len << 8) | self.buf[self.start + 2 + i].to_int64()
    }
    if len < 0L {
      self.violation(1002, "frame length has the most significant bit set")
    }
  }
  if self.max_frame_size is Some(limit) && len > limit {
    self.violation(
      1009,
      "frame of \{len} bytes exceeds max_frame_size \{limit}",
    )
  }
  if opcode is (Text | Binary) {
    self.msg_opcode = Some(opcode)
    self.msg_len = 0L
    self.wire_len = 0L
    self.msg_compressed = rsv == 4
    self.utf8.reset()
  }
  if !opcode.is_control() &&
    self.max_message_size is Some(limit) &&
    self.wire_len + len > limit {
    self.violation(
      1009,
      "message of at least \{self.wire_len + len} bytes exceeds max_message_size \{limit}",
    )
  }
  let mask_key = if masked {
    let key = FixedArray::make(4, b'\x00')
    for i in 0..<4 {
      key[i] = self.buf[self.start + 2 + ext + i]
    }
    Some(key)
  } else {
    None
  }
  self.start = self.start + need
  self.frame = Some({ fin, opcode, mask_key, remaining: len, mask_pos: 0, })
  true
}

///|
/// Take `n` buffered payload bytes of `frame`, unmasked.
fn WebSocketDecoder::take_payload(
  self : WebSocketDecoder,
  frame : WsFrameState,
  n : Int32,
) -> Bytes {
  let out = FixedArray::make(n, b'\x00')
  match frame.mask_key {
    Some(key) => {
      let mut pos = frame.mask_pos
      for i in 0..<n {
        out[i] = self.buf[self.start + i] ^ key[pos]
        pos = (pos + 1) & 3
      }
      frame.mask_pos = pos
    }
    None => self.buf.blit_to(out, len=n, src_offset=self.start, dst_offset=0)
  }
  self.start = self.start + n
  frame.remaining = frame.remaining - n.to_int64()
  Bytes::from_array(out[:])
}

///|
/// Consume the buffered payload of a data frame; returns the message when
/// its final fragment completes.
fn WebSocketDecoder::consume_data(
  self : WebSocketDecoder,
  frame : WsFrameState,
) -> WebSocketEvent? raise WebSocketProtocolError {
  let avail = self.end - self.start
  let n = if frame.remaining < avail.to_int64() {
    frame.remaining.to_int()
  } else {
    avail
  }
  if n > 0 {
    let chunk = self.take_payload(frame, n)
    self.wire_len = self.wire_len + n.to_int64()
    if self.msg_compressed {
      self.inflate(chunk[:])
    } else {
      self.accept_plain(chunk)
    }
  }
  if frame.remaining > 0L {
    return None
  }
  self.frame = None
  if !frame.fin {
    return None
  }
  if self.msg_compressed {
    // RFC 7692 7.2.2: append the sync-flush tail before the last inflate.
    self.inflate(b"\x00\x00\xff\xff")
    if self.inflater is Some(inf) {
      inf.end_message()
    }
    self.msg_compressed = false
  }
  let payload = ws_concat_bytes(self.msg_chunks, self.msg_len.to_int())
  self.msg_chunks.clear()
  self.msg_len = 0L
  let kind = self.msg_opcode
  self.msg_opcode = None
  match kind {
    Some(Text) => {
      if !self.utf8.is_complete() {
        self.violation(1007, "text message ends inside a UTF-8 sequence")
      }
      let text = @utf8.decode(payload) catch {
        _ => self.violation(1007, "text message is not valid UTF-8")
      }
      Some(Message(Text(text)))
    }
    _ => Some(Message(Binary(payload)))
  }
}

///|
/// Add an uncompressed payload chunk to the message being assembled.
fn WebSocketDecoder::accept_plain(
  self : WebSocketDecoder,
  chunk : Bytes,
) -> Unit raise WebSocketProtocolError {
  if self.msg_opcode is Some(Text) && !self.utf8.feed(chunk[:]) {
    self.violation(1007, "text message is not valid UTF-8")
  }
  self.msg_chunks.push(chunk)
  self.msg_len = self.msg_len + chunk.length().to_int64()
}

///|
/// Inflate compressed payload bytes of the current message (RFC 7692),
/// enforcing `max_message_size` on the inflated output after every 16 KiB
/// step, so a decompression bomb is stopped early.
fn WebSocketDecoder::inflate(
  self : WebSocketDecoder,
  input : BytesView,
) -> Unit raise WebSocketProtocolError {
  guard self.inflater is Some(inf) else { return }
  // After a final block the rest of the message (at least the appended
  // tail) is not part of the stream.
  if inf.finished {
    return
  }
  let mut rest = input
  for ;; {
    let r = inf.decoder.step(rest, inf.buf.mut_view()) catch {
      _ => self.violation(1007, "invalid permessage-deflate data")
    }
    if r.produced > 0 {
      let total = self.msg_len + r.produced.to_int64()
      if self.max_message_size is Some(limit) && total > limit {
        self.violation(
          1009,
          "inflated message of at least \{total} bytes exceeds max_message_size \{limit}",
        )
      }
      let out = Bytes::from_array(inf.buf[:r.produced])
      self.accept_plain(out)
    }
    rest = rest[r.consumed:]
    match r.status {
      Done => {
        inf.finished = true
        return
      }
      NeedMoreInput => if rest.length() == 0 || r.consumed == 0 { return }
      NeedMoreOutput => ()
    }
  }
}

///|
/// Decode a complete control frame.
fn WebSocketDecoder::finish_control(
  self : WebSocketDecoder,
  frame : WsFrameState,
) -> WebSocketEvent raise WebSocketProtocolError {
  let payload = self.take_payload(frame, frame.remaining.to_int())
  self.frame = None
  match frame.opcode {
    Ping => Ping(payload)
    Pong => Pong(payload)
    _ => {
      let (code, reason) = ws_parse_close_payload(payload) catch {
        WebSocketProtocolError(code~, reason~) => self.violation(code, reason)
      }
      self.closed = true
      self.start = 0
      self.end = 0
      Close(code~, reason~)
    }
  }
}

///|
/// Validate a received Close payload: empty, or a valid code plus a UTF-8
/// reason.
fn ws_parse_close_payload(
  payload : Bytes,
) -> (Int32?, String) raise WebSocketProtocolError {
  if payload.length() == 0 {
    return (None, "")
  }
  if payload.length() == 1 {
    raise WebSocketProtocolError(code=1002, reason="close payload of 1 byte")
  }
  let code = (payload[0].to_int() << 8) | payload[1].to_int()
  if !ws_close_code_is_valid(code) {
    raise WebSocketProtocolError(code=1002, reason="invalid close code \{code}")
  }
  let reason_bytes = payload[2:]
  if !WebSocketDecoder::is_valid_utf8(reason_bytes) {
    raise WebSocketProtocolError(
      code=1007,
      reason="close reason is not valid UTF-8",
    )
  }
  let reason = @utf8.decode(reason_bytes) catch {
    _ =>
      raise WebSocketProtocolError(
        code=1007,
        reason="close reason is not valid UTF-8",
      )
  }
  (Some(code), reason)
}

///|
/// Concatenate chunks into one `Bytes` of `total` bytes.
fn ws_concat_bytes(chunks : Array[Bytes], total : Int32) -> Bytes {
  if chunks.length() == 1 {
    return chunks[0]
  }
  let buf = FixedArray::make(total, b'\x00')
  let mut off = 0
  for chunk in chunks {
    buf.blit_from_bytes(off, chunk, 0, chunk.length())
    off = off + chunk.length()
  }
  Bytes::from_array(buf[:])
}
