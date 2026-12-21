/// - **Overlay**: builder-values — Effect `schema/VariantSchema`: one field list declared once, several struct schemas (variants) extracted from it, with type-erased `Record` values read through typed `VariantField` keys.

///|
/// Identity source for `VariantField` keys: a `Record` hands a value back only to
/// the field (by identity) that stored it.
let variant_field_ids : Ref[Int32] = Ref(0)

///|
fn next_variant_field_id() -> Int32 {
  variant_field_ids.val += 1
  variant_field_ids.val
}

///|
/// How one field appears in one variant: its value schema, how it is declared as a
/// struct property, and an optional constructor default (Effect `Overrideable` /
/// `withConstructorDefault`).
priv struct VariantSlot[A] {
  schema : Schema[A]
  to_field : (String, Schema[A]) -> Field[A]
  default : (() -> A)?
}

///|
fn[A] VariantSlot::required(schema : Schema[A]) -> VariantSlot[A] {
  { schema, to_field: (key, s) => Field::required(key, s), default: None, }
}

///|
/// A typed field of a variant struct (Effect `VariantSchema.Field`, or a plain schema
/// inside `VariantSchema.Struct`): its key and, per variant, the schema it has there
/// (or none, when the field is absent from that variant). It is also the typed key
/// to read and write its value in a `Record`.
pub struct VariantField[A] {
  priv key : String
  priv id : Int32
  /// The variants a `Field` config names; `None` for a plain schema, which is
  /// present in every variant.
  priv listed : Array[String]?
  priv slot : (String) -> VariantSlot[A]?
  priv cell : Ref[A?]
  priv format : (A) -> String
  priv equivalence : @Data.Equivalence[A]
}

///|
fn[A] VariantField::build(
  key : String,
  listed : Array[String]?,
  slot : (String) -> VariantSlot[A]?,
  format : (A) -> String,
  equivalence : @Data.Equivalence[A],
) -> VariantField[A] {
  {
    key,
    id: next_variant_field_id(),
    listed,
    slot,
    cell: Ref(None),
    format,
    equivalence,
  }
}

///|
fn[A] VariantField::from_schema(
  key : String,
  listed : Array[String]?,
  slot : (String) -> VariantSlot[A]?,
  repr : Schema[A],
) -> VariantField[A] {
  VariantField::build(
    key,
    listed,
    slot,
    a => repr.format_value(a),
    repr.to_equivalence(),
  )
}

///|
/// The same field (same key and identity, so `Record` values stay readable) with
/// other per-variant slots.
fn[A] VariantField::with_slots(
  self : VariantField[A],
  listed : Array[String]?,
  slot : (String) -> VariantSlot[A]?,
) -> VariantField[A] {
  { ..self, listed, slot, }
}

///|
/// A field present in every variant with the same schema (Effect: a plain schema in
/// a `VariantSchema.Struct`).
pub fn[A] VariantField::new(
  key : String,
  schema : Schema[A],
) -> VariantField[A] {
  let s = VariantSlot::required(schema)
  VariantField::from_schema(key, None, _ => Some(s), schema)
}

///|
/// A field whose value is a nested variant struct: in each variant it is that
/// struct's variant (Effect: a `VariantSchema.Struct` nested in another).
pub fn VariantField::nested(
  key : String,
  fields : VariantStruct,
) -> VariantField[Record] {
  VariantField::build(
    key,
    None,
    v => Some(VariantSlot::required(fields.extract(v))),
    r => r.to_string(),
    @Data.Equivalence::from_eq(),
  )
}

///|
/// The property key of this field.
pub fn[A] VariantField::key(self : VariantField[A]) -> String {
  self.key
}

///|
/// The variants this field was declared for, or `None` when it is present in every
/// variant (a plain schema).
pub fn[A] VariantField::variants(self : VariantField[A]) -> Array[String]? {
  self.listed
}

///|
/// Whether this field is present in `variant`.
pub fn[A] VariantField::has_variant(
  self : VariantField[A],
  variant : String,
) -> Bool {
  (self.slot)(variant) is Some(_)
}

