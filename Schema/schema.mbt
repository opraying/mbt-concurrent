/// - **Overlay**: builder-values — `Schema[A]`: bidirectional `Json` codec with checks, annotations and entry points.

///|
/// How many issues a run reports: stop at the first one, or accumulate all of them (the default).
#derive(Eq, @debug.Debug)
pub(all) enum Errors {
  First
  All
}

///|
/// What to do with object keys the schema does not declare: drop them (default) or report them.
#derive(Eq, @debug.Debug)
pub(all) enum OnExcessProperty {
  Ignore
  Reject
}

///|
priv struct Ctx {
  all : Bool
  reject_excess : Bool
  checks : Bool
  /// Nesting of `Schema::suspend` calls in this run (bounded by
  /// `SCHEMA_MAX_RECURSION`).
  depth : Ref[Int32]
  /// `true` (default) decodes through the JSON codec, where `Schema::number()`
  /// also accepts the strings `"Infinity"`, `"-Infinity"` and `"NaN"`; `false`
  /// decodes at the type level (Effect `Schema.Number`), which rejects them.
  json_codec : Bool
}

///|
/// Recursive (`Schema::suspend`) schemas may recurse at most this deep in one
/// decode/encode/validate: deeper input (for example a hand-built `Json` nested
/// 100k levels) fails with an `InvalidValue` issue instead of overflowing the
/// stack.
const SCHEMA_MAX_RECURSION : Int32 = 128

///|
/// Run `f` one `Schema::suspend` level deeper in `ctx`.
fn[A] Ctx::recurse(
  self : Ctx,
  actual : Json?,
  f : () -> A raise SchemaError,
) -> A raise SchemaError {
  if self.depth.val >= SCHEMA_MAX_RECURSION {
    raise SchemaError(
      InvalidValue(
        actual~,
        message="Maximum recursion depth of \{SCHEMA_MAX_RECURSION} exceeded",
      ),
    )
  }
  self.depth.val += 1
  defer {
    self.depth.val -= 1
  }
  f()
}

///|
fn Ctx::make(
  errors : Errors,
  on_excess_property : OnExcessProperty,
  disable_checks : Bool,
) -> Ctx {
  {
    all: errors == All,
    reject_excess: on_excess_property == Reject,
    checks: !disable_checks,
    depth: Ref(0),
    json_codec: true,
  }
}

///|
/// Annotations attached to a schema (Effect `resolveAnnotations`); `examples` and `default`
/// are stored in their encoded `Json` form.
#derive(Eq)
pub(all) struct Annotations {
  title : String?
  description : String?
  identifier : String?
  documentation : String?
  examples : Array[Json]
  default : Json?
  message : String?
}

///|
fn Annotations::empty() -> Annotations {
  {
    title: None,
    description: None,
    identifier: None,
    documentation: None,
    examples: [],
    default: None,
    message: None,
  }
}

///|
priv enum CheckMeta {
  MinLength(Int32)
  MaxLength(Int32)
  Format(String)
  StartsWith(String)
  EndsWith(String)
  Includes(String)
  Trimmed
  Uppercased
  Lowercased
  Capitalized
  Uncapitalized
  Ascii
  Minimum(Double, Bool)
  Maximum(Double, Bool)
  MultipleOf(Double)
  Integral
  Unique
  Pattern(String)
  /// At least this many Unicode code points (JSON Schema's `minLength` unit;
  /// `MinLength` counts UTF-16 code units).
  MinCodePoints(Int32)
  /// At most this many Unicode code points (JSON Schema's `maxLength` unit).
  MaxCodePoints(Int32)
  /// A finite number (no `NaN` or infinity).
  Finite
  /// A check group (Effect `FilterGroup`): the metas of each member check.
  /// JSON Schema exports the members as an `allOf` (with `type: integer`
  /// lifted out); every other consumer sees the members flattened.
  Group(Array[Array[CheckMeta]])
  /// Marks `Schema::non_empty_array`, which Effect models as a tuple with a
  /// rest element: JSON Schema adds `prefixItems` with the element schema.
  NonEmptyRest
}

///|
/// `metas` with every `Group` replaced by its members, recursively.
fn flatten_metas(metas : Array[CheckMeta]) -> Array[CheckMeta] {
  if !metas.iter().any(m => m is Group(_)) {
    return metas
  }
  let out : Array[CheckMeta] = []
  for m in metas {
    match m {
      Group(members) =>
        for g in members {
          out.append(flatten_metas(g))
        }
      other => out.push(other)
    }
  }
  out
}

