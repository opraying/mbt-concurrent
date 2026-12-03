/// - **Overlay**: builder-values — RFC 7692 permessage-deflate for WebSocket: Sec-WebSocket-Extensions parsing, WebSocketDeflate offers, responses and server selection, and the per-message compressor and bounded inflater over moonbitlang/core/compress/flate.

///|
/// The extension token of RFC 7692.
const WS_DEFLATE_TOKEN : String = "permessage-deflate"

///|
/// Output buffer of one compressor or inflater step: 16 KiB.
const WS_DEFLATE_CHUNK : Int32 = 16384

///|
/// Negotiated (or offered) parameters of the permessage-deflate extension
/// (RFC 7692 section 7.1).
///
/// - `server_no_context_takeover` / `client_no_context_takeover`: that side
///   resets its compressor after every message.
/// - `server_max_window_bits` / `client_max_window_bits`: the LZ77 window
///   (8-15 bits) that side's compressor may use; 15 (32 KiB) is the default.
///
/// The inflater always keeps a 32 KiB window, so any value the peer picks
/// can be received. The compressor always uses a 32 KiB window, so when the
/// window of the sending side is below 15 the endpoint sends its messages
/// uncompressed, which RFC 7692 allows for any message.
#derive(Eq, @debug.Debug)
pub(all) struct WebSocketDeflate {
  server_no_context_takeover : Bool
  client_no_context_takeover : Bool
  server_max_window_bits : Int32
  client_max_window_bits : Int32
}

///|
/// Parameters with RFC 7692 defaults: context takeover on both sides and
/// 15-bit windows. Window bits outside 8-15 are clamped into that range.
pub fn WebSocketDeflate::new(
  server_no_context_takeover~ : Bool = false,
  client_no_context_takeover~ : Bool = false,
  server_max_window_bits~ : Int32 = 15,
  client_max_window_bits~ : Int32 = 15,
) -> WebSocketDeflate {
  {
    server_no_context_takeover,
    client_no_context_takeover,
    server_max_window_bits: ws_clamp_bits(server_max_window_bits),
    client_max_window_bits: ws_clamp_bits(client_max_window_bits),
  }
}

///|
fn ws_clamp_bits(bits : Int32) -> Int32 {
  if bits < 8 {
    8
  } else if bits > 15 {
    15
  } else {
    bits
  }
}

///|
/// The `Sec-WebSocket-Extensions` element for these parameters:
/// `permessage-deflate` followed by every parameter that differs from its
/// default. A client sends it as its offer, a server as its response.
pub fn WebSocketDeflate::to_header(self : WebSocketDeflate) -> String {
  let sb = StringBuilder()
  sb.write_string(WS_DEFLATE_TOKEN)
  if self.server_no_context_takeover {
    sb.write_string("; server_no_context_takeover")
  }
  if self.client_no_context_takeover {
    sb.write_string("; client_no_context_takeover")
  }
  if self.server_max_window_bits < 15 {
    sb.write_string("; server_max_window_bits=\{self.server_max_window_bits}")
  }
  if self.client_max_window_bits < 15 {
    sb.write_string("; client_max_window_bits=\{self.client_max_window_bits}")
  }
  sb.to_string()
}

///|
/// One element of a `Sec-WebSocket-Extensions` header: the extension token
/// and its parameters (a value is `None` for a bare parameter).
priv struct WsExtension {
  name : String
  params : Array[(String, String?)]
}

///|
fn ws_is_tchar(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  "!#$%&'*+-.^_`|~".contains_char(c)
}

///|
/// Parse a `Sec-WebSocket-Extensions` value (RFC 6455 section 9.1:
/// `1#(token *(";" token ["=" (token | quoted-string)]))`). Returns `None`
/// when the value is malformed.
fn ws_parse_extensions(value : String) -> Array[WsExtension]? {
  let chars = value.to_array()
  let n = chars.length()
  let mut i = 0
  let skip_ws = () => {
    while i < n && (chars[i] == ' ' || chars[i] == '\t') {
      i = i + 1
    }
  }
  let token = () => {
    let start = i
    while i < n && ws_is_tchar(chars[i]) {
      i = i + 1
    }
    if i == start {
      None
    } else {
      Some(String::from_array(chars[start:i]))
    }
  }
  let out : Array[WsExtension] = []
  for ;; {
    skip_ws()
    if i < n && chars[i] == ',' {
      // empty list elements are allowed by the # rule
      i = i + 1
      continue
    }
    if i >= n {
      break
    }
    guard token() is Some(name) else { return None }
    let params : Array[(String, String?)] = []
    for ;; {
      skip_ws()
      if i >= n || chars[i] == ',' {
        break
      }
      guard chars[i] == ';' else { return None }
      i = i + 1
      skip_ws()
      guard token() is Some(pname) else { return None }
      skip_ws()
      if i < n && chars[i] == '=' {
        i = i + 1
        skip_ws()
        if i < n && chars[i] == '"' {
          i = i + 1
          let sb = StringBuilder()
          let mut closed = false
          while i < n {
            let c = chars[i]
            i = i + 1
            if c == '"' {
              closed = true
              break
            }
            if c == '\\' {
              guard i < n else { return None }
              sb.write_char(chars[i])
              i = i + 1
            } else {
              sb.write_char(c)
            }
          }
          guard closed else { return None }
          let v = sb.to_string()
          // RFC 6455 9.1: a quoted value must itself be a token
          guard v.length() > 0 && v.iter().all(ws_is_tchar) else { return None }
          params.push((pname, Some(v)))
        } else {
          guard token() is Some(v) else { return None }
          params.push((pname, Some(v)))
        }
      } else {
        params.push((pname, None))
      }
    }
    out.push({ name, params, })
  }
  Some(out)
}