///|
/// The value schema this field has in `variant`, or `None` when it is absent there.
pub fn[A] VariantField::schema(
  self : VariantField[A],
  variant : String,
) -> Schema[A]? {
  match (self.slot)(variant) {
    Some(s) => Some(s.schema)
    None => None
  }
}

///|
/// Give this field a constructor default in `variants` (all of its variants when
/// omitted), as Effect `VariantSchema.Overrideable` does: `VariantStruct::make`
/// and encoding fill a missing value with `default()`, while decoding still
/// requires the key. The result keeps this field's identity.
pub fn[A] VariantField::with_default(
  self : VariantField[A],
  default : () -> A,
  variants? : ArrayView[String],
) -> VariantField[A] {
  let only : Array[String]? = match variants {
    Some(vs) => Some(vs.to_owned())
    None => None
  }
  let orig = self.slot
  self.with_slots(self.listed, v => {
    match orig(v) {
      Some(s) =>
        match only {
          Some(vs) if !vs.contains(v) => Some(s)
          _ => Some({ ..s, default: Some(default), })
        }
      None => None
    }
  })
}

///|
/// Wrap `value` as a type-erased `Record` entry owned by this field.
fn[A] VariantField::entry(self : VariantField[A], value : A) -> RecordEntry {
  let cell = self.cell
  let owner = self.id
  let eqv = self.equivalence
  let format = self.format
  {
    key: self.key,
    owner,
    load: () => cell.val = Some(value),
    format: () => format(value),
    same: other => {
      if other.owner != owner {
        false
      } else {
        (other.load)()
        let b = cell.val
        cell.val = None
        match b {
          Some(b) => eqv.equals(value, b)
          None => false
        }
      }
    },
  }
}

///|
/// The typed value of `e` when this field stored it.
fn[A] VariantField::read(self : VariantField[A], e : RecordEntry) -> A? {
  if e.owner != self.id {
    return None
  }
  (e.load)()
  let v = self.cell.val
  self.cell.val = None
  v
}

///|
/// The property operations of this field in `variant`, over type-erased records.
fn[A] VariantField::ops(self : VariantField[A], variant : String) -> FieldOps? {
  guard (self.slot)(variant) is Some(s) else { return None }
  let field = (s.to_field)(self.key, s.schema)
  let key = self.key
  Some({
    key,
    prop: field.prop,
    dec: (obj, ctx, acc, entries) => {
      if (field.dec)(obj, ctx, acc) is Some(a) {
        entries.push(self.entry(a))
      }
    },
    enc: (rec, out, ctx, acc) => {
      match rec.get(self) {
        Some(a) => (field.enc)(a, out, ctx, acc)
        None =>
          match s.default {
            Some(d) => (field.enc)(d(), out, ctx, acc)
            None =>
              if field.prop.required {
                acc.add(MissingKey.at([Key(key)]))
              }
          }
      }
    },
    val: (rec, ctx, acc) => {
      match rec.get(self) {
        Some(a) => (field.val)(a, ctx, acc)
        None =>
          if s.default is None && field.prop.required {
            acc.add(MissingKey.at([Key(key)]))
          }
      }
    },
    arb: (g, entries) => entries.push(self.entry((field.arb)(g))),
    owns: e => e.owner == self.id,
    default: match s.default {
      Some(d) => Some(() => self.entry(d()))
      None => None
    },
  })
}

///|
/// A `VariantField` with its value type erased, as listed by `VariantStruct::fields`.
pub struct AnyVariantField {
  priv key : String
  priv listed : Array[String]?
  priv ops : (String) -> FieldOps?
}

///|
/// Erase the value type of this field.
pub fn[A] VariantField::to_any(self : VariantField[A]) -> AnyVariantField {
  { key: self.key, listed: self.listed, ops: v => self.ops(v), }
}

///|
/// The property key of this field.
pub fn AnyVariantField::key(self : AnyVariantField) -> String {
  self.key
}

///|
/// The variants this field was declared for, or `None` when it is present in every
/// variant.
pub fn AnyVariantField::variants(self : AnyVariantField) -> Array[String]? {
  self.listed
}

///|
/// Whether this field is present in `variant`.
pub fn AnyVariantField::has_variant(
  self : AnyVariantField,
  variant : String,
) -> Bool {
  (self.ops)(variant) is Some(_)
}

