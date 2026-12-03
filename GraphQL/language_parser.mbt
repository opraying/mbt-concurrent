/// - **Overlay**: c-procedural — GraphQL lexer and recursive-descent parser (October 2021 spec), with graphql-js-compatible syntax errors and token/size limits.

///|
/// Lexical token kinds (graphql-js `TokenKind`).
#derive(Eq, @debug.Debug)
priv enum TokenKind {
  SOF
  EOF
  Bang
  Dollar
  Amp
  ParenL
  ParenR
  Spread
  Colon
  Equals
  At
  BracketL
  BracketR
  BraceL
  Pipe
  BraceR
  Name
  IntTok
  FloatTok
  StringTok
  BlockStringTok
  Comment
}

///|
fn TokenKind::desc(self : TokenKind) -> String {
  match self {
    SOF => "<SOF>"
    EOF => "<EOF>"
    Bang => "\"!\""
    Dollar => "\"$\""
    Amp => "\"&\""
    ParenL => "\"(\""
    ParenR => "\")\""
    Spread => "\"...\""
    Colon => "\":\""
    Equals => "\"=\""
    At => "\"@\""
    BracketL => "\"[\""
    BracketR => "\"]\""
    BraceL => "\"{\""
    Pipe => "\"|\""
    BraceR => "\"}\""
    Name => "Name"
    IntTok => "Int"
    FloatTok => "Float"
    StringTok => "String"
    BlockStringTok => "BlockString"
    Comment => "Comment"
  }
}

///|
priv struct Token {
  kind : TokenKind
  start : Int32
  end_ : Int32
  value : String?
}

///|
fn Token::desc(self : Token) -> String {
  match self.value {
    Some(v) => self.kind.desc() + " \"" + v + "\""
    None => self.kind.desc()
  }
}

///|
/// Parser options. `max_tokens` and `max_source_length` bound the work a
/// hostile document can cause (graphql-js `maxTokens` / `maxSourceLength`).
pub(all) struct ParseOptions {
  max_tokens : Int32?
  max_source_length : Int32?
}

///|
/// Parse options; both limits default to unbounded.
pub fn ParseOptions::make(
  max_tokens? : Int32,
  max_source_length? : Int32,
) -> ParseOptions {
  { max_tokens, max_source_length, }
}

///|
priv struct Parser {
  source : String
  options : ParseOptions
  mut token : Token
  mut last_end : Int32
  mut peeked : Token?
  mut token_count : Int32
}

