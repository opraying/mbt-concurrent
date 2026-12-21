/// - **Overlay**: builder-values — Extended `Schema` combinators, `Issue` hooks/builders, and `TestSchema` assertions.

// ---------------------------------------------------------------- SchemaIssue extensions

///|
/// Return value of a rich filter predicate (Effect `Schema.FilterOutput`), normalized into
/// `Issue?` by `Issue::make_single` and `Issue::normalize_filter_output`.
#derive(Eq)
pub(all) enum FilterOutput {
  /// Validation passed.
  Pass
  /// Validation failed with the default check message.
  Fail
  /// Validation failed with a custom message.
  Message(String)
  /// Validation failed with an explicit `Issue`.
  Custom(Issue)
  /// Validation failed with an `Issue` attached at a relative path.
  AtPath(Array[PathSegment], Issue)
  /// Validation produced multiple `FilterOutput` entries.
  Many(Array[FilterOutput])
}

///|
/// Build a `Composite` issue pointing at a single child `key`
/// (Effect `SchemaIssue.makeCompositeAtKey`).
pub fn Issue::make_composite_at_key(
  expected : String,
  key : PathSegment,
  issue : Issue,
  actual? : Json,
) -> Issue {
  Composite(expected~, actual~, issues=[issue.at([key])])
}

///|
/// Convert a single `FilterOutput` into an `Issue?` (Effect `SchemaIssue.makeSingle`).
pub fn Issue::make_single(out : FilterOutput, actual? : Json) -> Issue? {
  match out {
    Pass => None
    Fail => Some(InvalidValue(actual~, message=""))
    Message(msg) => Some(InvalidValue(actual~, message=msg))
    Custom(issue) => Some(issue)
    AtPath(path, issue) => Some(issue.at(path))
    Many(items) =>
      Issue::normalize_filter_output("<filter>", Many(items), actual?)
  }
}

///|
/// Normalize a `FilterOutput` (including `Many`) into a single `Issue?`
/// (Effect `SchemaIssue.normalizeFilterOutput`). Returns `None` if all entries pass,
/// the single `Issue` if one fails, or `Composite` if multiple fail.
pub fn Issue::normalize_filter_output(
  expected : String,
  out : FilterOutput,
  actual? : Json,
) -> Issue? {
  match out {
    Many(items) => {
      let issues : Array[Issue] = []
      for item in items {
        if Issue::make_single(item, actual?) is Some(issue) {
          issues.push(issue)
        }
      }
      match issues.length() {
        0 => None
        1 => Some(issues[0])
        _ => Some(Composite(expected~, actual~, issues~))
      }
    }
    single => Issue::make_single(single, actual?)
  }
}

///|
/// Built-in leaf renderer used by default formatters (Effect `SchemaIssue.defaultLeafHook`).
pub fn Issue::default_leaf_hook(issue : Issue) -> String {
  leaf_message(issue)
}

///|
/// Built-in filter check renderer (Effect `SchemaIssue.defaultCheckHook`): returns `Some(msg)`
/// when the filter's inner issue carries an explicit message, or `None` to fall back to
/// `"Expected <filter>..."`.
pub fn Issue::default_check_hook(issue : Issue) -> String? {
  match issue {
    Filter(issue=inner, ..) =>
      match inner {
        InvalidValue(message~, ..) if message != "" => Some(message)
        Forbidden(message~) if message != "" => Some(message)
        _ => None
      }
    InvalidValue(message~, ..) if message != "" => Some(message)
    Forbidden(message~) if message != "" => Some(message)
    _ => None
  }
}

///|
fn flatten_with_hooks_into(
  issue : Issue,
  path : Array[PathSegment],
  message : String?,
  leaf_hook : (Issue) -> String,
  check_hook : (Issue) -> String?,
  out : Array[FlatIssue],
) -> Unit {
  match issue {
    Filter(actual~, expected~, issue=inner) => {
      let m = match message {
        Some(_) => message
        None =>
          match check_hook(issue) {
            Some(custom) => Some(custom)
            None =>
              match inner {
                InvalidValue(message="", ..) =>
                  Some(expected_message(expected, actual))
                _ => None
              }
          }
      }
      flatten_with_hooks_into(inner, path, m, leaf_hook, check_hook, out)
    }
    Encoding(issue=inner, ..) =>
      flatten_with_hooks_into(inner, path, message, leaf_hook, check_hook, out)
    Pointer(path=p, issue=inner) => {
      let next = path.copy()
      for seg in p {
        next.push(seg)
      }
      flatten_with_hooks_into(inner, next, message, leaf_hook, check_hook, out)
    }
    Composite(issues~, ..) | AnyOf(issues~, ..) if issues.length() > 0 => {
      // Do not let an outer `Filter` message clobber distinct multi-error leaves.
      let child_msg = if issues.length() > 1 { None } else { message }
      for child in issues {
        flatten_with_hooks_into(
          child, path, child_msg, leaf_hook, check_hook, out,
        )
      }
    }
    _ =>
      out.push({
        path,
        message: match message {
          Some(m) => m
          None => leaf_hook(issue)
        },
      })
  }
}

///|
/// Format this `Issue` using customizable `leaf_hook` and `check_hook` callbacks
/// (mirroring Effect `SchemaIssue.makeFormatterDefault` with hooks).
pub fn Issue::format_with_hooks(
  self : Issue,
  leaf_hook~ : (Issue) -> String = Issue::default_leaf_hook,
  check_hook~ : (Issue) -> String? = Issue::default_check_hook,
) -> String {
  let leaves : Array[FlatIssue] = []
  flatten_with_hooks_into(self, [], None, leaf_hook, check_hook, leaves)
  let sb = StringBuilder()
  for i, leaf in leaves {
    if i > 0 {
      sb.write_string("\n")
    }
    sb.write_string(leaf.message)
    if leaf.path.length() > 0 {
      sb.write_string("\n  at ")
      sb.write_string(PathSegment::format_path(leaf.path))
    }
  }
  sb.to_string()
}

// ---------------------------------------------------------------- SchemaParser & Schema core extensions

///|
/// Construct and validate a value of type `A` against this schema, returning `Some(value)`
/// when valid or `None` when validation fails (Effect `SchemaParser.makeOption`).
pub fn[A] Schema::make_option(
  self : Schema[A],
  value : A,
  disable_checks~ : Bool = false,
) -> A? {
  try self.make(value, errors=First, disable_checks~) catch {
    _ => None
  } noraise {
    v => Some(v)
  }
}

///|
/// Construct and validate a value of type `A` against this schema (Effect `Schema.make` /
/// `SchemaParser.make`), returning `value` when valid or raising `SchemaError`.
pub fn[A] Schema::make(
  self : Schema[A],
  value : A,
  errors~ : Errors = All,
  disable_checks~ : Bool = false,
) -> A raise SchemaError {
  self.val(value, Ctx::make(errors, Ignore, disable_checks))
  value
}

