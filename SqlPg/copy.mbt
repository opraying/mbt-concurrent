/// - **Overlay**: raii-async — COPY support: COPY FROM STDIN fed from a byte Stream and COPY TO STDOUT exposed as a byte Stream, with CopyFail on source failure or interruption, pull-based backpressure, chunking and byte limits; plus the text-format row codec.

///|
fn copy_error(message : String) -> @Sql.SqlError {
  @Sql.SqlError::unknown(message, operation="copy")
}

///|
/// A CopyFail message for `reason` (NUL characters, which the protocol cannot carry,
/// are dropped).
fn copy_fail_message(reason : String) -> Bytes {
  encode_copy_fail(reason.replace_all(old="\u{0}", new="")) catch {
    _ => encode_copy_fail("COPY aborted by the client") catch { _ => b"" }
  }
}

///|
/// Reads the answer to a COPY query up to its CopyInResponse (`want_in`) or
/// CopyOutResponse. Anything else means the statement is not the expected COPY: the
/// rest of the answer is drained to ReadyForQuery (a COPY in the wrong direction is
/// aborted) and the call fails.
async fn PgConnection::await_copy_response(
  self : PgConnection,
  want_in : Bool,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  let expected = if want_in {
    "COPY ... FROM STDIN"
  } else {
    "COPY ... TO STDOUT"
  }
  let mismatch = copy_error("the statement is not a " + expected + " statement")
  let msg = match self.receive() {
    Success(m) => m
    other => return relay(other)
  }
  let error = match msg {
    CopyInResponse(..) if want_in => return Success(())
    CopyOutResponse(..) if !want_in => return Success(())
    CopyBothResponse(..) => {
      self.broken = true
      self.socket.close()
      return Failure(copy_error("COPY BOTH (replication) is not supported"))
    }
    CopyInResponse(..) => {
      // A COPY FROM STDIN where output was expected: abort it.
      match self.send(copy_fail_message("expected " + expected)) {
        Success(_) => ()
        other => return relay(other)
      }
      mismatch
    }
    ErrorResponse(fields) => error_from_fields(fields, operation="copy")
    ReadyForQuery(status~) => {
      self.tx_status = status
      return Failure(mismatch)
    }
    _ => mismatch
  }
  match self.drain_results(Collector::new(self.config)) {
    Success(_) | Failure(_) => Failure(error)
    other => relay(other)
  }
}

///|
/// Aborts a COPY FROM STDIN with CopyFail and waits for ReadyForQuery, shielded from
/// cancellation and bounded by `cancel_timeout_ms`; a session that does not get back
/// to ReadyForQuery is closed.
async fn PgConnection::abort_copy_in(
  self : PgConnection,
  reason : String,
) -> Unit noraise {
  if !self.is_open() {
    return
  }
  let recovered = @async.protect_from_cancel(() => {
    @async.with_timeout_opt(self.config.cancel_timeout_ms, () => {
      match self.send(copy_fail_message(reason)) {
        Success(_) =>
          match self.drain_results(Collector::new(self.config)) {
            Success(_) | Failure(_) => self.is_open()
            _ => false
          }
        _ => false
      }
    })
  }) catch {
    _ => None
  }
  if recovered is Some(true) {
    return
  }
  self.broken = true
  self.socket.close()
}