///|
priv struct FieldOps {
  key : String
  prop : PropNode
  dec : (Map[String, Json], Ctx, Acc, Array[RecordEntry]) -> Unit raise SchemaError
  enc : (Record, Map[String, Json], Ctx, Acc) -> Unit raise SchemaError
  val : (Record, Ctx, Acc) -> Unit raise SchemaError
  arb : (GenCtx, Array[RecordEntry]) -> Unit raise SchemaError
  owns : (RecordEntry) -> Bool
  default : (() -> RecordEntry)?
}

// ---------------------------------------------------------------- records

///|
priv struct RecordEntry {
  key : String
  owner : Int32
  load : () -> Unit
  format : () -> String
  same : (RecordEntry) -> Bool
}

///|
/// The value of a variant struct: field values keyed by property, stored type-erased
/// and read back through the typed `VariantField` that wrote them
/// (`record.get(field)`). Records are immutable; `set` and `remove` return a new one.
pub struct Record {
  priv entries : Array[RecordEntry]
}

///|
/// An empty record.
pub fn Record::new() -> Record {
  { entries: [], }
}

///|
/// This record with `field` set to `value` (replacing any value under its key).
pub fn[A] Record::set(
  self : Record,
  field : VariantField[A],
  value : A,
) -> Record {
  self.put(field.entry(value))
}

///|
fn Record::put(self : Record, e : RecordEntry) -> Record {
  let out : Array[RecordEntry] = []
  let mut replaced = false
  for x in self.entries {
    if x.key == e.key {
      out.push(e)
      replaced = true
    } else {
      out.push(x)
    }
  }
  if !replaced {
    out.push(e)
  }
  { entries: out, }
}

///|
/// The value of `field`, or `None` when the record has no value written by this
/// field (same key and identity).
pub fn[A] Record::get(self : Record, field : VariantField[A]) -> A? {
  for e in self.entries {
    if e.key == field.key {
      return field.read(e)
    }
  }
  None
}

///|
/// Whether the record has a value under `key`.
pub fn Record::has(self : Record, key : String) -> Bool {
  self.entries.iter().any(e => e.key == key)
}

///|
/// The keys of the record, in insertion order.
pub fn Record::keys(self : Record) -> Array[String] {
  self.entries.map(e => e.key)
}

///|
/// The number of values in the record.
pub fn Record::length(self : Record) -> Int32 {
  self.entries.length()
}

///|
/// This record without the value under `key`.
pub fn Record::remove(self : Record, key : String) -> Record {
  { entries: self.entries.filter(e => e.key != key), }
}

///|
/// This record with every value of `other` set on it (`other` wins on shared keys).
pub fn Record::merge(self : Record, other : Record) -> Record {
  let mut out = self
  for e in other.entries {
    out = out.put(e)
  }
  out
}

///|
/// Records are equal when they have the same keys, each written by the same field,
/// with values equal under that field's schema equivalence.
pub impl Eq for Record with fn equal(self, other) {
  if self.entries.length() != other.entries.length() {
    return false
  }
  for e in self.entries {
    match other.entries.search_by(x => x.key == e.key) {
      Some(i) => if !(e.same)(other.entries[i]) { return false }
      None => return false
    }
  }
  true
}

///|
pub impl Hash for Record with fn hash_combine(self, hasher) {
  let sorted = self.entries.map(e => (e.key, (e.format)()))
  sorted.sort_by((a, b) => a.0.compare(b.0))
  for p in sorted {
    hasher.combine_string(p.0)
    hasher.combine_string(p.1)
  }
}

///|
/// `{key: value, ...}` with each value formatted by its field's schema.
pub impl Show for Record with fn output(self, logger) {
  logger.write_string("{")
  for i, e in self.entries {
    if i > 0 {
      logger.write_string(", ")
    }
    logger.write_string(e.key)
    logger.write_string(": ")
    logger.write_string((e.format)())
  }
  logger.write_string("}")
}

///|
pub extend Record with Show::{output, to_string}

// ---------------------------------------------------------------- structs

