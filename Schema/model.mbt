/// - **Overlay**: builder-values — Effect `schema/Model`: `VariantSchema` preset with the database (`select`, `insert`, `update`) and JSON (`json`, `jsonCreate`, `jsonUpdate`) variants, and the field helpers SQL models use (generated columns, sensitive values, options, timestamps with an injected clock, JSON text columns, generated ids).

///|
let model_variants : Array[String] = [
  "select", "insert", "update", "json", "jsonCreate", "jsonUpdate",
]

///|
let model_json_variants : Array[String] = ["json", "jsonCreate", "jsonUpdate"]

///|
/// A model class (Effect `Model.Class`): one field list with six variants. `select`
/// (the default, also the class schema) is a row read from the database, `insert`
/// and `update` are the rows written, and `json`, `jsonCreate` and `jsonUpdate` are
/// the API views. Values are `Record`s read through the `VariantField` keys.
pub struct Model {
  priv class_ : VariantClass
}

///|
/// The Model variant set: `select`, `insert`, `update`, `json`, `jsonCreate`,
/// `jsonUpdate`, with `select` as the default.
pub fn Model::variant_schema() -> VariantSchema {
  VariantSchema::make(model_variants, default_variant="select")
}

///|
/// Start a model named `identifier` (Effect `Model.Class<Self>(identifier)`); add fields
/// with `Model::add`.
pub fn Model::class_(identifier : String) -> Model {
  { class_: Model::variant_schema().class_(identifier), }
}

///|
/// This model with `field` added (a field with the same key is replaced in place).
pub fn[A] Model::add(self : Model, field : VariantField[A]) -> Model {
  { class_: self.class_.add(field), }
}

///|
/// This model with every field of `fields` added.
pub fn Model::merge(self : Model, fields : VariantStruct) -> Model {
  { class_: self.class_.merge(fields), }
}

///|
/// A new model named `identifier` with this model's fields, to add more to (Effect
/// `Model.extend<Self>(identifier)(fields)`).
pub fn Model::extend_(self : Model, identifier : String) -> Model {
  { class_: self.class_.extend_(identifier), }
}

///|
/// The model identifier.
pub fn Model::identifier(self : Model) -> String {
  self.class_.identifier()
}

///|
/// The fields of the model (Effect `Model.fields`).
pub fn Model::fields(self : Model) -> Array[AnyVariantField] {
  self.class_.fields()
}

///|
/// The model as a generic variant class.
pub fn Model::as_class(self : Model) -> VariantClass {
  self.class_
}

///|
/// The fields of the model as a variant struct (to nest it, or use it in a union).
pub fn Model::as_struct(self : Model) -> VariantStruct {
  self.class_.as_struct()
}

///|
/// The class schema: the `select` variant with the model identifier.
pub fn Model::schema(self : Model) -> Schema[Record] {
  self.class_.schema()
}

///|
/// The struct schema of `variant` (identifier and title `Name.variant`).
pub fn Model::variant(self : Model, variant : String) -> Schema[Record] {
  self.class_.variant(variant)
}

///|
/// The `select` variant: a row as read from the database.
pub fn Model::select(self : Model) -> Schema[Record] {
  self.variant("select")
}

///|
/// The `insert` variant: a row as written by an insert.
pub fn Model::insert(self : Model) -> Schema[Record] {
  self.variant("insert")
}

///|
/// The `update` variant: a row as written by an update.
pub fn Model::update(self : Model) -> Schema[Record] {
  self.variant("update")
}

///|
/// The `json` variant: the model as an API response.
pub fn Model::json(self : Model) -> Schema[Record] {
  self.variant("json")
}

///|
/// The `jsonCreate` variant: the payload of an API create request.
pub fn Model::json_create(self : Model) -> Schema[Record] {
  self.variant("jsonCreate")
}

///|
/// The `jsonUpdate` variant: the payload of an API update request.
pub fn Model::json_update(self : Model) -> Schema[Record] {
  self.variant("jsonUpdate")
}

///|
/// Build a value of `variant` (Effect `Model.insert.make(...)`): fill the missing
/// values that have a constructor default (`date_time_insert`, generated ids, ...),
/// then validate.
pub fn Model::make(
  self : Model,
  variant : String,
  record : Record,
  disable_checks~ : Bool = false,
) -> Record raise SchemaError {
  self.class_.make(variant, record, disable_checks~)
}