///|
fn is_name_start(c : Int32) -> Bool {
  (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
}

///|
fn is_digit(c : Int32) -> Bool {
  c >= 0x30 && c <= 0x39
}

///|
fn is_name_continue(c : Int32) -> Bool {
  is_name_start(c) || is_digit(c)
}

///|
fn is_unicode_scalar(c : Int32) -> Bool {
  (c >= 0 && c <= 0xD7FF) || (c >= 0xE000 && c <= 0x10FFFF)
}

///|
fn is_leading_surrogate(c : Int32) -> Bool {
  c >= 0xD800 && c <= 0xDBFF
}

///|
fn is_trailing_surrogate(c : Int32) -> Bool {
  c >= 0xDC00 && c <= 0xDFFF
}

///|
fn Parser::cu(self : Parser, i : Int32) -> Int32 {
  code_unit(self.source, i)
}

///|
fn Parser::is_supplementary(self : Parser, i : Int32) -> Bool {
  is_leading_surrogate(self.cu(i)) && is_trailing_surrogate(self.cu(i + 1))
}

///|
fn Parser::print_code_point_at(self : Parser, i : Int32) -> String {
  let c = self.cu(i)
  if c < 0 {
    return "<EOF>"
  }
  let cp = if self.is_supplementary(i) {
    0x10000 + ((c - 0xD800) << 10) + (self.cu(i + 1) - 0xDC00)
  } else {
    c
  }
  if cp >= 0x20 && cp <= 0x7E {
    let ch = cp.unsafe_to_char().to_string()
    return if ch == "\"" { "'\"'" } else { "\"" + ch + "\"" }
  }
  let hex = cp.to_string(radix=16).to_upper()
  "U+" + hex.pad_start(4, '0')
}

///|
fn Parser::err(self : Parser, offset : Int32, msg : String) -> GraphQLException {
  syntax_error(self.source, offset, msg)
}

///|
fn Parser::slice(self : Parser, start : Int32, end_ : Int32) -> String {
  let e = if end_ > self.source.length() { self.source.length() } else { end_ }
  let s = if start > e { e } else { start }
  self.source.unsafe_substring(start=s, end=e)
}

///|
fn Parser::read_token(
  self : Parser,
  start : Int32,
) -> Token raise GraphQLException {
  let n = self.source.length()
  let mut pos = start
  while pos < n {
    let c = self.cu(pos)
    match c {
      0xFEFF | 0x09 | 0x20 | 0x2C | 0x0A | 0x0D => {
        pos += 1
        continue
      }
      0x23 => {
        // comment
        let mut p = pos + 1
        while p < n {
          let d = self.cu(p)
          if d == 0x0A || d == 0x0D {
            break
          }
          if is_unicode_scalar(d) {
            p += 1
          } else if self.is_supplementary(p) {
            p += 2
          } else {
            break
          }
        }
        return {
          kind: Comment,
          start: pos,
          end_: p,
          value: Some(self.slice(pos + 1, p)),
        }
      }
      0x21 => return { kind: Bang, start: pos, end_: pos + 1, value: None, }
      0x24 => return { kind: Dollar, start: pos, end_: pos + 1, value: None, }
      0x26 => return { kind: Amp, start: pos, end_: pos + 1, value: None, }
      0x28 => return { kind: ParenL, start: pos, end_: pos + 1, value: None, }
      0x29 => return { kind: ParenR, start: pos, end_: pos + 1, value: None, }
      0x2E =>
        if self.cu(pos + 1) == 0x2E && self.cu(pos + 2) == 0x2E {
          return { kind: Spread, start: pos, end_: pos + 3, value: None, }
        }
      0x3A => return { kind: Colon, start: pos, end_: pos + 1, value: None, }
      0x3D => return { kind: Equals, start: pos, end_: pos + 1, value: None, }
      0x40 => return { kind: At, start: pos, end_: pos + 1, value: None, }
      0x5B => return { kind: BracketL, start: pos, end_: pos + 1, value: None, }
      0x5D => return { kind: BracketR, start: pos, end_: pos + 1, value: None, }
      0x7B => return { kind: BraceL, start: pos, end_: pos + 1, value: None, }
      0x7C => return { kind: Pipe, start: pos, end_: pos + 1, value: None, }
      0x7D => return { kind: BraceR, start: pos, end_: pos + 1, value: None, }
      0x22 =>
        return if self.cu(pos + 1) == 0x22 && self.cu(pos + 2) == 0x22 {
          self.read_block_string(pos)
        } else {
          self.read_string(pos)
        }
      _ => ()
    }
    if is_digit(c) || c == 0x2D {
      return self.read_number(pos, c)
    }
    if is_name_start(c) {
      let mut p = pos + 1
      while p < n && is_name_continue(self.cu(p)) {
        p += 1
      }
      return {
        kind: Name,
        start: pos,
        end_: p,
        value: Some(self.slice(pos, p)),
      }
    }
    let msg = if c == 0x27 {
      "Unexpected single quote character ('), did you mean to use a double quote (\")?"
    } else if is_unicode_scalar(c) || self.is_supplementary(pos) {
      "Unexpected character: \{self.print_code_point_at(pos)}."
    } else {
      "Invalid character: \{self.print_code_point_at(pos)}."
    }
    raise self.err(pos, msg)
  }
  { kind: EOF, start: n, end_: n, value: None, }
}

///|
fn Parser::read_digits(
  self : Parser,
  start : Int32,
  first : Int32,
) -> Int32 raise GraphQLException {
  if !is_digit(first) {
    raise self.err(
      start,
      "Invalid number, expected digit but got: \{self.print_code_point_at(start)}.",
    )
  }
  let mut p = start + 1
  while is_digit(self.cu(p)) {
    p += 1
  }
  p
}

///|
fn Parser::read_number(
  self : Parser,
  start : Int32,
  first : Int32,
) -> Token raise GraphQLException {
  let mut pos = start
  let mut c = first
  let mut is_float = false
  if c == 0x2D {
    pos += 1
    c = self.cu(pos)
  }
  if c == 0x30 {
    pos += 1
    c = self.cu(pos)
    if is_digit(c) {
      raise self.err(
        pos,
        "Invalid number, unexpected digit after 0: \{self.print_code_point_at(pos)}.",
      )
    }
  } else {
    pos = self.read_digits(pos, c)
    c = self.cu(pos)
  }
  if c == 0x2E {
    is_float = true
    pos += 1
    c = self.cu(pos)
    pos = self.read_digits(pos, c)
    c = self.cu(pos)
  }
  if c == 0x45 || c == 0x65 {
    is_float = true
    pos += 1
    c = self.cu(pos)
    if c == 0x2B || c == 0x2D {
      pos += 1
      c = self.cu(pos)
    }
    pos = self.read_digits(pos, c)
    c = self.cu(pos)
  }
  if c == 0x2E || is_name_start(c) {
    raise self.err(
      pos,
      "Invalid number, expected digit but got: \{self.print_code_point_at(pos)}.",
    )
  }
  {
    kind: if is_float {
      FloatTok
    } else {
      IntTok
    },
    start,
    end_: pos,
    value: Some(self.slice(start, pos)),
  }
}

///|
fn hex_digit(c : Int32) -> Int32 {
  if c >= 0x30 && c <= 0x39 {
    c - 0x30
  } else if c >= 0x41 && c <= 0x46 {
    c - 0x37
  } else if c >= 0x61 && c <= 0x66 {
    c - 0x57
  } else {
    -1
  }
}

///|
fn Parser::read_hex16(self : Parser, p : Int32) -> Int32 {
  (hex_digit(self.cu(p)) << 12) |
  (hex_digit(self.cu(p + 1)) << 8) |
  (hex_digit(self.cu(p + 2)) << 4) |
  hex_digit(self.cu(p + 3))
}

///|
fn write_code_point(sb : StringBuilder, cp : Int32) -> Unit {
  sb.write_char(cp.unsafe_to_char())
}

///|
fn Parser::read_string(
  self : Parser,
  start : Int32,
) -> Token raise GraphQLException {
  let n = self.source.length()
  let mut pos = start + 1
  let mut chunk = pos
  let sb = StringBuilder()
  while pos < n {
    let c = self.cu(pos)
    if c == 0x22 {
      sb.write_string(self.slice(chunk, pos))
      return {
        kind: StringTok,
        start,
        end_: pos + 1,
        value: Some(sb.to_string()),
      }
    }
    if c == 0x5C {
      sb.write_string(self.slice(chunk, pos))
      let size = if self.cu(pos + 1) == 0x75 {
        if self.cu(pos + 2) == 0x7B {
          // variable width \u{...}
          let mut point = 0
          let mut size = 3
          let mut ok = false
          while size < 12 {
            let d = self.cu(pos + size)
            size += 1
            if d == 0x7D {
              if size >= 5 && is_unicode_scalar(point) {
                ok = true
              }
              break
            }
            point = (point << 4) | hex_digit(d)
            if point < 0 {
              break
            }
          }
          if !ok {
            raise self.err(
              pos,
              "Invalid Unicode escape sequence: \"\{self.slice(pos, pos + size)}\".",
            )
          }
          write_code_point(sb, point)
          size
        } else {
          let code = self.read_hex16(pos + 2)
          if is_unicode_scalar(code) {
            write_code_point(sb, code)
            6
          } else if is_leading_surrogate(code) &&
            self.cu(pos + 6) == 0x5C &&
            self.cu(pos + 7) == 0x75 &&
            is_trailing_surrogate(self.read_hex16(pos + 8)) {
            let trail = self.read_hex16(pos + 8)
            write_code_point(
              sb,
              0x10000 + ((code - 0xD800) << 10) + (trail - 0xDC00),
            )
            12
          } else {
            raise self.err(
              pos,
              "Invalid Unicode escape sequence: \"\{self.slice(pos, pos + 6)}\".",
            )
          }
        }
      } else {
        let e = self.cu(pos + 1)
        let ch = match e {
          0x22 => '"'
          0x5C => '\\'
          0x2F => '/'
          0x62 => '\b'
          0x66 => (0x0C).unsafe_to_char()
          0x6E => '\n'
          0x72 => '\r'
          0x74 => '\t'
          _ =>
            raise self.err(
              pos,
              "Invalid character escape sequence: \"\{self.slice(pos, pos + 2)}\".",
            )
        }
        sb.write_char(ch)
        2
      }
      pos += size
      chunk = pos
      continue
    }
    if c == 0x0A || c == 0x0D {
      break
    }
    if is_unicode_scalar(c) {
      pos += 1
    } else if self.is_supplementary(pos) {
      pos += 2
    } else {
      raise self.err(
        pos,
        "Invalid character within String: \{self.print_code_point_at(pos)}.",
      )
    }
  }
  raise self.err(pos, "Unterminated string.")
}

///|
fn Parser::read_block_string(
  self : Parser,
  start : Int32,
) -> Token raise GraphQLException {
  let n = self.source.length()
  let mut pos = start + 3
  let mut chunk = pos
  let mut current = StringBuilder()
  let lines : Array[String] = []
  while pos < n {
    let c = self.cu(pos)
    if c == 0x22 && self.cu(pos + 1) == 0x22 && self.cu(pos + 2) == 0x22 {
      current.write_string(self.slice(chunk, pos))
      lines.push(current.to_string())
      return {
        kind: BlockStringTok,
        start,
        end_: pos + 3,
        value: Some(dedent_block_string_lines(lines).join("\n")),
      }
    }
    if c == 0x5C &&
      self.cu(pos + 1) == 0x22 &&
      self.cu(pos + 2) == 0x22 &&
      self.cu(pos + 3) == 0x22 {
      current.write_string(self.slice(chunk, pos))
      chunk = pos + 1
      pos += 4
      continue
    }
    if c == 0x0A || c == 0x0D {
      current.write_string(self.slice(chunk, pos))
      lines.push(current.to_string())
      if c == 0x0D && self.cu(pos + 1) == 0x0A {
        pos += 2
      } else {
        pos += 1
      }
      current = StringBuilder()
      chunk = pos
      continue
    }
    if is_unicode_scalar(c) {
      pos += 1
    } else if self.is_supplementary(pos) {
      pos += 2
    } else {
      raise self.err(
        pos,
        "Invalid character within String: \{self.print_code_point_at(pos)}.",
      )
    }
  }
  raise self.err(pos, "Unterminated string.")
}

///|
fn is_white_space(c : Int32) -> Bool {
  c == 0x09 || c == 0x20
}

///|
fn leading_white_space(s : String) -> Int32 {
  let mut i = 0
  while i < s.length() && is_white_space(code_unit(s, i)) {
    i += 1
  }
  i
}

///|
/// Dedent block string lines as the spec's BlockStringValue() does
/// (graphql-js `dedentBlockStringLines`).
fn dedent_block_string_lines(lines : Array[String]) -> Array[String] {
  let mut common = 0x7FFFFFFF
  let mut first_non_empty = -1
  let mut last_non_empty = -1
  for i, line in lines {
    let indent = leading_white_space(line)
    if indent == line.length() {
      continue
    }
    if first_non_empty < 0 {
      first_non_empty = i
    }
    last_non_empty = i
    if i != 0 && indent < common {
      common = indent
    }
  }
  let start = if first_non_empty < 0 { 0 } else { first_non_empty }
  let out : Array[String] = []
  for i in start..<(last_non_empty + 1) {
    let line = lines[i]
    out.push(
      if i == 0 || common >= line.length() {
        if i == 0 {
          line
        } else {
          ""
        }
      } else {
        line.unsafe_substring(start=common, end=line.length())
      },
    )
  }
  out
}

///|
/// The next non-comment token after `after`.
fn Parser::next_token(
  self : Parser,
  after : Token,
) -> Token raise GraphQLException {
  if after.kind == EOF {
    return after
  }
  let mut t = self.read_token(after.end_)
  while t.kind == Comment {
    t = self.read_token(t.end_)
  }
  t
}

///|
fn Parser::lookahead(self : Parser) -> Token raise GraphQLException {
  match self.peeked {
    Some(t) => t
    None => {
      let t = self.next_token(self.token)
      self.peeked = Some(t)
      t
    }
  }
}

///|
fn Parser::advance(self : Parser) -> Unit raise GraphQLException {
  let next = self.lookahead()
  self.last_end = self.token.end_
  self.token = next
  self.peeked = None
  if next.kind != EOF {
    self.token_count += 1
    if self.options.max_tokens is Some(max) && self.token_count > max {
      raise self.err(
        next.start,
        "Document contains more that \{max} tokens. Parsing aborted.",
      )
    }
  }
}

///|
fn Parser::new(
  source : String,
  options : ParseOptions,
) -> Parser raise GraphQLException {
  if options.max_source_length is Some(max) && source.length() > max {
    raise syntax_error(
      source,
      max,
      "Source contains more than \{max} UTF-16 code units. Parsing aborted.",
    )
  }
  {
    source,
    options,
    token: { kind: SOF, start: 0, end_: 0, value: None, },
    last_end: 0,
    peeked: None,
    token_count: 0,
  }
}

///|
fn Parser::loc(self : Parser, start : Token) -> Location {
  { start: start.start, end_: self.last_end, }
}

///|
fn Parser::peek(self : Parser, kind : TokenKind) -> Bool {
  self.token.kind == kind
}

///|
fn Parser::expect(
  self : Parser,
  kind : TokenKind,
) -> Token raise GraphQLException {
  let t = self.token
  if t.kind == kind {
    self.advance()
    return t
  }
  raise self.err(t.start, "Expected \{kind.desc()}, found \{t.desc()}.")
}

///|
fn Parser::expect_optional(
  self : Parser,
  kind : TokenKind,
) -> Bool raise GraphQLException {
  if self.token.kind == kind {
    self.advance()
    true
  } else {
    false
  }
}

///|
fn Parser::is_keyword(self : Parser, value : String) -> Bool {
  self.token.kind == Name && self.token.value == Some(value)
}

///|
fn Parser::expect_keyword(
  self : Parser,
  value : String,
) -> Unit raise GraphQLException {
  if self.is_keyword(value) {
    self.advance()
  } else {
    raise self.err(
      self.token.start,
      "Expected \"\{value}\", found \{self.token.desc()}.",
    )
  }
}

///|
fn Parser::expect_optional_keyword(
  self : Parser,
  value : String,
) -> Bool raise GraphQLException {
  if self.is_keyword(value) {
    self.advance()
    true
  } else {
    false
  }
}

///|
fn Parser::unexpected(self : Parser, at? : Token) -> GraphQLException {
  let t = at.unwrap_or(self.token)
  self.err(t.start, "Unexpected \{t.desc()}.")
}

///|
fn[T] Parser::any(
  self : Parser,
  open : TokenKind,
  item : (Parser) -> T raise GraphQLException,
  close : TokenKind,
) -> Array[T] raise GraphQLException {
  self.expect(open) |> ignore
  let out = []
  while !self.expect_optional(close) {
    out.push(item(self))
  }
  out
}

///|
fn[T] Parser::optional_many(
  self : Parser,
  open : TokenKind,
  item : (Parser) -> T raise GraphQLException,
  close : TokenKind,
) -> Array[T] raise GraphQLException {
  if self.expect_optional(open) {
    let out = [item(self)]
    while !self.expect_optional(close) {
      out.push(item(self))
    }
    out
  } else {
    []
  }
}

///|
fn[T] Parser::many(
  self : Parser,
  open : TokenKind,
  item : (Parser) -> T raise GraphQLException,
  close : TokenKind,
) -> Array[T] raise GraphQLException {
  self.expect(open) |> ignore
  let out = [item(self)]
  while !self.expect_optional(close) {
    out.push(item(self))
  }
  out
}

///|
fn[T] Parser::delimited_many(
  self : Parser,
  delim : TokenKind,
  item : (Parser) -> T raise GraphQLException,
) -> Array[T] raise GraphQLException {
  self.expect_optional(delim) |> ignore
  let out = [item(self)]
  while self.expect_optional(delim) {
    out.push(item(self))
  }
  out
}

///|
fn Parser::parse_name(self : Parser) -> NameNode raise GraphQLException {
  let t = self.expect(Name)
  { value: t.value.unwrap_or(""), loc: self.loc(t), }
}

///|
fn Parser::parse_document(self : Parser) -> DocumentNode raise GraphQLException {
  let definitions = self.many(SOF, p => p.parse_definition(), EOF)
  { definitions, source: self.source, token_count: self.token_count, }
}

///|
fn Parser::peek_description(self : Parser) -> Bool {
  self.peek(StringTok) || self.peek(BlockStringTok)
}

///|
fn Parser::parse_description(
  self : Parser,
) -> StringValueNode? raise GraphQLException {
  if self.peek_description() {
    Some(self.parse_string_literal())
  } else {
    None
  }
}

///|
fn Parser::parse_string_literal(
  self : Parser,
) -> StringValueNode raise GraphQLException {
  let t = self.token
  self.advance()
  {
    value: t.value.unwrap_or(""),
    block: t.kind == BlockStringTok,
    loc: self.loc(t),
  }
}

///|
fn Parser::parse_definition(
  self : Parser,
) -> DefinitionNode raise GraphQLException {
  if self.peek(BraceL) {
    return Operation(self.parse_operation_definition())
  }
  let has_description = self.peek_description()
  let keyword = if has_description { self.lookahead() } else { self.token }
  if has_description && keyword.kind == BraceL {
    raise self.err(
      self.token.start,
      "Unexpected description, descriptions are not supported on shorthand queries.",
    )
  }
  if keyword.kind == Name {
    match keyword.value {
      Some("schema") => return Schema(self.parse_schema_definition())
      Some("scalar") => return Type(self.parse_type_definition(Scalar))
      Some("type") => return Type(self.parse_type_definition(Object))
      Some("interface") => return Type(self.parse_type_definition(Interface))
      Some("union") => return Type(self.parse_type_definition(Union))
      Some("enum") => return Type(self.parse_type_definition(Enum))
      Some("input") => return Type(self.parse_type_definition(InputObject))
      Some("directive") => return Directive(self.parse_directive_definition())
      Some("query") | Some("mutation") | Some("subscription") =>
        return Operation(self.parse_operation_definition())
      Some("fragment") => return Fragment(self.parse_fragment_definition())
      _ => ()
    }
    if has_description {
      raise self.err(
        self.token.start,
        "Unexpected description, only GraphQL definitions support descriptions.",
      )
    }
    if keyword.value == Some("extend") {
      return self.parse_type_system_extension()
    }
  }
  raise self.unexpected(at=keyword)
}

///|
fn Parser::parse_operation_definition(
  self : Parser,
) -> OperationDefinitionNode raise GraphQLException {
  let start = self.token
  if self.peek(BraceL) {
    let selection_set = self.parse_selection_set()
    return {
      operation: Query,
      description: None,
      name: None,
      variable_definitions: [],
      directives: [],
      selection_set,
      loc: self.loc(start),
    }
  }
  let description = self.parse_description()
  let operation = self.parse_operation_type()
  let name = if self.peek(Name) { Some(self.parse_name()) } else { None }
  let variable_definitions = self.optional_many(
    ParenL,
    p => p.parse_variable_definition(),
    ParenR,
  )
  let directives = self.parse_directives(false)
  let selection_set = self.parse_selection_set()
  {
    operation,
    description,
    name,
    variable_definitions,
    directives,
    selection_set,
    loc: self.loc(start),
  }
}

///|
fn Parser::parse_operation_type(
  self : Parser,
) -> OperationType raise GraphQLException {
  let t = self.expect(Name)
  match t.value {
    Some("query") => Query
    Some("mutation") => Mutation
    Some("subscription") => Subscription
    _ => raise self.unexpected(at=t)
  }
}

///|
fn Parser::parse_variable_definition(
  self : Parser,
) -> VariableDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  let var_start = self.token
  self.expect(Dollar) |> ignore
  let variable = self.parse_name()
  let variable_loc = self.loc(var_start)
  self.expect(Colon) |> ignore
  let type_ = self.parse_type_reference()
  let default_value = if self.expect_optional(Equals) {
    Some(self.parse_value_literal(true))
  } else {
    None
  }
  let directives = self.parse_directives(true)
  {
    description,
    variable,
    variable_loc,
    type_,
    default_value,
    directives,
    loc: self.loc(start),
  }
}