///|
priv enum Ast {
  AString
  ANumber
  AInteger
  ABoolean
  ANull
  AUnknown
  ALiteral(Array[Json])
  AArray(Node)
  ATuple(Array[Node])
  ARecord(Node, Node?)
  AObject(Array[PropNode])
  AUnion(Array[Node], Bool)
  ASuspend(SuspendCell)
  ADeclare(Json?)
}

///|
priv struct PropNode {
  key : String
  node : Node
  required : Bool
  default : Json?
}

///|
priv struct SuspendCell {
  thunk : () -> Node
  mut cached : Node?
}

///|
fn SuspendCell::force(self : SuspendCell) -> Node {
  match self.cached {
    Some(n) => n
    None => {
      let n = (self.thunk)()
      self.cached = Some(n)
      n
    }
  }
}

///|
priv struct Node {
  ast : Ast
  checks : Array[CheckMeta]
  transformed : Bool
  ann : Annotations
  expected : String?
  /// The schema of the JSON text a string holds (`Schema::from_json_string`),
  /// exported as `contentMediaType` / `contentSchema`.
  content_json : Node?
}

///|
fn Node::make(ast : Ast) -> Node {
  {
    ast,
    checks: [],
    transformed: false,
    ann: Annotations::empty(),
    expected: None,
    content_json: None,
  }
}

///|
fn Node::describe(self : Node) -> String {
  if self.expected is Some(e) {
    return e
  }
  if self.ann.identifier is Some(id) {
    return id
  }
  match self.ast {
    AString => "string"
    ANumber => "number"
    AInteger => "integer"
    ABoolean => "boolean"
    ANull => "null"
    AUnknown => "unknown"
    ALiteral(values) => values.map(v => v.stringify()).join(" | ")
    AArray(_) | ATuple(_) => "array"
    ARecord(_, _) | AObject(_) => "object"
    AUnion(members, _) => {
      let parts : Array[String] = []
      for m in members {
        let d = m.describe()
        if !parts.contains(d) {
          parts.push(d)
        }
      }
      parts.join(" | ")
    }
    ASuspend(_) => "<suspend>"
    ADeclare(_) => "value"
  }
}

///|
/// Conservative test used to select union candidates: `false` only when `j` can never decode.
fn Node::accepts(self : Node, j : Json) -> Bool {
  match self.ast {
    AString => j is String(_)
    ANumber | AInteger => j is Number(_, ..)
    ABoolean => j is (True | False)
    ANull => j is Null
    AUnknown | ASuspend(_) | ADeclare(_) => true
    ALiteral(values) => values.contains(j)
    AArray(_) | ATuple(_) => j is Array(_)
    ARecord(_, _) => j is Object(_)
    AObject(props) =>
      match j {
        Object(obj) => {
          for p in props {
            if p.required && p.node.ast is ALiteral(values) {
              match obj.get(p.key) {
                Some(v) => if !values.contains(v) { return false }
                None => return false
              }
            }
          }
          true
        }
        _ => false
      }
    AUnion(members, _) => {
      for m in members {
        if m.accepts(j) {
          return true
        }
      }
      false
    }
  }
}

///|
priv struct GenCtx {
  rng : @Concurrent.SimRng
  size : Int32
  hints : Array[CheckMeta]
}

///|
fn GenCtx::child(self : GenCtx) -> GenCtx {
  { rng: self.rng, size: self.size, hints: [], }
}

///|
fn GenCtx::smaller(self : GenCtx) -> GenCtx {
  { rng: self.rng, size: self.size / 2, hints: [], }
}

///|
/// A reusable validation rule for values of type `A` (Effect `Check` / filter). Build one with
/// `make_filter` or the `is_*` functions and attach it with `Schema::check`.
pub struct Check[A] {
  priv run : (A, () -> Json?) -> Array[Issue]
  priv expected : String
  priv metas : Array[CheckMeta]
  priv aborts : Bool
}

///|
/// A bidirectional codec between `Json` and `A`: it decodes and validates unknown `Json`
/// into `A`, encodes `A` back, validates values of `A`, exports JSON Schema and generates
/// sample values. Effect's `Schema<Type, Encoded>` with `Encoded` fixed to `Json`.
pub struct Schema[A] {
  priv node : Node
  priv dec0 : (Json, Ctx) -> A raise SchemaError
  priv enc0 : (A, Ctx) -> Json raise SchemaError
  priv val0 : (A, Ctx) -> Unit raise SchemaError
  priv arb0 : (GenCtx) -> A raise SchemaError
  priv checks : Array[Check[A]]
  priv eq_override : @Data.Equivalence[A]?
  priv fmt_override : ((A) -> String)?
}

///|
fn error_to_issue(e : Error, actual : Json?) -> Issue {
  match e {
    SchemaError(issue) => issue
    _ => InvalidValue(actual~, message=e.to_string())
  }
}

