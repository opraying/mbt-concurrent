/// - **Overlay**: c-procedural — GraphQL AST printer, byte-compatible with graphql-js 16 `print` (line wrapping, block strings, descriptions).

///|
priv struct PrintPart {
  lines : Array[String]
  mut indent_before : Bool
  mut dedent_after : Bool
}

///|
/// graphql-js `PrintBuffer`: a run of text parts with indentation markers.
priv struct PB {
  parts : Array[PrintPart]
  mut length : Int32
  mut newlines : Int32
}

///|
fn pb(value : String) -> PB {
  if value.length() == 0 {
    return { parts: [], length: 0, newlines: 0, }
  }
  let lines = value.split("\n").map(v => v.to_owned()).to_array()
  {
    parts: [{ lines, indent_before: false, dedent_after: false, }],
    length: value.length(),
    newlines: lines.length() - 1,
  }
}

///|
fn pb_empty() -> PB {
  { parts: [], length: 0, newlines: 0, }
}

///|
fn PB::append(self : PB, other : PB) -> PB {
  if other.length == 0 {
    return self
  }
  for p in other.parts {
    self.parts.push(p)
  }
  self.length += other.length
  self.newlines += other.newlines
  self
}

///|
fn PB::append_s(self : PB, s : String) -> PB {
  self.append(pb(s))
}

///|
fn PB::indent(self : PB) -> PB {
  if self.length == 0 {
    return self
  }
  self.parts[0].indent_before = true
  self.parts[self.parts.length() - 1].dedent_after = true
  self.length += 2 * (self.newlines + 1)
  self
}

///|
fn PB::render(self : PB) -> String {
  let output = StringBuilder()
  let mut text = StringBuilder()
  let mut depth = 0
  let mut indentation = ""
  for part in self.parts {
    if part.indent_before {
      indentation = indentation + "  "
      text.write_string("  ")
      depth += 1
    }
    text.write_string(part.lines[0])
    for i in 1..<part.lines.length() {
      output.write_string(text.to_string())
      text = StringBuilder()
      text.write_string("\n")
      text.write_string(indentation)
      text.write_string(part.lines[i])
    }
    if part.dedent_after {
      depth -= 1
      indentation = indentation.unsafe_substring(start=0, end=depth * 2)
    }
  }
  output.write_string(text.to_string())
  output.to_string()
}

///|
fn join(items : Array[PB], sep~ : String = "") -> PB {
  let mut result = pb_empty()
  for item in items {
    if item.length == 0 {
      continue
    }
    if result.length == 0 {
      result = item
    } else {
      if sep != "" {
        result.append_s(sep) |> ignore
      }
      result.append(item) |> ignore
    }
  }
  result
}

///|
fn wrap(start : String, buf : PB?, end_~ : String = "") -> PB {
  match buf {
    Some(b) if b.length != 0 =>
      if start == "" {
        b.append_s(end_)
      } else {
        pb(start).append(b).append_s(end_)
      }
    _ => pb_empty()
  }
}

///|
fn block(items : Array[PB]) -> PB {
  wrap("{\n", Some(join(items, sep="\n").indent()), end_="\n}")
}

///|
fn has_multiline(items : Array[PB]) -> Bool {
  items.iter().any(i => i.newlines != 0)
}

///|
fn joined_length(items : Array[PB], sep : String) -> Int32 {
  let mut len = 0
  for i in items {
    if i.length != 0 {
      len += (if len == 0 { 0 } else { sep.length() }) + i.length
    }
  }
  len
}

///|
/// Print a string value as a quoted GraphQL string (graphql-js `printString`).
pub fn print_string(s : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  let mut chunk = 0
  for i in 0..<s.length() {
    let c = code_unit(s, i)
    let esc = match c {
      0x08 => "\\b"
      0x09 => "\\t"
      0x0A => "\\n"
      0x0C => "\\f"
      0x0D => "\\r"
      0x22 => "\\\""
      0x5C => "\\\\"
      _ =>
        if c <= 0x1F || (c >= 0x7F && c <= 0x9F) {
          "\\u" + c.to_string(radix=16).to_upper().pad_start(4, '0')
        } else {
          ""
        }
    }
    if esc != "" {
      sb.write_string(s.unsafe_substring(start=chunk, end=i))
      sb.write_string(esc)
      chunk = i + 1
    }
  }
  sb.write_string(s.unsafe_substring(start=chunk, end=s.length()))
  sb.write_char('"')
  sb.to_string()
}