///|
/// Runs `COPY ... FROM STDIN` (`sql`, sent with the simple query protocol) and feeds it
/// the bytes of `source` in the statement's format (text, csv or binary; see
/// `encode_copy_text_row`). Returns the number of rows copied.
///
/// The source is pulled one chunk at a time and each chunk is written before the next
/// is pulled, so a slow server slows the source down. Chunks larger than
/// `copy_chunk_size` are split into several CopyData messages, and the COPY is
/// aborted once `max_copy_bytes` would be exceeded. When the source fails or the
/// caller is interrupted, the driver sends CopyFail, so the server discards the
/// partial input and the session stays usable (it is closed if the server does not
/// answer within `cancel_timeout_ms`); the call then reports the source's error or
/// the interruption.
pub async fn PgConnection::copy_from(
  self : PgConnection,
  sql : String,
  source : @Stream.Stream[Bytes, @Sql.SqlError],
) -> @Concurrent.Outcome[Int64, @Sql.SqlError] noraise {
  self.locked(() => {
    let query = encode_query(sql) catch { e => return Failure(e) }
    match self.send(query) {
      Success(_) => ()
      other => return relay(other)
    }
    match self.await_copy_response(true) {
      Success(_) => ()
      other => return relay(other)
    }
    let chunk_size = if self.config.copy_chunk_size > 0 {
      self.config.copy_chunk_size
    } else {
      64 * 1024
    }
    let limit = self.config.max_copy_bytes
    let sent : Ref[Int64] = { val: 0L, }
    // Set when writing to the server failed: the session is already gone.
    let write_failed : Ref[Bool] = { val: false, }
    let flush = async fn(
      buf : @buffer.Buffer,
    ) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
      if buf.length() == 0 {
        return Success(())
      }
      let bytes = buf.to_bytes()
      buf.reset()
      match self.send(bytes) {
        Success(_) => Success(())
        other => {
          write_failed.val = true
          relay(other)
        }
      }
    }
    let pumped = source.run_for_each_array(chunk => {
      let buf = @buffer.Buffer()
      for data in chunk {
        sent.val += data.length().to_int64()
        if limit is Some(max) && sent.val > max {
          return Failure(
            copy_error("COPY FROM STDIN exceeds max_copy_bytes (\{max})"),
          )
        }
        let mut off = 0
        while off < data.length() {
          let rest = data.length() - off
          let n = if rest < chunk_size { rest } else { chunk_size }
          buf.write_bytesview(encode_copy_data(data[off:off + n]))
          off += n
          if buf.length() >= chunk_size {
            match flush(buf) {
              Success(_) => ()
              other => return other
            }
          }
        }
      }
      flush(buf)
    })
    match pumped {
      Success(_) => {
        match self.send(encode_copy_done()) {
          Success(_) => ()
          other => return relay(other)
        }
        self
        .drain_results(Collector::new(self.config))
        .map(r => r.rows_affected)
      }
      _ if write_failed.val => relay(pumped)
      Failure(e) | FailureWithCleanup(e, _) => {
        self.abort_copy_in("COPY FROM STDIN source failed: " + e.message())
        relay(pumped)
      }
      Interrupted(_) | InterruptedWithCleanup(_, _) => {
        self.abort_copy_in("COPY FROM STDIN interrupted by the client")
        relay(pumped)
      }
      Defect(d) => {
        self.abort_copy_in("COPY FROM STDIN source died: " + d.message)
        relay(pumped)
      }
    }
  })
}

///|
/// The next backend message during COPY TO STDOUT: blocking when `block`, otherwise
/// only a message already buffered (`None` when none is).
async fn PgConnection::next_copy_message(
  self : PgConnection,
  block : Bool,
) -> @Concurrent.Outcome[BackendMessage?, @Sql.SqlError] noraise {
  if block {
    return self.receive().map(m => Some(m))
  }
  while true {
    let next = self.reader.next() catch {
      e => {
        self.broken = true
        self.socket.close()
        return Failure(e)
      }
    }
    match next {
      None => return Success(None)
      Some(ParameterStatus(name~, value~)) => self.parameters[name] = value
      Some(NoticeResponse(_)) => ()
      Some(NotificationResponse(process_id~, channel~, payload~)) => {
        if self.notifications.length() >= max_queued_notifications {
          ignore(self.notifications.remove(0))
        }
        self.notifications.push({ process_id, channel, payload, })
      }
      Some(m) => return Success(Some(m))
    }
  }
  Success(None)
}