///|
/// Declare a custom schema with explicit `decode`, `encode`, and `validate` constructor hooks
/// (Effect `Schema.declareConstructor`).
pub fn[A] Schema::declare_constructor(
  decode~ : (Json) -> A raise,
  encode~ : (A) -> Json raise,
  validate~ : (A) -> Unit raise,
  expected~ : String = "value",
  json_schema? : Json,
  arbitrary? : (@Concurrent.SimRng, Int32) -> A,
) -> Schema[A] {
  let base = Schema::declare_(
    decode~,
    encode~,
    expected~,
    json_schema?,
    arbitrary?,
  )
  {
    ..base,
    val0: (a, _) => {
      validate(a) catch {
        e => raise SchemaError(error_to_issue(e, None))
      }
    },
  }
}

///|
/// Attach annotations directly on the encoded JSON side of a schema (Effect
/// `Schema.annotateEncoded`), supplying `examples` and `default` already in `Json` form.
pub fn[A] Schema::annotate_encoded(
  self : Schema[A],
  title? : String,
  description? : String,
  identifier? : String,
  documentation? : String,
  examples? : ArrayView[Json],
  default? : Json,
  message? : String,
  expected? : String,
) -> Schema[A] {
  let old = self.node.ann
  fn pick_str(new : String?, prev : String?) -> String? {
    match new {
      Some(_) => new
      None => prev
    }
  }

  let next_examples = match examples {
    Some(xs) => xs.to_owned()
    None => old.examples
  }
  let next_default = match default {
    Some(_) => default
    None => old.default
  }
  let ann : Annotations = {
    title: pick_str(title, old.title),
    description: pick_str(description, old.description),
    identifier: pick_str(identifier, old.identifier),
    documentation: pick_str(documentation, old.documentation),
    examples: next_examples,
    default: next_default,
    message: pick_str(message, old.message),
  }
  {
    ..self,
    node: {
      ..self.node,
      ann,
      expected: pick_str(expected, self.node.expected),
    },
  }
}