///|
/// A list of variant fields (Effect `VariantSchema.Struct`): each variant extracted
/// from it is a struct schema over the fields present in that variant.
pub struct VariantStruct {
  priv fields : Array[AnyVariantField]
  priv cache : Map[String, Schema[Record]]
}

///|
/// An empty variant struct; add fields with `VariantStruct::add`.
pub fn VariantStruct::new() -> VariantStruct {
  { fields: [], cache: Map([]), }
}

///|
fn VariantStruct::put(
  self : VariantStruct,
  f : AnyVariantField,
) -> VariantStruct {
  let out : Array[AnyVariantField] = []
  let mut replaced = false
  for x in self.fields {
    if x.key == f.key {
      out.push(f)
      replaced = true
    } else {
      out.push(x)
    }
  }
  if !replaced {
    out.push(f)
  }
  { fields: out, cache: Map([]), }
}

///|
/// This struct with `field` added (a field with the same key is replaced in place).
pub fn[A] VariantStruct::add(
  self : VariantStruct,
  field : VariantField[A],
) -> VariantStruct {
  self.put(field.to_any())
}

///|
/// This struct with every field of `other` added (Effect `{ ...fields, ...other }`).
pub fn VariantStruct::merge(
  self : VariantStruct,
  other : VariantStruct,
) -> VariantStruct {
  let mut out = self
  for f in other.fields {
    out = out.put(f)
  }
  out
}

///|
/// The fields of this struct, in declaration order (Effect `VariantSchema.fields`).
pub fn VariantStruct::fields(self : VariantStruct) -> Array[AnyVariantField] {
  self.fields.copy()
}

///|
/// The keys of the fields present in `variant`, in declaration order.
pub fn VariantStruct::variant_keys(
  self : VariantStruct,
  variant : String,
) -> Array[String] {
  self.fields.filter(f => f.has_variant(variant)).map(f => f.key)
}

///|
fn VariantStruct::variant_ops(
  self : VariantStruct,
  variant : String,
) -> Array[FieldOps] {
  let ops : Array[FieldOps] = []
  for f in self.fields {
    if (f.ops)(variant) is Some(o) {
      ops.push(o)
    }
  }
  ops
}

///|
/// The struct schema of `variant` (Effect `VariantSchema.extract`): the fields
/// present in that variant, each with its schema there. Decoding yields a `Record`;
/// encoding a record fills missing values that have a constructor default.
pub fn VariantStruct::extract(
  self : VariantStruct,
  variant : String,
) -> Schema[Record] {
  match self.cache.get(variant) {
    Some(s) => s
    None => {
      let s = record_struct_schema(self.variant_ops(variant))
      self.cache[variant] = s
      s
    }
  }
}

///|
/// Build a value of `variant` (Effect `schema.make`): fill the missing values that
/// have a constructor default, then validate the record against the variant.
pub fn VariantStruct::make(
  self : VariantStruct,
  variant : String,
  record : Record,
  disable_checks~ : Bool = false,
) -> Record raise SchemaError {
  let mut out = record
  for o in self.variant_ops(variant) {
    if o.default is Some(d) && !record.entries.iter().any(e => (o.owns)(e)) {
      out = out.put(d())
    }
  }
  self.extract(variant).make(out, disable_checks~)
}

///|
fn record_struct_schema(ops : Array[FieldOps]) -> Schema[Record] {
  let known : Map[String, Unit] = Map([])
  for o in ops {
    known[o.key] = ()
  }
  {
    node: Node::make(AObject(ops.map(o => o.prop))),
    dec0: (j, ctx) => {
      match j {
        Object(obj) => {
          let acc = Acc::make(ctx, "object", Some(j))
          let entries : Array[RecordEntry] = []
          for o in ops {
            (o.dec)(obj, ctx, acc, entries)
          }
          if ctx.reject_excess {
            for k, v in obj {
              if !known.contains(k) {
                acc.add(UnexpectedKey(actual=v).at([Key(k)]))
              }
            }
          }
          acc.finish()
          { entries, }
        }
        _ => type_error("object", j)
      }
    },
    enc0: (r, ctx) => {
      let acc = Acc::make(ctx, "object", None)
      let out : Map[String, Json] = Map([])
      for o in ops {
        (o.enc)(r, out, ctx, acc)
      }
      acc.finish()
      Json::object(out)
    },
    val0: (r, ctx) => {
      let acc = Acc::make(ctx, "object", None)
      for o in ops {
        (o.val)(r, ctx, acc)
      }
      acc.finish()
    },
    arb0: g => {
      let entries : Array[RecordEntry] = []
      for o in ops {
        (o.arb)(g, entries)
      }
      { entries, }
    },
    checks: [],
    eq_override: Some(@Data.Equivalence::from_eq()),
    fmt_override: Some(r => r.to_string()),
  }
}