///|
/// Runs `COPY ... TO STDOUT` (`sql`) and streams the data the server sends, one
/// element per CopyData message (one row in the text and csv formats; see
/// `parse_copy_text_row`).
///
/// The session stays locked while the stream runs. Data is read from the socket only
/// when the consumer pulls, so a slow consumer slows the server down; each pull
/// returns at most about `copy_chunk_size` bytes, and the stream fails once more
/// than `max_copy_bytes` arrive. A stream abandoned early (taken from, failed or
/// interrupted) sends a CancelRequest and drains the session back to ReadyForQuery
/// (closing it when that does not finish within `cancel_timeout_ms`).
pub fn PgConnection::copy_to(
  self : PgConnection,
  sql : String,
) -> @Stream.Stream[Bytes, @Sql.SqlError] {
  @Stream.Stream::unwrap_scoped(scope => {
    self.lock.acquire()
    // finished: the session is back at ReadyForQuery; data_done: CopyDone was seen.
    let finished : Ref[Bool] = { val: false, }
    let data_done : Ref[Bool] = { val: false, }
    let registered = scope.add_finalizer("SqlPg.copy_to", _ => {
      if !finished.val && self.is_open() {
        let recovered = @async.protect_from_cancel(() => {
          @async.with_timeout_opt(self.config.cancel_timeout_ms, () => {
            if !data_done.val {
              self.cancel()
            }
            match self.drain_results(Collector::new(self.config)) {
              Success(_) | Failure(_) => self.is_open()
              _ => false
            }
          })
        }) catch {
          _ => None
        }
        if !(recovered is Some(true)) {
          self.broken = true
          self.socket.close()
        }
      }
      self.busy = false
      self.lock.release()
      Ok(())
    })
    if registered is Err(msg) {
      self.lock.release()
      return Defect({ message: msg, location: "SqlPg.copy_to", })
    }
    if !self.is_open() {
      finished.val = true
      return Failure(closed_error())
    }
    self.busy = true
    let query = encode_query(sql) catch {
      e => {
        finished.val = true
        return Failure(e)
      }
    }
    match self.send(query) {
      Success(_) => ()
      other => return relay(other)
    }
    match self.await_copy_response(false) {
      Success(_) => ()
      other => {
        finished.val = true
        return relay(other)
      }
    }
    let chunk_size = if self.config.copy_chunk_size > 0 {
      self.config.copy_chunk_size
    } else {
      64 * 1024
    }
    let limit = self.config.max_copy_bytes
    let received : Ref[Int64] = { val: 0L, }
    Success(
      @Stream.Stream::paginate_async((), _ => {
        let out : Array[Bytes] = []
        let mut size = 0
        while size < chunk_size {
          let msg = match self.next_copy_message(out.length() == 0) {
            Success(Some(m)) => m
            Success(None) => break
            other => return relay(other)
          }
          match msg {
            CopyData(data) => {
              received.val += data.length().to_int64()
              if limit is Some(max) && received.val > max {
                return Failure(
                  copy_error("COPY TO STDOUT exceeds max_copy_bytes (\{max})"),
                )
              }
              size += data.length()
              out.push(data)
            }
            CopyDone => {
              data_done.val = true
              return match self.drain_results(Collector::new(self.config)) {
                Success(_) => {
                  finished.val = true
                  Success((out, None))
                }
                Failure(e) => {
                  finished.val = true
                  Failure(e)
                }
                other => relay(other)
              }
            }
            ErrorResponse(fields) => {
              let e = error_from_fields(fields, operation="copy")
              data_done.val = true
              return match self.drain_results(Collector::new(self.config)) {
                Success(_) | Failure(_) => {
                  finished.val = true
                  Failure(e)
                }
                other => relay(other)
              }
            }
            other => {
              self.broken = true
              self.socket.close()
              return Failure(
                protocol_error(
                  "unexpected message during COPY: \{@debug.to_string(other)}",
                ),
              )
            }
          }
        }
        Success((out, Some(())))
      }),
    )
  })
}

