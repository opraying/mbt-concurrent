/// - **Overlay**: raii-async — RFC 4180 streaming and synchronous CSV encoder/decoder with optional header and Schema codecs.

///|
/// Category of a CSV encoding or decoding error.
#derive(Eq, @debug.Debug)
pub(all) enum CsvErrorKind {
  Syntax
  RecordSize
  Header
  Schema
  InvalidUtf8
  Encode
}

///|
pub impl Show for CsvErrorKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CsvErrorKind with Show::{output}

///|
/// Error raised when CSV decoding or encoding fails.
#derive(Eq, @debug.Debug)
pub(all) suberror CsvError {
  CsvError(
    kind~ : CsvErrorKind,
    message~ : String,
    record~ : Int32,
    line~ : Int32,
    column~ : Int32?,
  )
}

///|
/// Return the `CsvErrorKind` of `self`.
pub fn CsvError::kind(self : CsvError) -> CsvErrorKind {
  match self {
    CsvError(kind~, ..) => kind
  }
}

///|
/// Return the human-readable error message of `self`.
pub fn CsvError::message(self : CsvError) -> String {
  match self {
    CsvError(message~, ..) => message
  }
}

///|
/// Return the 1-based record number associated with `self`.
pub fn CsvError::record(self : CsvError) -> Int32 {
  match self {
    CsvError(record~, ..) => record
  }
}

///|
/// Return the 1-based line number associated with `self`.
pub fn CsvError::line(self : CsvError) -> Int32 {
  match self {
    CsvError(line~, ..) => line
  }
}

