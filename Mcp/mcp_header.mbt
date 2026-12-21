/// - **Overlay**: sum-view — Decode the MCP-Name routing header (Effect `McpServer.decodeNameHeader`).

///|
let base64_sentinel_prefix : String = "=?base64?"

///|
let base64_sentinel_suffix : String = "?="

///|
fn is_printable_ascii_header(value : String) -> Bool {
  for c in value {
    let u = c.to_int()
    if u != 9 && (u < 0x20 || u > 0x7E) {
      return false
    }
  }
  true
}

///|
/// Decode an `Mcp-Name` header, including base64-wrapped values (Effect
/// `McpServer.decodeNameHeader`). Returns `None` for malformed values.
///
/// A wrapped value is `=?base64?<b64>?=`. The decoded bytes are UTF-8 with
/// a leading BOM kept, so it can be compared with the JSON body. Use in HTTP
/// middleware to identify the tool, prompt or resource targeted by a
/// `2026-07-28` request. Earlier protocols carry the name only in the JSON-RPC
/// body.
pub fn McpServer::decode_name_header(value : String) -> String? {
  let wrapped = value.length() >=
    base64_sentinel_prefix.length() + base64_sentinel_suffix.length() &&
    value.has_prefix(base64_sentinel_prefix) &&
    value.has_suffix(base64_sentinel_suffix)
  guard wrapped else {
    return if is_printable_ascii_header(value) { Some(value) } else { None }
  }
  let start = base64_sentinel_prefix.length()
  let end = value.length() - base64_sentinel_suffix.length()
  let inner = value.unsafe_substring(start~, end~)
  let bytes = @Encoding.Base64::decode(inner) catch { _ => return None }
  // Effect uses TextDecoder(..., { fatal: true, ignoreBOM: true }), which
  // keeps a leading U+FEFF. MoonBit `ignore_bom=true` would strip it.
  Some(@utf8.decode(bytes, ignore_bom=false)) catch {
    _ => None
  }
}