///|
/// Print a string as a GraphQL block string (graphql-js `printBlockString`).
pub fn print_block_string(value : String, minimize~ : Bool = false) -> String {
  let escaped = value.replace_all(old="\"\"\"", new="\\\"\"\"")
  let lines = split_lines(escaped)
  let is_single_line = lines.length() == 1
  let force_leading_newline = lines.length() > 1 &&
    lines[1:]
    .iter()
    .all(l => l.length() == 0 || is_white_space(code_unit(l, 0)))
  let has_trailing_triple_quotes = escaped.has_suffix("\\\"\"\"")
  let has_trailing_quote = value.has_suffix("\"") && !has_trailing_triple_quotes
  let has_trailing_slash = value.has_suffix("\\")
  let force_trailing_newline = has_trailing_quote || has_trailing_slash
  let print_as_multiple_lines = !minimize &&
    (
      !is_single_line ||
      value.length() > 70 ||
      force_trailing_newline ||
      force_leading_newline ||
      has_trailing_triple_quotes
    )
  let sb = StringBuilder()
  let skip_leading_newline = is_single_line &&
    is_white_space(code_unit(value, 0))
  if (print_as_multiple_lines && !skip_leading_newline) || force_leading_newline {
    sb.write_char('\n')
  }
  sb.write_string(escaped)
  if print_as_multiple_lines || force_trailing_newline {
    sb.write_char('\n')
  }
  "\"\"\"" + sb.to_string() + "\"\"\""
}

///|
/// Split on \r\n, \n or \r.
fn split_lines(s : String) -> Array[String] {
  let out = []
  let mut start = 0
  let mut i = 0
  let n = s.length()
  while i < n {
    let c = code_unit(s, i)
    if c == 0x0A || c == 0x0D {
      out.push(s.unsafe_substring(start~, end=i))
      i += if c == 0x0D && code_unit(s, i + 1) == 0x0A { 2 } else { 1 }
      start = i
    } else {
      i += 1
    }
  }
  out.push(s.unsafe_substring(start~, end=n))
  out
}

///|
fn p_name(n : NameNode) -> PB {
  pb(n.value)
}

///|
fn p_desc(d : StringValueNode?) -> PB? {
  d.map(d => p_string_value(d.value, d.block))
}

///|
fn p_string_value(value : String, block : Bool) -> PB {
  if block {
    pb(print_block_string(value))
  } else {
    pb(print_string(value))
  }
}

///|
fn p_value(v : ValueNode) -> PB {
  match v {
    Variable(n, ..) => join([pb("$"), p_name(n)])
    Int(s, ..) | Float(s, ..) | Enum(s, ..) => pb(s)
    String(s, block~, ..) => p_string_value(s, block)
    Boolean(b, ..) => pb(if b { "true" } else { "false" })
    Null(..) => pb("null")
    List(vs, ..) => join([pb("["), join(vs.map(p_value), sep=", "), pb("]")])
    Object(fs, ..) =>
      join([
        pb("{"),
        join(
          fs.map(f => join([p_name(f.name), pb(": "), p_value(f.value)])),
          sep=", ",
        ),
        pb("}"),
      ])
  }
}

///|
fn p_type(t : TypeNode) -> PB {
  match t {
    Named(n, ..) => p_name(n)
    List(t, ..) => join([pb("["), p_type(t), pb("]")])
    NonNull(t, ..) => join([p_type(t), pb("!")])
  }
}

///|
fn p_argument(a : ArgumentNode) -> PB {
  join([p_name(a.name), pb(": "), p_value(a.value)])
}

///|
fn p_directive(d : DirectiveNode) -> PB {
  join([
    pb("@"),
    p_name(d.name),
    wrap("(", Some(join(d.arguments.map(p_argument), sep=", ")), end_=")"),
  ])
}

///|
fn p_directives(ds : Array[DirectiveNode]) -> PB {
  join(ds.map(p_directive), sep=" ")
}

///|
fn p_selection_set(s : SelectionSetNode) -> PB {
  block(s.selections.map(p_selection))
}

///|
fn p_selection(s : SelectionNode) -> PB {
  match s {
    Field(f) => {
      let prefix = join([
        wrap("", f.alias_.map(p_name), end_=": "),
        p_name(f.name),
      ])
      let args = f.arguments.map(p_argument)
      let line = if args.length() == 0 {
        prefix
      } else {
        let wrapped = if prefix.length + joined_length(args, ", ") + 2 > 80 {
          wrap("(\n", Some(join(args, sep="\n").indent()), end_="\n)")
        } else {
          wrap("(", Some(join(args, sep=", ")), end_=")")
        }
        join([prefix, wrapped])
      }
      join([
        line,
        wrap(" ", Some(p_directives(f.directives))),
        wrap(" ", f.selection_set.map(p_selection_set)),
      ])
    }
    FragmentSpread(f) =>
      join([
        pb("..."),
        p_name(f.name),
        wrap(" ", Some(p_directives(f.directives))),
      ])
    InlineFragment(f) =>
      join(
        [
          pb("..."),
          wrap("on ", f.type_condition.map(p_name)),
          p_directives(f.directives),
          p_selection_set(f.selection_set),
        ],
        sep=" ",
      )
  }
}

///|
fn p_variable_definition(v : VariableDefinitionNode) -> PB {
  join([
    wrap("", p_desc(v.description), end_="\n"),
    pb("$" + v.variable.value),
    pb(": "),
    p_type(v.type_),
    wrap(" = ", v.default_value.map(p_value)),
    wrap(" ", Some(p_directives(v.directives))),
  ])
}

