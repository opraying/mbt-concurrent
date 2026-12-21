/// - **Overlay**: codec-boundary — Incremental NDJSON line splitter for devtools WebSocket frames (Effect Ndjson line rules).

///|
/// Splits a stream of text chunks into lines the way Effect's NDJSON decoder
/// does: `\n`, `\r\n` and a bare `\r` end a line, and a line may span chunks.
/// A pending line longer than `max_line_size` UTF-16 code units is an error.
priv struct LineSplitter {
  pending : StringBuilder
  mut pending_len : Int32
  mut skip_lf : Bool
  max_line_size : Int32
}

///|
fn LineSplitter::new(max_line_size : Int32) -> LineSplitter {
  { pending: StringBuilder(), pending_len: 0, skip_lf: false, max_line_size, }
}

///|
/// Feed one chunk; returns the lines it completed, or `None` when the pending
/// line exceeds the size limit.
fn LineSplitter::feed(
  self : LineSplitter,
  chunk : StringView,
) -> Array[String]? {
  let out : Array[String] = []
  let n = chunk.length()
  let mut start = 0
  for i in 0..<n {
    let c = chunk.code_unit_at(i)
    if c == '\n' || c == '\r' {
      if c == '\n' && self.skip_lf && i == start && self.pending_len == 0 {
        // the \n of a \r\n split across chunks or right after \r
        self.skip_lf = false
        start = i + 1
        continue
      }
      let seg_len = i - start
      if seg_len > self.max_line_size - self.pending_len {
        return None
      }
      self.pending.write_view(chunk[start:i])
      self.pending_len = self.pending_len + seg_len
      out.push(self.pending.to_string())
      self.pending.reset()
      self.pending_len = 0
      self.skip_lf = c == '\r'
      start = i + 1
    } else {
      self.skip_lf = false
    }
  }
  if start < n {
    let seg_len = n - start
    if seg_len > self.max_line_size - self.pending_len {
      return None
    }
    self.pending.write_view(chunk[start:n])
    self.pending_len = self.pending_len + seg_len
  }
  Some(out)
}

///|
fn is_blank_line(line : String) -> Bool {
  for c in line {
    if c != ' ' && c != '\t' {
      return false
    }
  }
  true
}

///|
/// Text of a WebSocket message (binary frames are decoded as UTF-8).
fn message_text(message : @Net.WebSocketMessage) -> String {
  match message {
    Text(t) => t
    Binary(b) => @utf8.decode_lossy(b)
  }
}

///|
/// Join encoded lines into one NDJSON chunk with a trailing newline, as
/// Effect's `Ndjson.encodeString` does for each chunk.
fn ndjson_chunk(lines : ArrayView[String]) -> String {
  let sb = StringBuilder()
  for line in lines {
    sb.write_string(line)
    sb.write_char('\n')
  }
  sb.to_string()
}