///|
fn[A] Schema::run_checks(
  self : Schema[A],
  a : A,
  ctx : Ctx,
  actual : () -> Json?,
) -> Unit raise SchemaError {
  if self.checks.length() == 0 || !ctx.checks {
    return
  }
  let issues : Array[Issue] = []
  for c in self.checks {
    let found = (c.run)(a, actual)
    if found.length() > 0 {
      if ctx.all {
        issues.append(found)
      } else {
        // "first" mode stops at the first issue, also inside a check group
        // (Effect FilterGroup).
        issues.push(found[0])
        break
      }
      if c.aborts {
        break
      }
    }
  }
  match issues.length() {
    0 => ()
    1 => raise SchemaError(issues[0])
    _ =>
      raise SchemaError(
        Composite(expected=self.node.describe(), actual=actual(), issues~),
      )
  }
}

///|
fn[A] Schema::dec(self : Schema[A], j : Json, ctx : Ctx) -> A raise SchemaError {
  let a = match self.node.ann.message {
    None => (self.dec0)(j, ctx)
    Some(message) =>
      (self.dec0)(j, ctx) catch {
        SchemaError(InvalidType(actual~, ..)) =>
          raise SchemaError(InvalidValue(actual~, message~))
        e => raise e
      }
  }
  self.run_checks(a, ctx, () => Some(j))
  a
}

///|
fn[A] Schema::enc(self : Schema[A], a : A, ctx : Ctx) -> Json raise SchemaError {
  self.run_checks(a, ctx, () => Some((self.enc0)(a, ctx)) catch { _ => None })
  (self.enc0)(a, ctx)
}

///|
fn[A] Schema::val(self : Schema[A], a : A, ctx : Ctx) -> Unit raise SchemaError {
  (self.val0)(a, ctx)
  self.run_checks(a, ctx, () => Some((self.enc0)(a, ctx)) catch { _ => None })
}

///|
fn[A] Schema::passes(self : Schema[A], a : A) -> Bool {
  for c in self.checks {
    if (c.run)(a, () => None).length() > 0 {
      return false
    }
  }
  true
}

///|
fn[A] Schema::arb(self : Schema[A], g : GenCtx) -> A raise SchemaError {
  if self.checks.length() == 0 {
    return (self.arb0)(g)
  }
  let hints : Array[CheckMeta] = []
  for c in self.checks {
    hints.append(flatten_metas(c.metas))
  }
  let g2 = { rng: g.rng, size: g.size, hints, }
  for _ in 0..<200 {
    let a = (self.arb0)(g2)
    if self.passes(a) {
      return a
    }
  }
  raise SchemaError(
    Forbidden(
      message="Arbitrary: no value satisfying the checks of \{self.node.describe()} was found in 200 attempts",
    ),
  )
}

///|
priv struct Acc {
  issues : Array[Issue]
  all : Bool
  expected : String
  actual : Json?
}

///|
fn Acc::make(ctx : Ctx, expected : String, actual : Json?) -> Acc {
  { issues: [], all: ctx.all, expected, actual, }
}

///|
fn Acc::add(self : Acc, issue : Issue) -> Unit raise SchemaError {
  self.issues.push(issue)
  if !self.all {
    self.finish()
  }
}

///|
fn[T] Acc::attempt(
  self : Acc,
  seg : PathSegment,
  f : () -> T raise SchemaError,
) -> T? raise SchemaError {
  try f() catch {
    SchemaError(issue) => {
      self.add(issue.at([seg]))
      None
    }
  } noraise {
    v => Some(v)
  }
}

///|
fn Acc::finish(self : Acc) -> Unit raise SchemaError {
  if self.issues.length() > 0 {
    raise SchemaError(
      Composite(expected=self.expected, actual=self.actual, issues=self.issues),
    )
  }
}