///|
fn Parser::parse_selection_set(
  self : Parser,
) -> SelectionSetNode raise GraphQLException {
  let start = self.token
  let selections = self.many(BraceL, p => p.parse_selection(), BraceR)
  { selections, loc: self.loc(start), }
}

///|
fn Parser::parse_selection(
  self : Parser,
) -> SelectionNode raise GraphQLException {
  if self.peek(Spread) {
    self.parse_fragment()
  } else {
    Field(self.parse_field())
  }
}

///|
fn Parser::parse_field(self : Parser) -> FieldNode raise GraphQLException {
  let start = self.token
  let name_or_alias = self.parse_name()
  let (alias_, name) = if self.expect_optional(Colon) {
    (Some(name_or_alias), self.parse_name())
  } else {
    (None, name_or_alias)
  }
  let arguments = self.parse_arguments(false)
  let directives = self.parse_directives(false)
  let selection_set = if self.peek(BraceL) {
    Some(self.parse_selection_set())
  } else {
    None
  }
  { alias_, name, arguments, directives, selection_set, loc: self.loc(start), }
}

///|
fn Parser::parse_arguments(
  self : Parser,
  is_const : Bool,
) -> Array[ArgumentNode] raise GraphQLException {
  self.optional_many(
    ParenL,
    p => {
      let start = p.token
      let name = p.parse_name()
      p.expect(Colon) |> ignore
      let value = p.parse_value_literal(is_const)
      ArgumentNode::{ name, value, loc: p.loc(start), }
    },
    ParenR,
  )
}

