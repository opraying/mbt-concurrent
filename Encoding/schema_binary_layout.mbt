/// - **Overlay**: pure — SchemaBinary layout model: the binary AST built from
/// JSON Schema documents or builders, Effect's layout compiler (struct field
/// ids, union positions and sentinels, array runs) and the layout fingerprint.

///|
/// A node of the binary layout AST that `SchemaBinary` compiles into Effect's
/// wire layout. Build one from a `@Schema.Schema` (`BinaryLayout::from_schema`),
/// from a JSON Schema document, or with the builders below.
pub struct BinaryLayout {
  priv id : Int32
  priv kind : AstKind
  priv mut compiled : CompiledLayout?
}

///|
/// One property of a `BinaryLayout::struct_` layout.
pub struct BinaryField {
  priv name : String
  priv layout : BinaryLayout
  priv optional : Bool
  priv field_id : Int64?
}

///|
priv enum BLit {
  LStr(String)
  LNum(Double)
  LBool(Bool)
}

///|
priv struct AProp {
  name : String
  ty : BinaryLayout
  optional : Bool
  field_id : Int64?
}

///|
priv enum AstKind {
  AString
  ANumber
  AInt
  ABool
  ANull
  AUndefined
  ABigInt
  ABytes
  AJson
  ANever
  AFixed(Int32)
  ALiteral(BLit)
  AStruct(Array[AProp], BinaryLayout?)
  AArray(Array[(BinaryLayout, Bool)], Array[BinaryLayout])
  AUnion(Array[BinaryLayout])
  AExit(BinaryLayout, BinaryLayout, BinaryLayout)
  ASuspend(Ref[BinaryLayout?])
}

///|
let binary_layout_next_id : Ref[Int32] = { val: 0, }

///|
fn BinaryLayout::mk(kind : AstKind) -> BinaryLayout {
  binary_layout_next_id.val += 1
  { id: binary_layout_next_id.val, kind, compiled: None, }
}

///|
/// Layout of a UTF-8 string (Effect `Schema.String`).
pub fn BinaryLayout::string() -> BinaryLayout {
  BinaryLayout::mk(AString)
}

///|
/// Layout of a JavaScript number: varint, scaled decimal or f64 (Effect
/// `Schema.Number`). Non-finite values are the strings `"NaN"`,
/// `"Infinity"` and `"-Infinity"` on the JSON side.
pub fn BinaryLayout::number() -> BinaryLayout {
  BinaryLayout::mk(ANumber)
}

///|
/// Layout of a safe integer written as a sign-magnitude varint (Effect
/// `Schema.Int`).
pub fn BinaryLayout::int() -> BinaryLayout {
  BinaryLayout::mk(AInt)
}

///|
/// Layout of a boolean (Effect `Schema.Boolean`).
pub fn BinaryLayout::boolean() -> BinaryLayout {
  BinaryLayout::mk(ABool)
}

///|
/// Layout of `null` (Effect `Schema.Null`).
pub fn BinaryLayout::null() -> BinaryLayout {
  BinaryLayout::mk(ANull)
}

///|
/// Layout of `undefined` / `void` (Effect `Schema.Undefined` and
/// `Schema.Void`); JSON `null` on our side.
pub fn BinaryLayout::undefined() -> BinaryLayout {
  BinaryLayout::mk(AUndefined)
}

///|
/// Layout of an arbitrary-precision integer as a zigzag varint (Effect
/// `Schema.BigInt`); decimal strings on the JSON side.
pub fn BinaryLayout::bigint() -> BinaryLayout {
  BinaryLayout::mk(ABigInt)
}

///|
/// Layout of raw bytes (Effect `Schema.Uint8Array`); standard base64 strings
/// on the JSON side.
pub fn BinaryLayout::bytes() -> BinaryLayout {
  BinaryLayout::mk(ABytes)
}

///|
/// Layout of any JSON value, written as its `JSON.stringify` text (Effect
/// `Schema.Unknown`, `Schema.Json` and `Schema.Defect()`).
pub fn BinaryLayout::json() -> BinaryLayout {
  BinaryLayout::mk(AJson)
}

///|
/// Layout with no values (Effect `Schema.Never`).
pub fn BinaryLayout::never() -> BinaryLayout {
  BinaryLayout::mk(ANever)
}

///|
/// Layout of a 32-bit signed integer, 4 bytes little-endian (Effect
/// `SchemaBinary.int32`).
pub fn BinaryLayout::int32() -> BinaryLayout {
  BinaryLayout::mk(AFixed(0))
}

///|
/// Layout of a 32-bit unsigned integer, 4 bytes little-endian (Effect
/// `SchemaBinary.uint32`).
pub fn BinaryLayout::uint32() -> BinaryLayout {
  BinaryLayout::mk(AFixed(1))
}

///|
/// Layout of a 64-bit signed integer, 8 bytes little-endian (Effect
/// `SchemaBinary.int64`); decimal strings on the JSON side.
pub fn BinaryLayout::int64() -> BinaryLayout {
  BinaryLayout::mk(AFixed(2))
}

///|
/// Layout of a 64-bit unsigned integer, 8 bytes little-endian (Effect
/// `SchemaBinary.uint64`); decimal strings on the JSON side.
pub fn BinaryLayout::uint64() -> BinaryLayout {
  BinaryLayout::mk(AFixed(3))
}

///|
/// Layout of one literal (Effect `Schema.Literal`): a string, number or
/// boolean JSON value. `null` gives `BinaryLayout::null()`.
pub fn BinaryLayout::literal(value : Json) -> BinaryLayout {
  match value {
    String(s) => BinaryLayout::mk(ALiteral(LStr(s)))
    Number(n, ..) => BinaryLayout::mk(ALiteral(LNum(n)))
    True => BinaryLayout::mk(ALiteral(LBool(true)))
    False => BinaryLayout::mk(ALiteral(LBool(false)))
    Null => BinaryLayout::mk(ANull)
    _ => BinaryLayout::mk(AJson)
  }
}