// ---------------------------------------------------------------- field constructors

///|
/// A field with its own schema in each listed variant (Effect `Model.Field`).
pub fn[A] Model::field(
  key : String,
  config : ArrayView[(String, Schema[A])],
) -> VariantField[A] {
  Model::variant_schema().field(key, config)
}

///|
/// A field present in the listed variants only (Effect `Model.FieldOnly`).
pub fn[A] Model::field_only(
  key : String,
  variants : ArrayView[String],
  schema : Schema[A],
) -> VariantField[A] {
  Model::variant_schema().field_only(key, variants, schema)
}

///|
/// A field present in every variant except the listed ones (Effect `Model.FieldExcept`).
pub fn[A] Model::field_except(
  key : String,
  variants : ArrayView[String],
  schema : Schema[A],
) -> VariantField[A] {
  Model::variant_schema().field_except(key, variants, schema)
}

///|
/// Map the schema of `field` in some variants (Effect `Model.fieldEvolve`).
pub fn[A] Model::field_evolve(
  field : VariantField[A],
  mapping : ArrayView[(String, (Schema[A]) -> Schema[A])],
) -> VariantField[A] {
  Model::variant_schema().field_evolve(field, mapping)
}

///|
/// The struct schema of `variant` of `fields` (Effect `Model.extract`).
pub fn Model::extract(
  fields : VariantStruct,
  variant : String,
) -> Schema[Record] {
  fields.extract(variant)
}

///|
/// A union of variant structs over the Model variants (Effect `Model.Union`).
pub fn Model::union(members : ArrayView[VariantStruct]) -> VariantUnion {
  Model::variant_schema().union(members)
}

///|
/// A column generated by the database, such as an auto-increment id (Effect
/// `Model.GeneratedByDb`): present in `select` and `json` only.
#alias(generated)
pub fn[A] Model::generated_by_db(
  key : String,
  schema : Schema[A],
) -> VariantField[A] {
  Model::field_only(key, ["select", "json"], schema)
}

///|
/// A column generated by the application, such as a UUID it assigns (Effect
/// `Model.GeneratedByApp`): present in `select`, `insert`, `update` and `json`, but
/// not in the JSON create and update payloads.
pub fn[A] Model::generated_by_app(
  key : String,
  schema : Schema[A],
) -> VariantField[A] {
  Model::field_only(key, ["select", "insert", "update", "json"], schema)
}

///|
/// A value kept out of every JSON variant, such as a password hash (Effect
/// `Model.Sensitive`): present in `select`, `insert` and `update` only.
pub fn[A] Model::sensitive(key : String, schema : Schema[A]) -> VariantField[A] {
  Model::field_only(key, ["select", "insert", "update"], schema)
}

///|
/// An optional value in every variant (Effect `Model.optionalOption`): the key may be
/// missing or `null` (both decode to `None`), and `None` is encoded by omitting it.
pub fn[A] Model::optional_option(
  key : String,
  schema : Schema[A],
) -> VariantField[A?] {
  let s = optional_option_slot(schema)
  VariantField::build(
    key,
    None,
    _ => Some(s),
    option_format(a => schema.format_value(a)),
    option_equivalence(schema.to_equivalence()),
  )
}

///|
fn[A] optional_option_slot(schema : Schema[A]) -> VariantSlot[A?] {
  let base = schema.nullable()
  {
    schema: base,
    to_field: (key, evolved) => {
      prop: { key, node: evolved.node, required: false, default: None, },
      dec: (obj, ctx, acc) => {
        match obj.get(key) {
          None => Some(None)
          Some(v) => acc.attempt(Key(key), () => evolved.dec(v, ctx))
        }
      },
      enc: (opt, out, ctx, acc) => {
        match opt {
          None => ()
          Some(_) =>
            match acc.attempt(Key(key), () => evolved.enc(opt, ctx)) {
              Some(v) => out[key] = v
              None => ()
            }
        }
      },
      val: (opt, ctx, acc) => {
        match opt {
          None => ()
          Some(_) => ignore(acc.attempt(Key(key), () => evolved.val(opt, ctx)))
        }
      },
      arb: g => if g.rng.next_int(3) == 0 { None } else { evolved.arb(g) },
    },
    default: None,
  }
}