///|
fn Parser::parse_fragment(
  self : Parser,
) -> SelectionNode raise GraphQLException {
  let start = self.token
  self.expect(Spread) |> ignore
  let has_type_condition = self.expect_optional_keyword("on")
  if !has_type_condition && self.peek(Name) {
    let name = self.parse_fragment_name()
    let directives = self.parse_directives(false)
    return FragmentSpread({ name, directives, loc: self.loc(start), })
  }
  let type_condition = if has_type_condition {
    Some(self.parse_name())
  } else {
    None
  }
  let directives = self.parse_directives(false)
  let selection_set = self.parse_selection_set()
  InlineFragment({
    type_condition,
    directives,
    selection_set,
    loc: self.loc(start),
  })
}

///|
fn Parser::parse_fragment_name(
  self : Parser,
) -> NameNode raise GraphQLException {
  if self.token.value == Some("on") {
    raise self.unexpected()
  }
  self.parse_name()
}

///|
fn Parser::parse_fragment_definition(
  self : Parser,
) -> FragmentDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  self.expect_keyword("fragment")
  let name = self.parse_fragment_name()
  self.expect_keyword("on")
  let type_condition = self.parse_name()
  let directives = self.parse_directives(false)
  let selection_set = self.parse_selection_set()
  {
    description,
    name,
    type_condition,
    directives,
    selection_set,
    loc: self.loc(start),
  }
}