///|
/// Reverse the decoding and encoding directions of a `Json`-valued schema
/// (Effect `Schema.flip`).
pub fn Schema::flip(self : Schema[Json]) -> Schema[Json] {
  {
    node: { ..self.node, transformed: true, },
    dec0: (j, ctx) => self.enc(j, ctx),
    enc0: (j, ctx) => self.dec(j, ctx),
    val0: (j, ctx) => ignore(self.dec(j, ctx)),
    arb0: g => {
      let a = self.arb(g)
      self.enc(a, Ctx::make(First, Ignore, false))
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

// ---------------------------------------------------------------- Field & Fields extensions

///|
/// Attach key-level metadata annotations to a `Field[A]` (Effect `Schema.annotateKey`),
/// including an optional `message_missing_key` that customizes `MissingKey` failures.
pub fn[A] Field::annotate_key(
  self : Field[A],
  title? : String,
  description? : String,
  documentation? : String,
  message_missing_key? : String,
) -> Field[A] {
  let old = self.prop.node.ann
  fn pick(new : String?, prev : String?) -> String? {
    match new {
      Some(_) => new
      None => prev
    }
  }

  let ann : Annotations = {
    ..old,
    title: pick(title, old.title),
    description: pick(description, old.description),
    documentation: pick(documentation, old.documentation),
    message: pick(message_missing_key, old.message),
  }
  let prop : PropNode = { ..self.prop, node: { ..self.prop.node, ann, }, }
  let key = self.prop.key
  let dec : (Map[String, Json], Ctx, Acc) -> A? raise SchemaError = match
    message_missing_key {
    None => self.dec
    Some(msg) =>
      (obj, ctx, acc) => {
        if !obj.contains(key) && self.prop.required {
          acc.add(InvalidValue(actual=None, message=msg).at([Key(key)]))
          None
        } else {
          (self.dec)(obj, ctx, acc)
        }
      }
  }
  { ..self, prop, dec, }
}

///|
/// Read the key-level annotations attached to a `Field[A]`
/// (Effect `Schema.resolveAnnotationsKey`).
pub fn[A] Field::resolve_annotations_key(self : Field[A]) -> Annotations {
  self.prop.node.ann
}

///|
/// Declare an optional object property `key` with a lazily computed decoded-type default
/// (Effect `Schema.withDecodingDefaultTypeKey`). When `omit_on_encode` is `true`, the key
/// is omitted during encoding.
pub fn[A] Field::with_decoding_default_type_key(
  key : String,
  schema : Schema[A],
  default_value : () -> A,
  omit_on_encode~ : Bool = false,
) -> Field[A] {
  let base = Field::with_default_fn(key, schema, default_value)
  if !omit_on_encode {
    base
  } else {
    { ..base, enc: (_, _, _, _) => (), }
  }
}

///|
/// Declare a constructor-defaulted field (Effect `Schema.withConstructorDefault`) that falls
/// back to `default_value()` when omitted on decode and exports its encoded default.
pub fn[A] Field::with_constructor_default(
  key : String,
  schema : Schema[A],
  default_value : () -> A,
) -> Field[A] {
  Field::with_default_fn(key, schema, default_value)
}

///|
/// Declare a literal discriminator field `key: value` that accepts an omitted or matching tag
/// on decode and omits `key` during encoding (Effect `Schema.tagDefaultOmit`).
pub fn Field::tag_default_omit(key : String, value : String) -> Field[Unit] {
  let lit = Json::string(value)
  let expected = lit.stringify()
  {
    prop: {
      key,
      node: Node::make(ALiteral([lit])),
      required: false,
      default: Some(lit),
    },
    dec: (obj, _, acc) => {
      match obj.get(key) {
        None => Some(())
        Some(String(s)) if s == value => Some(())
        Some(other) => {
          acc.add(InvalidType(expected~, actual=Some(other)).at([Key(key)]))
          None
        }
      }
    },
    enc: (_, _, _, _) => (),
    val: (_, _, _) => (),
    arb: _ => (),
  }
}

///|
/// Combine `self` with `other` by assigning/overriding fields from `other` onto `self`
/// (Effect `Schema.fieldsAssign`). When `other` redeclares an existing key, `other`'s
/// property schema supersedes `self`'s metadata.
pub fn[A, B] Fields::fields_assign(
  self : Fields[A],
  other : Fields[B],
) -> Fields[(A, B)] {
  let overridden : Map[String, Unit] = Map([])
  for p in other.props {
    overridden[p.key] = ()
  }
  let merged_props : Array[PropNode] = []
  for p in self.props {
    if !overridden.contains(p.key) {
      merged_props.push(p)
    }
  }
  for p in other.props {
    merged_props.push(p)
  }
  {
    props: merged_props,
    dec: (obj, ctx, acc) => {
      let a = (self.dec)(obj, ctx, acc)
      let b = (other.dec)(obj, ctx, acc)
      match (a, b) {
        (Some(va), Some(vb)) => Some((va, vb))
        _ => None
      }
    },
    enc: (pair, out, ctx, acc) => {
      (self.enc)(pair.0, out, ctx, acc)
      (other.enc)(pair.1, out, ctx, acc)
    },
    val: (pair, ctx, acc) => {
      (self.val)(pair.0, ctx, acc)
      (other.val)(pair.1, ctx, acc)
    },
    arb: g => ((self.arb)(g), (other.arb)(g)),
  }
}

// ---------------------------------------------------------------- Struct & collection combinators

///|
fn rename_object_keys(j : Json, mapping : Map[String, String]) -> Json {
  match j {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        let next_k = match mapping.get(k) {
          Some(renamed) => renamed
          None => k
        }
        out[next_k] = v
      }
      Json::object(out)
    }
    other => other
  }
}

///|
fn rename_node_keys(node : Node, forward : Map[String, String]) -> Node {
  match node.ast {
    AObject(props) => {
      let next_props = props.map(p => {
        let next_key = match forward.get(p.key) {
          Some(renamed) => renamed
          None => p.key
        }
        { ..p, key: next_key, }
      })
      { ..node, ast: AObject(next_props), }
    }
    _ => node
  }
}

///|
/// Rename object keys in the encoded JSON representation without changing the decoded type
/// (Effect `Schema.encodeKeys`). Each pair `(decoded_key, encoded_key)` maps a decoded field
/// name to its encoded JSON property name.
pub fn[A] Schema::encode_keys(
  self : Schema[A],
  mapping : ArrayView[(String, String)],
) -> Schema[A] {
  let forward : Map[String, String] = Map([])
  let reverse : Map[String, String] = Map([])
  for pair in mapping {
    let (decoded_k, encoded_k) = pair
    forward[decoded_k] = encoded_k
    reverse[encoded_k] = decoded_k
  }
  {
    node: rename_node_keys(self.node, forward),
    dec0: (j, ctx) => self.dec(rename_object_keys(j, reverse), ctx),
    enc0: (a, ctx) => rename_object_keys(self.enc(a, ctx), forward),
    val0: (a, ctx) => self.val(a, ctx),
    arb0: g => self.arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Enrich a decoded value `A` with derived data `B` during decoding, and strip `B` back out
/// during encoding (Effect `Schema.extendTo`).
pub fn[A, B] Schema::extend_to(
  self : Schema[A],
  compute : (A) -> B,
) -> Schema[(A, B)] {
  self.transform(decode=a => (a, compute(a)), encode=pair => pair.0)
}

///|
/// Attach optional minimum and/or maximum length checks to an array schema
/// (Effect `Schema.withArrayLengthConstraints`).
pub fn[A] Schema::with_array_length_constraints(
  self : Schema[Array[A]],
  minimum? : Int32,
  maximum? : Int32,
) -> Schema[Array[A]] {
  match (minimum, maximum) {
    (Some(lo), Some(hi)) => self.check(is_between_length(lo, hi))
    (Some(lo), None) => self.check(is_min_length(lo))
    (None, Some(hi)) => self.check(is_max_length(hi))
    (None, None) => self
  }
}

// ---------------------------------------------------------------- Middleware & error recovery

///|
/// Intercept the decoding pipeline of this schema (Effect `Schema.middlewareDecoding`).
/// `middleware` receives a thunk that runs the inner decode and may inspect, transform,
/// log, or recover from its result.
pub fn[A] Schema::middleware_decoding(
  self : Schema[A],
  middleware : (() -> A raise SchemaError) -> A raise SchemaError,
) -> Schema[A] {
  { ..self, dec0: (j, ctx) => middleware(() => self.dec(j, ctx)), checks: [], }
}

///|
/// Intercept the encoding pipeline of this schema (Effect `Schema.middlewareEncoding`).
/// `middleware` receives a thunk that runs the inner encode and may inspect, transform,
/// log, or recover from its result.
pub fn[A] Schema::middleware_encoding(
  self : Schema[A],
  middleware : (() -> Json raise SchemaError) -> Json raise SchemaError,
) -> Schema[A] {
  { ..self, enc0: (a, ctx) => middleware(() => self.enc(a, ctx)), checks: [], }
}

///|
/// Recover from a decoding failure by producing a fallback `A` or raising a new `SchemaError`
/// (Effect `Schema.catchDecoding`).
pub fn[A] Schema::catch_decoding(
  self : Schema[A],
  recover : (Issue) -> A raise SchemaError,
) -> Schema[A] {
  self.middleware_decoding(run => {
    run() catch {
      SchemaError(issue) => recover(issue)
    }
  })
}

///|
/// Recover from a decoding failure with access to both the `Issue` and the original `Json`
/// input (Effect `Schema.catchDecodingWithContext`).
pub fn[A] Schema::catch_decoding_with_context(
  self : Schema[A],
  recover : (Issue, Json) -> A raise SchemaError,
) -> Schema[A] {
  {
    ..self,
    dec0: (j, ctx) => {
      self.dec(j, ctx) catch {
        SchemaError(issue) => recover(issue, j)
      }
    },
    checks: [],
  }
}

///|
/// Recover from an encoding failure by producing a fallback `Json` or raising a new
/// `SchemaError` (Effect `Schema.catchEncoding`).
pub fn[A] Schema::catch_encoding(
  self : Schema[A],
  recover : (Issue) -> Json raise SchemaError,
) -> Schema[A] {
  self.middleware_encoding(run => {
    run() catch {
      SchemaError(issue) => recover(issue)
    }
  })
}

///|
/// Recover from an encoding failure with access to both the `Issue` and the input value `A`
/// (Effect `Schema.catchEncodingWithContext`).
pub fn[A] Schema::catch_encoding_with_context(
  self : Schema[A],
  recover : (Issue, A) -> Json raise SchemaError,
) -> Schema[A] {
  {
    ..self,
    enc0: (a, ctx) => {
      self.enc(a, ctx) catch {
        SchemaError(issue) => recover(issue, a)
      }
    },
    checks: [],
  }
}

///|
/// Decode JSON `null` to a lazily computed decoded-type `A` default without running the
/// inner decoder on `null` (Effect `Schema.withDecodingDefaultType`).
pub fn[A] Schema::with_decoding_default_type(
  self : Schema[A],
  default_value : () -> A,
) -> Schema[A] {
  let ctx = Ctx::make(First, Ignore, false)
  let encoded_default : Json? = Some(self.enc(default_value(), ctx)) catch {
    _ => None
  }
  {
    node: { ..self.node, ann: { ..self.node.ann, default: encoded_default, }, },
    dec0: (j, c) => {
      match j {
        Null => default_value()
        _ => self.dec(j, c)
      }
    },
    enc0: (a, c) => self.enc(a, c),
    val0: (a, c) => self.val(a, c),
    arb0: g => {
      if g.rng.next_int(4) == 0 {
        default_value()
      } else {
        self.arb(g)
      }
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

// ---------------------------------------------------------------- Additional checks

///|
/// Validate that a `String` satisfies `matches`, and emit `"pattern": pattern` in exported
/// JSON Schema (Effect `Schema.isPattern`, pure-sync without JS `RegExp`).
pub fn is_pattern(
  pattern : String,
  matches~ : (String) -> Bool,
  expected? : String,
) -> Check[String] {
  let label = match expected {
    Some(e) => e
    None => "a string matching the RegExp \{pattern}"
  }
  meta_check(matches, label, [Pattern(pattern)])
}

///|
/// Validate that every key of a `Map[String, V]` decodes against `key_schema`
/// (Effect `Schema.isPropertyNames`), reporting failures at each offending key path.
pub fn[V] is_property_names(
  key_schema : Schema[String],
  expected~ : String = "an object with property names matching the schema",
) -> Check[Map[String, V]] {
  make_filter_issues(
    m => {
      let issues : Array[Issue] = []
      let ctx = Ctx::make(All, Ignore, false)
      for k, _ in m {
        try ignore(key_schema.dec(Json::string(k), ctx)) catch {
          SchemaError(issue) => issues.push(issue.at([Key(k)]))
        } noraise {
          _ => ()
        }
      }
      issues
    },
    expected~,
  )
}

///|
/// Validate that all keys in an `Array[(K, V)]` are unique (Effect `Schema.isUniqueKey`).
pub fn[K : Eq, V] is_unique_key(
  expected~ : String = "an array with unique keys",
) -> Check[Array[(K, V)]] {
  make_filter(
    entries => {
      for i in 0..<entries.length() {
        for j in (i + 1)..<entries.length() {
          if entries[i].0 == entries[j].0 {
            return false
          }
        }
      }
      true
    },
    expected~,
  )
}

// ---------------------------------------------------------------- Canonical codec & format adapters

///|
/// Return the canonical JSON codec for this schema (Effect `Schema.toCodecJson`).
/// In `opraying/concurrent/Schema`, `Schema[A]` already encodes directly to `@json.Json`.
pub fn[A] Schema::to_codec_json(self : Schema[A]) -> Schema[A] {
  self
}

///|
/// Return the isomorphism codec between `A` and its serialized `Json` form
/// (Effect `Schema.toCodecIso`).
pub fn[A] Schema::to_codec_iso(self : Schema[A]) -> Schema[A] {
  self
}

///|
/// Derive a `@Data.Iso[A, Json]` optic from this schema (Effect `Schema.toIso`):
/// `get` encodes a value `A` to `Json`, and `set` decodes `Json` back into `A`.
/// Aborts if encoding or decoding fails; use `to_codec_iso` for checked `SchemaError`
/// handling.
pub fn[A] Schema::to_iso(self : Schema[A]) -> @Data.Iso[A, Json] {
  @Data.Iso::make(
    a => {
      self.encode(a) catch {
        SchemaError(issue) =>
          abort("Schema validation failed: \{issue.format()}")
      }
    },
    j => {
      self.decode_unknown(j) catch {
        SchemaError(issue) =>
          abort("Schema validation failed: \{issue.format()}")
      }
    },
  )
}

///|
/// Return the identity `@Data.Iso[A, A]` over this schema's source (`Type`) side
/// (Effect `Schema.toIsoSource`).
pub fn[A] Schema::to_iso_source(_self : Schema[A]) -> @Data.Iso[A, A] {
  @Data.Iso::id()
}

///|
/// Return the identity `@Data.Iso[@json.Json, @json.Json]` over this schema's focus (`Iso`)
/// side (Effect `Schema.toIsoFocus`).
pub fn[A] Schema::to_iso_focus(
  _self : Schema[A],
) -> @Data.Iso[@json.Json, @json.Json] {
  @Data.Iso::id()
}

///|
/// Override this schema's derived ISO codec with an explicit target codec `to` and
/// `transformation` between `A` and `B` (Effect `Schema.overrideToCodecIso`).
pub fn[A, B] Schema::override_to_codec_iso(
  self : Schema[A],
  to : Schema[B],
  transformation : Transformation[A, B],
) -> Schema[A] {
  let composed = to.decode_to_with(self, transformation)
  {
    ..composed,
    eq_override: self.eq_override,
    fmt_override: self.fmt_override,
  }
}

///|
/// Construct a bidirectional `Transformation[From, @json.Json]` bridging `From` and
/// `encode_to`'s JSON representation via `transformation` (Effect `Schema.link`).
pub fn[From, To] Schema::link(
  encode_to : Schema[To],
  transformation : Transformation[From, To],
) -> Transformation[From, @json.Json] {
  {
    decode: {
      apply: input => {
        match input {
          Some(j) => {
            let to_val = encode_to.decode_unknown(j)
            transformation.decode.run(Some(to_val))
          }
          None => transformation.decode.run(None)
        }
      },
    },
    encode: {
      apply: input => {
        match transformation.encode.run(input) {
          Some(to_val) => Some(encode_to.encode(to_val))
          None => None
        }
      },
    },
  }
}

///|
/// Construct a decode-only `Schema[T]` that decodes through `to` followed by `decode`
/// and forbids encoding with `Issue::Forbidden` (Effect `Schema.linkDecoding`).
pub fn[T, To] Schema::link_decoding(
  to : Schema[To],
  decode : Getter[T, To],
) -> Schema[T] {
  {
    node: { ..to.node, transformed: true, },
    dec0: (j, ctx) => {
      let to_val = to.dec(j, ctx)
      let opt_t = decode.run(Some(to_val)) catch {
        SchemaError(issue) =>
          raise SchemaError(Encoding(actual=Some(j), issue~))
      }
      match opt_t {
        Some(t) => t
        None => raise SchemaError(Encoding(actual=Some(j), issue=MissingKey))
      }
    },
    enc0: (_, _) => {
      raise SchemaError(Forbidden(message="Encoding is not supported"))
    },
    val0: (_, _) => (),
    arb0: g => {
      let to_val = to.arb(g)
      match decode.run(Some(to_val)) {
        Some(t) => t
        None =>
          raise SchemaError(
            Forbidden(message="Arbitrary: link_decoding getter returned None"),
          )
      }
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Extract the decoded type-side schema (Effect `Schema.toType`), preserving all
/// type-side validation, checks, arbitrary generation, and equivalence/formatter overrides.
pub fn[A] Schema::to_type(self : Schema[A]) -> Schema[A] {
  self
}

///|
/// Extract the encoded `Json`-side schema (Effect `Schema.toEncoded`), discarding
/// decoding transformations while retaining the encoded structural shape and constraints.
pub fn[A] Schema::to_encoded(self : Schema[A]) -> Schema[Json] {
  Schema::from_json_schema_document(self.to_json_schema_document())
}

///|
/// Override the `@Data.Equivalence[A]` derived by `Schema::to_equivalence`
/// (Effect `Schema.overrideToEquivalence`).
pub fn[A] Schema::override_to_equivalence(
  self : Schema[A],
  equivalence : @Data.Equivalence[A],
) -> Schema[A] {
  { ..self, eq_override: Some(equivalence), }
}

///|
/// Derive a `@Data.Equivalence[A]` from this schema (Effect `Schema.toEquivalence`):
/// uses any override registered via `override_to_equivalence`, or otherwise compares
/// values structurally through their encoded `Json` representation (treating `NaN == NaN`).
pub fn[A] Schema::to_equivalence(self : Schema[A]) -> @Data.Equivalence[A] {
  match self.eq_override {
    Some(eq) => eq
    None =>
      @Data.Equivalence::make((a, b) => {
        let ja = self.encode(a, disable_checks=true) catch { _ => return false }
        let jb = self.encode(b, disable_checks=true) catch { _ => return false }
        json_eq_with_nan(ja, jb)
      })
  }
}

///|
/// Override the value formatter associated with this schema
/// (Effect `Schema.overrideToFormatter`). Invoked by `Schema::format_value`.
pub fn[A] Schema::override_to_formatter(
  self : Schema[A],
  formatter : (A) -> String,
) -> Schema[A] {
  { ..self, fmt_override: Some(formatter), }
}

///|
/// Format a decoded value `A` using the formatter installed via `override_to_formatter`,
/// or fall back to its stringified encoded JSON representation.
pub fn[A] Schema::format_value(self : Schema[A], value : A) -> String {
  match self.fmt_override {
    Some(fmt) => fmt(value)
    None => {
      let j = self.encode(value, disable_checks=true) catch {
        _ => return "<unformattable>"
      }
      j.stringify()
    }
  }
}

///|
/// Decode a `URLSearchParams` query string through a bracket-path tree into `inner`,
/// and encode `inner`'s JSON object back into a percent-encoded query string
/// (Effect `Schema.fromURLSearchParams`).
pub fn[A] Schema::from_url_search_params(inner : Schema[A]) -> Schema[A] {
  {
    node: {
      ..Node::make(AString),
      expected: Some("a URLSearchParams query string"),
      transformed: true,
    },
    dec0: (j, ctx) => {
      match j {
        String(query) => {
          let tree = Getter::make_tree_record(
            parse_url_search_params_entries(query)[:],
          )
          inner.dec(Json::object(tree), ctx) catch {
            SchemaError(issue) =>
              raise SchemaError(Encoding(actual=Some(j), issue~))
          }
        }
        _ => type_error("string", j)
      }
    },
    enc0: (a, ctx) => {
      let encoded = inner.enc(a, ctx)
      match encoded {
        Object(m) =>
          Json::string(
            encode_url_search_params_entries(
              Getter::collect_bracket_path_entries(m)[:],
            ),
          )
        _ => Json::string("")
      }
    },
    val0: (a, ctx) => inner.val(a, ctx),
    arb0: g => inner.arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Decode `FormData` entries (`[["k", v], ...]` or flat bracket-path JSON object)
/// through a bracket-path tree into `inner`, and encode `inner`'s JSON object back into
/// flat `[["k", v], ...]` bracket-path entries (Effect `Schema.fromFormData`).
pub fn[A] Schema::from_form_data(inner : Schema[A]) -> Schema[A] {
  {
    node: {
      ..Node::make(ADeclare(None)),
      expected: Some("form data"),
      transformed: true,
    },
    dec0: (j, ctx) => {
      let entries : Array[(String, Json)] = match j {
        Array(items) => {
          let out : Array[(String, Json)] = []
          for item in items {
            match item {
              Array(pair) if pair.length() == 2 =>
                match pair[0] {
                  String(k) => out.push((k, pair[1]))
                  _ => type_error("a [string, value] form entry", item)
                }
              _ => type_error("a [string, value] form entry", item)
            }
          }
          out
        }
        Object(m) => {
          let out : Array[(String, Json)] = []
          for k, v in m {
            out.push((k, v))
          }
          out
        }
        _ => type_error("form data", j)
      }
      let tree = Getter::make_tree_record(entries[:])
      inner.dec(Json::object(tree), ctx) catch {
        SchemaError(issue) =>
          raise SchemaError(Encoding(actual=Some(j), issue~))
      }
    },
    enc0: (a, ctx) => {
      let encoded = inner.enc(a, ctx)
      match encoded {
        Object(m) => {
          let entries = Getter::collect_bracket_path_entries(m)
          Json::array(
            entries.map(pair => Json::array([Json::string(pair.0), pair.1])),
          )
        }
        _ => Json::array([])
      }
    },
    val0: (a, ctx) => inner.val(a, ctx),
    arb0: g => inner.arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Allow an array schema to decode from either a JSON array OR a single bare JSON element
/// (wrapped as `[element]`, Effect `Schema.toCodecArrayFromSingle`). Encoding still emits
/// a JSON array.
pub fn[A] Schema::to_codec_array_from_single(
  self : Schema[Array[A]],
) -> Schema[Array[A]] {
  {
    ..self,
    dec0: (j, ctx) => {
      match j {
        Array(_) => self.dec(j, ctx)
        single => self.dec(Json::array([single]), ctx)
      }
    },
    checks: [],
  }
}

///|
fn has_suspend_cell(cells : Array[SuspendCell], cell : SuspendCell) -> Bool {
  for c in cells {
    if physical_equal(c, cell) {
      return true
    }
  }
  false
}

///|
fn node_accepts_null_inner(node : Node, seen : Array[SuspendCell]) -> Bool {
  match node.ast {
    ANull | AUnknown | ADeclare(_) => true
    ALiteral(values) => values.contains(Json::null())
    AUnion(members, _) => {
      for m in members {
        if node_accepts_null_inner(m, seen) {
          return true
        }
      }
      false
    }
    ASuspend(cell) => {
      if has_suspend_cell(seen, cell) {
        return false
      }
      seen.push(cell)
      let res = node_accepts_null_inner(cell.force(), seen)
      ignore(seen.pop())
      res
    }
    _ => false
  }
}

///|
fn node_accepts_null(node : Node) -> Bool {
  node_accepts_null_inner(node, [])
}

///|
fn normalize_go_json_inner(
  node : Node,
  j : Json,
  depth : Int32,
  active : Array[SuspendCell],
) -> Json {
  if depth >= SCHEMA_MAX_RECURSION {
    return j
  }
  match node.ast {
    AArray(elem) =>
      match j {
        Null => Json::array([])
        Array(xs) =>
          Json::array(
            xs.map(x => normalize_go_json_inner(elem, x, depth + 1, [])),
          )
        other => other
      }
    ATuple(elems) =>
      match j {
        Array(xs) => {
          let out : Array[Json] = []
          for i, x in xs {
            if i < elems.length() {
              out.push(normalize_go_json_inner(elems[i], x, depth + 1, []))
            } else {
              out.push(x)
            }
          }
          Json::array(out)
        }
        other => other
      }
    ARecord(val_node, _) =>
      match j {
        Null => Json::empty_object()
        Object(m) => {
          let out : Map[String, Json] = Map([])
          for k, v in m {
            out[k] = normalize_go_json_inner(val_node, v, depth + 1, [])
          }
          Json::object(out)
        }
        other => other
      }
    AObject(props) =>
      match j {
        Object(m) => {
          let prop_map : Map[String, PropNode] = Map([])
          for p in props {
            prop_map[p.key] = p
          }
          let out : Map[String, Json] = Map([])
          for k, v in m {
            match prop_map.get(k) {
              Some(p) =>
                if !p.required && v is Null && !node_accepts_null(p.node) {
                  ()
                } else {
                  out[k] = normalize_go_json_inner(p.node, v, depth + 1, [])
                }
              None => out[k] = v
            }
          }
          Json::object(out)
        }
        other => other
      }
    AUnion(members, _) => {
      if j is Null {
        if node_accepts_null(node) {
          return j
        }
        for m in members {
          let norm = normalize_go_json_inner(m, j, depth + 1, active)
          if norm != j && m.accepts(norm) {
            return norm
          }
        }
        return j
      }
      for m in members {
        if m.accepts(j) {
          let norm = normalize_go_json_inner(m, j, depth + 1, active)
          if norm != j {
            return norm
          }
        }
      }
      j
    }
    ASuspend(cell) => {
      if has_suspend_cell(active, cell) {
        return j
      }
      active.push(cell)
      let res = normalize_go_json_inner(cell.force(), j, depth + 1, active)
      ignore(active.pop())
      res
    }
    _ => j
  }
}

///|
fn normalize_go_json(node : Node, j : Json) -> Json {
  normalize_go_json_inner(node, j, 0, [])
}

///|
/// Derive a Go-JSON-compatible codec (Effect `Schema.toCodecGoJson`) that normalizes Go's
/// `null` slices to `[]`, `null` maps to `{}`, and `null` optional object fields to omitted
/// keys before decoding. Encoding and attached checks are preserved.
pub fn[A] Schema::to_codec_go_json(self : Schema[A]) -> Schema[A] {
  {
    ..self,
    dec0: (j, ctx) => (self.dec0)(normalize_go_json(self.node, j), ctx),
  }
}

///|
fn coerce_from_string_tree_inner(
  node : Node,
  j : Json,
  depth : Int32,
  active : Array[SuspendCell],
) -> Json {
  if depth >= SCHEMA_MAX_RECURSION {
    return j
  }
  match node.ast {
    ANumber | AInteger =>
      match j {
        String(s) => {
          let trimmed = trim_string(s)
          if trimmed.length() > 0 {
            let parsed : Double? = Some(@string.parse_double(trimmed)) catch {
              _ => None
            }
            match parsed {
              Some(d) => Json::number(d)
              None => j
            }
          } else {
            j
          }
        }
        other => other
      }
    ABoolean =>
      match j {
        String("true") => Json::boolean(true)
        String("false") => Json::boolean(false)
        other => other
      }
    ANull =>
      match j {
        String("null") => Json::null()
        other => other
      }
    ALiteral(values) =>
      match j {
        String(_) => {
          if values.contains(j) {
            return j
          }
          for v in values {
            if stringify_json_leaves(v) == j {
              return v
            }
          }
          j
        }
        other => other
      }
    AArray(elem) =>
      match j {
        Array(xs) =>
          Json::array(
            xs.map(x => coerce_from_string_tree_inner(elem, x, depth + 1, [])),
          )
        other => other
      }
    ATuple(elems) =>
      match j {
        Array(xs) => {
          let out : Array[Json] = []
          for i, x in xs {
            if i < elems.length() {
              out.push(
                coerce_from_string_tree_inner(elems[i], x, depth + 1, []),
              )
            } else {
              out.push(x)
            }
          }
          Json::array(out)
        }
        other => other
      }
    ARecord(val_node, _) =>
      match j {
        Object(m) => {
          let out : Map[String, Json] = Map([])
          for k, v in m {
            out[k] = coerce_from_string_tree_inner(val_node, v, depth + 1, [])
          }
          Json::object(out)
        }
        other => other
      }
    AObject(props) =>
      match j {
        Object(m) => {
          let prop_map : Map[String, PropNode] = Map([])
          for p in props {
            prop_map[p.key] = p
          }
          let out : Map[String, Json] = Map([])
          for k, v in m {
            match prop_map.get(k) {
              Some(p) =>
                out[k] = coerce_from_string_tree_inner(p.node, v, depth + 1, [])
              None => out[k] = v
            }
          }
          Json::object(out)
        }
        other => other
      }
    AUnion(members, _) =>
      match j {
        Object(_) | Array(_) => {
          let mut any_accepted = false
          for m in members {
            if m.accepts(j) {
              any_accepted = true
              let coerced = coerce_from_string_tree_inner(
                m,
                j,
                depth + 1,
                active,
              )
              if coerced != j {
                return coerced
              }
            }
          }
          if !any_accepted {
            for m in members {
              let coerced = coerce_from_string_tree_inner(
                m,
                j,
                depth + 1,
                active,
              )
              if coerced != j && m.accepts(coerced) {
                return coerced
              }
            }
          }
          j
        }
        _ => {
          for m in members {
            if m.accepts(j) {
              return j
            }
          }
          for m in members {
            let coerced = coerce_from_string_tree_inner(m, j, depth + 1, active)
            if coerced != j && m.accepts(coerced) {
              return coerced
            }
          }
          j
        }
      }
    ASuspend(cell) => {
      if has_suspend_cell(active, cell) {
        return j
      }
      active.push(cell)
      let res = coerce_from_string_tree_inner(
        cell.force(),
        j,
        depth + 1,
        active,
      )
      ignore(active.pop())
      res
    }
    _ => j
  }
}

///|
fn coerce_from_string_tree(node : Node, j : Json) -> Json {
  coerce_from_string_tree_inner(node, j, 0, [])
}

///|
fn stringify_json_leaves(j : Json) -> Json {
  match j {
    String(_) => j
    Number(n, ..) => Json::string(n.to_string())
    True => Json::string("true")
    False => Json::string("false")
    Null => Json::string("null")
    Array(xs) => Json::array(xs.map(stringify_json_leaves))
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        out[k] = stringify_json_leaves(v)
      }
      Json::object(out)
    }
  }
}

///|
/// Convert this schema to a StringTree codec (Effect `Schema.toCodecStringTree`) where
/// stringified leaf values (numbers, booleans, nulls) are parsed on decode and emitted as
/// strings on encode while preserving nested object/array structure and attached checks.
pub fn[A] Schema::to_codec_string_tree(self : Schema[A]) -> Schema[A] {
  {
    ..self,
    dec0: (j, ctx) => (self.dec0)(coerce_from_string_tree(self.node, j), ctx),
    enc0: (a, ctx) => stringify_json_leaves((self.enc0)(a, ctx)),
  }
}

///|
fn escape_xml_text(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    match c {
      '&' => sb.write_string("&amp;")
      '<' => sb.write_string("&lt;")
      '>' => sb.write_string("&gt;")
      '"' => sb.write_string("&quot;")
      '\'' => sb.write_string("&apos;")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn repeat_indent(unit : String, depth : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<depth {
    sb.write_string(unit)
  }
  sb.to_string()
}

///|
fn render_xml_node(
  tag : String,
  j : Json,
  array_item_name : String,
  pretty : Bool,
  indent : String,
  sort_keys : Bool,
  depth : Int32,
  sb : StringBuilder,
) -> Unit {
  let pad = if pretty { repeat_indent(indent, depth) } else { "" }
  let nl = if pretty { "\n" } else { "" }
  match j {
    Null => sb.write_string("\{pad}<\{tag}/>")
    True => sb.write_string("\{pad}<\{tag}>true</\{tag}>")
    False => sb.write_string("\{pad}<\{tag}>false</\{tag}>")
    Number(n, ..) => sb.write_string("\{pad}<\{tag}>\{n}</\{tag}>")
    String(s) => sb.write_string("\{pad}<\{tag}>\{escape_xml_text(s)}</\{tag}>")
    Array(xs) =>
      if xs.length() == 0 {
        sb.write_string("\{pad}<\{tag}/>")
      } else {
        sb.write_string("\{pad}<\{tag}>\{nl}")
        for i, item in xs {
          render_xml_node(
            array_item_name,
            item,
            array_item_name,
            pretty,
            indent,
            sort_keys,
            depth + 1,
            sb,
          )
          if pretty {
            sb.write_string("\n")
          }
          ignore(i)
        }
        sb.write_string("\{pad}</\{tag}>")
      }
    Object(m) => {
      let keys : Array[String] = []
      for k, _ in m {
        keys.push(k)
      }
      if sort_keys {
        keys.sort()
      }
      if keys.length() == 0 {
        sb.write_string("\{pad}<\{tag}/>")
      } else {
        sb.write_string("\{pad}<\{tag}>\{nl}")
        for k in keys {
          if m.get(k) is Some(v) {
            render_xml_node(
              k,
              v,
              array_item_name,
              pretty,
              indent,
              sort_keys,
              depth + 1,
              sb,
            )
            if pretty {
              sb.write_string("\n")
            }
          }
        }
        sb.write_string("\{pad}</\{tag}>")
      }
    }
  }
}

///|
/// Derive a synchronous XML encoder for this schema (Effect `Schema.toEncoderXml`).
/// Encodes `A` to `Json` via `self.encode` and renders an XML string.
pub fn[A] Schema::to_encoder_xml(
  self : Schema[A],
  root_name~ : String = "root",
  array_item_name~ : String = "item",
  pretty~ : Bool = true,
  indent~ : String = "  ",
  sort_keys~ : Bool = true,
) -> (A) -> String raise SchemaError {
  value => {
    let encoded = self.encode(value)
    let sb = StringBuilder()
    render_xml_node(
      root_name, encoded, array_item_name, pretty, indent, sort_keys, 0, sb,
    )
    sb.to_string()
  }
}

///|
/// Derive a `@Data.Differ[A, @Data.JsonPatch]` for values described by this schema
/// (Effect `Schema.toDifferJsonPatch`): diffs two values via their encoded JSON
/// representation and applies patches back through `decode`.
pub fn[A] Schema::to_differ_json_patch(
  self : Schema[A],
) -> @Data.Differ[A, @Data.JsonPatch] {
  @Data.Differ::make(
    empty=@Data.JsonPatch::empty(),
    diff=(old_val, new_val) => {
      let old_json = self.encode(old_val) catch {
        _ => return @Data.JsonPatch::empty()
      }
      let new_json = self.encode(new_val) catch {
        _ => return @Data.JsonPatch::empty()
      }
      @Data.JsonPatch::get(old_json, new_json)
    },
    combine=(p1, p2) => p1.concat(p2),
    patch=(p, old_val) => {
      if p.is_empty() {
        return old_val
      }
      let old_json = self.encode(old_val) catch { _ => return old_val }
      let next_json = p.apply(old_json) catch { _ => return old_val }
      self.decode(next_json) catch {
        _ => old_val
      }
    },
  )
}

// ---------------------------------------------------------------- testing/TestSchema

///|
/// Pure-sync assertion helper for testing a `Schema[A]`'s decoding, encoding, construction,
/// arbitrary generation, and encode-then-decode round trips (Effect `testing/TestSchema`).
pub struct TestSchema[A] {
  priv schema : Schema[A]
}

///|
/// Wrap a `Schema[A]` in a `TestSchema[A]` assertion harness (Effect `new TestSchema.Asserts(schema)`).
pub fn[A] TestSchema::make(schema : Schema[A]) -> TestSchema[A] {
  { schema, }
}

///|
/// Return the underlying `Schema[A]` held by this `TestSchema`.
pub fn[A] TestSchema::schema(self : TestSchema[A]) -> Schema[A] {
  self.schema
}

///|
/// Assert that `Schema::make` succeeds on `value`.
pub fn[A] TestSchema::assert_make(
  self : TestSchema[A],
  value : A,
) -> A raise Failure {
  self.schema.make(value) catch {
    SchemaError(issue) =>
      fail("TestSchema::assert_make failed:\n\{issue.format()}")
  }
}

///|
/// Assert that `Schema::make` fails on `value`, optionally verifying that the formatted
/// issue contains `expected_message`.
pub fn[A] TestSchema::assert_make_fail(
  self : TestSchema[A],
  value : A,
  expected_message? : String,
) -> Issue raise Failure {
  try self.schema.make(value) catch {
    SchemaError(issue) => {
      if expected_message is Some(msg) {
        let formatted = issue.format()
        if !formatted.contains(msg) {
          fail(
            "TestSchema::assert_make_fail: expected message containing \{msg.to_string()}, got:\n\{formatted}",
          )
        }
      }
      issue
    }
  } noraise {
    _ => fail("TestSchema::assert_make_fail: expected failure, but succeeded")
  }
}

///|
/// Assert that decoding `input` succeeds and equals `expected`.
pub fn[A : Eq] TestSchema::assert_decode(
  self : TestSchema[A],
  input : Json,
  expected : A,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
) -> Unit raise Failure {
  let actual = self.schema.decode_unknown(input, errors~, on_excess_property~) catch {
    SchemaError(issue) =>
      fail("TestSchema::assert_decode failed:\n\{issue.format()}")
  }
  if actual != expected {
    fail("TestSchema::assert_decode mismatch for input \{input.stringify()}")
  }
}

///|
/// Assert that decoding `input` fails, optionally checking that the formatted issue
/// contains `expected_message`, and return the resulting `Issue`.
pub fn[A] TestSchema::assert_decode_fail(
  self : TestSchema[A],
  input : Json,
  expected_message? : String,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
) -> Issue raise Failure {
  try self.schema.decode_unknown(input, errors~, on_excess_property~) catch {
    SchemaError(issue) => {
      if expected_message is Some(msg) {
        let formatted = issue.format()
        if !formatted.contains(msg) {
          fail(
            "TestSchema::assert_decode_fail: expected message containing \{msg}, got:\n\{formatted}",
          )
        }
      }
      issue
    }
  } noraise {
    _ => fail("TestSchema::assert_decode_fail: expected failure, but succeeded")
  }
}

///|
/// Assert that encoding `value` succeeds and equals `expected`.
pub fn[A] TestSchema::assert_encode(
  self : TestSchema[A],
  value : A,
  expected : Json,
  errors~ : Errors = All,
) -> Unit raise Failure {
  let actual = self.schema.encode(value, errors~) catch {
    SchemaError(issue) =>
      fail("TestSchema::assert_encode failed:\n\{issue.format()}")
  }
  if actual != expected {
    fail(
      "TestSchema::assert_encode mismatch: expected \{expected.stringify()}, got \{actual.stringify()}",
    )
  }
}

///|
/// Assert that encoding `value` fails, optionally checking that the formatted issue
/// contains `expected_message`, and return the resulting `Issue`.
pub fn[A] TestSchema::assert_encode_fail(
  self : TestSchema[A],
  value : A,
  expected_message? : String,
  errors~ : Errors = All,
) -> Issue raise Failure {
  try self.schema.encode(value, errors~) catch {
    SchemaError(issue) => {
      if expected_message is Some(msg) {
        let formatted = issue.format()
        if !formatted.contains(msg) {
          fail(
            "TestSchema::assert_encode_fail: expected message containing \{msg}, got:\n\{formatted}",
          )
        }
      }
      issue
    }
  } noraise {
    _ => fail("TestSchema::assert_encode_fail: expected failure, but succeeded")
  }
}

///|
fn json_eq_with_nan(a : Json, b : Json) -> Bool {
  match (a, b) {
    (Number(x, ..), Number(y, ..)) => (x.is_nan() && y.is_nan()) || x == y
    (Array(xs), Array(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i in 0..<xs.length() {
        if !json_eq_with_nan(xs[i], ys[i]) {
          return false
        }
      }
      true
    }
    (Object(mx), Object(my)) => {
      if mx.length() != my.length() {
        return false
      }
      for k, vx in mx {
        match my.get(k) {
          Some(vy) => if !json_eq_with_nan(vx, vy) { return false }
          None => return false
        }
      }
      true
    }
    _ => a == b
  }
}

///|
/// Generate `runs` deterministic arbitrary values from `self.schema`, encode each to `Json`,
/// decode back, and re-encode to verify both `A -> Encoded -> A` (with `NaN`-aware equality)
/// and `Encoded -> A -> Encoded` round-trip fidelity (Effect `TestSchema.Asserts.verifyRoundTrip`).
pub fn[A : Eq] TestSchema::verify_round_trip(
  self : TestSchema[A],
  seed~ : UInt64 = 1UL,
  runs~ : Int32 = 20,
) -> Unit raise Failure {
  let samples = self.schema.sample(seed~, count=runs) catch {
    SchemaError(issue) =>
      fail("TestSchema::verify_round_trip sampling failed:\n\{issue.format()}")
  }
  for i, value in samples {
    let encoded = self.schema.encode(value) catch {
      SchemaError(issue) =>
        fail(
          "TestSchema::verify_round_trip encode failed at run \{i}:\n\{issue.format()}",
        )
    }
    let decoded = self.schema.decode_unknown(encoded) catch {
      SchemaError(issue) =>
        fail(
          "TestSchema::verify_round_trip decode failed at run \{i} for \{encoded.stringify()}:\n\{issue.format()}",
        )
    }
    let re_encoded = self.schema.encode(decoded) catch {
      SchemaError(issue) =>
        fail(
          "TestSchema::verify_round_trip re-encode failed at run \{i}:\n\{issue.format()}",
        )
    }
    if !json_eq_with_nan(re_encoded, encoded) {
      fail(
        "TestSchema::verify_round_trip Encoded -> A -> Encoded mismatch at run \{i}: expected \{encoded.stringify()}, got \{re_encoded.stringify()}",
      )
    }
    let same_value = decoded == value || (value != value && decoded != decoded)
    if !same_value {
      fail(
        "TestSchema::verify_round_trip mismatch at run \{i} for encoded \{encoded.stringify()}",
      )
    }
  }
}

///|
/// Generate `runs` deterministic arbitrary values from `self.schema` and assert every
/// generated value passes `Schema::is_valid` (Effect `TestSchema.Asserts.arbitrary().verifyGeneration`).
pub fn[A] TestSchema::verify_generation(
  self : TestSchema[A],
  seed~ : UInt64 = 1UL,
  runs~ : Int32 = 20,
) -> Unit raise Failure {
  let samples = self.schema.sample(seed~, count=runs) catch {
    SchemaError(issue) =>
      fail("TestSchema::verify_generation sampling failed:\n\{issue.format()}")
  }
  for i, value in samples {
    if !self.schema.is_valid(value) {
      fail("TestSchema::verify_generation invalid sample at run \{i}")
    }
  }
}