///|
/// Union of literals (Effect `Schema.Literals`).
pub fn BinaryLayout::literals(values : ArrayView[Json]) -> BinaryLayout {
  let ms : Array[BinaryLayout] = []
  for v in values {
    ms.push(BinaryLayout::literal(v))
  }
  BinaryLayout::union(ms)
}

///|
/// A required struct property.
pub fn BinaryField::required(
  name : String,
  layout : BinaryLayout,
  field_id? : Int64,
) -> BinaryField {
  { name, layout, optional: false, field_id, }
}

///|
/// An optional struct property (Effect `Schema.optionalKey`: the key may be
/// absent).
pub fn BinaryField::optional(
  name : String,
  layout : BinaryLayout,
  field_id? : Int64,
) -> BinaryField {
  { name, layout, optional: true, field_id, }
}

///|
/// Struct layout (Effect `Schema.Struct`), with an optional index signature
/// whose keys are any string (Effect `Schema.StructWithRest` / `Record`).
pub fn BinaryLayout::struct_(
  fields : ArrayView[BinaryField],
  rest? : BinaryLayout,
) -> BinaryLayout {
  let props : Array[AProp] = []
  for f in fields {
    props.push({
      name: f.name,
      ty: f.layout,
      optional: f.optional,
      field_id: f.field_id,
    })
  }
  BinaryLayout::mk(AStruct(props, rest))
}

///|
/// Record layout with string keys (Effect `Schema.Record(Schema.String, value)`).
pub fn BinaryLayout::record(value : BinaryLayout) -> BinaryLayout {
  BinaryLayout::mk(AStruct([], Some(value)))
}

///|
/// Array layout (Effect `Schema.Array`).
pub fn BinaryLayout::array(item : BinaryLayout) -> BinaryLayout {
  BinaryLayout::mk(AArray([], [item]))
}

///|
/// Non-empty array layout (Effect `Schema.NonEmptyArray`).
pub fn BinaryLayout::non_empty_array(item : BinaryLayout) -> BinaryLayout {
  BinaryLayout::mk(AArray([(item, false)], [item]))
}

///|
/// Tuple layout (Effect `Schema.Tuple`); elements from `optional_from` on are
/// optional (Effect `Schema.optionalKey` elements).
pub fn BinaryLayout::tuple(
  elements : ArrayView[BinaryLayout],
  optional_from? : Int32,
  rest? : BinaryLayout,
) -> BinaryLayout {
  let cut = optional_from.unwrap_or(elements.length())
  let els : Array[(BinaryLayout, Bool)] = []
  for i, e in elements {
    els.push((e, i >= cut))
  }
  BinaryLayout::mk(
    AArray(
      els,
      match rest {
        Some(r) => [r]
        None => []
      },
    ),
  )
}

///|
/// Union layout (Effect `Schema.Union`).
pub fn BinaryLayout::union(members : ArrayView[BinaryLayout]) -> BinaryLayout {
  BinaryLayout::mk(AUnion(members.to_owned()))
}

///|
/// Union of `self` and `null` (Effect `Schema.NullOr`).
pub fn BinaryLayout::nullable(self : BinaryLayout) -> BinaryLayout {
  BinaryLayout::union([self, BinaryLayout::null()])
}

///|
/// Exit layout (Effect `Schema.Exit(success, failure, defect)`). Its JSON side
/// is Effect's encoded exit: `{"_tag":"Success","value":..}` or
/// `{"_tag":"Failure","cause":[{"_tag":"Fail","error":..} |
/// {"_tag":"Die","defect":..} | {"_tag":"Interrupt","fiberId":n|null}]}`.
pub fn BinaryLayout::exit(
  success~ : BinaryLayout,
  failure~ : BinaryLayout,
  defect? : BinaryLayout,
) -> BinaryLayout {
  BinaryLayout::mk(
    AExit(success, failure, defect.unwrap_or(BinaryLayout::json())),
  )
}

///|
/// Derive a layout from a `@Schema.Schema[A]` through its JSON Schema document.
/// A `void` schema gives `BinaryLayout::undefined()`.
pub fn[A] BinaryLayout::from_schema(schema : @Schema.Schema[A]) -> BinaryLayout {
  if schema.is_void() {
    return BinaryLayout::undefined()
  }
  BinaryLayout::from_json_schema(schema.to_json_schema_document())
}

///|
/// Derive a layout from a JSON Schema document (as produced by
/// `@Schema.Schema::to_json_schema_document`). Recognised keywords: `type`,
/// `enum`, `const`, `properties`, `required`, `additionalProperties`,
/// `items`, `prefixItems`, `minItems`, `anyOf`, `oneOf`, `$ref`, `format:
/// "bigint"`, and the SchemaBinary markers `x-effect-binary` (`"i32"`,
/// `"u32"`, `"i64"`, `"u64"`, `"bytes"`) and `x-effect-binary-field-id`.
/// Anything else is a JSON leaf.
pub fn BinaryLayout::from_json_schema(
  document : @Schema.JsonSchemaDocument,
) -> BinaryLayout {
  let ctx : JsonAstCtx = {
    defs: document.definitions,
    memo: Map([]),
    done_refs: Map([]),
    pending_refs: Map([]),
  }
  ctx.convert(document.schema)
}

///|
priv struct JsonAstCtx {
  defs : Map[String, Json]
  memo : Map[String, BinaryLayout]
  done_refs : Map[String, BinaryLayout]
  pending_refs : Map[String, BinaryLayout?]
}

///|
fn json_lit(v : Json) -> BinaryLayout {
  BinaryLayout::literal(v)
}

///|
fn JsonAstCtx::convert(self : JsonAstCtx, j : Json) -> BinaryLayout {
  let key = j.stringify()
  if self.memo.get(key) is Some(hit) {
    return hit
  }
  let out = self.convert_node(j)
  self.memo[key] = out
  out
}