///|
fn[A] option_format(format : (A) -> String) -> (A?) -> String {
  o => {
    match o {
      Some(a) => format(a)
      None => "null"
    }
  }
}

///|
fn[A] option_equivalence(eqv : @Data.Equivalence[A]) -> @Data.Equivalence[A?] {
  @Data.Equivalence::make((x, y) => {
    match (x, y) {
      (None, None) => true
      (Some(a), Some(b)) => eqv.equals(a, b)
      _ => false
    }
  })
}

///|
/// Make `field` optional (Effect `Model.FieldOption`): in the database variants it is
/// nullable (`null` is `None`), in the JSON variants it may also be missing and
/// `None` is encoded by omitting the key. Variants the field is absent from stay
/// absent; a plain field becomes a field of all six variants.
pub fn[A] Model::field_option(field : VariantField[A]) -> VariantField[A?] {
  let orig = field.slot
  let listed = match field.listed {
    Some(l) => l
    None => model_variants.copy()
  }
  VariantField::build(
    field.key,
    Some(listed),
    v => {
      if !listed.contains(v) {
        return None
      }
      match orig(v) {
        Some(s) =>
          if model_json_variants.contains(v) {
            Some(optional_option_slot(s.schema))
          } else {
            Some(VariantSlot::required(s.schema.nullable()))
          }
        None => None
      }
    },
    option_format(field.format),
    option_equivalence(field.equivalence),
  )
}

///|
/// A boolean stored as `0` / `1` (SQLite): `BooleanFromBit` in the database variants
/// and a JSON boolean in the JSON variants (Effect `Model.BooleanSqlite`).
pub fn Model::boolean_sqlite(key : String) -> VariantField[Bool] {
  let bit = boolean_from_bit()
  let b = Schema::bool()
  Model::field(key, [
    ("select", bit),
    ("insert", bit),
    ("update", bit),
    ("json", b),
    ("jsonCreate", b),
    ("jsonUpdate", b),
  ])
}

///|
/// `0` / `1` as `false` / `true` (Effect `Schema.BooleanFromBit`).
fn boolean_from_bit() -> Schema[Bool] {
  Schema::literals([0, 1]).transform(decode=n => n == 1, encode=b => {
    if b {
      1
    } else {
      0
    }
  })
}

///|
/// Reads 1 to ~max~ ASCII digits of ~cs~ starting at ~i~; returns the value and
/// the position after the digits, or ~None~ when there is no digit.
fn model_lenient_digits(
  cs : Array[Char],
  i : Int32,
  max : Int32,
) -> (Int32, Int32)? {
  let mut j = i
  let mut v = 0
  while j < cs.length() && j - i < max && cs[j] >= '0' && cs[j] <= '9' {
    v = v * 10 + cs[j].to_int() - '0'.to_int()
    j = j + 1
  }
  if j == i {
    None
  } else {
    Some((v, j))
  }
}

///|
fn model_lenient_pad(v : Int32, width : Int32) -> String {
  let s = v.to_string()
  if s.length() >= width {
    s
  } else {
    "0" + s
  }
}

///|
fn model_lenient_month_name(word : String) -> Int32? {
  let w = word.to_lower()
  let names = [
    "january", "february", "march", "april", "may", "june", "july", "august", "september",
    "october", "november", "december",
  ]
  for i, name in names {
    if w == name || w == name[:3].to_owned() || (w == "sept" && i == 8) {
      return Some(i + 1)
    }
  }
  None
}

///|
fn model_lenient_alpha(cs : Array[Char], i : Int32) -> (String, Int32) {
  let mut j = i
  let buf = StringBuilder()
  while j < cs.length() &&
        ((cs[j] >= 'a' && cs[j] <= 'z') || (cs[j] >= 'A' && cs[j] <= 'Z')) {
    buf.write_char(cs[j])
    j = j + 1
  }
  (buf.to_string(), j)
}

///|
fn model_lenient_skip_spaces(cs : Array[Char], i : Int32) -> Int32 {
  let mut j = i
  while j < cs.length() && (cs[j] == ' ' || cs[j] == '\t') {
    j = j + 1
  }
  j
}