///|
/// Window bits of a `*_max_window_bits` value: 8-15 written as 1-2 digits.
fn ws_parse_window_bits(value : String) -> Int32? {
  match value {
    "8" => Some(8)
    "9" => Some(9)
    "10" => Some(10)
    "11" => Some(11)
    "12" => Some(12)
    "13" => Some(13)
    "14" => Some(14)
    "15" => Some(15)
    _ => None
  }
}

///|
/// Parameters of one permessage-deflate element, validated as a server reads
/// an offer (`client_max_window_bits` may be bare) or as a client reads a
/// response (every window value is required). `None` for an unknown or
/// repeated parameter or an invalid value. The second result tells whether
/// `client_max_window_bits` was present.
fn ws_deflate_params(
  params : Array[(String, String?)],
  is_offer : Bool,
) -> (WebSocketDeflate, Bool)? {
  let seen : Array[String] = []
  let mut snct = false
  let mut cnct = false
  let mut sbits = 15
  let mut cbits = 15
  let mut has_cbits = false
  for p in params {
    let (raw_name, value) = p
    let name = raw_name.to_lower()
    if seen.contains(name) {
      return None
    }
    seen.push(name)
    match (name, value) {
      ("server_no_context_takeover", None) => snct = true
      ("client_no_context_takeover", None) => cnct = true
      ("server_max_window_bits", Some(v)) =>
        match ws_parse_window_bits(v) {
          Some(b) => sbits = b
          None => return None
        }
      ("client_max_window_bits", Some(v)) => {
        has_cbits = true
        match ws_parse_window_bits(v) {
          Some(b) => cbits = b
          None => return None
        }
      }
      ("client_max_window_bits", None) if is_offer => has_cbits = true
      _ => return None
    }
  }
  Some(
    (
      {
        server_no_context_takeover: snct,
        client_no_context_takeover: cnct,
        server_max_window_bits: sbits,
        client_max_window_bits: cbits,
      },
      has_cbits,
    ),
  )
}

///|
/// Server side of the negotiation (RFC 7692 section 7.1): pick the first
/// permessage-deflate offer of a client's `Sec-WebSocket-Extensions` value
/// that this endpoint can honour. Offers with unknown or repeated
/// parameters, invalid values, or a `server_max_window_bits` below 15 (the
/// compressor always uses a 32 KiB window) are declined; other extensions
/// are ignored. The result answers the requested `*_no_context_takeover`
/// parameters; `WebSocketDeflate::to_header` renders the response. `None`
/// when no offer is acceptable (or the header is malformed).
pub fn WebSocketDeflate::negotiate(offers : String) -> WebSocketDeflate? {
  guard ws_parse_extensions(offers) is Some(exts) else { return None }
  for ext in exts {
    if ext.name.to_lower() != WS_DEFLATE_TOKEN {
      continue
    }
    guard ws_deflate_params(ext.params, true) is Some((offer, _)) else {
      continue
    }
    if offer.server_max_window_bits < 15 {
      continue
    }
    return Some({ ..offer, client_max_window_bits: 15, })
  }
  None
}