// ---------------------------------------------------------------- variant schema

///|
/// A set of variant names with a default one (Effect `VariantSchema.make`): the
/// factory for fields, classes and unions over those variants.
pub struct VariantSchema {
  priv variants : Array[String]
  priv default_variant : String
}

///|
/// Declare the variants and the default one (Effect `VariantSchema.make({ variants,
/// defaultVariant })`).
pub fn VariantSchema::make(
  variants : ArrayView[String],
  default_variant~ : String,
) -> VariantSchema {
  { variants: variants.to_owned(), default_variant, }
}

///|
/// The variant names, in declaration order.
pub fn VariantSchema::variants(self : VariantSchema) -> Array[String] {
  self.variants.copy()
}

///|
/// The default variant (the one a class decodes as).
pub fn VariantSchema::default_variant(self : VariantSchema) -> String {
  self.default_variant
}

///|
/// A field with its own schema in each listed variant and absent from the others
/// (Effect `Field({ variant: schema, ... })`). A later entry for the same variant wins.
pub fn[A] VariantSchema::field(
  self : VariantSchema,
  key : String,
  config : ArrayView[(String, Schema[A])],
) -> VariantField[A] {
  ignore(self)
  let slots : Map[String, VariantSlot[A]] = Map([])
  let listed : Array[String] = []
  for p in config {
    if !slots.contains(p.0) {
      listed.push(p.0)
    }
    slots[p.0] = VariantSlot::required(p.1)
  }
  let repr = match config.length() {
    0 => Schema::never()
    n => config[n - 1].1
  }
  VariantField::from_schema(key, Some(listed), v => slots.get(v), repr)
}

///|
/// A field with the same schema in the listed variants only (Effect `FieldOnly`).
pub fn[A] VariantSchema::field_only(
  self : VariantSchema,
  key : String,
  variants : ArrayView[String],
  schema : Schema[A],
) -> VariantField[A] {
  self.field(key, variants.map(v => (v, schema)))
}

///|
/// A field with the same schema in every variant except the listed ones (Effect
/// `FieldExcept`).
pub fn[A] VariantSchema::field_except(
  self : VariantSchema,
  key : String,
  variants : ArrayView[String],
  schema : Schema[A],
) -> VariantField[A] {
  let excluded = variants.to_owned()
  self.field(
    key,
    self.variants.filter(v => !excluded.contains(v)).map(v => (v, schema)),
  )
}

///|
/// Map the schema of `field` in some variants (Effect `fieldEvolve`); a plain field
/// first becomes a field of every variant. Variants the field is absent from stay
/// absent. The result keeps the field's identity.
pub fn[A] VariantSchema::field_evolve(
  self : VariantSchema,
  field : VariantField[A],
  mapping : ArrayView[(String, (Schema[A]) -> Schema[A])],
) -> VariantField[A] {
  let fns : Map[String, (Schema[A]) -> Schema[A]] = Map([])
  for p in mapping {
    fns[p.0] = p.1
  }
  let orig = field.slot
  let listed = match field.listed {
    Some(l) => l
    None => self.variants.copy()
  }
  field.with_slots(Some(listed), v => {
    if !listed.contains(v) {
      return None
    }
    match (orig(v), fns.get(v)) {
      (Some(s), Some(f)) => {
        let schema = f(s.schema)
        Some({ ..s, schema, })
      }
      (other, _) => other
    }
  })
}

///|
/// The struct schema of `variant` of `fields` (Effect `extract`).
pub fn VariantSchema::extract(
  self : VariantSchema,
  fields : VariantStruct,
  variant : String,
) -> Schema[Record] {
  ignore(self)
  fields.extract(variant)
}