///|
fn Parser::parse_value_literal(
  self : Parser,
  is_const : Bool,
) -> ValueNode raise GraphQLException {
  let t = self.token
  match t.kind {
    BracketL => {
      let values = self.any(
        BracketL,
        p => p.parse_value_literal(is_const),
        BracketR,
      )
      List(values, loc=self.loc(t))
    }
    BraceL => {
      let fields = self.any(
        BraceL,
        p => {
          let start = p.token
          let name = p.parse_name()
          p.expect(Colon) |> ignore
          let value = p.parse_value_literal(is_const)
          ObjectFieldNode::{ name, value, loc: p.loc(start), }
        },
        BraceR,
      )
      Object(fields, loc=self.loc(t))
    }
    IntTok => {
      self.advance()
      Int(t.value.unwrap_or(""), loc=self.loc(t))
    }
    FloatTok => {
      self.advance()
      Float(t.value.unwrap_or(""), loc=self.loc(t))
    }
    StringTok | BlockStringTok => {
      let s = self.parse_string_literal()
      String(s.value, block=s.block, loc=s.loc)
    }
    Name => {
      self.advance()
      match t.value {
        Some("true") => Boolean(true, loc=self.loc(t))
        Some("false") => Boolean(false, loc=self.loc(t))
        Some("null") => Null(loc=self.loc(t))
        v => Enum(v.unwrap_or(""), loc=self.loc(t))
      }
    }
    Dollar => {
      if is_const {
        self.expect(Dollar) |> ignore
        if self.token.kind == Name {
          raise self.err(
            t.start,
            "Unexpected variable \"$\{self.token.value.unwrap_or("")}\" in constant value.",
          )
        } else {
          raise self.unexpected(at=t)
        }
      }
      self.expect(Dollar) |> ignore
      let name = self.parse_name()
      Variable(name, loc=self.loc(t))
    }
    _ => raise self.unexpected()
  }
}