///|
fn non_finite_number_enum(j : Json) -> Bool {
  guard j is Object(m) else { return false }
  guard m.get("type") is Some(String("string")) else { return false }
  guard m.get("enum") is Some(Array(vs)) && vs.length() > 0 else {
    return false
  }
  vs.iter().all(v => v is String("NaN" | "Infinity" | "-Infinity"))
}

///|
fn is_number_type(j : Json) -> Bool {
  guard j is Object(m) else { return false }
  m.get("type") is Some(String("number"))
}

///|
fn JsonAstCtx::convert_ref(self : JsonAstCtx, r : String) -> BinaryLayout {
  let name = if r.has_prefix("#/$defs/") {
    r.unsafe_substring(start=8, end=r.length())
  } else if r.has_prefix("#/definitions/") {
    r.unsafe_substring(start=14, end=r.length())
  } else {
    return BinaryLayout::json()
  }
  if self.done_refs.get(name) is Some(done) {
    return done
  }
  if self.pending_refs.get(name) is Some(pending) {
    match pending {
      Some(s) => return s
      None => {
        let s = BinaryLayout::mk(ASuspend({ val: None, }))
        self.pending_refs[name] = Some(s)
        return s
      }
    }
  }
  guard self.defs.get(name) is Some(def) else { return BinaryLayout::json() }
  self.pending_refs[name] = None
  let target = self.convert(def)
  if self.pending_refs.get(name) is Some(Some(s)) {
    if s.kind is ASuspend(cell) {
      cell.val = Some(target)
    }
  }
  self.pending_refs.remove(name)
  self.done_refs[name] = target
  target
}

///|
fn JsonAstCtx::convert_node(self : JsonAstCtx, j : Json) -> BinaryLayout {
  let m = match j {
    True => return BinaryLayout::json()
    False => return BinaryLayout::never()
    Object(m) => m
    _ => return BinaryLayout::json()
  }
  if m.get("$ref") is Some(String(r)) {
    return self.convert_ref(r)
  }
  match m.get("x-effect-binary") {
    Some(String("i32")) => return BinaryLayout::int32()
    Some(String("u32")) => return BinaryLayout::uint32()
    Some(String("i64")) => return BinaryLayout::int64()
    Some(String("u64")) => return BinaryLayout::uint64()
    Some(String("bytes")) => return BinaryLayout::bytes()
    _ => ()
  }
  let members = match m.get("anyOf") {
    Some(Array(xs)) => Some(xs)
    _ =>
      match m.get("oneOf") {
        Some(Array(xs)) => Some(xs)
        _ => None
      }
  }
  if members is Some(xs) {
    if xs.length() == 2 &&
      is_number_type(xs[0]) &&
      non_finite_number_enum(xs[1]) {
      return BinaryLayout::number()
    }
    let ms : Array[BinaryLayout] = []
    for x in xs {
      ms.push(self.convert(x))
    }
    return BinaryLayout::union(ms)
  }
  if m.get("enum") is Some(Array(vs)) {
    if vs.length() == 1 {
      return json_lit(vs[0])
    }
    let ms : Array[BinaryLayout] = []
    for v in vs {
      ms.push(json_lit(v))
    }
    return BinaryLayout::union(ms)
  }
  if m.get("const") is Some(v) {
    return json_lit(v)
  }
  match m.get("type") {
    Some(String(t)) => self.convert_typed(t, m)
    Some(Array(ts)) => {
      let ms : Array[BinaryLayout] = []
      for t in ts {
        ms.push(
          match t {
            String(t) => self.convert_typed(t, m)
            _ => BinaryLayout::json()
          },
        )
      }
      BinaryLayout::union(ms)
    }
    _ =>
      if m.contains("properties") {
        self.convert_typed("object", m)
      } else {
        BinaryLayout::json()
      }
  }
}

///|
fn JsonAstCtx::convert_typed(
  self : JsonAstCtx,
  t : String,
  m : Map[String, Json],
) -> BinaryLayout {
  match t {
    "string" =>
      if m.get("format") is Some(String("bigint")) {
        BinaryLayout::bigint()
      } else {
        BinaryLayout::string()
      }
    "number" => BinaryLayout::number()
    "integer" => BinaryLayout::int()
    "boolean" => BinaryLayout::boolean()
    "null" => BinaryLayout::null()
    "object" => {
      let rest = match m.get("additionalProperties") {
        Some(Object(_) as s) => Some(self.convert(s))
        _ => None
      }
      guard m.get("properties") is Some(Object(props)) else {
        return match rest {
          Some(r) => BinaryLayout::mk(AStruct([], Some(r)))
          None => BinaryLayout::json()
        }
      }
      let required : Map[String, Bool] = Map([])
      if m.get("required") is Some(Array(rs)) {
        for r in rs {
          if r is String(r) {
            required[r] = true
          }
        }
      }
      let fields : Array[AProp] = []
      for name, schema in props {
        let mut field_id : Int64? = None
        let mut schema = schema
        if schema is Object(pm) {
          if pm.get("x-effect-binary-field-id") is Some(Number(id, ..)) {
            let copy : Map[String, Json] = Map([])
            for k, v in pm {
              if k != "x-effect-binary-field-id" {
                copy[k] = v
              }
            }
            field_id = Some(id.to_int64())
            schema = Json::object(copy)
          }
        }
        fields.push({
          name,
          ty: self.convert(schema),
          optional: !required.contains(name),
          field_id,
        })
      }
      BinaryLayout::mk(AStruct(fields, rest))
    }
    "array" => {
      let min_items = match m.get("minItems") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      let elements : Array[(BinaryLayout, Bool)] = []
      let has_prefix = if m.get("prefixItems") is Some(Array(ps)) {
        for i, p in ps {
          elements.push((self.convert(p), i >= min_items))
        }
        true
      } else {
        false
      }
      let rest = match m.get("items") {
        Some(False) => []
        Some(s) => [self.convert(s)]
        None => if has_prefix { [] } else { [BinaryLayout::json()] }
      }
      BinaryLayout::mk(AArray(elements, rest))
    }
    _ => BinaryLayout::json()
  }
}