///|
/// Appends one value in COPY text format (backslash escapes for backslash, tab,
/// newline and carriage return).
fn write_copy_text(buf : @buffer.Buffer, s : String) -> Unit {
  for c in s {
    match c {
      '\\' => buf.write_bytesview(b"\\\\")
      '\t' => buf.write_bytesview(b"\\t")
      '\n' => buf.write_bytesview(b"\\n")
      '\r' => buf.write_bytesview(b"\\r")
      _ => buf.write_char_utf8(c)
    }
  }
}

///|
/// One row in PostgreSQL's COPY text format (the default of `COPY ... FROM STDIN`):
/// tab-separated values in their text representation (the same as text parameters),
/// `\N` for NULL, and a trailing newline.
pub fn encode_copy_text_row(values : ArrayView[@Sql.SqlValue]) -> Bytes {
  let buf = @buffer.Buffer()
  for i, v in values {
    if i > 0 {
      buf.write_byte(b'\t')
    }
    match encode_param_text(v) {
      None => buf.write_bytesview(b"\\N")
      Some(s) => write_copy_text(buf, s)
    }
  }
  buf.write_byte(b'\n')
  buf.to_bytes()
}

///|
fn octal_digit(b : Byte) -> Int32 {
  if b >= b'0' && b <= b'7' {
    b.to_int() - '0'.to_int()
  } else {
    -1
  }
}

///|
/// Parses one row of PostgreSQL's COPY text format (an element of `copy_to` for
/// `COPY ... TO STDOUT` without options): the raw text of each column, `None` for
/// `\N`. A trailing newline is ignored; backslash escapes (`\b \f \n \r \t \v`, octal
/// `\ooo`, hex `\xhh`, and an escaped character standing for itself) are decoded.
/// Values that are not UTF-8 after unescaping fail.
pub fn parse_copy_text_row(
  line : BytesView,
) -> Array[String?] raise @Sql.SqlError {
  let mut end = line.length()
  if end > 0 && line[end - 1] == b'\n' {
    end -= 1
    if end > 0 && line[end - 1] == b'\r' {
      end -= 1
    }
  }
  let out : Array[String?] = []
  let field = @buffer.Buffer()
  // Whether the current field is exactly the unescaped marker \N.
  let mut null_marker = false
  let mut i = 0
  let push = (is_null : Bool) => {
    if is_null {
      out.push(None)
    } else {
      out.push(
        Some(
          @utf8.decode(field.to_bytes()) catch {
            _ => raise copy_error("COPY row is not valid UTF-8")
          },
        ),
      )
    }
    field.reset()
  }
  while i < end {
    let b = line[i]
    if b == b'\t' {
      push(null_marker)
      null_marker = false
      i += 1
      continue
    }
    if b != b'\\' {
      field.write_byte(b)
      i += 1
      continue
    }
    if i + 1 >= end {
      raise copy_error("COPY row ends with a lone backslash")
    }
    let e = line[i + 1]
    i += 2
    match e {
      b'N' =>
        if field.length() == 0 && (i >= end || line[i] == b'\t') {
          null_marker = true
        } else {
          field.write_byte(b'N')
        }
      b'b' => field.write_byte(b'\x08')
      b'f' => field.write_byte(b'\x0c')
      b'n' => field.write_byte(b'\n')
      b'r' => field.write_byte(b'\r')
      b't' => field.write_byte(b'\t')
      b'v' => field.write_byte(b'\x0b')
      b'x' => {
        let mut v = 0
        let mut digits = 0
        while digits < 2 && i < end {
          let d = hex_digit(line[i].to_int())
          if d < 0 {
            break
          }
          v = v * 16 + d
          i += 1
          digits += 1
        }
        if digits == 0 {
          field.write_byte(b'x')
        } else {
          field.write_byte(v.to_byte())
        }
      }
      _ if octal_digit(e) >= 0 => {
        let mut v = octal_digit(e)
        let mut digits = 1
        while digits < 3 && i < end && octal_digit(line[i]) >= 0 {
          v = v * 8 + octal_digit(line[i])
          i += 1
          digits += 1
        }
        field.write_byte((v & 0xff).to_byte())
      }
      other => field.write_byte(other)
    }
  }
  push(null_marker)
  out
}
