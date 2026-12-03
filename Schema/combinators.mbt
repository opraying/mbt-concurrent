/// - **Overlay**: builder-values — composite schemas: nullable, defaults, arrays, tuples, records, structs, and unions.

///|
/// Union matching mode for `Schema::union`: `AnyOf` accepts the first matching member (default),
/// while `OneOf` requires that exactly one member matches.
#derive(Eq, @debug.Debug)
pub(all) enum UnionMode {
  AnyOf
  OneOf
}

///|
fn collection_len_bounds(g : GenCtx, default_max : Int32) -> (Int32, Int32) {
  let mut min = 0
  let mut max = -1
  for h in g.hints {
    match h {
      MinLength(n) => if n > min { min = n }
      MaxLength(n) => if max < 0 || n < max { max = n }
      _ => ()
    }
  }
  let hi = if max >= 0 {
    @cmp.maximum(min, max)
  } else {
    min + @cmp.minimum(g.size, default_max)
  }
  (min, hi)
}

///|
fn Node::has_suspend(self : Node) -> Bool {
  match self.ast {
    ASuspend(_) => true
    AArray(elem) => elem.has_suspend()
    ATuple(elems) => elems.iter().any(e => e.has_suspend())
    ARecord(val, _) => val.has_suspend()
    AObject(props) => props.iter().any(p => p.node.has_suspend())
    AUnion(members, _) => members.iter().any(m => m.has_suspend())
    _ => false
  }
}

// ---------------------------------------------------------------- nullable & defaults