// ---------------------------------------------------------------------------
// Compiled layouts
// ---------------------------------------------------------------------------

///|
#derive(Eq)
priv enum LeafKind {
  KBool
  KNull
  KUndefined
  KNumber
  KInt
  KString
  KBytes
  KBigInt
  KI32
  KU32
  KI64
  KU64
  KJson
}

///|
priv struct Layout {
  lid : Int32
  mut node : LNode
}

///|
priv enum LNode {
  Pending
  Leaf(LeafKind, Int32)
  Lit(Layout, Array[BLit])
  Never
  Struct(SL)
  Arr(AL)
  Union(UL)
  ExitL(Layout, Layout, Layout)
}

///|
priv struct SField {
  name : String
  id : UInt32
  mut index : Int32
  optional : Bool
  mut layout : Layout
  mut wire_mask : Int32
  mut inline : Bool
}

///|
priv struct SExtra {
  mut layout : Layout
  mut wire_mask : Int32
}

///|
priv struct SL {
  fields : Array[SField]
  by_id : Map[UInt32, SField]
  extra : SExtra?
  names : Map[String, Bool]
  mut optional_count : Int32
}

///|
priv struct ASlot {
  optional : Bool
  layout : Layout
}

///|
priv struct AL {
  elements : Array[ASlot]
  rest : Array[Layout]
  has_count : Bool
  min_count : Int32
  mut uniform : Layout?
}

///|
priv enum SKey {
  KName(String)
  KIndex(Int32)
}

///|
priv struct Variant {
  tag : UInt32
  sentinels : Array[(SKey, BLit)]
  tuple : Bool
  payload : Layout
  mut position : Int32
}

///|
priv struct UMember {
  kind : Int32
  layout : Layout
  mut position : Int32
}

///|
priv struct UL {
  variants : Array[Variant]
  by_tag : Map[UInt32, Variant]
  mut discriminator : (String, Array[(BLit, Variant)])?
  others : Array[UMember]
  by_kind : Map[Int32, Layout]
  by_pos : Array[(Variant?, Layout)]
  expected : String
}

///|
priv struct CompiledLayout {
  root : Layout
  fingerprint : Bytes
}

///|
priv struct Compiler {
  memo : Map[Int32, Layout]
  mut next_lid : Int32
  mut string_slots : Int32
}

///|
fn sb_compile_error(msg : String) -> EncodingError {
  EncodingError::encode(module_name="SchemaBinary", "Binary layout: " + msg)
}

///|
fn Compiler::new_layout(self : Compiler, node : LNode) -> Layout {
  self.next_lid += 1
  { lid: self.next_lid, node, }
}

///|
fn Compiler::leaf(self : Compiler, kind : LeafKind) -> Layout {
  let slot = if kind == KString {
    let s = self.string_slots
    self.string_slots += 1
    s
  } else {
    0
  }
  self.new_layout(Leaf(kind, slot))
}

///|
fn lit_leaf_kind(v : BLit) -> LeafKind {
  match v {
    LStr(_) => KString
    LNum(_) => KNumber
    LBool(_) => KBool
  }
}

///|
/// Effect's `astKind` union-mem kind code.
fn ast_kind(ast : BinaryLayout) -> Int32 raise EncodingError {
  match ast.kind {
    AString => 5
    ABool => 1
    ANull => 2
    AUndefined => 3
    ANumber | AInt | AFixed(0) | AFixed(1) => 4
    ABigInt | AFixed(_) => 7
    ALiteral(LStr(_)) => 5
    ALiteral(LNum(_)) => 4
    ALiteral(LBool(_)) => 1
    AJson => 17
    AStruct(_, _) => 9
    AArray(_, _) => 11
    ABytes => 6
    AExit(_, _, _) => 18
    ASuspend(cell) =>
      match cell.val {
        Some(t) => ast_kind(t)
        None => raise sb_compile_error("unresolved recursive reference")
      }
    ANever | AUnion(_) =>
      raise sb_compile_error("union members are not uniquely identifiable")
  }
}

///|
fn resolve_suspend(ast : BinaryLayout) -> BinaryLayout {
  let mut a = ast
  while a.kind is ASuspend(cell) {
    match cell.val {
      Some(t) => a = t
      None => break
    }
  }
  a
}

///|
fn blit_same(a : BLit, b : BLit) -> Bool {
  match (a, b) {
    (LStr(x), LStr(y)) => x == y
    (LNum(x), LNum(y)) => x == y
    (LBool(x), LBool(y)) => x == y
    _ => false
  }
}

///|
fn compile_layout(root : BinaryLayout) -> CompiledLayout raise EncodingError {
  match root.compiled {
    Some(c) => return c
    None => ()
  }
  let c : Compiler = { memo: Map([]), next_lid: 0, string_slots: 0, }
  let layout = c.compile(root)
  let fp = layout_fingerprint(layout)
  let out = { root: layout, fingerprint: fp, }
  root.compiled = Some(out)
  out
}

///|
fn Compiler::compile(
  self : Compiler,
  ast : BinaryLayout,
) -> Layout raise EncodingError {
  if self.memo.get(ast.id) is Some(hit) {
    return hit
  }
  let layout = self.go(ast)
  self.memo[ast.id] = layout
  layout
}