///|
fn[A] leaf(
  ast : Ast,
  dec0 : (Json, Ctx) -> A raise SchemaError,
  enc0 : (A, Ctx) -> Json raise SchemaError,
  arb0 : (GenCtx) -> A raise SchemaError,
) -> Schema[A] {
  {
    node: Node::make(ast),
    dec0,
    enc0,
    val0: (_, _) => (),
    arb0,
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
fn[T] type_error(expected : String, j : Json) -> T raise SchemaError {
  raise SchemaError(InvalidType(expected~, actual=Some(j)))
}

// ---------------------------------------------------------------- primitives

///|
/// Schema for a JSON string (Effect `Schema.String`).
pub fn Schema::string() -> Schema[String] {
  leaf(
    AString,
    (j, _) => {
      match j {
        String(s) => s
        _ => type_error("string", j)
      }
    },
    (s, _) => Json::string(s),
    g => gen_string(g),
  )
}

///|
/// Schema for a JSON boolean (Effect `Schema.Boolean`).
pub fn Schema::bool() -> Schema[Bool] {
  leaf(
    ABoolean,
    (j, _) => {
      match j {
        True => true
        False => false
        _ => type_error("boolean", j)
      }
    },
    (b, _) => Json::boolean(b),
    g => g.rng.next_int(2) == 1,
  )
}

///|
/// Schema for a 32-bit integer: an integral JSON number between -2147483648
/// and 2147483647 (Effect `Schema.Number.check(Schema.isInt(),
/// Schema.isBetween({ minimum: -2147483648, maximum: 2147483647 }))`).
/// A non-integer or unsafe number fails with "Expected an integer", an
/// out-of-range one with "Expected a value between -2147483648 and
/// 2147483647" (both when collecting all errors). The JSON Schema export is
/// `{"type": "integer", "minimum": -2147483648, "maximum": 2147483647}`.
pub fn Schema::int() -> Schema[Int32] {
  let base = leaf(
    AInteger,
    (j, ctx) => {
      match j {
        Number(d, ..) => {
          let not_integer = d != d.floor() ||
            d.abs() > max_safe_integer.to_double()
          let out_of_range = !(d >= -2147483648.0 && d <= 2147483647.0)
          let integer_issue : Issue = InvalidType(
            expected="an integer",
            actual=Some(j),
          )
          let range_issue : Issue = InvalidType(
            expected="a value between -2147483648 and 2147483647",
            actual=Some(j),
          )
          if not_integer && out_of_range && ctx.all {
            raise SchemaError(
              Composite(expected="integer", actual=Some(j), issues=[
                integer_issue, range_issue,
              ]),
            )
          } else if not_integer {
            raise SchemaError(integer_issue)
          } else if out_of_range {
            raise SchemaError(range_issue)
          } else {
            d.to_int()
          }
        }
        _ => type_error("number", j)
      }
    },
    (i, _) => Json::number(i.to_double()),
    g => gen_int64(g, -2147483648L, 2147483647L).to_int(),
  )
  {
    ..base,
    node: {
      ..base.node,
      checks: [Minimum(-2147483648.0, false), Maximum(2147483647.0, false)],
    },
  }
}

///|
let max_safe_integer : Int64 = 9007199254740991L

///|
fn parse_int64_text(s : String) -> Int64? {
  if s.length() == 0 || s.length() > 20 {
    return None
  }
  for i, c in s {
    if !((c >= '0' && c <= '9') || (i == 0 && c == '-' && s.length() > 1)) {
      return None
    }
  }
  Some(@string.parse_int64(s)) catch {
    _ => None
  }
}

///|
/// Schema for a 64-bit integer. Decodes an integral JSON number within the safe range
/// (`±(2^53 - 1)`) or a decimal string; encodes a number when the value is within the safe range
/// and a decimal string otherwise, so no precision is ever lost.
pub fn Schema::int64() -> Schema[Int64] {
  let string_node : Node = {
    ..Node::make(AString),
    expected: Some("a string that will be decoded as a 64-bit integer"),
  }
  leaf(
    AUnion([Node::make(AInteger), string_node], false),
    (j, _) => {
      match j {
        Number(d, ..) =>
          if d == d.floor() && d.abs() <= max_safe_integer.to_double() {
            d.to_int64()
          } else {
            type_error("a safe integer", j)
          }
        String(s) =>
          match parse_int64_text(s) {
            Some(n) => n
            None =>
              type_error("a string that will be decoded as a 64-bit integer", j)
          }
        _ => type_error("integer | string", j)
      }
    },
    (n, _) => {
      if n >= -max_safe_integer && n <= max_safe_integer {
        Json::number(n.to_double())
      } else {
        Json::string(n.to_string())
      }
    },
    g => gen_int64(g, -9223372036854775807L - 1L, 9223372036854775807L),
  )
}

///|
fn is_finite_double(d : Double) -> Bool {
  d == d && d != @double.infinity && d != @double.neg_infinity
}

///|
fn double_to_json(d : Double) -> Json {
  if d != d {
    Json::string("NaN")
  } else if d == @double.infinity {
    Json::string("Infinity")
  } else if d == @double.neg_infinity {
    Json::string("-Infinity")
  } else {
    Json::number(d)
  }
}

///|
/// Schema for a finite JSON number (Effect `Schema.Finite`). `NaN` and the infinities are
/// rejected in both directions because JSON cannot represent them.
#alias(finite)
pub fn Schema::double() -> Schema[Double] {
  let s : Schema[Double] = leaf(
    ANumber,
    (j, _) => {
      match j {
        Number(d, ..) =>
          if is_finite_double(d) {
            d
          } else {
            type_error("a finite number", j)
          }
        _ => type_error("number", j)
      }
    },
    (d, _) => {
      if is_finite_double(d) {
        Json::number(d)
      } else {
        raise SchemaError(
          InvalidType(
            expected="a finite number",
            actual=Some(double_to_json(d)),
          ),
        )
      }
    },
    g => gen_double(g),
  )
  {
    ..s,
    val0: (d, _) => {
      if !is_finite_double(d) {
        raise SchemaError(
          InvalidType(
            expected="a finite number",
            actual=Some(double_to_json(d)),
          ),
        )
      }
    },
  }
}

///|
/// Schema for any `Double` (Effect `Schema.Number`): finite values are JSON numbers, and the
/// non-finite ones use Effect's JSON codec strings `"NaN"`, `"Infinity"` and `"-Infinity"`.
/// The AST keeps the non-finite string literals for JSON Schema export, but `expected` is
/// forced to `"number"` so `describe` / union / NullOr messages match Effect's type-level
/// wording (`Expected number`, `Expected number | null`, `Expected number | string`) rather
/// than listing the codec's `"Infinity" | "-Infinity" | "NaN"` alternatives.
pub fn Schema::number() -> Schema[Double] {
  let non_finite : Array[Json] = ["Infinity", "-Infinity", "NaN"]
  let s = leaf(
    AUnion([Node::make(ANumber), Node::make(ALiteral(non_finite))], false),
    (j, ctx) => {
      match j {
        Number(d, ..) => d
        String("NaN" | "Infinity" | "-Infinity") if !ctx.json_codec =>
          type_error("number", j)
        String("NaN") => @double.not_a_number
        String("Infinity") => @double.infinity
        String("-Infinity") => @double.neg_infinity
        _ => type_error("number", j)
      }
    },
    (d, _) => double_to_json(d),
    g => gen_double(g),
  )
  { ..s, node: { ..s.node, expected: Some("number"), }, }
}

///|
/// Schema for JSON `null`, decoded to `Unit` (Effect `Schema.Null`).
pub fn Schema::null() -> Schema[Unit] {
  leaf(
    ANull,
    (j, _) => {
      match j {
        Null => ()
        _ => type_error("null", j)
      }
    },
    (_, _) => Json::null(),
    _ => (),
  )
}

///|
/// Schema for an absent value, decoded to `Unit` (Effect `Schema.Void`;
/// `void` is a reserved word in MoonBit).
/// JSON has no `undefined`, so it decodes and encodes `null` like
/// `Schema::null()`; unlike it, `is_void` reports it as absent (an MCP
/// tool with a void success schema returns no content).
pub fn Schema::void_() -> Schema[Unit] {
  {
    ..leaf(
      ANull,
      (j, _) => {
        match j {
          Null => ()
          _ => type_error("void", j)
        }
      },
      (_, _) => Json::null(),
      _ => (),
    ),
    node: { ..Node::make(ANull), expected: Some("void"), },
  }
}

///|
/// Whether this schema describes an absent value (Effect's `isVoid` /
/// `isUndefined` test on the encoded side): `Schema::void_()`, a union whose
/// members are all absent, or a suspended schema that resolves to one.
/// `Schema::null()` is a present `null` and is not absent.
pub fn[A] Schema::is_void(self : Schema[A]) -> Bool {
  node_is_void(self.node, 0)
}

///|
fn node_is_void(node : Node, depth : Int32) -> Bool {
  if depth > 64 {
    return false
  }
  match node.ast {
    ANull => node.expected is Some("void")
    AUnion(members, _) =>
      !members.is_empty() && members.iter().all(m => node_is_void(m, depth + 1))
    ASuspend(cell) => node_is_void(cell.force(), depth + 1)
    _ => false
  }
}

///|
/// Schema that accepts any `Json` value unchanged (Effect `Schema.Unknown` / `Schema.Json`).
#alias(unknown)
pub fn Schema::json() -> Schema[Json] {
  leaf(AUnknown, (j, _) => j, (j, _) => j, g => gen_json(g))
}

///|
/// Schema that never accepts any value (Effect `Schema.Never`).
pub fn[A] Schema::never() -> Schema[A] {
  {
    node: { ..Node::make(ALiteral([])), expected: Some("never"), },
    dec0: (_, _) => {
      raise SchemaError(InvalidType(expected="never", actual=None))
    },
    enc0: (_, _) => {
      raise SchemaError(InvalidType(expected="never", actual=None))
    },
    val0: (_, _) => {
      raise SchemaError(InvalidType(expected="never", actual=None))
    },
    arb0: _ => {
      raise SchemaError(Forbidden(message="Arbitrary: cannot generate never"))
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema for a non-empty JSON string (Effect `Schema.NonEmptyString`).
pub fn Schema::non_empty_string() -> Schema[String] {
  Schema::string().check(is_non_empty())
}

///|
/// Schema for a string without leading or trailing whitespace (Effect `Schema.Trimmed`).
pub fn Schema::trimmed() -> Schema[String] {
  Schema::string().check(is_trimmed())
}

///|
/// Schema for a non-negative 32-bit integer (Effect `Schema.Natural`).
pub fn Schema::natural() -> Schema[Int32] {
  Schema::int().check(is_non_negative())
}

///|
/// Schema for a TCP/UDP port number `0..=65535` (Effect `Schema.Port`).
pub fn Schema::port() -> Schema[Int32] {
  Schema::int().check(is_between(minimum=0, maximum=65535))
}

///|
/// Schema for an arbitrary-precision integer encoded as a decimal string
/// (Effect `Schema.BigInt` with its JSON codec).
pub fn Schema::bigint() -> Schema[@bigint.BigInt] {
  let expected = "a string that will be decoded as a bigint"
  {
    ..leaf(
      AString,
      (j, _) => {
        match j {
          String(s) =>
            if is_integer_text(s) {
              @string.parse_bigint(s) catch {
                _ => type_error(expected, j)
              }
            } else {
              type_error(expected, j)
            }
          _ => type_error(expected, j)
        }
      },
      (n, _) => Json::string(n.to_string()),
      g => {
        let n = @bigint.BigInt::from_int64(
          gen_int64(g, -9223372036854775807L - 1L, 9223372036854775807L),
        )
        if g.rng.next_int(4) == 0 {
          n * n * n
        } else {
          n
        }
      },
    ),
    node: {
      ..Node::make(AString),
      expected: Some(expected),
      checks: [Format("bigint")],
    },
  }
}

///|
fn is_integer_text(s : String) -> Bool {
  if s.length() == 0 {
    return false
  }
  for i, c in s {
    if !((c >= '0' && c <= '9') || (i == 0 && c == '-' && s.length() > 1)) {
      return false
    }
  }
  true
}

///|
/// Schema that accepts exactly `value` (compared through its `ToJson` form) and decodes to it
/// (Effect `Schema.Literal`).
pub fn[A : ToJson] Schema::literal(value : A) -> Schema[A] {
  Schema::literals([value])
}

///|
/// Schema that accepts any one of `values` (Effect `Schema.Literals`).
pub fn[A : ToJson] Schema::literals(values : ArrayView[A]) -> Schema[A] {
  let values = values.to_owned()
  let encoded = values.map(v => v.to_json())
  let node = Node::make(ALiteral(encoded))
  let expected = node.describe()
  {
    node,
    dec0: (j, _) => {
      match encoded.search(j) {
        Some(i) => values[i]
        None => type_error(expected, j)
      }
    },
    enc0: (a, _) => {
      let j = a.to_json()
      if encoded.contains(j) {
        j
      } else {
        type_error(expected, j)
      }
    },
    val0: (a, _) => {
      let j = a.to_json()
      if !encoded.contains(j) {
        type_error(expected, j)
      }
    },
    arb0: g => {
      if values.length() == 0 {
        raise SchemaError(Forbidden(message="Arbitrary: empty literal set"))
      } else {
        values[g.rng.next_int(values.length())]
      }
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema for an enumeration: each case is a JSON string paired with the value it decodes to
/// (Effect `Schema.Enum` / a string-literal union mapped to a MoonBit `enum`).
pub fn[A : Eq] Schema::enum_of(cases : ArrayView[(String, A)]) -> Schema[A] {
  let cases = cases.to_owned()
  let names : Array[Json] = cases.map(c => Json::string(c.0))
  let node = Node::make(ALiteral(names))
  let expected = node.describe()
  fn name_of(a : A) -> Json raise SchemaError {
    for c in cases {
      if c.1 == a {
        return Json::string(c.0)
      }
    }
    raise SchemaError(InvalidType(expected~, actual=None))
  }

  {
    node,
    dec0: (j, _) => {
      match names.search(j) {
        Some(i) => cases[i].1
        None => type_error(expected, j)
      }
    },
    enc0: (a, _) => name_of(a),
    val0: (a, _) => ignore(name_of(a)),
    arb0: g => {
      if cases.length() == 0 {
        raise SchemaError(Forbidden(message="Arbitrary: empty enum"))
      } else {
        cases[g.rng.next_int(cases.length())].1
      }
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Custom leaf schema (Effect `Schema.declare`): `decode` and `encode` may raise any error; a
/// `SchemaError` keeps its issue and any other error becomes an `InvalidValue` with its text.
/// `json_schema` is the fragment exported for it and `arbitrary` its sample generator.
pub fn[A] Schema::declare_(
  decode~ : (Json) -> A raise,
  encode~ : (A) -> Json raise,
  expected~ : String = "value",
  json_schema? : Json,
  arbitrary? : (@Concurrent.SimRng, Int32) -> A,
) -> Schema[A] {
  {
    node: { ..Node::make(ADeclare(json_schema)), expected: Some(expected), },
    dec0: (j, _) => {
      decode(j) catch {
        SchemaError(issue) => raise SchemaError(issue)
        e =>
          raise SchemaError(
            InvalidType(expected="\{expected} (\{e})", actual=Some(j)),
          )
      }
    },
    enc0: (a, _) => {
      encode(a) catch {
        e => raise SchemaError(error_to_issue(e, None))
      }
    },
    val0: (_, _) => (),
    arb0: g => {
      match arbitrary {
        Some(f) => f(g.rng, g.size)
        None =>
          raise SchemaError(
            Forbidden(
              message="Arbitrary: \{expected} has no generator; add one with with_arbitrary",
            ),
          )
      }
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema backed by the type's own `ToJson` / `FromJson` implementations (for example derived
/// ones). Decode failures keep core's `JsonDecodeError` text, including its path.
pub fn[A : ToJson + @json.FromJson] Schema::from_json_traits(
  expected~ : String = "value",
  json_schema? : Json,
  arbitrary? : (@Concurrent.SimRng, Int32) -> A,
) -> Schema[A] {
  Schema::declare_(
    decode=j => @json.from_json(j),
    encode=a => ToJson::to_json(a),
    expected~,
    json_schema?,
    arbitrary?,
  )
}

///|
/// Replace the sample generator used by `generate` / `sample` and by the `@Testing.Gen` bridge.
pub fn[A] Schema::with_arbitrary(
  self : Schema[A],
  arbitrary : (@Concurrent.SimRng, Int32) -> A,
) -> Schema[A] {
  { ..self, arb0: g => arbitrary(g.rng, g.size), }
}

// ---------------------------------------------------------------- annotations and checks

///|
/// Attach annotations. `examples` and `default` are stored encoded and exported to JSON Schema
/// (values that fail to encode are skipped); `identifier` names the schema in messages and in
/// `$defs`; `message` replaces the wrong-type message; `expected` replaces the description used
/// in `Expected ..., got ...` messages.
pub fn[A] Schema::annotate(
  self : Schema[A],
  title? : String,
  description? : String,
  identifier? : String,
  documentation? : String,
  examples? : ArrayView[A],
  default? : A,
  message? : String,
  expected? : String,
) -> Schema[A] {
  let old = self.node.ann
  let ctx = Ctx::make(First, Ignore, false)
  fn pick(new : String?, prev : String?) -> String? {
    match new {
      Some(_) => new
      None => prev
    }
  }

  let encoded_examples = match examples {
    None => old.examples
    Some(xs) => {
      let out = []
      for x in xs {
        try self.enc(x, ctx) catch {
          _ => ()
        } noraise {
          j => out.push(j)
        }
      }
      out
    }
  }
  let encoded_default = match default {
    None => old.default
    Some(d) => Some(self.enc(d, ctx)) catch { _ => old.default }
  }
  let ann : Annotations = {
    title: pick(title, old.title),
    description: pick(description, old.description),
    identifier: pick(identifier, old.identifier),
    documentation: pick(documentation, old.documentation),
    examples: encoded_examples,
    default: encoded_default,
    message: pick(message, old.message),
  }
  {
    ..self,
    node: { ..self.node, ann, expected: pick(expected, self.node.expected), },
  }
}

///|
/// The annotations currently attached to this schema (Effect `resolveAnnotations`).
#alias(resolve_annotations)
pub fn[A] Schema::annotations(self : Schema[A]) -> Annotations {
  self.node.ann
}

///|
/// Short description of what this schema expects, as used in `Expected ..., got ...` messages.
pub fn[A] Schema::expected(self : Schema[A]) -> String {
  self.node.describe()
}

///|
/// Add a check. Checks run after decoding and before encoding; with `errors=All` every failing
/// check of the schema is reported unless one of them was marked with `Check::abort`.
pub fn[A] Schema::check(self : Schema[A], check : Check[A]) -> Schema[A] {
  let node = if self.node.transformed {
    self.node
  } else {
    { ..self.node, checks: [..self.node.checks, ..check.metas], }
  }
  { ..self, node, checks: [..self.checks, check], }
}

///|
/// Add a custom predicate check (shortcut for `check(make_filter(...))`).
pub fn[A] Schema::filter(
  self : Schema[A],
  predicate : (A) -> Bool,
  expected~ : String = "<filter>",
  message? : String,
) -> Schema[A] {
  self.check(make_filter(predicate, expected~, message?))
}

// ---------------------------------------------------------------- transformations

///|
/// Change the decoded type with two total functions (Effect `decodeTo` with
/// `SchemaTransformation.transform`).
pub fn[A, B] Schema::transform(
  self : Schema[A],
  decode~ : (A) -> B,
  encode~ : (B) -> A,
) -> Schema[B] {
  self.transform_or_fail(decode=a => decode(a), encode=b => encode(b))
}

///|
/// Change the decoded type with two functions that may fail (Effect `decodeTo` with
/// `SchemaTransformation.transformOrFail`). A raised `SchemaError` keeps its issue; any other
/// error becomes an `InvalidValue` carrying its text. Failures are reported as `Encoding` issues.
pub fn[A, B] Schema::transform_or_fail(
  self : Schema[A],
  decode~ : (A) -> B raise,
  encode~ : (B) -> A raise,
) -> Schema[B] {
  {
    node: { ..self.node, transformed: true, },
    dec0: (j, ctx) => {
      let a = self.dec(j, ctx)
      decode(a) catch {
        e =>
          raise SchemaError(
            Encoding(actual=Some(j), issue=error_to_issue(e, Some(j))),
          )
      }
    },
    enc0: (b, ctx) => {
      let a = encode(b) catch {
        e =>
          raise SchemaError(
            Encoding(actual=None, issue=error_to_issue(e, None)),
          )
      }
      self.enc(a, ctx)
    },
    val0: (_, _) => (),
    arb0: g => {
      for _ in 0..<200 {
        let a = self.arb(g.child())
        try decode(a) catch {
          _ => ()
        } noraise {
          b => return b
        }
      }
      raise SchemaError(
        Forbidden(
          message="Arbitrary: the decoding transformation rejected 200 generated values",
        ),
      )
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Narrow `A` to a more specific type `B` (Effect `refine` / `brand`, typically a newtype):
/// `narrow` returns `None` to reject a value and `widen` converts back.
pub fn[A, B] Schema::refine(
  self : Schema[A],
  narrow : (A) -> B?,
  widen : (B) -> A,
  expected~ : String = "<refinement>",
) -> Schema[B] {
  let ctx = Ctx::make(First, Ignore, false)
  let out : Schema[B] = self.transform_or_fail(
    decode=a => {
      match narrow(a) {
        Some(b) => b
        None => {
          let actual : Json? = Some(self.enc(a, ctx)) catch { _ => None }
          raise SchemaError(
            Filter(actual~, expected~, issue=InvalidValue(actual~, message="")),
          )
        }
      }
    },
    encode=b => widen(b),
  )
  out
}

///|
/// View a schema for one enum case's payload `B` as a schema for the whole enum `A`, for use as
/// a `union` member: `inject` wraps a decoded payload and `project` returns `None` for values of
/// other cases, which makes encoding and validation skip this member.
pub fn[A, B] Schema::variant(
  self : Schema[B],
  inject : (B) -> A,
  project : (A) -> B?,
) -> Schema[A] {
  let expected = self.node.describe()
  fn pick(a : A) -> B raise SchemaError {
    match project(a) {
      Some(b) => b
      None => raise SchemaError(InvalidType(expected~, actual=None))
    }
  }

  {
    node: { ..self.node, transformed: true, },
    dec0: (j, ctx) => inject(self.dec(j, ctx)),
    enc0: (a, ctx) => self.enc(pick(a), ctx),
    val0: (a, ctx) => self.val(pick(a), ctx),
    arb0: g => inject(self.arb(g)),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Defer building a schema until it is first used, which makes recursive schemas possible
/// (Effect `Schema.suspend`). `identifier` names the definition in JSON Schema `$defs`.
pub fn[A] Schema::suspend(
  thunk : () -> Schema[A],
  identifier? : String,
) -> Schema[A] {
  let cache : Ref[Schema[A]?] = { val: None, }
  fn force() -> Schema[A] {
    match cache.val {
      Some(s) => s
      None => {
        let s = thunk()
        cache.val = Some(s)
        s
      }
    }
  }

  let cell : SuspendCell = { thunk: () => force().node, cached: None, }
  {
    node: {
      ..Node::make(ASuspend(cell)),
      ann: { ..Annotations::empty(), identifier, },
    },
    dec0: (j, ctx) => ctx.recurse(Some(j), () => force().dec(j, ctx)),
    enc0: (a, ctx) => ctx.recurse(None, () => force().enc(a, ctx)),
    val0: (a, ctx) => ctx.recurse(None, () => force().val(a, ctx)),
    arb0: g => force().arb(g.smaller()),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}