///|
fn model_lenient_slice(cs : Array[Char], a : Int32, b : Int32) -> String {
  let buf = StringBuilder()
  for k = a; k < b; k = k + 1 {
    buf.write_char(cs[k])
  }
  buf.to_string()
}

///|
/// Normalizes the time and zone part that follows a lenient date (spaces, then
/// ~H:M[:S[.fff]]~, then an optional zone) into an ISO ~THH:MM:SS...~ suffix.
/// ~None~ when the remainder is not understood.
fn model_lenient_rest(cs : Array[Char], start : Int32) -> String? {
  let mut i = model_lenient_skip_spaces(cs, start)
  if i == cs.length() {
    return Some("")
  }
  if i == start {
    // The legacy parser does not take a ~T~ separator after a non-ISO date.
    return None
  }
  let mut prefix = ""
  if cs[i] >= '0' && cs[i] <= '9' {
    guard model_lenient_digits(cs, i, 2) is Some((h, j1)) else { return None }
    guard j1 < cs.length() && cs[j1] == ':' else { return None }
    guard model_lenient_digits(cs, j1 + 1, 2) is Some((mi, j2)) else {
      return None
    }
    let mut j = j2
    let mut s = 0
    let mut frac = ""
    if j < cs.length() && cs[j] == ':' {
      guard model_lenient_digits(cs, j + 1, 2) is Some((sec, j3)) else {
        return None
      }
      s = sec
      j = j3
      if j < cs.length() && cs[j] == '.' {
        let k = j + 1
        let mut e = k
        while e < cs.length() && cs[e] >= '0' && cs[e] <= '9' {
          e = e + 1
        }
        if e == k {
          return None
        }
        frac = "." + model_lenient_slice(cs, k, e)
        j = e
      }
    }
    prefix = "T\{model_lenient_pad(h, 2)}:\{model_lenient_pad(mi, 2)}:\{model_lenient_pad(s, 2)}\{frac}"
    i = model_lenient_skip_spaces(cs, j)
  }
  let mut zone = ""
  if i < cs.length() {
    let c = cs[i]
    if c == '+' || c == '-' {
      guard model_lenient_digits(cs, i + 1, 2) is Some((oh, j1)) && j1 == i + 3 else {
        return None
      }
      let mut j = j1
      if j < cs.length() && cs[j] == ':' {
        j = j + 1
      }
      guard model_lenient_digits(cs, j, 2) is Some((om, j2)) && j2 == j + 2 else {
        return None
      }
      zone = "\{c}\{model_lenient_pad(oh, 2)}:\{model_lenient_pad(om, 2)}"
      i = j2
    } else {
      let (word, j) = model_lenient_alpha(cs, i)
      let w = word.to_upper()
      if w == "Z" || w == "GMT" || w == "UTC" || w == "UT" {
        zone = "Z"
        i = j
        if i < cs.length() && (cs[i] == '+' || cs[i] == '-') && w != "Z" {
          let sign = cs[i]
          guard model_lenient_digits(cs, i + 1, 2) is Some((oh, j1)) &&
            j1 == i + 3 else {
            return None
          }
          let mut k = j1
          if k < cs.length() && cs[k] == ':' {
            k = k + 1
          }
          guard model_lenient_digits(cs, k, 2) is Some((om, j2)) && j2 == k + 2 else {
            return None
          }
          zone = "\{sign}\{model_lenient_pad(oh, 2)}:\{model_lenient_pad(om, 2)}"
          i = j2
        }
      } else {
        return None
      }
    }
  }
  i = model_lenient_skip_spaces(cs, i)
  if i != cs.length() {
    return None
  }
  Some(prefix + zone)
}

///|
fn model_lenient_year(cs : Array[Char]) -> Int32 {
  (cs[0].to_int() - '0'.to_int()) * 1000 +
  (cs[1].to_int() - '0'.to_int()) * 100 +
  (cs[2].to_int() - '0'.to_int()) * 10 +
  cs[3].to_int() -
  '0'.to_int()
}