///|
fn Compiler::go(
  self : Compiler,
  ast : BinaryLayout,
) -> Layout raise EncodingError {
  match ast.kind {
    AString => self.leaf(KString)
    ANumber => self.leaf(KNumber)
    AInt => self.leaf(KInt)
    ABool => self.leaf(KBool)
    ANull => self.leaf(KNull)
    AUndefined => self.leaf(KUndefined)
    ABigInt => self.leaf(KBigInt)
    ABytes => self.leaf(KBytes)
    AJson => self.leaf(KJson)
    AFixed(0) => self.leaf(KI32)
    AFixed(1) => self.leaf(KU32)
    AFixed(2) => self.leaf(KI64)
    AFixed(_) => self.leaf(KU64)
    ANever => self.new_layout(Never)
    ALiteral(v) => {
      let leaf = self.leaf(lit_leaf_kind(v))
      self.new_layout(Lit(leaf, [v]))
    }
    ASuspend(cell) =>
      match cell.val {
        Some(t) => {
          let layout = self.compile(t)
          self.memo[ast.id] = layout
          layout
        }
        None => raise sb_compile_error("unresolved recursive reference")
      }
    AExit(v, e, d) => {
      let layout = self.new_layout(Pending)
      self.memo[ast.id] = layout
      let vl = self.compile(v)
      let el = self.compile(e)
      let dl = self.compile(d)
      layout.node = ExitL(vl, el, dl)
      layout
    }
    AStruct(props, rest) => self.compile_struct(ast, props, rest)
    AArray(elements, rest) => self.compile_array(ast, elements, rest)
    AUnion(members) => self.compile_union(ast, flatten_members(members))
  }
}

///|
fn flatten_members(members : Array[BinaryLayout]) -> Array[BinaryLayout] {
  let out : Array[BinaryLayout] = []
  let seen : Map[Int32, Bool] = Map([])
  fn go(ast : BinaryLayout) {
    let resolved = resolve_suspend(ast)
    if seen.contains(resolved.id) {
      return
    }
    seen[resolved.id] = true
    match resolved.kind {
      ANever => ()
      AUnion(ms) =>
        for m in ms {
          go(m)
        }
      _ => out.push(resolved)
    }
  }
  for m in members {
    go(m)
  }
  out
}

///|
fn utf8_of(s : String) -> Bytes {
  let w = BWriter::new()
  w.string(s)
  w.to_bytes()
}

///|
fn fnv32(bytes : Bytes) -> UInt32 {
  let mut hash = 0x811C9DC5U
  for b in bytes {
    hash = (hash ^ b.to_uint()) * 0x01000193U
  }
  hash
}

///|
fn fnv64(bytes : Array[Byte]) -> UInt64 {
  let mut hash = 14695981039346656037UL
  for b in bytes {
    hash = (hash ^ b.to_uint64()) * 1099511628211UL
  }
  hash
}

///|
fn Compiler::compile_struct(
  self : Compiler,
  ast : BinaryLayout,
  props : Array[AProp],
  rest : BinaryLayout?,
) -> Layout raise EncodingError {
  let fields : Array[SField] = []
  let id_names : Map[UInt32, Array[String]] = Map([])
  let placeholder = self.new_layout(Pending)
  for p in props {
    let name_bytes = utf8_of(p.name)
    let id = match p.field_id {
      Some(explicit) => {
        if explicit < 0L || explicit > 0xFFFFFFFFL {
          raise sb_compile_error("illegal field id for \{p.name}")
        }
        explicit.to_uint()
      }
      None => fnv32(name_bytes)
    }
    match id_names.get(id) {
      Some(names) => names.push(p.name)
      None => id_names[id] = [p.name]
    }
    fields.push({
      name: p.name,
      id,
      index: 0,
      optional: p.optional,
      layout: placeholder,
      wire_mask: 0,
      inline: false,
    })
  }
  for id, names in id_names {
    if id == 0U || names.length() > 1 {
      raise sb_compile_error("field id collision: \{id} (\{names.join(", ")})")
    }
  }
  let extra : SExtra? = match rest {
    Some(_) => Some({ layout: placeholder, wire_mask: 0, })
    None => None
  }
  let names : Map[String, Bool] = Map([])
  for f in fields {
    names[f.name] = true
  }
  let sl : SL = { fields, by_id: Map([]), extra, names, optional_count: 0, }
  let layout = self.new_layout(Struct(sl))
  self.memo[ast.id] = layout
  for i, field in fields {
    field.layout = self.compile(props[i].ty)
    field.wire_mask = field_wire_mask(field.layout)
    field.inline = is_inline_slot(field.layout)
    if field.optional {
      sl.optional_count += 1
    }
    sl.by_id[field.id] = field
  }
  stable_sort(fields, (a, b) => a.id.compare(b.id))
  for i, f in fields {
    f.index = i
  }
  match (extra, rest) {
    (Some(e), Some(r)) => {
      e.layout = self.compile(r)
      e.wire_mask = field_wire_mask(e.layout)
    }
    _ => ()
  }
  layout
}

///|
fn[T] stable_sort(arr : Array[T], cmp : (T, T) -> Int32) -> Unit {
  // insertion sort: stable, and the arrays sorted here are small
  for i in 1..<arr.length() {
    let x = arr[i]
    let mut j = i - 1
    while j >= 0 && cmp(arr[j], x) > 0 {
      arr[j + 1] = arr[j]
      j -= 1
    }
    arr[j + 1] = x
  }
}

///|
fn Compiler::compile_array(
  self : Compiler,
  ast : BinaryLayout,
  elements : Array[(BinaryLayout, Bool)],
  rest : Array[BinaryLayout],
) -> Layout raise EncodingError {
  let has_count = rest.length() > 0 || elements.iter().any(e => e.1)
  let required = elements.iter().filter(e => !e.1).count()
  let tail_len = if rest.length() > 1 { rest.length() - 1 } else { 0 }
  let al : AL = {
    elements: [],
    rest: [],
    has_count,
    min_count: required + tail_len,
    uniform: None,
  }
  let layout = self.new_layout(Arr(al))
  self.memo[ast.id] = layout
  for e in elements {
    al.elements.push({ optional: e.1, layout: self.compile(e.0), })
  }
  for r in rest {
    al.rest.push(self.compile(r))
  }
  if al.elements.length() == 0 && al.rest.length() == 1 {
    al.uniform = Some(al.rest[0])
  }
  layout
}