///|
/// Return the optional 1-based column number associated with `self`.
pub fn CsvError::column(self : CsvError) -> Int32? {
  match self {
    CsvError(column~, ..) => column
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn CsvError::to_string(self : CsvError) -> String {
  match self {
    CsvError(kind~, message~, record~, line~, column~) =>
      match column {
        Some(col) =>
          "CsvError(\{kind}, record \{record}, line \{line}, col \{col}): \{message}"
        None => "CsvError(\{kind}, record \{record}, line \{line}): \{message}"
      }
  }
}

///|
pub impl Show for CsvError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend CsvError with Show::{output}

///|
/// Namespace for RFC 4180 CSV encoding and decoding operations.
pub(all) struct Csv {}

///|
priv enum CsvState {
  FieldStart
  Unquoted
  Quoted
  AfterQuote
  AfterCr
}

///|
priv struct CsvParser {
  delimiter : Char
  ignore_empty_lines : Bool
  max_record_size : Int32
  mut state : CsvState
  mut cell : StringBuilder
  mut row : Array[String]
  mut record_size : Int32
  mut record_num : Int32
  mut line_num : Int32
  mut col_num : Int32
  mut has_any_char : Bool
  mut record_has_char : Bool
}

///|
fn CsvParser::new(
  delimiter : Char,
  ignore_empty_lines : Bool,
  max_record_size : Int32,
) -> CsvParser {
  {
    delimiter,
    ignore_empty_lines,
    max_record_size,
    state: FieldStart,
    cell: StringBuilder(),
    row: [],
    record_size: 0,
    record_num: 1,
    line_num: 1,
    col_num: 0,
    has_any_char: false,
    record_has_char: false,
  }
}

///|
/// `max_record_size` counts UTF-16 code units, as Effect does, so a
/// character outside the BMP counts twice.
fn csv_utf16_len(ch : Char) -> Int32 {
  if ch.to_int() > 0xFFFF {
    2
  } else {
    1
  }
}

///|
fn CsvParser::check_size(self : CsvParser) -> CsvError? {
  if self.max_record_size > 0 && self.record_size > self.max_record_size {
    Some(
      CsvError(
        kind=RecordSize,
        message="CSV record exceeded max_record_size of \{self.max_record_size}",
        record=self.record_num,
        line=self.line_num,
        column=Some(self.col_num),
      ),
    )
  } else {
    None
  }
}

///|
fn CsvParser::finish_record(
  self : CsvParser,
  out : Array[Array[String]],
) -> Unit {
  if self.record_has_char || !self.ignore_empty_lines {
    self.row.push(self.cell.to_string())
    out.push(self.row)
    self.record_num += 1
  }
  self.row = []
  self.cell = StringBuilder()
  self.record_size = 0
  self.record_has_char = false
  self.state = FieldStart
}

///|
/// Feed `chunk`, pushing completed records into `out`. On a syntax or size
/// error, the records completed before the error stay in `out`.
fn CsvParser::feed(
  self : CsvParser,
  chunk : StringView,
  out : Array[Array[String]],
) -> Unit raise CsvError {
  let mut idx = 0
  let chars = chunk.to_array()
  let len = chars.length()
  while idx < len {
    let ch = chars[idx]
    if !self.has_any_char && ch == '\u{feff}' {
      self.has_any_char = true
      idx += 1
      continue
    }
    self.has_any_char = true
    match self.state {
      AfterCr => {
        if ch == '\n' {
          self.state = FieldStart
          idx += 1
          continue
        }
        self.state = FieldStart
        continue
      }
      FieldStart => {
        self.col_num += 1
        if ch == '"' {
          self.record_size += csv_utf16_len(ch)
          self.record_has_char = true
          match self.check_size() {
            Some(err) => raise err
            None => ()
          }
          self.state = Quoted
        } else if ch == self.delimiter {
          self.record_size += csv_utf16_len(ch)
          self.record_has_char = true
          match self.check_size() {
            Some(err) => raise err
            None => ()
          }
          self.row.push("")
          self.cell = StringBuilder()
        } else if ch == '\r' {
          self.finish_record(out)
          self.line_num += 1
          self.col_num = 0
          self.state = AfterCr
        } else if ch == '\n' {
          self.finish_record(out)
          self.line_num += 1
          self.col_num = 0
        } else {
          self.record_size += csv_utf16_len(ch)
          self.record_has_char = true
          match self.check_size() {
            Some(err) => raise err
            None => ()
          }
          self.cell.write_char(ch)
          self.state = Unquoted
        }
      }
      Unquoted => {
        self.col_num += 1
        if ch == self.delimiter {
          self.record_size += csv_utf16_len(ch)
          match self.check_size() {
            Some(err) => raise err
            None => ()
          }
          self.row.push(self.cell.to_string())
          self.cell = StringBuilder()
          self.state = FieldStart
        } else if ch == '"' {
          raise CsvError(
            kind=Syntax,
            message="Unexpected quote in unquoted CSV field",
            record=self.record_num,
            line=self.line_num,
            column=Some(self.col_num),
          )
        } else if ch == '\r' {
          self.finish_record(out)
          self.line_num += 1
          self.col_num = 0
          self.state = AfterCr
        } else if ch == '\n' {
          self.finish_record(out)
          self.line_num += 1
          self.col_num = 0
        } else {
          self.record_size += csv_utf16_len(ch)
          match self.check_size() {
            Some(err) => raise err
            None => ()
          }
          self.cell.write_char(ch)
        }
      }
      Quoted => {
        self.col_num += 1
        self.record_size += csv_utf16_len(ch)
        match self.check_size() {
          Some(err) => raise err
          None => ()
        }
        if ch == '"' {
          self.state = AfterQuote
        } else {
          if ch == '\n' {
            self.line_num += 1
            self.col_num = 0
          }
          self.cell.write_char(ch)
        }
      }
      AfterQuote => {
        self.col_num += 1
        if ch == '"' {
          self.record_size += csv_utf16_len(ch)
          match self.check_size() {
            Some(err) => raise err
            None => ()
          }
          self.cell.write_char('"')
          self.state = Quoted
        } else if ch == self.delimiter {
          self.record_size += csv_utf16_len(ch)
          match self.check_size() {
            Some(err) => raise err
            None => ()
          }
          self.row.push(self.cell.to_string())
          self.cell = StringBuilder()
          self.state = FieldStart
        } else if ch == '\r' {
          self.finish_record(out)
          self.line_num += 1
          self.col_num = 0
          self.state = AfterCr
        } else if ch == '\n' {
          self.finish_record(out)
          self.line_num += 1
          self.col_num = 0
        } else {
          raise CsvError(
            kind=Syntax,
            message="Unexpected character '\{ch}' after closing quote",
            record=self.record_num,
            line=self.line_num,
            column=Some(self.col_num),
          )
        }
      }
    }
    idx += 1
  }
}

///|
fn CsvParser::end(self : CsvParser) -> Array[Array[String]] raise CsvError {
  let out : Array[Array[String]] = []
  match self.state {
    Quoted =>
      raise CsvError(
        kind=Syntax,
        message="Unterminated quoted CSV field at end of input",
        record=self.record_num,
        line=self.line_num,
        column=Some(self.col_num),
      )
    FieldStart =>
      if self.record_has_char || !self.row.is_empty() {
        self.finish_record(out)
      }
    Unquoted | AfterQuote => self.finish_record(out)
    AfterCr => ()
  }
  out
}

///|
fn csv_validate_delimiter(delimiter : Char) -> CsvError? {
  if delimiter == '"' || delimiter == '\r' || delimiter == '\n' {
    Some(
      CsvError(
        kind=Syntax,
        message="Invalid CSV delimiter '\{delimiter}'",
        record=0,
        line=0,
        column=None,
      ),
    )
  } else {
    None
  }
}

///|
fn csv_escape_cell(cell : String, delimiter : Char) -> String {
  // A leading U+FEFF would be taken for a byte order mark when it starts the
  // document, so such cells are always quoted.
  let mut needs_quote = cell.has_prefix("\u{feff}")
  for ch in cell {
    if ch == delimiter || ch == '"' || ch == '\r' || ch == '\n' {
      needs_quote = true
      break
    }
  }
  if !needs_quote {
    return cell
  }
  let buf = StringBuilder()
  buf.write_char('"')
  for ch in cell {
    if ch == '"' {
      buf.write_string("\"\"")
    } else {
      buf.write_char(ch)
    }
  }
  buf.write_char('"')
  buf.to_string()
}

///|
fn csv_format_row(
  row : ArrayView[String],
  delimiter : Char,
  newline : String,
) -> String {
  let buf = StringBuilder()
  if row.length() == 1 && row[0].is_empty() {
    // A record holding one empty field is written as `""` so it is not
    // mistaken for (or skipped as) an empty line.
    buf.write_string("\"\"")
  }
  for i in 0..<row.length() {
    if i > 0 {
      buf.write_char(delimiter)
    }
    buf.write_string(csv_escape_cell(row[i], delimiter))
  }
  buf.write_string(newline)
  buf.to_string()
}

///|
fn csv_cell_to_json(cell : String) -> @json.Json {
  @json.Json::string(cell)
}

///|
fn csv_json_to_cell(v : @json.Json) -> String raise CsvError {
  match v {
    String(s) => s
    Number(n, repr~) =>
      match repr {
        Some(r) => r
        None => n.to_string()
      }
    True => "true"
    False => "false"
    Null => ""
    Array(_) | Object(_) =>
      raise CsvError(
        kind=Encode,
        message="CSV cell must encode to a primitive JSON value",
        record=0,
        line=0,
        column=None,
      )
  }
}

///|
fn csv_validate_headers(headers : ArrayView[String]) -> Unit raise CsvError {
  let seen : Map[String, Bool] = Map([])
  for h in headers {
    if seen.contains(h) {
      raise CsvError(
        kind=Header,
        message="Duplicate CSV header '\{h}'",
        record=1,
        line=1,
        column=None,
      )
    }
    seen.set(h, true)
  }
}

///|
fn csv_row_to_map(
  headers : ArrayView[String],
  row : ArrayView[String],
  record_num : Int32,
) -> Map[String, String] raise CsvError {
  if row.length() != headers.length() {
    raise CsvError(
      kind=Header,
      message="CSV record width \{row.length()} does not match header width \{headers.length()}",
      record=record_num,
      line=record_num,
      column=None,
    )
  }
  let m : Map[String, String] = Map([])
  for i in 0..<headers.length() {
    m.set(headers[i], row[i])
  }
  m
}

///|
/// Synchronously parse an RFC 4180 CSV string into rows of string cells.
/// `max_record_size` (default 1 MiB, `<= 0` disables it) bounds one record
/// in UTF-16 code units, counting quotes and delimiters but not the record
/// separator, like Effect's `maxRecordSize`; the same limit applies to every
/// `Csv` decoder.
pub fn Csv::parse_rows(
  input : StringView,
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> Array[Array[String]] raise CsvError {
  match csv_validate_delimiter(delimiter) {
    Some(err) => raise err
    None => ()
  }
  let parser = CsvParser::new(delimiter, ignore_empty_lines, max_record_size)
  let rows : Array[Array[String]] = []
  parser.feed(input, rows)
  for r in parser.end() {
    rows.push(r)
  }
  rows
}

///|
/// Synchronously parse an RFC 4180 CSV string using the first row as unique column headers.
pub fn Csv::parse_objects(
  input : StringView,
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> Array[Map[String, String]] raise CsvError {
  let rows = Csv::parse_rows(
    input,
    delimiter~,
    ignore_empty_lines~,
    max_record_size~,
  )
  if rows.is_empty() {
    return []
  }
  let headers = rows[0]
  csv_validate_headers(headers)
  let out : Array[Map[String, String]] = []
  for i in 1..<rows.length() {
    out.push(csv_row_to_map(headers, rows[i], i + 1))
  }
  out
}

///|
/// Format rows of string cells as an RFC 4180 CSV string.
pub fn Csv::format_rows(
  rows : ArrayView[Array[String]],
  delimiter~ : Char = ',',
  newline~ : String = "\r\n",
) -> String {
  let buf = StringBuilder()
  for row in rows {
    buf.write_string(csv_format_row(row, delimiter, newline))
  }
  buf.to_string()
}

///|
/// Format keyed record objects into an RFC 4180 CSV string using the given `columns` order.
pub fn Csv::format_objects(
  rows : ArrayView[Map[String, String]],
  columns : ArrayView[String],
  headers~ : Bool = true,
  delimiter~ : Char = ',',
  newline~ : String = "\r\n",
) -> String {
  let buf = StringBuilder()
  if headers {
    buf.write_string(csv_format_row(columns, delimiter, newline))
  }
  for obj in rows {
    let cells : Array[String] = []
    for col in columns {
      cells.push(obj.get(col).unwrap_or(""))
    }
    buf.write_string(csv_format_row(cells, delimiter, newline))
  }
  buf.to_string()
}

///|
/// Create a streaming `Channel` that decodes CSV string chunks into rows of cells.
pub fn Csv::decode_string(
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> @Stream.Channel[Array[String], String, CsvError, CsvError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let parser = CsvParser::new(delimiter, ignore_empty_lines, max_record_size)
    let mut done = false
    let mut pending_failure : CsvError? = None
    let delim_err = csv_validate_delimiter(delimiter)
    async fn() -> @Stream.ChannelStep[Array[String], CsvError, Unit] noraise {
      match delim_err {
        Some(err) => return Halt(@Concurrent.Cause::fail(err))
        None => ()
      }
      match pending_failure {
        Some(err) => {
          pending_failure = None
          return Halt(@Concurrent.Cause::fail(err))
        }
        None => ()
      }
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(chunks) => {
            let out : Array[Array[String]] = []
            for chunk in chunks {
              parser.feed(chunk, out) catch {
                err => {
                  done = true
                  // Emit the records completed before the error, then fail.
                  if out.is_empty() {
                    return Halt(@Concurrent.Cause::fail(err))
                  }
                  pending_failure = Some(err)
                  return Emit(out)
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(_) => {
            done = true
            let rows = parser.end() catch {
              err => return Halt(@Concurrent.Cause::fail(err))
            }
            if !rows.is_empty() {
              return Emit(rows)
            } else {
              return Done(())
            }
          }
          Halt(cause) => {
            done = true
            return Halt(cause)
          }
        }
      }
      Done(())
    }
  })
}

///|
/// Create a streaming `Channel` that decodes UTF-8 CSV byte chunks into rows of cells.
pub fn Csv::decode(
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> @Stream.Channel[Array[String], Bytes, CsvError, CsvError, Unit, Unit] {
  let utf8_ch : @Stream.Channel[String, Bytes, CsvError, CsvError, Unit, Unit] = @Stream.Channel::from_pull(fn(
      _scope,
      _group,
      upstream,
    ) {
      let dec = Utf8StreamDecoder::new()
      let mut done = false
      async fn() -> @Stream.ChannelStep[String, CsvError, Unit] noraise {
        if done {
          return Done(())
        }
        while true {
          match upstream.next() {
            Emit(chunks) => {
              let out : Array[String] = []
              for b in chunks {
                match dec.push(b) {
                  Ok(s) => if !s.is_empty() { out.push(s) }
                  Err(msg) => {
                    done = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        CsvError(
                          kind=InvalidUtf8,
                          message=msg,
                          record=0,
                          line=0,
                          column=None,
                        ),
                      ),
                    )
                  }
                }
              }
              if !out.is_empty() {
                return Emit(out)
              }
            }
            Done(_) => {
              done = true
              match dec.finish() {
                Ok(s) =>
                  if !s.is_empty() {
                    return Emit([s])
                  } else {
                    return Done(())
                  }
                Err(msg) =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      CsvError(
                        kind=InvalidUtf8,
                        message=msg,
                        record=0,
                        line=0,
                        column=None,
                      ),
                    ),
                  )
              }
            }
            Halt(cause) => {
              done = true
              return Halt(cause)
            }
          }
        }
        Done(())
      }
    },
  )
  utf8_ch.pipe_to_or_fail(
    Csv::decode_string(delimiter~, ignore_empty_lines~, max_record_size~),
  )
}

///|
/// Channel stage decoding parsed CSV rows into typed values (shared by the
/// string and byte schema decoders, so rows are never re-serialized).
fn[A] csv_schema_stage(
  schema : @Schema.Schema[A],
  headers : Bool,
) -> @Stream.Channel[A, Array[String], CsvError, CsvError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let mut header_row : Array[String]? = None
    let mut record_num = 0
    async fn() -> @Stream.ChannelStep[A, CsvError, Unit] noraise {
      while true {
        match upstream.next() {
          Emit(rows) => {
            let out : Array[A] = []
            for row in rows {
              record_num += 1
              if headers {
                match header_row {
                  None => {
                    let _ = csv_validate_headers(row) catch {
                      err => return Halt(@Concurrent.Cause::fail(err))
                    }
                    header_row = Some(row)
                    continue
                  }
                  Some(hdrs) => {
                    if row.length() != hdrs.length() {
                      return Halt(
                        @Concurrent.Cause::fail(
                          CsvError(
                            kind=Header,
                            message="CSV record width \{row.length()} does not match header width \{hdrs.length()}",
                            record=record_num,
                            line=record_num,
                            column=None,
                          ),
                        ),
                      )
                    }
                    let obj : Map[String, @json.Json] = Map([])
                    for i in 0..<hdrs.length() {
                      obj.set(hdrs[i], csv_cell_to_json(row[i]))
                    }
                    match schema.decode_result(@json.Json::object(obj)) {
                      Ok(v) => out.push(v)
                      Err(issue) =>
                        return Halt(
                          @Concurrent.Cause::fail(
                            CsvError(
                              kind=Schema,
                              message=issue.format(),
                              record=record_num,
                              line=record_num,
                              column=None,
                            ),
                          ),
                        )
                    }
                  }
                }
              } else {
                let arr : Array[@json.Json] = []
                for c in row {
                  arr.push(csv_cell_to_json(c))
                }
                match schema.decode_result(@json.Json::array(arr)) {
                  Ok(v) => out.push(v)
                  Err(issue) =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        CsvError(
                          kind=Schema,
                          message=issue.format(),
                          record=record_num,
                          line=record_num,
                          column=None,
                        ),
                      ),
                    )
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(_) => return Done(())
          Halt(cause) => return Halt(cause)
        }
      }
      Done(())
    }
  })
}

///|
/// Create a streaming `Channel` that decodes CSV string chunks into typed values via `@Schema.Schema[A]`.
/// When `headers=true`, the first row provides object keys; otherwise each row is decoded as a JSON array of cells.
pub fn[A] Csv::decode_schema_string(
  schema : @Schema.Schema[A],
  headers~ : Bool = false,
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> @Stream.Channel[A, String, CsvError, CsvError, Unit, Unit] {
  let row_ch = Csv::decode_string(
    delimiter~,
    ignore_empty_lines~,
    max_record_size~,
  )
  row_ch.pipe_to_or_fail(csv_schema_stage(schema, headers))
}

///|
/// Create a streaming `Channel` that decodes UTF-8 CSV byte chunks into typed values via `@Schema.Schema[A]`.
pub fn[A] Csv::decode_schema(
  schema : @Schema.Schema[A],
  headers~ : Bool = false,
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> @Stream.Channel[A, Bytes, CsvError, CsvError, Unit, Unit] {
  Csv::decode(delimiter~, ignore_empty_lines~, max_record_size~).pipe_to_or_fail(
    csv_schema_stage(schema, headers),
  )
}

///|
/// Create a streaming `Channel` that encodes rows of string cells into RFC 4180 CSV strings.
pub fn Csv::encode_string(
  delimiter~ : Char = ',',
  newline~ : String = "\r\n",
) -> @Stream.Channel[String, Array[String], CsvError, CsvError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let delim_err = csv_validate_delimiter(delimiter)
    async fn() -> @Stream.ChannelStep[String, CsvError, Unit] noraise {
      match delim_err {
        Some(err) => return Halt(@Concurrent.Cause::fail(err))
        None => ()
      }
      match upstream.next() {
        Emit(rows) => {
          let buf = StringBuilder()
          for row in rows {
            buf.write_string(csv_format_row(row, delimiter, newline))
          }
          Emit([buf.to_string()])
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Create a streaming `Channel` that encodes rows of string cells into UTF-8 RFC 4180 CSV bytes.
pub fn Csv::encode(
  delimiter~ : Char = ',',
  newline~ : String = "\r\n",
) -> @Stream.Channel[Bytes, Array[String], CsvError, CsvError, Unit, Unit] {
  Csv::encode_string(delimiter~, newline~).map_out(s => @utf8.encode(s))
}

///|
/// Create a streaming `Channel` that encodes typed values via `@Schema.Schema[A]` into RFC 4180 CSV strings.
pub fn[A] Csv::encode_schema_string(
  schema : @Schema.Schema[A],
  columns~ : ArrayView[String] = [],
  headers~ : Bool = false,
  delimiter~ : Char = ',',
  newline~ : String = "\r\n",
) -> @Stream.Channel[String, A, CsvError, CsvError, Unit, Unit] {
  let cols = columns.to_owned()
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let delim_err = csv_validate_delimiter(delimiter)
    let mut header_emitted = !headers
    let mut record_num = 0
    async fn() -> @Stream.ChannelStep[String, CsvError, Unit] noraise {
      match delim_err {
        Some(err) => return Halt(@Concurrent.Cause::fail(err))
        None => ()
      }
      if !header_emitted {
        header_emitted = true
        if cols.is_empty() {
          return Halt(
            @Concurrent.Cause::fail(
              CsvError(
                kind=Header,
                message="headers=true requires non-empty columns",
                record=0,
                line=0,
                column=None,
              ),
            ),
          )
        }
        return Emit([csv_format_row(cols, delimiter, newline)])
      }
      match upstream.next() {
        Emit(items) => {
          let buf = StringBuilder()
          for item in items {
            record_num += 1
            let encoded = match schema.encode_result(item) {
              Ok(j) => j
              Err(issue) =>
                return Halt(
                  @Concurrent.Cause::fail(
                    CsvError(
                      kind=Schema,
                      message=issue.format(),
                      record=record_num,
                      line=record_num,
                      column=None,
                    ),
                  ),
                )
            }
            let cells : Array[String] = []
            match encoded {
              Array(arr) =>
                for v in arr {
                  let c = csv_json_to_cell(v) catch {
                    err => return Halt(@Concurrent.Cause::fail(err))
                  }
                  cells.push(c)
                }
              Object(obj) => {
                if cols.is_empty() {
                  return Halt(
                    @Concurrent.Cause::fail(
                      CsvError(
                        kind=Header,
                        message="Encoding object records to CSV requires columns",
                        record=record_num,
                        line=record_num,
                        column=None,
                      ),
                    ),
                  )
                }
                for col in cols {
                  match obj.get(col) {
                    Some(v) => {
                      let c = csv_json_to_cell(v) catch {
                        err => return Halt(@Concurrent.Cause::fail(err))
                      }
                      cells.push(c)
                    }
                    None => cells.push("")
                  }
                }
              }
              _ => {
                let c = csv_json_to_cell(encoded) catch {
                  err => return Halt(@Concurrent.Cause::fail(err))
                }
                cells.push(c)
              }
            }
            buf.write_string(csv_format_row(cells, delimiter, newline))
          }
          Emit([buf.to_string()])
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Create a streaming `Channel` that encodes typed values via `@Schema.Schema[A]` into UTF-8 RFC 4180 CSV bytes.
pub fn[A] Csv::encode_schema(
  schema : @Schema.Schema[A],
  columns~ : ArrayView[String] = [],
  headers~ : Bool = false,
  delimiter~ : Char = ',',
  newline~ : String = "\r\n",
) -> @Stream.Channel[Bytes, A, CsvError, CsvError, Unit, Unit] {
  Csv::encode_schema_string(schema, columns~, headers~, delimiter~, newline~).map_out(s => {
      @utf8.encode(s)
    },
  )
}

///|
/// Pipe a `Stream` of CSV strings through `Csv::decode_string`.
pub fn Csv::decode_stream_string(
  stream : @Stream.Stream[String, CsvError],
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> @Stream.Stream[Array[String], CsvError] {
  stream.pipe_through_channel(
    Csv::decode_string(delimiter~, ignore_empty_lines~, max_record_size~),
  )
}

///|
/// Pipe a `Stream` of UTF-8 CSV bytes through `Csv::decode`.
pub fn Csv::decode_stream(
  stream : @Stream.Stream[Bytes, CsvError],
  delimiter~ : Char = ',',
  ignore_empty_lines~ : Bool = false,
  max_record_size~ : Int32 = 1048576,
) -> @Stream.Stream[Array[String], CsvError] {
  stream.pipe_through_channel(
    Csv::decode(delimiter~, ignore_empty_lines~, max_record_size~),
  )
}