///|
/// Accept `null` as `None` and any value matching `self` as `Some(value)`
/// (Effect `Schema.NullOr` / `Schema.OptionFromNullOr`).
#alias(null_or)
#alias(option_from_null_or)
#alias(option_from_nullish_or)
pub fn[A] Schema::nullable(self : Schema[A]) -> Schema[A?] {
  let node = Node::make(AUnion([self.node, Node::make(ANull)], false))
  {
    node,
    dec0: (j, ctx) => {
      match j {
        Null => None
        _ =>
          Some(
            self.dec(j, ctx) catch {
              // A type mismatch of the whole value reports the union, as
              // Effect's `NullOr` does ("Expected number | null").
              SchemaError(InvalidType(expected~, actual~)) =>
                raise SchemaError(
                  InvalidType(expected=expected + " | null", actual~),
                )
              e => raise e
            },
          )
      }
    },
    enc0: (opt, ctx) => {
      match opt {
        None => Json::null()
        Some(a) => self.enc(a, ctx)
      }
    },
    val0: (opt, ctx) => {
      match opt {
        None => ()
        Some(a) => self.val(a, ctx)
      }
    },
    arb0: g => {
      if g.rng.next_int(4) == 0 {
        None
      } else {
        Some(self.arb(g.child()))
      }
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Decode `null` to `default` while delegating all non-null inputs to `self`, and record
/// `default` in the schema's annotations (Effect `withDecodingDefault`).
#alias(with_decoding_default)
pub fn[A] Schema::with_default(self : Schema[A], default : A) -> Schema[A] {
  let annotated = self.annotate(default~)
  {
    ..annotated,
    dec0: (j, ctx) => {
      match j {
        Null => default
        _ => self.dec(j, ctx)
      }
    },
    enc0: (a, ctx) => self.enc(a, ctx),
    val0: (a, ctx) => self.val(a, ctx),
    arb0: g => self.arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

// ---------------------------------------------------------------- arrays, chunks & tuples

///|
/// Schema for a JSON array of elements decoded by `self` (Effect `Schema.Array`).
/// Element issues are accumulated with their array index path.
pub fn[A] Schema::array(self : Schema[A]) -> Schema[Array[A]] {
  {
    node: Node::make(AArray(self.node)),
    dec0: (j, ctx) => {
      match j {
        Array(xs) => {
          let acc = Acc::make(ctx, "array", Some(j))
          let out : Array[A] = []
          for i, item in xs {
            match acc.attempt(Index(i), () => self.dec(item, ctx)) {
              Some(v) => out.push(v)
              None => ()
            }
          }
          acc.finish()
          out
        }
        _ => type_error("array", j)
      }
    },
    enc0: (xs, ctx) => {
      let acc = Acc::make(ctx, "array", None)
      let out : Array[Json] = []
      for i, item in xs {
        match acc.attempt(Index(i), () => self.enc(item, ctx)) {
          Some(v) => out.push(v)
          None => ()
        }
      }
      acc.finish()
      Json::array(out)
    },
    val0: (xs, ctx) => {
      let acc = Acc::make(ctx, "array", None)
      for i, item in xs {
        ignore(acc.attempt(Index(i), () => self.val(item, ctx)))
      }
      acc.finish()
    },
    arb0: g => {
      let (lo, hi) = collection_len_bounds(g, 6)
      let n = rand_between(g.rng, lo, hi)
      let out : Array[A] = []
      for _ in 0..<n {
        out.push(self.arb(g.smaller()))
      }
      out
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema for a JSON array containing at least one element (Effect `Schema.NonEmptyArray`).
pub fn[A] Schema::non_empty_array(self : Schema[A]) -> Schema[Array[A]] {
  // Effect's NonEmptyArray is a tuple with a rest element: an empty array is
  // missing its first element ("Missing key at [0]"), and JSON Schema has
  // `prefixItems` plus `minItems: 1`.
  let first_element : Check[Array[A]] = {
    run: (xs, _) => {
      if xs.is_empty() {
        [Pointer(path=[Index(0)], issue=MissingKey)]
      } else {
        []
      }
    },
    expected: "a non-empty array",
    metas: [MinLength(1), NonEmptyRest],
    aborts: true,
  }
  self.array().check(first_element)
}

///|
/// Schema for a JSON array with no duplicate elements (Effect `Schema.UniqueArray`).
pub fn[A : Eq] Schema::unique_array(self : Schema[A]) -> Schema[Array[A]] {
  self.array().check(is_unique())
}

///|
/// Schema for an immutable `@Data.Chunk[A]` encoded as a JSON array (Effect `Schema.Chunk`).
pub fn[A] Schema::chunk(self : Schema[A]) -> Schema[@Data.Chunk[A]] {
  self
  .array()
  .transform(decode=xs => @Data.Chunk::from_view(xs), encode=chunk => {
    chunk.to_array()
  })
}

///|
fn check_tuple_excess(
  xs : Array[Json],
  arity : Int32,
  acc : Acc,
) -> Unit raise SchemaError {
  if xs.length() > arity {
    for i in arity..<xs.length() {
      acc.add(UnexpectedKey(actual=xs[i]).at([Index(i)]))
    }
  }
}

///|
fn[A] decode_tuple_slot(
  xs : Array[Json],
  index : Int32,
  schema : Schema[A],
  ctx : Ctx,
  acc : Acc,
) -> A? raise SchemaError {
  if index < xs.length() {
    acc.attempt(Index(index), () => schema.dec(xs[index], ctx))
  } else {
    acc.add(MissingKey.at([Index(index)]))
    None
  }
}

///|
/// Schema for a fixed 2-element JSON tuple (Effect `Schema.Tuple`).
pub fn[A, B] Schema::tuple2(s1 : Schema[A], s2 : Schema[B]) -> Schema[(A, B)] {
  {
    node: Node::make(ATuple([s1.node, s2.node])),
    dec0: (j, ctx) => {
      match j {
        Array(xs) => {
          let acc = Acc::make(ctx, "tuple", Some(j))
          let v1 = decode_tuple_slot(xs, 0, s1, ctx, acc)
          let v2 = decode_tuple_slot(xs, 1, s2, ctx, acc)
          check_tuple_excess(xs, 2, acc)
          acc.finish()
          (v1.unwrap(), v2.unwrap())
        }
        _ => type_error("array", j)
      }
    },
    enc0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      let j1 = acc.attempt(Index(0), () => s1.enc(t.0, ctx))
      let j2 = acc.attempt(Index(1), () => s2.enc(t.1, ctx))
      acc.finish()
      Json::array([j1.unwrap(), j2.unwrap()])
    },
    val0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      ignore(acc.attempt(Index(0), () => s1.val(t.0, ctx)))
      ignore(acc.attempt(Index(1), () => s2.val(t.1, ctx)))
      acc.finish()
    },
    arb0: g => (s1.arb(g.smaller()), s2.arb(g.smaller())),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema for a fixed 3-element JSON tuple (Effect `Schema.Tuple`).
pub fn[A, B, C] Schema::tuple3(
  s1 : Schema[A],
  s2 : Schema[B],
  s3 : Schema[C],
) -> Schema[(A, B, C)] {
  {
    node: Node::make(ATuple([s1.node, s2.node, s3.node])),
    dec0: (j, ctx) => {
      match j {
        Array(xs) => {
          let acc = Acc::make(ctx, "tuple", Some(j))
          let v1 = decode_tuple_slot(xs, 0, s1, ctx, acc)
          let v2 = decode_tuple_slot(xs, 1, s2, ctx, acc)
          let v3 = decode_tuple_slot(xs, 2, s3, ctx, acc)
          check_tuple_excess(xs, 3, acc)
          acc.finish()
          (v1.unwrap(), v2.unwrap(), v3.unwrap())
        }
        _ => type_error("array", j)
      }
    },
    enc0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      let j1 = acc.attempt(Index(0), () => s1.enc(t.0, ctx))
      let j2 = acc.attempt(Index(1), () => s2.enc(t.1, ctx))
      let j3 = acc.attempt(Index(2), () => s3.enc(t.2, ctx))
      acc.finish()
      Json::array([j1.unwrap(), j2.unwrap(), j3.unwrap()])
    },
    val0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      ignore(acc.attempt(Index(0), () => s1.val(t.0, ctx)))
      ignore(acc.attempt(Index(1), () => s2.val(t.1, ctx)))
      ignore(acc.attempt(Index(2), () => s3.val(t.2, ctx)))
      acc.finish()
    },
    arb0: g => (s1.arb(g.smaller()), s2.arb(g.smaller()), s3.arb(g.smaller())),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema for a fixed 4-element JSON tuple (Effect `Schema.Tuple`).
pub fn[A, B, C, D] Schema::tuple4(
  s1 : Schema[A],
  s2 : Schema[B],
  s3 : Schema[C],
  s4 : Schema[D],
) -> Schema[(A, B, C, D)] {
  {
    node: Node::make(ATuple([s1.node, s2.node, s3.node, s4.node])),
    dec0: (j, ctx) => {
      match j {
        Array(xs) => {
          let acc = Acc::make(ctx, "tuple", Some(j))
          let v1 = decode_tuple_slot(xs, 0, s1, ctx, acc)
          let v2 = decode_tuple_slot(xs, 1, s2, ctx, acc)
          let v3 = decode_tuple_slot(xs, 2, s3, ctx, acc)
          let v4 = decode_tuple_slot(xs, 3, s4, ctx, acc)
          check_tuple_excess(xs, 4, acc)
          acc.finish()
          (v1.unwrap(), v2.unwrap(), v3.unwrap(), v4.unwrap())
        }
        _ => type_error("array", j)
      }
    },
    enc0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      let j1 = acc.attempt(Index(0), () => s1.enc(t.0, ctx))
      let j2 = acc.attempt(Index(1), () => s2.enc(t.1, ctx))
      let j3 = acc.attempt(Index(2), () => s3.enc(t.2, ctx))
      let j4 = acc.attempt(Index(3), () => s4.enc(t.3, ctx))
      acc.finish()
      Json::array([j1.unwrap(), j2.unwrap(), j3.unwrap(), j4.unwrap()])
    },
    val0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      ignore(acc.attempt(Index(0), () => s1.val(t.0, ctx)))
      ignore(acc.attempt(Index(1), () => s2.val(t.1, ctx)))
      ignore(acc.attempt(Index(2), () => s3.val(t.2, ctx)))
      ignore(acc.attempt(Index(3), () => s4.val(t.3, ctx)))
      acc.finish()
    },
    arb0: g => {
      (
        s1.arb(g.smaller()),
        s2.arb(g.smaller()),
        s3.arb(g.smaller()),
        s4.arb(g.smaller()),
      )
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema for a fixed 5-element JSON tuple (Effect `Schema.Tuple`).
pub fn[A, B, C, D, E] Schema::tuple5(
  s1 : Schema[A],
  s2 : Schema[B],
  s3 : Schema[C],
  s4 : Schema[D],
  s5 : Schema[E],
) -> Schema[(A, B, C, D, E)] {
  {
    node: Node::make(ATuple([s1.node, s2.node, s3.node, s4.node, s5.node])),
    dec0: (j, ctx) => {
      match j {
        Array(xs) => {
          let acc = Acc::make(ctx, "tuple", Some(j))
          let v1 = decode_tuple_slot(xs, 0, s1, ctx, acc)
          let v2 = decode_tuple_slot(xs, 1, s2, ctx, acc)
          let v3 = decode_tuple_slot(xs, 2, s3, ctx, acc)
          let v4 = decode_tuple_slot(xs, 3, s4, ctx, acc)
          let v5 = decode_tuple_slot(xs, 4, s5, ctx, acc)
          check_tuple_excess(xs, 5, acc)
          acc.finish()
          (v1.unwrap(), v2.unwrap(), v3.unwrap(), v4.unwrap(), v5.unwrap())
        }
        _ => type_error("array", j)
      }
    },
    enc0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      let j1 = acc.attempt(Index(0), () => s1.enc(t.0, ctx))
      let j2 = acc.attempt(Index(1), () => s2.enc(t.1, ctx))
      let j3 = acc.attempt(Index(2), () => s3.enc(t.2, ctx))
      let j4 = acc.attempt(Index(3), () => s4.enc(t.3, ctx))
      let j5 = acc.attempt(Index(4), () => s5.enc(t.4, ctx))
      acc.finish()
      Json::array([
        j1.unwrap(),
        j2.unwrap(),
        j3.unwrap(),
        j4.unwrap(),
        j5.unwrap(),
      ])
    },
    val0: (t, ctx) => {
      let acc = Acc::make(ctx, "tuple", None)
      ignore(acc.attempt(Index(0), () => s1.val(t.0, ctx)))
      ignore(acc.attempt(Index(1), () => s2.val(t.1, ctx)))
      ignore(acc.attempt(Index(2), () => s3.val(t.2, ctx)))
      ignore(acc.attempt(Index(3), () => s4.val(t.3, ctx)))
      ignore(acc.attempt(Index(4), () => s5.val(t.4, ctx)))
      acc.finish()
    },
    arb0: g => {
      (
        s1.arb(g.smaller()),
        s2.arb(g.smaller()),
        s3.arb(g.smaller()),
        s4.arb(g.smaller()),
        s5.arb(g.smaller()),
      )
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

// ---------------------------------------------------------------- records & maps

///|
/// Schema for a JSON object with arbitrary string keys and values decoded by `value`
/// (Effect `Schema.Record`). When `key` is supplied, every property name is also decoded/validated
/// through it.
#alias(map_of)
pub fn[V] Schema::record(
  value : Schema[V],
  key? : Schema[String],
) -> Schema[Map[String, V]] {
  let key_node = match key {
    Some(k) => Some(k.node)
    None => None
  }
  {
    node: Node::make(ARecord(value.node, key_node)),
    dec0: (j, ctx) => {
      match j {
        Object(obj) => {
          let acc = Acc::make(ctx, "object", Some(j))
          let out : Map[String, V] = Map([])
          for k, v in obj {
            let decoded_key = match key {
              None => Some(k)
              Some(ks) =>
                acc.attempt(Key(k), () => ks.dec(Json::string(k), ctx))
            }
            let decoded_val = acc.attempt(Key(k), () => value.dec(v, ctx))
            match (decoded_key, decoded_val) {
              (Some(dk), Some(dv)) => out[dk] = dv
              _ => ()
            }
          }
          acc.finish()
          out
        }
        _ => type_error("object", j)
      }
    },
    enc0: (m, ctx) => {
      let acc = Acc::make(ctx, "object", None)
      let out : Map[String, Json] = Map([])
      for k, v in m {
        let encoded_key = match key {
          None => Some(k)
          Some(ks) =>
            acc.attempt(Key(k), () => {
              match ks.enc(k, ctx) {
                String(s) => s
                other => type_error("string", other)
              }
            })
        }
        let encoded_val = acc.attempt(Key(k), () => value.enc(v, ctx))
        match (encoded_key, encoded_val) {
          (Some(ek), Some(ev)) => out[ek] = ev
          _ => ()
        }
      }
      acc.finish()
      Json::object(out)
    },
    val0: (m, ctx) => {
      let acc = Acc::make(ctx, "object", None)
      for k, v in m {
        match key {
          Some(ks) => ignore(acc.attempt(Key(k), () => ks.val(k, ctx)))
          None => ()
        }
        ignore(acc.attempt(Key(k), () => value.val(v, ctx)))
      }
      acc.finish()
    },
    arb0: g => {
      let (lo, hi) = collection_len_bounds(g, 5)
      let n = rand_between(g.rng, lo, hi)
      let out : Map[String, V] = Map([])
      let mut attempts = 0
      while out.length() < n && attempts < n * 4 + 8 {
        attempts += 1
        let k = match key {
          Some(ks) => ks.arb(g.smaller())
          None =>
            String::from_array(
              gen_chars(g, rand_between(g.rng, 1, 8), alphabet, false, false),
            )
        }
        if !out.contains(k) {
          out[k] = value.arb(g.smaller())
        }
      }
      out
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Schema for a `Map[K, V]` encoded as a JSON array of `[key, value]` 2-tuples
/// (Effect `Schema.ReadonlyMap`).
pub fn[K : Eq + Hash, V] Schema::map_entries(
  key : Schema[K],
  value : Schema[V],
) -> Schema[Map[K, V]] {
  Schema::tuple2(key, value)
  .array()
  .transform(
    decode=entries => {
      let out : Map[K, V] = Map([])
      for entry in entries {
        out[entry.0] = entry.1
      }
      out
    },
    encode=m => {
      let out : Array[(K, V)] = []
      for k, v in m {
        out.push((k, v))
      }
      out
    },
  )
}

// ---------------------------------------------------------------- struct fields & builders

///|
/// One declared field of a JSON object schema, used with `Schema::struct1`..`Schema::struct8`
/// and `Fields` for arbitrary-arity structs.
pub struct Field[A] {
  priv prop : PropNode
  priv dec : (Map[String, Json], Ctx, Acc) -> A? raise SchemaError
  priv enc : (A, Map[String, Json], Ctx, Acc) -> Unit raise SchemaError
  priv val : (A, Ctx, Acc) -> Unit raise SchemaError
  priv arb : (GenCtx) -> A raise SchemaError
}

///|
/// Declare a required object property `key` decoded by `schema`.
#alias(field)
pub fn[A] Field::required(key : String, schema : Schema[A]) -> Field[A] {
  {
    prop: { key, node: schema.node, required: true, default: None, },
    dec: (obj, ctx, acc) => {
      match obj.get(key) {
        Some(v) => acc.attempt(Key(key), () => schema.dec(v, ctx))
        None => {
          acc.add(MissingKey.at([Key(key)]))
          None
        }
      }
    },
    enc: (a, out, ctx, acc) => {
      match acc.attempt(Key(key), () => schema.enc(a, ctx)) {
        Some(v) => out[key] = v
        None => ()
      }
    },
    val: (a, ctx, acc) => {
      ignore(acc.attempt(Key(key), () => schema.val(a, ctx)))
    },
    arb: g => schema.arb(g.smaller()),
  }
}

///|
/// Declare an optional object property `key` (Effect `Schema.optionalKey`): an omitted key
/// decodes to `None`, and `None` omits the key when encoding.
pub fn[A] Field::optional(key : String, schema : Schema[A]) -> Field[A?] {
  {
    prop: { key, node: schema.node, required: false, default: None, },
    dec: (obj, ctx, acc) => {
      match obj.get(key) {
        None => Some(None)
        Some(v) =>
          match acc.attempt(Key(key), () => schema.dec(v, ctx)) {
            Some(a) => Some(Some(a))
            None => None
          }
      }
    },
    enc: (opt, out, ctx, acc) => {
      match opt {
        None => ()
        Some(a) =>
          match acc.attempt(Key(key), () => schema.enc(a, ctx)) {
            Some(v) => out[key] = v
            None => ()
          }
      }
    },
    val: (opt, ctx, acc) => {
      match opt {
        None => ()
        Some(a) => ignore(acc.attempt(Key(key), () => schema.val(a, ctx)))
      }
    },
    arb: g => {
      if g.rng.next_int(3) == 0 {
        None
      } else {
        Some(schema.arb(g.smaller()))
      }
    },
  }
}

///|
/// Declare an optional or nullable object property `key` (Effect `Schema.OptionFromOptionalNullOr`):
/// either an omitted key or JSON `null` decodes to `None`, and `None` omits the key on encode.
pub fn[A] Field::optional_or_null(
  key : String,
  schema : Schema[A],
) -> Field[A?] {
  let prop_node = Node::make(AUnion([schema.node, Node::make(ANull)], false))
  {
    prop: { key, node: prop_node, required: false, default: None, },
    dec: (obj, ctx, acc) => {
      match obj.get(key) {
        None | Some(Null) => Some(None)
        Some(v) =>
          match acc.attempt(Key(key), () => schema.dec(v, ctx)) {
            Some(a) => Some(Some(a))
            None => None
          }
      }
    },
    enc: (opt, out, ctx, acc) => {
      match opt {
        None => ()
        Some(a) =>
          match acc.attempt(Key(key), () => schema.enc(a, ctx)) {
            Some(v) => out[key] = v
            None => ()
          }
      }
    },
    val: (opt, ctx, acc) => {
      match opt {
        None => ()
        Some(a) => ignore(acc.attempt(Key(key), () => schema.val(a, ctx)))
      }
    },
    arb: g => {
      if g.rng.next_int(3) == 0 {
        None
      } else {
        Some(schema.arb(g.smaller()))
      }
    },
  }
}

///|
/// Declare an optional object property `key` that falls back to `default` when omitted
/// (Effect `withDecodingDefaultKey`), and exports `default` in JSON Schema.
pub fn[A] Field::with_default(
  key : String,
  schema : Schema[A],
  default : A,
) -> Field[A] {
  Field::with_default_fn(key, schema, () => default)
}

///|
/// Declare an optional object property `key` with a lazily computed default value (safe for
/// mutable defaults such as empty arrays or maps).
pub fn[A] Field::with_default_fn(
  key : String,
  schema : Schema[A],
  default : () -> A,
) -> Field[A] {
  let ctx = Ctx::make(First, Ignore, false)
  let encoded_default : Json? = Some(schema.enc(default(), ctx)) catch {
    _ => None
  }
  {
    prop: { key, node: schema.node, required: false, default: encoded_default, },
    dec: (obj, ctx, acc) => {
      match obj.get(key) {
        None => Some(default())
        Some(v) => acc.attempt(Key(key), () => schema.dec(v, ctx))
      }
    },
    enc: (a, out, ctx, acc) => {
      match acc.attempt(Key(key), () => schema.enc(a, ctx)) {
        Some(v) => out[key] = v
        None => ()
      }
    },
    val: (a, ctx, acc) => {
      ignore(acc.attempt(Key(key), () => schema.val(a, ctx)))
    },
    arb: g => {
      if g.rng.next_int(4) == 0 {
        default()
      } else {
        schema.arb(g.smaller())
      }
    },
  }
}

///|
/// Declare a required constant string discriminator property `key: value` (Effect `Schema.tag`).
/// Participates in union candidate dispatch and JSON Schema `const` export.
pub fn Field::tag(key : String, value : String) -> Field[Unit] {
  let lit = Json::string(value)
  let expected = lit.stringify()
  {
    prop: {
      key,
      node: Node::make(ALiteral([lit])),
      required: true,
      default: None,
    },
    dec: (obj, _, acc) => {
      match obj.get(key) {
        Some(String(s)) if s == value => Some(())
        Some(other) => {
          acc.add(InvalidType(expected~, actual=Some(other)).at([Key(key)]))
          None
        }
        None => {
          acc.add(MissingKey.at([Key(key)]))
          None
        }
      }
    },
    enc: (_, out, _, _) => out[key] = lit,
    val: (_, _, _) => (),
    arb: _ => (),
  }
}

///|
/// Composable group of object fields for building arbitrary-arity struct schemas via
/// `Fields::one`, `Fields::both`, `Fields::and_field`, `Fields::map` and `Schema::object`.
pub struct Fields[A] {
  priv props : Array[PropNode]
  priv dec : (Map[String, Json], Ctx, Acc) -> A? raise SchemaError
  priv enc : (A, Map[String, Json], Ctx, Acc) -> Unit raise SchemaError
  priv val : (A, Ctx, Acc) -> Unit raise SchemaError
  priv arb : (GenCtx) -> A raise SchemaError
}

///|
/// Lift a single `Field[A]` into a `Fields[A]` builder.
pub fn[A] Fields::one(field : Field[A]) -> Fields[A] {
  {
    props: [field.prop],
    dec: field.dec,
    enc: field.enc,
    val: field.val,
    arb: field.arb,
  }
}

///|
/// Combine two field groups into a pair, preserving field order and full error accumulation.
pub fn[A, B] Fields::both(
  self : Fields[A],
  other : Fields[B],
) -> Fields[(A, B)] {
  {
    props: [..self.props, ..other.props],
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

///|
/// Append one more `Field[B]` to a `Fields[A]` group.
pub fn[A, B] Fields::and_field(
  self : Fields[A],
  field : Field[B],
) -> Fields[(A, B)] {
  self.both(Fields::one(field))
}

///|
/// Map a `Fields[A]` group to a domain type `B` using `build` and `deconstruct`.
pub fn[A, B] Fields::map(
  self : Fields[A],
  build~ : (A) -> B,
  deconstruct~ : (B) -> A,
) -> Fields[B] {
  {
    props: self.props,
    dec: (obj, ctx, acc) => {
      match (self.dec)(obj, ctx, acc) {
        Some(a) => Some(build(a))
        None => None
      }
    },
    enc: (b, out, ctx, acc) => (self.enc)(deconstruct(b), out, ctx, acc),
    val: (b, ctx, acc) => (self.val)(deconstruct(b), ctx, acc),
    arb: g => build((self.arb)(g)),
  }
}

///|
/// Turn a `Fields[T]` group into a JSON object `Schema[T]` with full error accumulation,
/// optional excess-property rejection, JSON Schema export and deterministic generation.
pub fn[T] Schema::object(fields : Fields[T]) -> Schema[T] {
  let known : Map[String, Unit] = Map([])
  for p in fields.props {
    known[p.key] = ()
  }
  {
    node: Node::make(AObject(fields.props)),
    dec0: (j, ctx) => {
      match j {
        Object(obj) => {
          let acc = Acc::make(ctx, "object", Some(j))
          let res = (fields.dec)(obj, ctx, acc)
          if ctx.reject_excess {
            for k, v in obj {
              if !known.contains(k) {
                acc.add(UnexpectedKey(actual=v).at([Key(k)]))
              }
            }
          }
          acc.finish()
          res.unwrap()
        }
        _ => type_error("object", j)
      }
    },
    enc0: (t, ctx) => {
      let acc = Acc::make(ctx, "object", None)
      let out : Map[String, Json] = Map([])
      (fields.enc)(t, out, ctx, acc)
      acc.finish()
      Json::object(out)
    },
    val0: (t, ctx) => {
      let acc = Acc::make(ctx, "object", None)
      (fields.val)(t, ctx, acc)
      acc.finish()
    },
    arb0: fields.arb,
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Build a tagged JSON object schema (Effect `Schema.TaggedStruct`) that requires
/// `tag_key: tag_value` alongside `fields`.
pub fn[T] Schema::tagged_struct(
  tag_value : String,
  fields : Fields[T],
  tag_key~ : String = "_tag",
) -> Schema[T] {
  Schema::object(
    Fields::one(Field::tag(tag_key, tag_value))
    .both(fields)
    .map(build=pair => pair.1, deconstruct=t => ((), t)),
  )
}

///|
/// Build an object schema with 1 field (Effect `Schema.Struct`).
pub fn[T, F1] Schema::struct1(
  f1 : Field[F1],
  build~ : (F1) -> T,
  deconstruct~ : (T) -> F1,
) -> Schema[T] {
  Schema::object(Fields::one(f1).map(build~, deconstruct~))
}

///|
/// Build an object schema with 2 fields (Effect `Schema.Struct`).
pub fn[T, F1, F2] Schema::struct2(
  f1 : Field[F1],
  f2 : Field[F2],
  build~ : (F1, F2) -> T,
  deconstruct~ : (T) -> (F1, F2),
) -> Schema[T] {
  Schema::object(
    Fields::one(f1).and_field(f2).map(build=p => build(p.0, p.1), deconstruct~),
  )
}

///|
/// Build an object schema with 3 fields (Effect `Schema.Struct`).
pub fn[T, F1, F2, F3] Schema::struct3(
  f1 : Field[F1],
  f2 : Field[F2],
  f3 : Field[F3],
  build~ : (F1, F2, F3) -> T,
  deconstruct~ : (T) -> (F1, F2, F3),
) -> Schema[T] {
  Schema::object(
    Fields::one(f1)
    .and_field(f2)
    .and_field(f3)
    .map(build=p => build(p.0.0, p.0.1, p.1), deconstruct=t => {
      let (a, b, c) = deconstruct(t)
      ((a, b), c)
    }),
  )
}

///|
/// Build an object schema with 4 fields (Effect `Schema.Struct`).
pub fn[T, F1, F2, F3, F4] Schema::struct4(
  f1 : Field[F1],
  f2 : Field[F2],
  f3 : Field[F3],
  f4 : Field[F4],
  build~ : (F1, F2, F3, F4) -> T,
  deconstruct~ : (T) -> (F1, F2, F3, F4),
) -> Schema[T] {
  Schema::object(
    Fields::one(f1)
    .and_field(f2)
    .and_field(f3)
    .and_field(f4)
    .map(build=p => build(p.0.0.0, p.0.0.1, p.0.1, p.1), deconstruct=t => {
      let (a, b, c, d) = deconstruct(t)
      (((a, b), c), d)
    }),
  )
}

///|
/// Build an object schema with 5 fields (Effect `Schema.Struct`).
pub fn[T, F1, F2, F3, F4, F5] Schema::struct5(
  f1 : Field[F1],
  f2 : Field[F2],
  f3 : Field[F3],
  f4 : Field[F4],
  f5 : Field[F5],
  build~ : (F1, F2, F3, F4, F5) -> T,
  deconstruct~ : (T) -> (F1, F2, F3, F4, F5),
) -> Schema[T] {
  Schema::object(
    Fields::one(f1)
    .and_field(f2)
    .and_field(f3)
    .and_field(f4)
    .and_field(f5)
    .map(build=p => build(p.0.0.0.0, p.0.0.0.1, p.0.0.1, p.0.1, p.1), deconstruct=t => {
      let (a, b, c, d, e) = deconstruct(t)
      ((((a, b), c), d), e)
    }),
  )
}

///|
/// Build an object schema with 6 fields (Effect `Schema.Struct`).
pub fn[T, F1, F2, F3, F4, F5, F6] Schema::struct6(
  f1 : Field[F1],
  f2 : Field[F2],
  f3 : Field[F3],
  f4 : Field[F4],
  f5 : Field[F5],
  f6 : Field[F6],
  build~ : (F1, F2, F3, F4, F5, F6) -> T,
  deconstruct~ : (T) -> (F1, F2, F3, F4, F5, F6),
) -> Schema[T] {
  Schema::object(
    Fields::one(f1)
    .and_field(f2)
    .and_field(f3)
    .and_field(f4)
    .and_field(f5)
    .and_field(f6)
    .map(
      build=p => build(p.0.0.0.0.0, p.0.0.0.0.1, p.0.0.0.1, p.0.0.1, p.0.1, p.1),
      deconstruct=t => {
        let (a, b, c, d, e, f) = deconstruct(t)
        (((((a, b), c), d), e), f)
      },
    ),
  )
}

///|
/// Build an object schema with 7 fields (Effect `Schema.Struct`).
pub fn[T, F1, F2, F3, F4, F5, F6, F7] Schema::struct7(
  f1 : Field[F1],
  f2 : Field[F2],
  f3 : Field[F3],
  f4 : Field[F4],
  f5 : Field[F5],
  f6 : Field[F6],
  f7 : Field[F7],
  build~ : (F1, F2, F3, F4, F5, F6, F7) -> T,
  deconstruct~ : (T) -> (F1, F2, F3, F4, F5, F6, F7),
) -> Schema[T] {
  Schema::object(
    Fields::one(f1)
    .and_field(f2)
    .and_field(f3)
    .and_field(f4)
    .and_field(f5)
    .and_field(f6)
    .and_field(f7)
    .map(
      build=p => {
        build(
          p.0.0.0.0.0.0,
          p.0.0.0.0.0.1,
          p.0.0.0.0.1,
          p.0.0.0.1,
          p.0.0.1,
          p.0.1,
          p.1,
        )
      },
      deconstruct=t => {
        let (a, b, c, d, e, f, g) = deconstruct(t)
        ((((((a, b), c), d), e), f), g)
      },
    ),
  )
}

///|
/// Build an object schema with 8 fields (Effect `Schema.Struct`).
pub fn[T, F1, F2, F3, F4, F5, F6, F7, F8] Schema::struct8(
  f1 : Field[F1],
  f2 : Field[F2],
  f3 : Field[F3],
  f4 : Field[F4],
  f5 : Field[F5],
  f6 : Field[F6],
  f7 : Field[F7],
  f8 : Field[F8],
  build~ : (F1, F2, F3, F4, F5, F6, F7, F8) -> T,
  deconstruct~ : (T) -> (F1, F2, F3, F4, F5, F6, F7, F8),
) -> Schema[T] {
  Schema::object(
    Fields::one(f1)
    .and_field(f2)
    .and_field(f3)
    .and_field(f4)
    .and_field(f5)
    .and_field(f6)
    .and_field(f7)
    .and_field(f8)
    .map(
      build=p => {
        build(
          p.0.0.0.0.0.0.0,
          p.0.0.0.0.0.0.1,
          p.0.0.0.0.0.1,
          p.0.0.0.0.1,
          p.0.0.0.1,
          p.0.0.1,
          p.0.1,
          p.1,
        )
      },
      deconstruct=t => {
        let (a, b, c, d, e, f, g, h) = deconstruct(t)
        (((((((a, b), c), d), e), f), g), h)
      },
    ),
  )
}

// ---------------------------------------------------------------- unions & tagged unions

///|
fn[A] pick_union_member(
  members : Array[Schema[A]],
  g : GenCtx,
) -> Schema[A] raise SchemaError {
  if members.length() == 0 {
    raise SchemaError(Forbidden(message="Arbitrary: empty union"))
  }
  if g.size <= 0 {
    let leaves : Array[Schema[A]] = []
    for m in members {
      if !m.node.has_suspend() {
        leaves.push(m)
      }
    }
    if leaves.length() > 0 {
      return leaves[g.rng.next_int(leaves.length())]
    }
  }
  members[g.rng.next_int(members.length())]
}

///|
/// Union of member schemas producing the same type `A` (Effect `Schema.Union`, typically paired
/// with `Schema::variant`). Uses `Node::accepts` to focus errors on plausible candidates; in
/// `OneOf` mode, fails with `Issue::OneOf` when more than one member matches.
pub fn[A] Schema::union(
  members : ArrayView[Schema[A]],
  mode~ : UnionMode = AnyOf,
) -> Schema[A] {
  let members = members.to_owned()
  let one_of = mode == OneOf
  let node = Node::make(AUnion(members.map(m => m.node), one_of))
  let expected = node.describe()
  {
    node,
    dec0: (j, ctx) => {
      let candidates : Array[Schema[A]] = []
      for m in members {
        if m.node.accepts(j) {
          candidates.push(m)
        }
      }
      if candidates.length() == 0 {
        raise SchemaError(AnyOf(expected~, actual=Some(j), issues=[]))
      }
      if !one_of {
        let issues : Array[Issue] = []
        for m in candidates {
          try m.dec(j, ctx) catch {
            SchemaError(issue) => issues.push(issue)
          } noraise {
            v => return v
          }
        }
        if issues.length() == 1 && candidates.length() == 1 {
          raise SchemaError(issues[0])
        }
        raise SchemaError(AnyOf(expected~, actual=Some(j), issues~))
      } else {
        let issues : Array[Issue] = []
        let matched : Array[(A, String)] = []
        for m in candidates {
          try m.dec(j, ctx) catch {
            SchemaError(issue) => issues.push(issue)
          } noraise {
            v => matched.push((v, m.node.describe()))
          }
        }
        match matched.length() {
          1 => matched[0].0
          0 =>
            if issues.length() == 1 && candidates.length() == 1 {
              raise SchemaError(issues[0])
            } else {
              raise SchemaError(AnyOf(expected~, actual=Some(j), issues~))
            }
          _ =>
            raise SchemaError(
              OneOf(expected~, actual=Some(j), successes=matched.map(p => p.1)),
            )
        }
      }
    },
    enc0: (a, ctx) => {
      if !one_of {
        let issues : Array[Issue] = []
        for m in members {
          try m.enc(a, ctx) catch {
            SchemaError(issue) => issues.push(issue)
          } noraise {
            j => return j
          }
        }
        raise SchemaError(AnyOf(expected~, actual=None, issues~))
      } else {
        let issues : Array[Issue] = []
        let matched : Array[(Json, String)] = []
        for m in members {
          try m.enc(a, ctx) catch {
            SchemaError(issue) => issues.push(issue)
          } noraise {
            j => matched.push((j, m.node.describe()))
          }
        }
        match matched.length() {
          1 => matched[0].0
          0 =>
            if issues.length() == 1 && members.length() == 1 {
              raise SchemaError(issues[0])
            } else {
              raise SchemaError(AnyOf(expected~, actual=None, issues~))
            }
          _ =>
            raise SchemaError(
              OneOf(expected~, actual=None, successes=matched.map(p => p.1)),
            )
        }
      }
    },
    val0: (a, ctx) => {
      if !one_of {
        let issues : Array[Issue] = []
        for m in members {
          try m.val(a, ctx) catch {
            SchemaError(issue) => issues.push(issue)
          } noraise {
            _ => return
          }
        }
        raise SchemaError(AnyOf(expected~, actual=None, issues~))
      } else {
        let issues : Array[Issue] = []
        let matched : Array[String] = []
        for m in members {
          try m.val(a, ctx) catch {
            SchemaError(issue) => issues.push(issue)
          } noraise {
            _ => matched.push(m.node.describe())
          }
        }
        match matched.length() {
          1 => ()
          0 =>
            if issues.length() == 1 && members.length() == 1 {
              raise SchemaError(issues[0])
            } else {
              raise SchemaError(AnyOf(expected~, actual=None, issues~))
            }
          _ =>
            raise SchemaError(OneOf(expected~, actual=None, successes=matched))
        }
      }
    },
    arb0: g => pick_union_member(members, g).arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// `true` when `node` is an object schema without a `key` property, i.e. a
/// `tagged_union` variant that does not declare the discriminator itself.
fn object_node_lacks_key(node : Node, key : String) -> Bool {
  match node.ast {
    AObject(props) => !props.iter().any(p => p.key == key)
    _ => false
  }
}

///|
/// Discriminated union of object schemas dispatched directly on `tag_key` (default `"_tag"`,
/// Effect `Schema.TaggedUnion`). Each entry pairs the expected tag string with its variant schema.
///
/// Variants are usually `tagged_struct`s that declare the discriminator themselves. A
/// plain object variant without a `tag_key` field is supported too: the union strips the
/// discriminator before decoding it (so `OnExcessProperty::Reject` does not flag it),
/// adds `tag_key: tag` to its encoded output so values round-trip, and exports the
/// discriminator as a required `const` property in JSON Schema.
#alias(to_tagged_union)
pub fn[A] Schema::tagged_union(
  cases : ArrayView[(String, Schema[A])],
  tag_key~ : String = "_tag",
) -> Schema[A] {
  let cases = cases.to_owned()
  let by_tag : Map[String, (Schema[A], Bool)] = Map([])
  let tag_names : Array[String] = []
  let members : Array[Schema[A]] = []
  let member_nodes : Array[Node] = []
  let untagged : Array[Bool] = []
  for pair in cases {
    let lacks_tag = object_node_lacks_key(pair.1.node, tag_key)
    by_tag[pair.0] = (pair.1, lacks_tag)
    tag_names.push(Json::string(pair.0).stringify())
    members.push(pair.1)
    untagged.push(lacks_tag)
    member_nodes.push(
      match pair.1.node.ast {
        AObject(props) if lacks_tag => {
          let tag_prop : PropNode = {
            key: tag_key,
            node: Node::make(ALiteral([Json::string(pair.0)])),
            required: true,
            default: None,
          }
          { ..pair.1.node, ast: AObject([tag_prop, ..props]), }
        }
        _ => pair.1.node
      },
    )
  }
  let expected_tags = tag_names.join(" | ")
  let node = Node::make(AUnion(member_nodes, true))
  let expected = node.describe()
  {
    node,
    dec0: (j, ctx) => {
      match j {
        Object(obj) =>
          match obj.get(tag_key) {
            None =>
              raise SchemaError(
                Composite(expected~, actual=Some(j), issues=[
                  MissingKey.at([Key(tag_key)]),
                ]),
              )
            Some(String(tag)) =>
              match by_tag.get(tag) {
                Some((schema, true)) => {
                  let body : Map[String, Json] = Map([])
                  for k, v in obj {
                    if k != tag_key {
                      body[k] = v
                    }
                  }
                  schema.dec(Json::object(body), ctx)
                }
                Some((schema, false)) => schema.dec(j, ctx)
                None =>
                  raise SchemaError(
                    Composite(expected~, actual=Some(j), issues=[
                      InvalidType(
                        expected=expected_tags,
                        actual=Some(Json::string(tag)),
                      ).at([Key(tag_key)]),
                    ]),
                  )
              }
            Some(other) =>
              raise SchemaError(
                Composite(expected~, actual=Some(j), issues=[
                  InvalidType(expected=expected_tags, actual=Some(other)).at([
                    Key(tag_key),
                  ]),
                ]),
              )
          }
        _ => type_error("object", j)
      }
    },
    enc0: (a, ctx) => {
      let issues : Array[Issue] = []
      for i, m in members {
        try m.enc(a, ctx) catch {
          SchemaError(issue) => issues.push(issue)
        } noraise {
          Object(out) if untagged[i] && !out.contains(tag_key) => {
            let tagged : Map[String, Json] = Map([])
            tagged[tag_key] = Json::string(cases[i].0)
            for k, v in out {
              tagged[k] = v
            }
            return Json::object(tagged)
          }
          j => return j
        }
      }
      raise SchemaError(AnyOf(expected~, actual=None, issues~))
    },
    val0: (a, ctx) => {
      let issues : Array[Issue] = []
      for m in members {
        try m.val(a, ctx) catch {
          SchemaError(issue) => issues.push(issue)
        } noraise {
          _ => return
        }
      }
      raise SchemaError(AnyOf(expected~, actual=None, issues~))
    },
    arb0: g => pick_union_member(members, g).arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}