///|
/// Client side of the negotiation: validate the server's
/// `Sec-WebSocket-Extensions` response to the `offer` this client sent
/// (RFC 7692 section 7.1). Returns the negotiated parameters, `None` when
/// the server accepted no extension, or `Err(reason)` when the response must
/// fail the connection: an extension that was not offered, more than one
/// permessage-deflate element, an unknown or repeated parameter, an invalid
/// value, a `client_max_window_bits` the offer did not include or larger than
/// offered, or a `server_max_window_bits` larger than requested.
pub fn WebSocketDeflate::accept_response(
  offer : WebSocketDeflate?,
  response : String?,
) -> Result[WebSocketDeflate?, String] {
  guard response is Some(value) else { return Ok(None) }
  guard ws_parse_extensions(value) is Some(exts) else {
    return Err("malformed Sec-WebSocket-Extensions: \{value}")
  }
  if exts.is_empty() {
    return Ok(None)
  }
  guard offer is Some(o) else {
    return Err("server selected an extension that was not offered: \{value}")
  }
  if exts.length() > 1 {
    return Err("server selected more than one extension: \{value}")
  }
  let ext = exts[0]
  if ext.name.to_lower() != WS_DEFLATE_TOKEN {
    return Err("server selected an extension that was not offered: \{ext.name}")
  }
  guard ws_deflate_params(ext.params, false) is Some((got, has_cbits)) else {
    return Err("invalid permessage-deflate parameters: \{value}")
  }
  if has_cbits && o.client_max_window_bits == 15 {
    return Err("server sent client_max_window_bits, which was not offered")
  }
  if got.client_max_window_bits > o.client_max_window_bits {
    return Err("server raised client_max_window_bits above the offer")
  }
  if got.server_max_window_bits > o.server_max_window_bits {
    return Err("server_max_window_bits above the requested limit")
  }
  if o.server_no_context_takeover && !got.server_no_context_takeover {
    return Err("server ignored server_no_context_takeover")
  }
  Ok(
    Some({
      ..got,
      client_no_context_takeover: got.client_no_context_takeover ||
      o.client_no_context_takeover,
      client_max_window_bits: if has_cbits {
        got.client_max_window_bits
      } else {
        o.client_max_window_bits
      },
    }),
  )
}

///|
/// The sending half of a negotiated permessage-deflate: compresses each
/// message with a sync flush (RFC 7692 section 7.2.1), keeping the LZ77
/// window across messages unless `reset_each`.
priv struct WsDeflater {
  encoder : @flate.IncrementalEncoder
  reset_each : Bool
  buf : FixedArray[Byte]
}

///|
/// The compressor of an endpoint of `role`, or `None` when the window this
/// side may use is below 15 bits (messages are then sent uncompressed).
fn WsDeflater::for_role(
  params : WebSocketDeflate,
  role : WebSocketRole,
) -> WsDeflater? {
  let (bits, reset_each) = match role {
    Server => (params.server_max_window_bits, params.server_no_context_takeover)
    Client => (params.client_max_window_bits, params.client_no_context_takeover)
  }
  if bits < 15 {
    return None
  }
  Some({
    encoder: @flate.IncrementalEncoder(level=6),
    reset_each,
    buf: FixedArray::make(WS_DEFLATE_CHUNK, b'\x00'),
  })
}

///|
/// Compress one message payload: DEFLATE with a sync flush, minus the
/// trailing `00 00 ff ff` of the final empty stored block.
fn WsDeflater::compress(self : WsDeflater, payload : BytesView) -> Bytes {
  let out = Buffer(capacity=payload.length() / 2 + 16)
  let mut rest = payload
  for ;; {
    let r = self.encoder.step(rest, self.buf.mut_view(), action=SyncFlush)
    for i in 0..<r.produced {
      out.write_byte(self.buf[i])
    }
    rest = rest[r.consumed:]
    if r.status is (NeedMoreInput | Done) && rest.length() == 0 {
      break
    }
  }
  if self.reset_each {
    self.encoder.reset()
  }
  let bytes = out.to_bytes()
  let n = bytes.length()
  if n == 0 {
    // Nothing new since the last flush (an empty message): the encoder emits
    // no block, so send the empty stored block of RFC 7692 7.2.3.6 (the
    // receiver appends the 00 00 ff ff tail to it).
    return b"\x00"
  }
  if n >= 4 &&
    bytes[n - 4] == b'\x00' &&
    bytes[n - 3] == b'\x00' &&
    bytes[n - 2] == b'\xff' &&
    bytes[n - 1] == b'\xff' {
    bytes[:n - 4].to_owned()
  } else {
    bytes
  }
}

///|
/// The receiving half: inflates the frames of compressed messages through
/// one raw DEFLATE stream (the peer's context), reset after each message
/// when the peer does not take over its context or ended its stream.
priv struct WsInflater {
  decoder : @flate.IncrementalDecoder
  reset_each : Bool
  buf : FixedArray[Byte]
  /// The peer's stream reached a final block inside the current message.
  mut finished : Bool
}

///|
fn WsInflater::for_role(
  params : WebSocketDeflate,
  role : WebSocketRole,
) -> WsInflater {
  // The peer of a server is a client and vice versa.
  let reset_each = match role {
    Server => params.client_no_context_takeover
    Client => params.server_no_context_takeover
  }
  {
    decoder: @flate.IncrementalDecoder(),
    reset_each,
    buf: FixedArray::make(WS_DEFLATE_CHUNK, b'\x00'),
    finished: false,
  }
}

///|
/// The message ended: start a fresh stream when required.
fn WsInflater::end_message(self : WsInflater) -> Unit {
  if self.reset_each || self.finished {
    self.decoder.reset()
  }
  self.finished = false
}