///|
/// Rewrites a lenient, non-ISO date string of the kinds V8's legacy ~Date~
/// parser accepts (unpadded ~YYYY-M-D~, ~YYYY/M/D~, US ~M/D/YYYY~, English month
/// names, surrounding whitespace) into an ISO string that
/// ~@Data.DateTime::make~ parses, or ~None~ when the input is not one of them.
fn model_lenient_date_string(input : String) -> String? {
  let cs = input.trim(chars=" \t\n\r\u{000b}\u{000c}\u{00a0}").to_array()
  let n = cs.length()
  if n == 0 {
    return None
  }
  let iso = (y : Int32, m : Int32, d : Int32) => {
    "\{model_lenient_pad(y, 4)}-\{model_lenient_pad(m, 2)}-\{model_lenient_pad(d, 2)}"
  }
  let digit = (k : Int32) => cs[k] >= '0' && cs[k] <= '9'
  // Year-first: YYYY-M-D or YYYY/M/D (including padded slash forms).
  if n >= 8 &&
    digit(0) &&
    digit(1) &&
    digit(2) &&
    digit(3) &&
    (cs[4] == '-' || cs[4] == '/') {
    let sep = cs[4]
    guard model_lenient_digits(cs, 5, 2) is Some((m, j1)) else { return None }
    guard j1 < n && cs[j1] == sep else { return None }
    let m_len = j1 - 5
    guard model_lenient_digits(cs, j1 + 1, 2) is Some((d, j2)) else {
      return None
    }
    let d_len = j2 - j1 - 1
    // A fully padded dash date is ISO and was already tried as is.
    if sep == '-' && m_len == 2 && d_len == 2 {
      // Only surrounding whitespace can have made it lenient; retry trimmed,
      // and only for the date-only form or a space-separated time.
      let trimmed = model_lenient_slice(cs, 0, n)
      if trimmed == input {
        return None
      }
      if j2 < n && cs[j2] == 'T' {
        return None
      }
      guard model_lenient_rest(cs, j2) is Some(rest) else { return None }
      return Some(iso(model_lenient_year(cs), m, d) + rest)
    }
    guard model_lenient_rest(cs, j2) is Some(rest) else { return None }
    return Some(iso(model_lenient_year(cs), m, d) + rest)
  }
  // US month/day/year: M/D/YYYY
  if digit(0) {
    guard model_lenient_digits(cs, 0, 2) is Some((a, j1)) else { return None }
    if j1 < n && cs[j1] == '/' {
      guard model_lenient_digits(cs, j1 + 1, 2) is Some((d, j2)) else {
        return None
      }
      guard j2 < n && cs[j2] == '/' else { return None }
      guard model_lenient_digits(cs, j2 + 1, 4) is Some((y, j3)) && j3 == j2 + 5 else {
        return None
      }
      guard model_lenient_rest(cs, j3) is Some(rest) else { return None }
      return Some(iso(y, a, d) + rest)
    }
    // Day-first with English month: D Month YYYY
    let j = model_lenient_skip_spaces(cs, j1)
    if j == j1 {
      return None
    }
    let (word, j2) = model_lenient_alpha(cs, j)
    guard model_lenient_month_name(word) is Some(m) else { return None }
    let j3 = model_lenient_skip_spaces(cs, j2)
    if j3 == j2 {
      return None
    }
    guard model_lenient_digits(cs, j3, 4) is Some((y, j4)) && j4 == j3 + 4 else {
      return None
    }
    guard model_lenient_rest(cs, j4) is Some(rest) else { return None }
    return Some(iso(y, m, a) + rest)
  }
  // English month first: Month D[,] YYYY, optionally after a weekday name.
  let (first, f_end) = model_lenient_alpha(cs, 0)
  let mut word = first
  let mut w_end = f_end
  if model_lenient_month_name(first) is None {
    let mut j = f_end
    if j < n && cs[j] == ',' {
      j = j + 1
    }
    let k = model_lenient_skip_spaces(cs, j)
    if k == j {
      return None
    }
    let (second, s_end) = model_lenient_alpha(cs, k)
    word = second
    w_end = s_end
  }
  guard model_lenient_month_name(word) is Some(m) else { return None }
  let mut j = w_end
  if j < n && cs[j] == '.' {
    j = j + 1
  }
  let k = model_lenient_skip_spaces(cs, j)
  if k == j {
    return None
  }
  guard model_lenient_digits(cs, k, 2) is Some((d, j1)) else { return None }
  let mut j2 = j1
  if j2 < n && cs[j2] == ',' {
    j2 = j2 + 1
  }
  let j3 = model_lenient_skip_spaces(cs, j2)
  if j3 == j2 {
    return None
  }
  guard model_lenient_digits(cs, j3, 4) is Some((y, j4)) && j4 == j3 + 4 else {
    return None
  }
  guard model_lenient_rest(cs, j4) is Some(rest) else { return None }
  Some(iso(y, m, d) + rest)
}

