/// - **Overlay**: raii-async — Streaming UTF-8 and NDJSON codecs with cross-chunk boundary buffering.

///|
fn utf8_lead_expected_len(b : Byte) -> Int32 {
  let v = b.to_int()
  if v < 0x80 {
    1
  } else if v >= 0xC0 && v <= 0xDF {
    2
  } else if v >= 0xE0 && v <= 0xEF {
    3
  } else if v >= 0xF0 && v <= 0xF7 {
    4
  } else {
    // Continuation or invalid lead byte — let @utf8.decode reject immediately.
    1
  }
}

///|
fn utf8_is_continuation(b : Byte) -> Bool {
  let v = b.to_int()
  v >= 0x80 && v <= 0xBF
}

///|
fn concat_bytes(carry : Array[Byte], next : Bytes) -> Bytes {
  if carry.is_empty() {
    return next
  }
  let total = carry.length() + next.length()
  let arr : FixedArray[Byte] = FixedArray::make(total, b'\x00')
  for i in 0..<carry.length() {
    arr[i] = carry[i]
  }
  let offset = carry.length()
  for i in 0..<next.length() {
    arr[offset + i] = next[i]
  }
  Bytes::from_array(arr)
}

///|
fn bytes_slice(b : Bytes, start : Int32, end : Int32) -> Bytes {
  let len = end - start
  if len <= 0 {
    return b""
  }
  let arr : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  for i in 0..<len {
    arr[i] = b[start + i]
  }
  Bytes::from_array(arr)
}

///|
/// Encode each `String` element in `self` to UTF-8 `Bytes`.
#alias(encode_text)
pub fn[E] Stream::encode_utf8(self : Stream[String, E]) -> Stream[Bytes, E] {
  self.map(s => @utf8.encode(s))
}

///|
/// Decode a stream of arbitrary `Bytes` chunks into UTF-8 `String` chunks,
/// buffering trailing incomplete multi-byte UTF-8 sequences across chunk boundaries
/// so codepoints split between chunks decode losslessly.
#alias(decode_text)
pub fn[E] Stream::decode_utf8(
  self : Stream[Bytes, E],
  on_invalid~ : (String) -> E,
) -> Stream[String, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let carry : Array[Byte] = []
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[String] = []
            for bs in chunk {
              let all = concat_bytes(carry, bs)
              carry.clear()
              let n = all.length()
              if n == 0 {
                continue
              }
              // Scan back up to 3 bytes to check if the tail is an incomplete UTF-8 sequence.
              let mut lead_idx = n - 1
              let min_scan = if n - 4 > 0 { n - 4 } else { 0 }
              while lead_idx > min_scan && utf8_is_continuation(all[lead_idx]) {
                lead_idx = lead_idx - 1
              }
              let mut split_at = n
              if !utf8_is_continuation(all[lead_idx]) {
                let expected = utf8_lead_expected_len(all[lead_idx])
                let avail = n - lead_idx
                if avail < expected {
                  split_at = lead_idx
                }
              }
              if split_at < n {
                for i in split_at..<n {
                  carry.push(all[i])
                }
              }
              if split_at > 0 {
                let prefix = if split_at == n {
                  all
                } else {
                  bytes_slice(all, 0, split_at)
                }
                let decoded = @utf8.decode(prefix) catch {
                  err => {
                    done.val = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("invalid UTF-8: \{@debug.to_string(err)}"),
                      ),
                    )
                  }
                }
                if !decoded.is_empty() {
                  out.push(decoded)
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          End => {
            done.val = true
            if !carry.is_empty() {
              let rem = Bytes::from_array(carry)
              carry.clear()
              let decoded = @utf8.decode(rem) catch {
                err =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      on_invalid(
                        "truncated trailing UTF-8 sequence: \{@debug.to_string(err)}",
                      ),
                    ),
                  )
              }
              if !decoded.is_empty() {
                return Emit([decoded])
              }
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}

///|
/// Encode each `@json.Json` element as a newline-delimited JSON line (`"<json>\n"`).
pub fn[E] Stream::ndjson_encode(
  self : Stream[@json.Json, E],
) -> Stream[String, E] {
  self.map(v => v.stringify() + "\n")
}

///|
/// Decode a stream of arbitrary `String` chunks as newline-delimited JSON (`NDJSON`),
/// handling lines split across chunk boundaries and `\r\n` endings while skipping blank lines.
pub fn[E] Stream::ndjson_decode(
  self : Stream[String, E],
  on_invalid~ : (String) -> E,
) -> Stream[@json.Json, E] {
  Stream::from_pull((scope, group) => {
    let up = self.split_lines().to_pull(scope, group)
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(lines) => {
            let out : Array[@json.Json] = []
            for raw_line in lines {
              let trimmed = raw_line.trim().to_owned()
              if trimmed.is_empty() {
                continue
              }
              let parsed = @json.parse(trimmed) catch {
                err => {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::fail(
                      on_invalid(
                        "invalid NDJSON line: \{@debug.to_string(err)}",
                      ),
                    ),
                  )
                }
              }
              out.push(parsed)
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          End => {
            done.val = true
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}