///|
fn p_input_value_def(v : InputValueDefinitionNode) -> PB {
  join([
    wrap("", p_desc(v.description), end_="\n"),
    p_name(v.name),
    pb(": "),
    p_type(v.type_),
    wrap(" = ", v.default_value.map(p_value)),
    wrap(" ", Some(p_directives(v.directives))),
  ])
}

///|
fn p_arg_defs(args : Array[InputValueDefinitionNode]) -> PB {
  let items = args.map(p_input_value_def)
  if has_multiline(items) {
    wrap("(\n", Some(join(items, sep="\n").indent()), end_="\n)")
  } else {
    wrap("(", Some(join(items, sep=", ")), end_=")")
  }
}

///|
fn p_definition(d : DefinitionNode) -> PB {
  match d {
    Operation(op) => {
      let var_items = op.variable_definitions.map(p_variable_definition)
      let var_defs = if has_multiline(var_items) {
        wrap("(\n", Some(join(var_items, sep="\n")), end_="\n)")
      } else {
        wrap("(", Some(join(var_items, sep=", ")), end_=")")
      }
      let keyword = op.operation.keyword()
      let prefix = join([
        wrap("", p_desc(op.description), end_="\n"),
        join(
          [
            pb(keyword),
            join([op.name.map(p_name).unwrap_or(pb_empty()), var_defs]),
            p_directives(op.directives),
          ],
          sep=" ",
        ),
      ])
      join([
        if op.operation == Query && prefix.length == keyword.length() {
          pb_empty()
        } else {
          join([prefix, pb(" ")])
        },
        p_selection_set(op.selection_set),
      ])
    }
    Fragment(f) =>
      join([
        wrap("", p_desc(f.description), end_="\n"),
        pb("fragment "),
        p_name(f.name),
        pb(" on "),
        p_name(f.type_condition),
        pb(" "),
        wrap("", Some(p_directives(f.directives)), end_=" "),
        p_selection_set(f.selection_set),
      ])
    Schema(s) => {
      let ops = s.operation_types.map(o => {
        join([pb(o.operation.keyword()), pb(": "), p_name(o.type_)])
      })
      if s.extension {
        join(
          [pb("extend schema"), p_directives(s.directives), block(ops)],
          sep=" ",
        )
      } else {
        join([
          wrap("", p_desc(s.description), end_="\n"),
          join([pb("schema"), p_directives(s.directives), block(ops)], sep=" "),
        ])
      }
    }
    Type(t) => {
      let head = if t.extension {
        "extend " + t.kind.keyword()
      } else {
        t.kind.keyword()
      }
      let body = match t.kind {
        Scalar => [pb(head), p_name(t.name), p_directives(t.directives)]
        Object | Interface =>
          [
            pb(head),
            p_name(t.name),
            wrap("implements ", Some(join(t.interfaces.map(p_name), sep=" & "))),
            p_directives(t.directives),
            block(
              t.fields.map(f => {
                join([
                  wrap("", p_desc(f.description), end_="\n"),
                  p_name(f.name),
                  p_arg_defs(f.arguments),
                  pb(": "),
                  p_type(f.type_),
                  wrap(" ", Some(p_directives(f.directives))),
                ])
              }),
            ),
          ]
        Union =>
          [
            pb(head),
            p_name(t.name),
            p_directives(t.directives),
            wrap("= ", Some(join(t.types.map(p_name), sep=" | "))),
          ]
        Enum =>
          [
            pb(head),
            p_name(t.name),
            p_directives(t.directives),
            block(
              t.values.map(v => {
                join([
                  wrap("", p_desc(v.description), end_="\n"),
                  join([p_name(v.name), p_directives(v.directives)], sep=" "),
                ])
              }),
            ),
          ]
        InputObject =>
          [
            pb(head),
            p_name(t.name),
            p_directives(t.directives),
            block(t.input_fields.map(p_input_value_def)),
          ]
      }
      if t.extension {
        join(body, sep=" ")
      } else {
        join([wrap("", p_desc(t.description), end_="\n"), join(body, sep=" ")])
      }
    }
    Directive(d) =>
      join([
        wrap("", p_desc(d.description), end_="\n"),
        pb("directive @"),
        p_name(d.name),
        p_arg_defs(d.arguments),
        if d.repeatable {
          pb(" repeatable")
        } else {
          pb_empty()
        },
        pb(" on "),
        join(d.locations.map(p_name), sep=" | "),
      ])
  }
}

///|
/// Print a document in graphql-js `print` format.
pub fn print(doc : DocumentNode) -> String {
  join(doc.definitions.map(p_definition), sep="\n\n").render()
}

///|
/// Print a single value literal in graphql-js `print` format.
pub fn print_value(v : ValueNode) -> String {
  p_value(v).render()
}

///|
/// Print a type reference in graphql-js `print` format.
pub fn print_type(t : TypeNode) -> String {
  p_type(t).render()
}

///|
/// Print a selection set or single selection.
pub fn print_selection(s : SelectionNode) -> String {
  p_selection(s).render()
}

///|
/// Print one definition.
pub fn print_definition(d : DefinitionNode) -> String {
  p_definition(d).render()
}