///|
/// Parses a date-time string the way Effect's ~DateTime.make~ does: the ISO-8601
/// parser first, then the lenient legacy forms of the JS ~Date~ parser (with
/// zone-less strings read as UTC, as Effect appends ~Z~ to them).
fn model_date_time_make(s : String) -> @Data.DateTime raise {
  @Data.DateTime::make(s) catch {
    err =>
      match model_lenient_date_string(s) {
        Some(iso) => @Data.DateTime::make(iso) catch { _ => raise err }
        None => raise err
      }
  }
}

///|
/// A calendar date as an ISO `YYYY-MM-DD` string, decoded to a UTC `DateTime` at
/// midnight (Effect `Model.Date`); any date-time input is accepted and its time
/// dropped.
pub fn Model::date() -> Schema[@Data.DateTime] {
  Schema::string().transform_or_fail(
    decode=s => {
      let dt = model_date_time_make(s) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=Some(Json::string(s)),
              message="Invalid DateTime input",
            ),
          )
      }
      dt.to_utc().remove_time()
    },
    encode=d => d.format_iso_date(),
  )
}

///|
/// A UTC date-time as an ISO 8601 string (Effect `Schema.DateTimeUtcFromString`).
fn date_time_utc_from_string() -> Schema[@Data.DateTime] {
  Schema::string().with_transformation(
    Transformation::date_time_utc_from_string(),
  )
}

///|
/// A UTC date-time as integral epoch milliseconds (Effect
/// `Schema.DateTimeUtcFromMillis`).
const MAX_EPOCH_MILLIS : Double = 8_640_000_000_000_000.0

///|
fn date_time_utc_from_millis() -> Schema[@Data.DateTime] {
  Schema::number()
  .check(is_int())
  .transform_or_fail(
    decode=ms => {
      if ms < -MAX_EPOCH_MILLIS || ms > MAX_EPOCH_MILLIS {
        raise SchemaError(
          InvalidValue(
            actual=Some(Json::number(ms)),
            message="Invalid DateTime input",
          ),
        )
      }
      @Data.DateTime::from_epoch_millis(ms.to_int64())
    },
    encode=dt => dt.to_epoch_millis().to_double(),
  )
}

///|
/// A date (`Model::date`) in every variant, defaulting to today in UTC on `clock`
/// (Effect `Model.DateWithNow`).
pub fn Model::date_with_now(
  key : String,
  clock~ : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  VariantField::new(key, Model::date()).with_default(() => {
    @Data.DateTime::now(clock).to_utc().remove_time()
  })
}

///|
/// An ISO date-time in every variant, defaulting to the current time on `clock`
/// (Effect `Model.DateTimeWithNow`).
pub fn Model::date_time_with_now(
  key : String,
  clock~ : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  VariantField::new(key, date_time_utc_from_string()).with_default(() => {
    @Data.DateTime::now(clock).to_utc()
  })
}

///|
/// An epoch-milliseconds date-time in every variant, defaulting to the current time on
/// `clock` (Effect `Model.DateTimeFromNumberWithNow`).
pub fn Model::date_time_from_number_with_now(
  key : String,
  clock~ : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  VariantField::new(key, date_time_utc_from_millis()).with_default(() => {
    @Data.DateTime::now(clock).to_utc()
  })
}

///|
fn date_time_field(
  key : String,
  db : Schema[@Data.DateTime],
  json : Schema[@Data.DateTime],
  defaulted : Array[String],
  clock : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  let config : Array[(String, Schema[@Data.DateTime])] = [("select", db)]
  for v in defaulted {
    config.push((v, db))
  }
  config.push(("json", json))
  Model::field(key, config).with_default(
    () => @Data.DateTime::now(clock).to_utc(),
    variants=defaulted,
  )
}