///|
fn collect_sentinels(ast : BinaryLayout) -> Array[(SKey, BLit)] {
  match ast.kind {
    AStruct(props, _) => {
      let out = []
      for p in props {
        if !p.optional && p.ty.kind is ALiteral(v) {
          out.push((KName(p.name), v))
        }
      }
      out
    }
    AArray(elements, _) => {
      let out = []
      for i, e in elements {
        if !e.1 && e.0.kind is ALiteral(v) {
          out.push((KIndex(i), v))
        }
      }
      out
    }
    _ => []
  }
}

///|
fn blit_kind_code(v : BLit) -> Byte {
  match v {
    LStr(_) => 1
    LNum(_) => 2
    LBool(_) => 3
  }
}

///|
fn js_number_string(n : Double) -> String {
  Json::number(n).stringify()
}

///|
fn blit_text(v : BLit) -> String {
  match v {
    LStr(s) => s
    LNum(n) => js_number_string(n)
    LBool(b) => if b { "true" } else { "false" }
  }
}

///|
fn blit_expected(v : BLit) -> String {
  match v {
    LStr(s) => Json::string(s).stringify()
    other => blit_text(other)
  }
}

///|
/// Effect Union.getExpected / leaf getExpected, in AST declaration order.
fn ast_expected(ast : BinaryLayout) -> String {
  match resolve_suspend(ast).kind {
    AString => "string"
    ANumber | AInt | AFixed(0) | AFixed(1) => "number"
    ABool => "boolean"
    ANull => "null"
    AUndefined => "undefined"
    ABigInt | AFixed(_) => "bigint"
    ABytes => "Uint8Array"
    AJson => "unknown"
    ANever => "never"
    ALiteral(v) => blit_expected(v)
    AStruct(props, _) => {
      let lits : Array[String] = []
      for p in props {
        if p.ty.kind is ALiteral(v) {
          let opt = if p.optional { "?" } else { "" }
          lits.push(
            "readonly " +
            Json::string(p.name).stringify() +
            opt +
            ": " +
            blit_expected(v),
          )
        }
      }
      if lits.length() > 0 {
        "{ " + lits.join(", ") + ", ... }"
      } else {
        "object"
      }
    }
    AArray(elements, _) => {
      let lits : Array[String] = []
      for e in elements {
        if e.0.kind is ALiteral(v) {
          let opt = if e.1 { "?" } else { "" }
          lits.push(blit_expected(v) + opt)
        }
      }
      if lits.length() > 0 {
        "readonly [ " + lits.join(", ") + ", ... ]"
      } else {
        "array"
      }
    }
    AUnion(ms) => union_ast_expected(ms)
    AExit(_, _, _) => "Exit"
    ASuspend(_) => "unknown"
  }
}

///|
fn union_ast_expected(members : Array[BinaryLayout]) -> String {
  let parts : Array[String] = []
  for m in members {
    let text = ast_expected(m)
    if !parts.contains(text) {
      parts.push(text)
    }
  }
  if parts.length() == 0 {
    "never"
  } else {
    parts.join(" | ")
  }
}

///|
fn push_u32(out : Array[Byte], n : UInt32) -> Unit {
  out.push((n & 0xFFU).to_byte())
  out.push(((n >> 8) & 0xFFU).to_byte())
  out.push(((n >> 16) & 0xFFU).to_byte())
  out.push(((n >> 24) & 0xFFU).to_byte())
}

///|
fn push_u64(out : Array[Byte], n : UInt64) -> Unit {
  for i in 0..<8 {
    out.push(((n >> (i * 8)) & 0xFFUL).to_byte())
  }
}

///|
fn push_uvarint(out : Array[Byte], n : Int32) -> Unit {
  let mut v = n
  while v > 0x7F {
    out.push(((v & 0x7F) | 0x80).to_byte())
    v = v >> 7
  }
  out.push(v.to_byte())
}

///|
fn push_bytes(out : Array[Byte], b : Bytes) -> Unit {
  for x in b {
    out.push(x)
  }
}

///|
fn bytes_compare(a : Bytes, b : Bytes) -> Int32 {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<n {
    if a[i] != b[i] {
      return a[i].to_int() - b[i].to_int()
    }
  }
  a.length() - b.length()
}

///|
/// JavaScript `<` on strings: UTF-16 code unit order.
fn js_string_compare(a : String, b : String) -> Int32 {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<n {
    let x = a.at(i).to_int()
    let y = b.at(i).to_int()
    if x != y {
      return x - y
    }
  }
  a.length() - b.length()
}

///|
fn sentinel_set_hash(sentinels : Array[(SKey, BLit)]) -> UInt32 {
  let sorted = sentinels.copy()
  stable_sort(sorted, (a, b) => {
    match (a.0, b.0) {
      (KIndex(x), KIndex(y)) => x - y
      (KIndex(_), KName(_)) => -1
      (KName(_), KIndex(_)) => 1
      (KName(x), KName(y)) => bytes_compare(utf8_of(x), utf8_of(y))
    }
  })
  let out : Array[Byte] = []
  for s in sorted {
    let (key_text, numeric) = match s.0 {
      KIndex(i) => (i.to_string(), true)
      KName(n) => (n, false)
    }
    let key_bytes = utf8_of(key_text)
    out.push(if numeric { 0 } else { 1 })
    push_u32(out, key_bytes.length().reinterpret_as_uint())
    push_bytes(out, key_bytes)
    let value_bytes = utf8_of(blit_text(s.1))
    out.push(blit_kind_code(s.1))
    push_u32(out, value_bytes.length().reinterpret_as_uint())
    push_bytes(out, value_bytes)
  }
  fnv32(Bytes::from_array(out))
}

///|
fn match_rank(layout : Layout) -> Int32 {
  match layout.node {
    Leaf(KJson, _) => 2
    Struct(_) => 1
    _ => 0
  }
}