///|
fn Parser::parse_directives(
  self : Parser,
  is_const : Bool,
) -> Array[DirectiveNode] raise GraphQLException {
  let out = []
  while self.peek(At) {
    let start = self.token
    self.expect(At) |> ignore
    let name = self.parse_name()
    let arguments = self.parse_arguments(is_const)
    out.push({ name, arguments, loc: self.loc(start), })
  }
  out
}

///|
fn Parser::parse_type_reference(
  self : Parser,
) -> TypeNode raise GraphQLException {
  let start = self.token
  let t = if self.expect_optional(BracketL) {
    let inner = self.parse_type_reference()
    self.expect(BracketR) |> ignore
    TypeNode::List(inner, loc=self.loc(start))
  } else {
    let name = self.parse_name()
    TypeNode::Named(name, loc=name.loc)
  }
  if self.expect_optional(Bang) {
    NonNull(t, loc=self.loc(start))
  } else {
    t
  }
}

///|
fn Parser::parse_schema_definition(
  self : Parser,
) -> SchemaDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  self.expect_keyword("schema")
  let directives = self.parse_directives(true)
  let operation_types = self.many(
    BraceL,
    p => p.parse_operation_type_definition(),
    BraceR,
  )
  {
    extension: false,
    description,
    directives,
    operation_types,
    loc: self.loc(start),
  }
}