///|
/// A creation timestamp (Effect `Model.DateTimeInsert`): an ISO date-time in `select`,
/// `insert` and `json`, set to the current time on `clock` when an insert value
/// leaves it out, and absent from `update` and the JSON payloads.
pub fn Model::date_time_insert(
  key : String,
  clock~ : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  let s = date_time_utc_from_string()
  date_time_field(key, s, s, ["insert"], clock)
}

///|
/// `Model::date_time_insert` stored as epoch milliseconds (Effect
/// `Model.DateTimeInsertFromNumber`).
pub fn Model::date_time_insert_from_number(
  key : String,
  clock~ : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  let s = date_time_utc_from_millis()
  date_time_field(key, s, s, ["insert"], clock)
}

///|
/// A modification timestamp (Effect `Model.DateTimeUpdate`): an ISO date-time in
/// `select`, `insert`, `update` and `json`, set to the current time on `clock` when
/// an insert or update value leaves it out, and absent from the JSON payloads.
pub fn Model::date_time_update(
  key : String,
  clock~ : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  let s = date_time_utc_from_string()
  date_time_field(key, s, s, ["insert", "update"], clock)
}

///|
/// `Model::date_time_update` stored as epoch milliseconds (Effect
/// `Model.DateTimeUpdateFromNumber`).
pub fn Model::date_time_update_from_number(
  key : String,
  clock~ : @Concurrent.Clock,
) -> VariantField[@Data.DateTime] {
  let s = date_time_utc_from_millis()
  date_time_field(key, s, s, ["insert", "update"], clock)
}

///|
/// A value stored as JSON text (Effect `Model.JsonFromString`): a JSON string holding
/// the encoded value in the database variants, the encoded value itself in the JSON
/// variants.
pub fn[A] Model::json_from_string(
  key : String,
  schema : Schema[A],
) -> VariantField[A] {
  let text = Schema::from_json_string(schema)
  Model::field(key, [
    ("select", text),
    ("insert", text),
    ("update", text),
    ("json", schema),
    ("jsonCreate", schema),
    ("jsonUpdate", schema),
  ])
}

///|
fn[A] generated_insert(
  key : String,
  schema : Schema[A],
  generate : () -> A,
) -> VariantField[A] {
  Model::generated_by_app(key, schema).with_default(generate, variants=[
    "insert",
  ])
}

///|
/// A UUID v4 primary key assigned by the application (Effect `Model.UuidV4Insert`):
/// present in `select`, `insert`, `update` and `json`, and set to `generate()` when
/// an insert value leaves it out. Pass a secure source, such as
/// `() => secure_random.uuid_v4()` from `@Crypto.SecureRandom`.
pub fn Model::uuid_v4_insert(
  key : String,
  generate~ : () -> String,
  schema~ : Schema[String] = Schema::string().check(is_uuid(version=4)),
) -> VariantField[String] {
  generated_insert(key, schema, generate)
}

///|
/// A UUID v7 primary key assigned by the application (Effect `Model.UuidV7Insert`), as
/// `Model::uuid_v4_insert`; pass a time-ordered source such as
/// `() => secure_random.uuid_v7()`.
pub fn Model::uuid_v7_insert(
  key : String,
  generate~ : () -> String,
  schema~ : Schema[String] = Schema::string().check(is_uuid(version=7)),
) -> VariantField[String] {
  generated_insert(key, schema, generate)
}

///|
/// A 16-byte UUID v4 primary key assigned by the application (Effect
/// `Model.UuidV4BytesInsert`), base64 in JSON; pass a source such as
/// `() => secure_random.uuid_v4_bytes()`.
pub fn Model::uuid_v4_bytes_insert(
  key : String,
  generate~ : () -> Bytes,
  schema~ : Schema[Bytes] = Schema::bytes_from_base64()
    .check(make_filter(b => b.length() == 16, expected="a 16-byte UUID"))
    .with_arbitrary((rng, _) => {
      Bytes::makei(16, _ => rng.next_int(256).to_byte())
    }),
) -> VariantField[Bytes] {
  generated_insert(key, schema, generate)
}