///|
fn find_discriminator(
  variants : Array[Variant],
) -> (String, Array[(BLit, Variant)])? {
  if variants.length() < 2 || variants.iter().any(v => v.tuple) {
    return None
  }
  for candidate in variants[0].sentinels {
    guard candidate.0 is KName(key) else { continue }
    let rows : Array[(BLit, Variant)] = []
    for variant in variants {
      let mut found : BLit? = None
      for s in variant.sentinels {
        if s.0 is KName(k) && k == key {
          found = Some(s.1)
          break
        }
      }
      guard found is Some(lit) else { break }
      if rows.iter().any(r => blit_same(r.0, lit)) {
        break
      }
      if lit is LNum(n) && n.is_nan() {
        break
      }
      rows.push((lit, variant))
    }
    if rows.length() == variants.length() {
      return Some((key, rows))
    }
  }
  None
}

///|
fn Compiler::compile_union(
  self : Compiler,
  ast : BinaryLayout,
  members : Array[BinaryLayout],
) -> Layout raise EncodingError {
  if members.length() == 0 {
    return self.new_layout(Never)
  }
  let variant_members : Array[(BinaryLayout, Array[(SKey, BLit)])] = []
  let row_members : Array[(BinaryLayout, Int32)] = []
  let literal_values : Map[Int32, Array[BLit]] = Map([])
  for mem in members {
    if mem.kind is ALiteral(v) {
      let kind = ast_kind(mem)
      match literal_values.get(kind) {
        None => literal_values[kind] = [v]
        Some(vs) => if !vs.iter().any(x => blit_same(x, v)) { vs.push(v) }
      }
      continue
    }
    if mem.kind is (AStruct(_, _) | AArray(_, _)) {
      let sentinels = collect_sentinels(mem)
      if sentinels.length() > 0 {
        variant_members.push((mem, sentinels))
        continue
      }
    }
    row_members.push((mem, ast_kind(mem)))
  }
  let literal_rows : Map[Int32, Layout] = Map([])
  for kind, values in literal_values {
    let leaf = self.leaf(lit_leaf_kind(values[0]))
    literal_rows[kind] = self.new_layout(Lit(leaf, values))
  }
  if variant_members.length() == 0 &&
    row_members.length() == 0 &&
    literal_rows.length() == 1 {
    for _, row in literal_rows {
      return row
    }
  }
  let kinds : Map[Int32, Bool] = Map([])
  for k, _ in literal_rows {
    kinds[k] = true
  }
  for rm in row_members {
    if kinds.contains(rm.1) {
      raise sb_compile_error("union members are not uniquely identifiable")
    }
    kinds[rm.1] = true
  }
  if variant_members.length() == 0 &&
    literal_rows.length() == 0 &&
    row_members.length() == 1 {
    let layout = self.compile(row_members[0].0)
    self.memo[ast.id] = layout
    return layout
  }
  let tags : Map[UInt32, Bool] = Map([])
  let variant_tags : Array[UInt32] = []
  for vm in variant_members {
    let tag = sentinel_set_hash(vm.1)
    if tags.contains(tag) {
      raise sb_compile_error("sentinel collision: \{tag}")
    }
    tags[tag] = true
    variant_tags.push(tag)
  }
  let ul : UL = {
    variants: [],
    by_tag: Map([]),
    discriminator: None,
    others: [],
    by_kind: Map([]),
    by_pos: [],
    expected: union_ast_expected(members),
  }
  let layout = self.new_layout(Union(ul))
  self.memo[ast.id] = layout
  for v, vm in variant_members {
    let (mem, sentinels) = vm
    let tag = variant_tags[v]
    let full = self.compile(mem)
    let (payload, tuple) = match (mem.kind, full.node) {
      (AStruct(_, _), Struct(sl)) => {
        let sentinel_names : Map[String, Bool] = Map([])
        for s in sentinels {
          if s.0 is KName(n) {
            sentinel_names[n] = true
          }
        }
        let fields = sl.fields.filter(f => !sentinel_names.contains(f.name))
        let by_id : Map[UInt32, SField] = Map([])
        let mut optional_count = 0
        for f in fields {
          by_id[f.id] = f
          if f.optional {
            optional_count += 1
          }
        }
        let payload_sl : SL = {
          fields,
          by_id,
          extra: sl.extra,
          names: sl.names,
          optional_count,
        }
        (self.new_layout(Struct(payload_sl)), false)
      }
      _ => (full, true)
    }
    let row : Variant = { tag, sentinels, tuple, payload, position: 0, }
    ul.variants.push(row)
    ul.by_tag[tag] = row
  }
  for kind, row in literal_rows {
    ul.others.push({ kind, layout: row, position: 0, })
    ul.by_kind[kind] = row
  }
  for rm in row_members {
    let row = self.compile(rm.0)
    ul.others.push({ kind: rm.1, layout: row, position: 0, })
    ul.by_kind[rm.1] = row
  }
  let by_tag_sorted = ul.variants.copy()
  stable_sort(by_tag_sorted, (a, b) => a.tag.compare(b.tag))
  for row in by_tag_sorted {
    row.position = ul.by_pos.length()
    ul.by_pos.push((Some(row), row.payload))
  }
  let by_kind_sorted = ul.others.copy()
  stable_sort(by_kind_sorted, (a, b) => a.kind - b.kind)
  for mem in by_kind_sorted {
    mem.position = ul.by_pos.length()
    ul.by_pos.push((None, mem.layout))
  }
  stable_sort(ul.others, (a, b) => match_rank(a.layout) - match_rank(b.layout))
  ul.discriminator = find_discriminator(ul.variants)
  layout
}

///|
fn is_self_delimiting(layout : Layout) -> Bool {
  match layout.node {
    Lit(leaf, _) => is_self_delimiting(leaf)
    Leaf(KInt, _) => true
    _ => false
  }
}

///|
fn packed_size(layout : Layout) -> Int32? {
  match layout.node {
    Lit(leaf, _) => packed_size(leaf)
    Leaf(KBool, _) => Some(1)
    Leaf(KI32 | KU32, _) => Some(4)
    Leaf(KI64 | KU64, _) => Some(8)
    _ => None
  }
}