///|
/// Start a class-like definition named `identifier` (Effect `Class<Self>(identifier)`);
/// add fields with `VariantClass::add`.
pub fn VariantSchema::class_(
  self : VariantSchema,
  identifier : String,
) -> VariantClass {
  { identifier, variant_schema: self, fields: VariantStruct::new(), }
}

///|
/// A union of variant structs (Effect `Union`): each variant is the union of the
/// members' variants.
pub fn VariantSchema::union(
  self : VariantSchema,
  members : ArrayView[VariantStruct],
) -> VariantUnion {
  { variant_schema: self, members: members.to_owned(), }
}

// ---------------------------------------------------------------- classes & unions

///|
/// A named variant struct (Effect `VariantSchema.Class`): its default variant is the
/// class schema (identifier `Name`), and every variant `v` is a struct schema with
/// identifier and title `Name.v`.
pub struct VariantClass {
  priv identifier : String
  priv variant_schema : VariantSchema
  priv fields : VariantStruct
}

///|
/// This class with `field` added (a field with the same key is replaced in place).
pub fn[A] VariantClass::add(
  self : VariantClass,
  field : VariantField[A],
) -> VariantClass {
  { ..self, fields: self.fields.add(field), }
}

///|
/// This class with every field of `fields` added.
pub fn VariantClass::merge(
  self : VariantClass,
  fields : VariantStruct,
) -> VariantClass {
  { ..self, fields: self.fields.merge(fields), }
}

///|
/// A new class named `identifier` with this class's fields, to add more to (Effect
/// `Class.extend<Self>(identifier)(fields)`).
pub fn VariantClass::extend_(
  self : VariantClass,
  identifier : String,
) -> VariantClass {
  { ..self, identifier, fields: self.fields.merge(VariantStruct::new()), }
}

///|
/// The class identifier.
pub fn VariantClass::identifier(self : VariantClass) -> String {
  self.identifier
}

///|
/// The fields of the class (Effect `fields`).
pub fn VariantClass::fields(self : VariantClass) -> Array[AnyVariantField] {
  self.fields.fields()
}

///|
/// The fields of the class as a variant struct (to nest it, or use it in a union).
pub fn VariantClass::as_struct(self : VariantClass) -> VariantStruct {
  self.fields
}

///|
/// The variant set this class was declared with.
pub fn VariantClass::variant_schema(self : VariantClass) -> VariantSchema {
  self.variant_schema
}

///|
/// The struct schema of `variant`, annotated with identifier and title `Name.variant`.
pub fn VariantClass::variant(
  self : VariantClass,
  variant : String,
) -> Schema[Record] {
  let id = self.identifier + "." + variant
  self.fields.extract(variant).annotate(identifier=id, title=id)
}

///|
/// The class schema: the default variant, annotated with the class identifier.
pub fn VariantClass::schema(self : VariantClass) -> Schema[Record] {
  self.fields
  .extract(self.variant_schema.default_variant)
  .annotate(identifier=self.identifier)
}

///|
/// Build a value of `variant`, filling constructor defaults (`VariantStruct::make`).
pub fn VariantClass::make(
  self : VariantClass,
  variant : String,
  record : Record,
  disable_checks~ : Bool = false,
) -> Record raise SchemaError {
  self.fields.make(variant, record, disable_checks~)
}

///|
/// A union of variant structs (Effect `VariantSchema.Union`).
pub struct VariantUnion {
  priv variant_schema : VariantSchema
  priv members : Array[VariantStruct]
}

///|
/// The union of the members' `variant` schemas.
pub fn VariantUnion::variant(
  self : VariantUnion,
  variant : String,
) -> Schema[Record] {
  Schema::union(self.members.map(m => m.extract(variant)))
}

///|
/// The union of the members' default variants.
pub fn VariantUnion::schema(self : VariantUnion) -> Schema[Record] {
  self.variant(self.variant_schema.default_variant)
}

///|
/// The members of the union.
pub fn VariantUnion::members(self : VariantUnion) -> Array[VariantStruct] {
  self.members.copy()
}