///|
fn Parser::parse_operation_type_definition(
  self : Parser,
) -> OperationTypeDefinitionNode raise GraphQLException {
  let start = self.token
  let operation = self.parse_operation_type()
  self.expect(Colon) |> ignore
  let type_ = self.parse_name()
  { operation, type_, loc: self.loc(start), }
}

///|
fn Parser::parse_implements(
  self : Parser,
) -> Array[NameNode] raise GraphQLException {
  if self.expect_optional_keyword("implements") {
    self.delimited_many(Amp, p => p.parse_name())
  } else {
    []
  }
}

///|
fn Parser::parse_field_definition(
  self : Parser,
) -> FieldDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  let name = self.parse_name()
  let arguments = self.parse_argument_defs()
  self.expect(Colon) |> ignore
  let type_ = self.parse_type_reference()
  let directives = self.parse_directives(true)
  { description, name, arguments, type_, directives, loc: self.loc(start), }
}

///|
fn Parser::parse_argument_defs(
  self : Parser,
) -> Array[InputValueDefinitionNode] raise GraphQLException {
  self.optional_many(ParenL, p => p.parse_input_value_def(), ParenR)
}

///|
fn Parser::parse_input_value_def(
  self : Parser,
) -> InputValueDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  let name = self.parse_name()
  self.expect(Colon) |> ignore
  let type_ = self.parse_type_reference()
  let default_value = if self.expect_optional(Equals) {
    Some(self.parse_value_literal(true))
  } else {
    None
  }
  let directives = self.parse_directives(true)
  { description, name, type_, default_value, directives, loc: self.loc(start), }
}

///|
fn Parser::parse_enum_value_definition(
  self : Parser,
) -> EnumValueDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  match self.token.value {
    Some("true") | Some("false") | Some("null") =>
      raise self.err(
        self.token.start,
        "\{self.token.desc()} is reserved and cannot be used for an enum value.",
      )
    _ => ()
  }
  let name = self.parse_name()
  let directives = self.parse_directives(true)
  { description, name, directives, loc: self.loc(start), }
}

///|
fn Parser::type_body(
  self : Parser,
  kind : TypeDefinitionKind,
  extension : Bool,
  start : Token,
  description : StringValueNode?,
) -> TypeDefinitionNode raise GraphQLException {
  let name = self.parse_name()
  let mut interfaces = []
  let mut fields = []
  let mut types = []
  let mut values = []
  let mut input_fields = []
  let mut directives = []
  match kind {
    Scalar => directives = self.parse_directives(true)
    Object | Interface => {
      interfaces = self.parse_implements()
      directives = self.parse_directives(true)
      fields = self.optional_many(
        BraceL,
        p => p.parse_field_definition(),
        BraceR,
      )
    }
    Union => {
      directives = self.parse_directives(true)
      types = if self.expect_optional(Equals) {
        self.delimited_many(Pipe, p => p.parse_name())
      } else {
        []
      }
    }
    Enum => {
      directives = self.parse_directives(true)
      values = self.optional_many(
        BraceL,
        p => p.parse_enum_value_definition(),
        BraceR,
      )
    }
    InputObject => {
      directives = self.parse_directives(true)
      input_fields = self.optional_many(
        BraceL,
        p => p.parse_input_value_def(),
        BraceR,
      )
    }
  }
  if extension &&
    interfaces.length() == 0 &&
    directives.length() == 0 &&
    fields.length() == 0 &&
    types.length() == 0 &&
    values.length() == 0 &&
    input_fields.length() == 0 {
    raise self.unexpected()
  }
  {
    kind,
    extension,
    description,
    name,
    interfaces,
    directives,
    fields,
    types,
    values,
    input_fields,
    loc: self.loc(start),
  }
}