///|
fn is_inline_slot(layout : Layout) -> Bool {
  packed_size(layout) is Some(_) ||
  is_self_delimiting(layout) ||
  layout.node is Leaf(KNull | KUndefined, _)
}

///|
fn is_zero_width_slot(layout : Layout) -> Bool {
  match layout.node {
    Lit(leaf, _) => is_zero_width_slot(leaf)
    Leaf(KNull | KUndefined, _) => true
    _ => false
  }
}

///|
const WIRE_SIZED : Int32 = 0

///|
const WIRE_VARINT : Int32 = 1

///|
const WIRE_FIXED64 : Int32 = 2

///|
const WIRE_FALSE : Int32 = 3

///|
const WIRE_TRUE : Int32 = 4

///|
const WIRE_DECIMAL : Int32 = 5

///|
const WIRE_FIXED32 : Int32 = 6

///|
fn field_wire_mask(layout : Layout) -> Int32 {
  match layout.node {
    Lit(leaf, _) => field_wire_mask(leaf)
    Leaf(KBool, _) => (1 << WIRE_FALSE) | (1 << WIRE_TRUE)
    Leaf(KNumber, _) =>
      (1 << WIRE_VARINT) | (1 << WIRE_FIXED64) | (1 << WIRE_DECIMAL)
    Leaf(KInt, _) => 1 << WIRE_VARINT
    Leaf(KI32 | KU32, _) => 1 << WIRE_FIXED32
    _ => 1 << WIRE_SIZED
  }
}

// ---------------------------------------------------------------------------
// Fingerprint
// ---------------------------------------------------------------------------

///|
priv struct FpState {
  cache : Map[Int32, UInt64]
  stack : Array[Int32]
  mut escape : Int32
}

///|
const FP_MAX_ESCAPE : Int32 = 2147483647

///|
fn layout_fingerprint(root : Layout) -> Bytes {
  let st : FpState = { cache: Map([]), stack: [], escape: FP_MAX_ESCAPE, }
  let h = st.go(root)
  let out : Array[Byte] = []
  push_u64(out, h)
  Bytes::from_array(out)
}

///|
fn FpState::go(self : FpState, layout : Layout) -> UInt64 {
  let mut at = -1
  for i = self.stack.length() - 1; i >= 0; i = i - 1 {
    if self.stack[i] == layout.lid {
      at = i
      break
    }
  }
  if at >= 0 {
    if at < self.escape {
      self.escape = at
    }
    let out : Array[Byte] = [0]
    push_uvarint(out, self.stack.length() - at)
    return fnv64(out)
  }
  if self.cache.get(layout.lid) is Some(c) {
    return c
  }
  let me = self.stack.length()
  let outer_escape = self.escape
  self.escape = FP_MAX_ESCAPE
  self.stack.push(layout.lid)
  let hash = fnv64(self.structure(layout))
  let _ = self.stack.pop()
  let closed = self.escape >= me
  if closed {
    self.cache[layout.lid] = hash
  }
  self.escape = if closed {
    outer_escape
  } else if outer_escape < self.escape {
    outer_escape
  } else {
    self.escape
  }
  hash
}

///|
fn leaf_code(kind : LeafKind) -> Byte {
  match kind {
    KBool => 1
    KNull => 2
    KUndefined => 3
    KNumber => 4
    KInt => 5
    KString => 6
    KBytes => 8
    KBigInt => 9
    KJson => 10
    KI32 => 26
    KU32 => 27
    KI64 => 28
    KU64 => 29
  }
}

///|
fn FpState::structure(self : FpState, layout : Layout) -> Array[Byte] {
  let out : Array[Byte] = []
  match layout.node {
    Pending => out.push(16)
    Leaf(kind, _) => out.push(leaf_code(kind))
    Never => out.push(16)
    Lit(leaf, values) => {
      out.push(25)
      for b in self.structure(leaf) {
        out.push(b)
      }
      push_uvarint(out, values.length())
      let sorted = values.map(v => (blit_kind_code(v), blit_text(v)))
      stable_sort(sorted, (a, b) => {
        let c = js_string_compare(a.1, b.1)
        if c != 0 {
          c
        } else {
          a.0.to_int() - b.0.to_int()
        }
      })
      for s in sorted {
        out.push(s.0)
        let bytes = utf8_of(s.1)
        push_uvarint(out, bytes.length())
        push_bytes(out, bytes)
      }
    }
    Struct(sl) => {
      out.push(17)
      push_uvarint(out, sl.fields.length())
      for f in sl.fields {
        push_u32(out, f.id)
        out.push(if f.optional { 1 } else { 0 })
        push_u64(out, self.go(f.layout))
      }
      match sl.extra {
        Some(e) => {
          push_uvarint(out, 1)
          push_u64(out, self.go(e.layout))
        }
        None => push_uvarint(out, 0)
      }
    }
    Arr(al) => {
      out.push(18)
      push_uvarint(out, al.elements.length())
      for s in al.elements {
        out.push(if s.optional { 1 } else { 0 })
        push_u64(out, self.go(s.layout))
      }
      push_uvarint(out, al.rest.length())
      for r in al.rest {
        push_u64(out, self.go(r))
      }
    }
    Union(ul) => {
      out.push(19)
      push_uvarint(out, ul.by_pos.length())
      for p in ul.by_pos {
        match p.0 {
          None => out.push(0)
          Some(v) => {
            out.push(1)
            out.push(if v.tuple { 1 } else { 0 })
            push_u32(out, v.tag)
          }
        }
        push_u64(out, self.go(p.1))
      }
    }
    ExitL(v, e, d) => {
      out.push(22)
      push_u64(out, self.go(v))
      push_u64(out, self.go(e))
      push_u64(out, self.go(d))
    }
  }
  out
}

///|
/// The 8-byte layout fingerprint Effect writes after the `0x21` envelope byte
/// in fingerprint mode (FNV-64 of the layout structure, little-endian).
pub fn BinaryLayout::fingerprint(
  self : BinaryLayout,
) -> Bytes raise EncodingError {
  compile_layout(self).fingerprint
}