///|
fn Parser::parse_type_definition(
  self : Parser,
  kind : TypeDefinitionKind,
) -> TypeDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  self.expect_keyword(kind.keyword())
  self.type_body(kind, false, start, description)
}

///|
fn Parser::parse_type_system_extension(
  self : Parser,
) -> DefinitionNode raise GraphQLException {
  let keyword = self.lookahead()
  if keyword.kind == Name {
    let kind : TypeDefinitionKind? = match keyword.value {
      Some("schema") => {
        let start = self.token
        self.expect_keyword("extend")
        self.expect_keyword("schema")
        let directives = self.parse_directives(true)
        let operation_types = self.optional_many(
          BraceL,
          p => p.parse_operation_type_definition(),
          BraceR,
        )
        if directives.length() == 0 && operation_types.length() == 0 {
          raise self.unexpected()
        }
        return Schema({
          extension: true,
          description: None,
          directives,
          operation_types,
          loc: self.loc(start),
        })
      }
      Some("scalar") => Some(Scalar)
      Some("type") => Some(Object)
      Some("interface") => Some(Interface)
      Some("union") => Some(Union)
      Some("enum") => Some(Enum)
      Some("input") => Some(InputObject)
      _ => None
    }
    if kind is Some(kind) {
      let start = self.token
      self.expect_keyword("extend")
      self.expect_keyword(kind.keyword())
      return Type(self.type_body(kind, true, start, None))
    }
  }
  raise self.unexpected(at=keyword)
}

///|
let directive_location_names : Array[String] = [
  "QUERY", "MUTATION", "SUBSCRIPTION", "FIELD", "FRAGMENT_DEFINITION", "FRAGMENT_SPREAD",
  "INLINE_FRAGMENT", "VARIABLE_DEFINITION", "SCHEMA", "SCALAR", "OBJECT", "FIELD_DEFINITION",
  "ARGUMENT_DEFINITION", "INTERFACE", "UNION", "ENUM", "ENUM_VALUE", "INPUT_OBJECT",
  "INPUT_FIELD_DEFINITION", "DIRECTIVE_DEFINITION",
]

///|
fn Parser::parse_directive_definition(
  self : Parser,
) -> DirectiveDefinitionNode raise GraphQLException {
  let start = self.token
  let description = self.parse_description()
  self.expect_keyword("directive")
  self.expect(At) |> ignore
  let name = self.parse_name()
  let arguments = self.parse_argument_defs()
  let repeatable = self.expect_optional_keyword("repeatable")
  self.expect_keyword("on")
  let locations = self.delimited_many(Pipe, p => {
    let t = p.token
    let n = p.parse_name()
    if directive_location_names.contains(n.value) {
      n
    } else {
      raise p.unexpected(at=t)
    }
  })
  { description, name, arguments, repeatable, locations, loc: self.loc(start), }
}

///|
/// Parse a GraphQL document (graphql-js `parse`). Raises a
/// `GraphQLException` carrying a "Syntax Error: ..." message and location.
pub fn parse(
  source : String,
  options~ : ParseOptions = ParseOptions::make(),
) -> DocumentNode raise GraphQLException {
  Parser::new(source, options).parse_document()
}

///|
/// Parse a single input value literal, which may contain variables
/// (graphql-js `parseValue`).
pub fn parse_value(source : String) -> ValueNode raise GraphQLException {
  let p = Parser::new(source, ParseOptions::make())
  p.expect(SOF) |> ignore
  let v = p.parse_value_literal(false)
  p.expect(EOF) |> ignore
  v
}

///|
/// Parse a constant input value literal (graphql-js `parseConstValue`).
pub fn parse_const_value(source : String) -> ValueNode raise GraphQLException {
  let p = Parser::new(source, ParseOptions::make())
  p.expect(SOF) |> ignore
  let v = p.parse_value_literal(true)
  p.expect(EOF) |> ignore
  v
}

///|
/// Parse a type reference such as `[String!]!` (graphql-js `parseType`).
pub fn parse_type(source : String) -> TypeNode raise GraphQLException {
  let p = Parser::new(source, ParseOptions::make())
  p.expect(SOF) |> ignore
  let t = p.parse_type_reference()
  p.expect(EOF) |> ignore
  t
}
