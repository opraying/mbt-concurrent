/// - **Overlay**: builder-values — Effect-v4-aligned Match combinator algebra over typed values and Json tagged objects.

///|
/// Namespace and value-bound pattern matcher (`Match::value`) carrying a
/// concrete input value and evaluating cases in order with short-circuiting.
pub struct Match[In, Out] {
  priv input : In
  priv matched : Result[Out, In]
}

///|
/// Reusable type-level pattern matcher (`Match::type_` / `Match::fn_`) that
/// evaluates ordered cases against any provided input value.
pub struct Matcher[In, Out] {
  priv cases : Array[(In) -> Out?]
}

///|
fn match_json_field(input : Json, field : String) -> String? {
  match input {
    Object(obj) =>
      match obj.get(field) {
        Some(String(v)) => Some(v)
        _ => None
      }
    _ => None
  }
}

///|
fn[In, Out] match_copy_cases(
  cases : Array[(In) -> Out?],
  next : (In) -> Out?,
) -> Array[(In) -> Out?] {
  let out : Array[(In) -> Out?] = Array(capacity=cases.length() + 1)
  for c in cases {
    out.push(c)
  }
  out.push(next)
  out
}

///|
/// Create a reusable `Matcher[In, Out]` for matching values of type `In`.
pub fn[In, Out] Match::type_() -> Matcher[In, Out] {
  { cases: [], }
}

///|
/// Create a reusable `Matcher[Arg, Out]` by projecting `Arg` through `select`
/// and matching the selected value with `matcher`.
pub fn[Arg, In, Out] Match::fn_(
  select : (Arg) -> In,
  matcher : Matcher[In, Out],
) -> Matcher[Arg, Out] {
  let inner = matcher.cases
  {
    cases: [
      fn(arg) {
        let selected = select(arg)
        for c in inner {
          if c(selected) is Some(out) {
            return Some(out)
          }
        }
        None
      },
    ],
  }
}

///|
/// Create a value-bound `Match[In, Out]` for matching a single concrete `input`.
pub fn[In, Out] Match::value(input : In) -> Match[In, Out] {
  { input, matched: Err(input), }
}

///|
/// Match a `Json` tagged object immediately by its `_tag` field using `handlers`,
/// aborting if the object has no matching `_tag` handler.
pub fn[Out] Match::value_tags(
  input : Json,
  handlers : Map[String, (Json) -> Out],
) -> Out {
  Match::value(input).tags_exhaustive(handlers)
}

///|
/// Build a reusable matcher function over `Json` tagged objects by `_tag`,
/// aborting at runtime if an input has no matching `_tag` handler.
pub fn[Out] Match::type_tags(
  handlers : Map[String, (Json) -> Out],
) -> (Json) -> Out {
  Match::type_().tags_exhaustive(handlers)
}

///|
/// Predicate matching any value unconditionally.
pub fn[A] Match::any(_value : A) -> Bool {
  true
}

///|
/// Predicate matching any non-null `Json` value.
pub fn Match::defined(value : Json) -> Bool {
  !(value is Null)
}

///|
/// Predicate matching a `Json` `Null` value.
pub fn Match::null_(value : Json) -> Bool {
  value is Null
}

///|
/// Predicate matching any `Json` string value.
pub fn Match::string(value : Json) -> Bool {
  value is String(_)
}

///|
/// Predicate matching any non-empty `Json` string value.
pub fn Match::non_empty_string(value : Json) -> Bool {
  match value {
    String(s) => !s.is_empty()
    _ => false
  }
}

///|
/// Predicate matching any `Json` number value.
pub fn Match::number(value : Json) -> Bool {
  value is Number(_, ..)
}

///|
/// Predicate matching any `Json` boolean value (`true` or `false`).
pub fn Match::boolean(value : Json) -> Bool {
  value is True || value is False
}

///|
/// Predicate matching any `Json` object value (non-null, non-array record).
pub fn Match::record(value : Json) -> Bool {
  value is Object(_)
}

///|
/// Build a predicate matching any value equal to one of `values`.
pub fn[A : Eq] Match::is_(values : ArrayView[A]) -> (A) -> Bool {
  let owned = values.to_owned()
  fn(value) {
    for target in owned {
      if value == target {
        return true
      }
    }
    false
  }
}

///|
/// Identity combinator anchoring the expected return type `Out` in a value-match pipeline.
pub fn[In, Out] Match::with_return_type(
  self : Match[In, Out],
) -> Match[In, Out] {
  self
}

///|
/// Add a positive predicate branch to a value-bound matcher.
pub fn[In, Out] Match::when(
  self : Match[In, Out],
  predicate : (In) -> Bool,
  handler : (In) -> Out,
) -> Match[In, Out] {
  if self.matched is Ok(_) {
    return self
  }
  if predicate(self.input) {
    { input: self.input, matched: Ok(handler(self.input)), }
  } else {
    self
  }
}

///|
/// Add a branch that runs `filter` on the input and, when it passes, calls
/// `handler` with the filter's output instead of the original input (Effect
/// `Match.whenFilter`). The filter runs once per match; an earlier matching
/// branch short-circuits it.
pub fn[In, Pass, Fail, Out] Match::when_filter(
  self : Match[In, Out],
  filter : Filter[In, Pass, Fail],
  handler : (Pass) -> Out,
) -> Match[In, Out] {
  if self.matched is Ok(_) {
    return self
  }
  match filter.to_result(self.input) {
    Ok(pass) => { input: self.input, matched: Ok(handler(pass)), }
    Err(_) => self
  }
}

///|
/// Add a branch matching when any predicate in `predicates` holds.
pub fn[In, Out] Match::when_or(
  self : Match[In, Out],
  predicates : ArrayView[(In) -> Bool],
  handler : (In) -> Out,
) -> Match[In, Out] {
  if self.matched is Ok(_) {
    return self
  }
  for pred in predicates {
    if pred(self.input) {
      return { input: self.input, matched: Ok(handler(self.input)), }
    }
  }
  self
}

///|
/// Add a branch matching when every predicate in `predicates` holds.
pub fn[In, Out] Match::when_and(
  self : Match[In, Out],
  predicates : ArrayView[(In) -> Bool],
  handler : (In) -> Out,
) -> Match[In, Out] {
  if self.matched is Ok(_) {
    return self
  }
  for pred in predicates {
    if !pred(self.input) {
      return self
    }
  }
  { input: self.input, matched: Ok(handler(self.input)), }
}

///|
/// Add a negated branch matching when `predicate` returns `false`.
pub fn[In, Out] Match::not(
  self : Match[In, Out],
  predicate : (In) -> Bool,
  handler : (In) -> Out,
) -> Match[In, Out] {
  if self.matched is Ok(_) {
    return self
  }
  if !predicate(self.input) {
    { input: self.input, matched: Ok(handler(self.input)), }
  } else {
    self
  }
}

///|
/// Add literal-keyed branches from `handlers` for any `Hash + Eq` input type.
pub fn[In : Hash + Eq, Out] Match::literals(
  self : Match[In, Out],
  handlers : Map[In, (In) -> Out],
) -> Match[In, Out] {
  if self.matched is Ok(_) {
    return self
  }
  match handlers.get(self.input) {
    Some(handler) => { input: self.input, matched: Ok(handler(self.input)), }
    None => self
  }
}

///|
/// Add literal-keyed branches from `handlers` and finalize exhaustively.
pub fn[In : Hash + Eq, Out] Match::literals_exhaustive(
  self : Match[In, Out],
  handlers : Map[In, (In) -> Out],
) -> Out {
  self.literals(handlers).exhaustive()
}

///|
/// Match a `Json` object whose string `field` equals any value in `values`.
pub fn[Out] Match::discriminator(
  self : Match[Json, Out],
  field : StringView,
  values : ArrayView[String],
  handler : (Json) -> Out,
) -> Match[Json, Out] {
  if self.matched is Ok(_) {
    return self
  }
  match match_json_field(self.input, field.to_owned()) {
    Some(actual) => {
      for target in values {
        if actual == target {
          return { input: self.input, matched: Ok(handler(self.input)), }
        }
      }
      self
    }
    None => self
  }
}

///|
/// Match a `Json` object whose string `field` starts with `prefix`.
pub fn[Out] Match::discriminator_starts_with(
  self : Match[Json, Out],
  field : StringView,
  prefix : StringView,
  handler : (Json) -> Out,
) -> Match[Json, Out] {
  if self.matched is Ok(_) {
    return self
  }
  match match_json_field(self.input, field.to_owned()) {
    Some(actual) if actual.has_prefix(prefix) =>
      { input: self.input, matched: Ok(handler(self.input)), }
    _ => self
  }
}

///|
/// Dispatch a `Json` object by its string `field` through a handler map.
pub fn[Out] Match::discriminators(
  self : Match[Json, Out],
  field : StringView,
  handlers : Map[String, (Json) -> Out],
) -> Match[Json, Out] {
  if self.matched is Ok(_) {
    return self
  }
  match match_json_field(self.input, field.to_owned()) {
    Some(actual) =>
      match handlers.get(actual) {
        Some(handler) =>
          { input: self.input, matched: Ok(handler(self.input)), }
        None => self
      }
    None => self
  }
}

///|
/// Dispatch a `Json` object by its string `field` and finalize exhaustively.
pub fn[Out] Match::discriminators_exhaustive(
  self : Match[Json, Out],
  field : StringView,
  handlers : Map[String, (Json) -> Out],
) -> Out {
  self.discriminators(field, handlers).exhaustive()
}

///|
/// Match a `Json` object whose `_tag` field equals any entry in `tags`.
pub fn[Out] Match::tag(
  self : Match[Json, Out],
  tags : ArrayView[String],
  handler : (Json) -> Out,
) -> Match[Json, Out] {
  self.discriminator("_tag", tags, handler)
}

///|
/// Match a `Json` object whose `_tag` field starts with `prefix`.
pub fn[Out] Match::tag_starts_with(
  self : Match[Json, Out],
  prefix : StringView,
  handler : (Json) -> Out,
) -> Match[Json, Out] {
  self.discriminator_starts_with("_tag", prefix, handler)
}

///|
/// Dispatch a `Json` object by its `_tag` field through a handler map.
pub fn[Out] Match::tags(
  self : Match[Json, Out],
  handlers : Map[String, (Json) -> Out],
) -> Match[Json, Out] {
  self.discriminators("_tag", handlers)
}

///|
/// Dispatch a `Json` object by its `_tag` field and finalize exhaustively.
pub fn[Out] Match::tags_exhaustive(
  self : Match[Json, Out],
  handlers : Map[String, (Json) -> Out],
) -> Out {
  self.discriminators_exhaustive("_tag", handlers)
}

///|
/// Finalize a value-bound matcher, calling `fallback` if no branch matched.
pub fn[In, Out] Match::or_else(
  self : Match[In, Out],
  fallback : (In) -> Out,
) -> Out {
  match self.matched {
    Ok(out) => out
    Err(unmatched) => fallback(unmatched)
  }
}

///|
/// Finalize a value-bound matcher, aborting if no branch matched.
pub fn[In, Out] Match::or_else_absurd(self : Match[In, Out]) -> Out {
  match self.matched {
    Ok(out) => out
    Err(_) => abort("Data.Match::or_else_absurd: unmatched value")
  }
}

///|
/// Finalize a value-bound matcher into `Some(out)` on match or `None` otherwise.
pub fn[In, Out] Match::option(self : Match[In, Out]) -> Out? {
  match self.matched {
    Ok(out) => Some(out)
    Err(_) => None
  }
}

///|
/// Finalize a value-bound matcher into `Ok(out)` on match or `Err(input)` otherwise.
pub fn[In, Out] Match::result(self : Match[In, Out]) -> Result[Out, In] {
  self.matched
}

///|
/// Finalize a value-bound matcher asserting every case was covered; aborts if unmatched.
pub fn[In, Out] Match::exhaustive(self : Match[In, Out]) -> Out {
  match self.matched {
    Ok(out) => out
    Err(_) => abort("Data.Match::exhaustive: unmatched value")
  }
}

///|
/// Identity combinator anchoring the expected return type `Out` in a reusable matcher pipeline.
pub fn[In, Out] Matcher::with_return_type(
  self : Matcher[In, Out],
) -> Matcher[In, Out] {
  self
}

///|
/// Add a positive predicate branch to a reusable matcher.
pub fn[In, Out] Matcher::when(
  self : Matcher[In, Out],
  predicate : (In) -> Bool,
  handler : (In) -> Out,
) -> Matcher[In, Out] {
  {
    cases: match_copy_cases(self.cases, fn(input) {
      if predicate(input) {
        Some(handler(input))
      } else {
        None
      }
    }),
  }
}

///|
/// Add a branch that runs `filter` on the input and, when it passes, calls
/// `handler` with the filter's output instead of the original input (Effect
/// `Match.whenFilter`). The filter runs once per evaluated input.
pub fn[In, Pass, Fail, Out] Matcher::when_filter(
  self : Matcher[In, Out],
  filter : Filter[In, Pass, Fail],
  handler : (Pass) -> Out,
) -> Matcher[In, Out] {
  {
    cases: match_copy_cases(self.cases, fn(input) {
      match filter.to_result(input) {
        Ok(pass) => Some(handler(pass))
        Err(_) => None
      }
    }),
  }
}

///|
/// Add a branch matching when any predicate in `predicates` holds.
pub fn[In, Out] Matcher::when_or(
  self : Matcher[In, Out],
  predicates : ArrayView[(In) -> Bool],
  handler : (In) -> Out,
) -> Matcher[In, Out] {
  let owned = predicates.to_owned()
  {
    cases: match_copy_cases(self.cases, fn(input) {
      for pred in owned {
        if pred(input) {
          return Some(handler(input))
        }
      }
      None
    }),
  }
}

///|
/// Add a branch matching when every predicate in `predicates` holds.
pub fn[In, Out] Matcher::when_and(
  self : Matcher[In, Out],
  predicates : ArrayView[(In) -> Bool],
  handler : (In) -> Out,
) -> Matcher[In, Out] {
  let owned = predicates.to_owned()
  {
    cases: match_copy_cases(self.cases, fn(input) {
      for pred in owned {
        if !pred(input) {
          return None
        }
      }
      Some(handler(input))
    }),
  }
}

///|
/// Add a negated branch matching when `predicate` returns `false`.
pub fn[In, Out] Matcher::not(
  self : Matcher[In, Out],
  predicate : (In) -> Bool,
  handler : (In) -> Out,
) -> Matcher[In, Out] {
  {
    cases: match_copy_cases(self.cases, fn(input) {
      if !predicate(input) {
        Some(handler(input))
      } else {
        None
      }
    }),
  }
}

///|
/// Add literal-keyed branches from `handlers` for any `Hash + Eq` input type.
pub fn[In : Hash + Eq, Out] Matcher::literals(
  self : Matcher[In, Out],
  handlers : Map[In, (In) -> Out],
) -> Matcher[In, Out] {
  {
    cases: match_copy_cases(self.cases, fn(input) {
      match handlers.get(input) {
        Some(handler) => Some(handler(input))
        None => None
      }
    }),
  }
}

///|
/// Add literal-keyed branches from `handlers` and compile into an exhaustive function.
pub fn[In : Hash + Eq, Out] Matcher::literals_exhaustive(
  self : Matcher[In, Out],
  handlers : Map[In, (In) -> Out],
) -> (In) -> Out {
  self.literals(handlers).exhaustive()
}

///|
/// Add a branch matching a `Json` object whose string `field` equals any entry in `values`.
pub fn[Out] Matcher::discriminator(
  self : Matcher[Json, Out],
  field : StringView,
  values : ArrayView[String],
  handler : (Json) -> Out,
) -> Matcher[Json, Out] {
  let key = field.to_owned()
  let owned = values.to_owned()
  {
    cases: match_copy_cases(self.cases, fn(input) {
      match match_json_field(input, key) {
        Some(actual) => {
          for target in owned {
            if actual == target {
              return Some(handler(input))
            }
          }
          None
        }
        None => None
      }
    }),
  }
}

///|
/// Add a branch matching a `Json` object whose string `field` starts with `prefix`.
pub fn[Out] Matcher::discriminator_starts_with(
  self : Matcher[Json, Out],
  field : StringView,
  prefix : StringView,
  handler : (Json) -> Out,
) -> Matcher[Json, Out] {
  let key = field.to_owned()
  let pfx = prefix.to_owned()
  {
    cases: match_copy_cases(self.cases, fn(input) {
      match match_json_field(input, key) {
        Some(actual) if actual.has_prefix(pfx) => Some(handler(input))
        _ => None
      }
    }),
  }
}

///|
/// Add a branch dispatching a `Json` object by its string `field` through `handlers`.
pub fn[Out] Matcher::discriminators(
  self : Matcher[Json, Out],
  field : StringView,
  handlers : Map[String, (Json) -> Out],
) -> Matcher[Json, Out] {
  let key = field.to_owned()
  {
    cases: match_copy_cases(self.cases, fn(input) {
      match match_json_field(input, key) {
        Some(actual) =>
          match handlers.get(actual) {
            Some(handler) => Some(handler(input))
            None => None
          }
        None => None
      }
    }),
  }
}

///|
/// Add `discriminators(field, handlers)` and compile into an exhaustive function.
pub fn[Out] Matcher::discriminators_exhaustive(
  self : Matcher[Json, Out],
  field : StringView,
  handlers : Map[String, (Json) -> Out],
) -> (Json) -> Out {
  self.discriminators(field, handlers).exhaustive()
}

///|
/// Add a branch matching a `Json` object whose `_tag` field equals any entry in `tags`.
pub fn[Out] Matcher::tag(
  self : Matcher[Json, Out],
  tags : ArrayView[String],
  handler : (Json) -> Out,
) -> Matcher[Json, Out] {
  self.discriminator("_tag", tags, handler)
}

///|
/// Add a branch matching a `Json` object whose `_tag` field starts with `prefix`.
pub fn[Out] Matcher::tag_starts_with(
  self : Matcher[Json, Out],
  prefix : StringView,
  handler : (Json) -> Out,
) -> Matcher[Json, Out] {
  self.discriminator_starts_with("_tag", prefix, handler)
}

///|
/// Add a branch dispatching a `Json` object by its `_tag` field through `handlers`.
pub fn[Out] Matcher::tags(
  self : Matcher[Json, Out],
  handlers : Map[String, (Json) -> Out],
) -> Matcher[Json, Out] {
  self.discriminators("_tag", handlers)
}

///|
/// Add `tags(handlers)` and compile into an exhaustive function.
pub fn[Out] Matcher::tags_exhaustive(
  self : Matcher[Json, Out],
  handlers : Map[String, (Json) -> Out],
) -> (Json) -> Out {
  self.discriminators_exhaustive("_tag", handlers)
}

///|
/// Compile a reusable matcher into `(In) -> Result[Out, In]`.
pub fn[In, Out] Matcher::result(
  self : Matcher[In, Out],
) -> (In) -> Result[Out, In] {
  let cases = self.cases
  fn(input) {
    for c in cases {
      if c(input) is Some(out) {
        return Ok(out)
      }
    }
    Err(input)
  }
}

///|
/// Compile a reusable matcher into `(In) -> Out?`.
pub fn[In, Out] Matcher::option(self : Matcher[In, Out]) -> (In) -> Out? {
  let run = self.result()
  fn(input) {
    match run(input) {
      Ok(out) => Some(out)
      Err(_) => None
    }
  }
}

///|
/// Compile a reusable matcher into `(In) -> Out`, falling back to `fallback` on no match.
pub fn[In, Out] Matcher::or_else(
  self : Matcher[In, Out],
  fallback : (In) -> Out,
) -> (In) -> Out {
  let run = self.result()
  fn(input) {
    match run(input) {
      Ok(out) => out
      Err(unmatched) => fallback(unmatched)
    }
  }
}

///|
/// Compile a reusable matcher into `(In) -> Out`, aborting if no branch matches.
pub fn[In, Out] Matcher::or_else_absurd(self : Matcher[In, Out]) -> (In) -> Out {
  let run = self.result()
  fn(input) {
    match run(input) {
      Ok(out) => out
      Err(_) => abort("Data.Matcher::or_else_absurd: unmatched value")
    }
  }
}

///|
/// Compile an exhaustive reusable matcher into `(In) -> Out`, aborting if unmatched at runtime.
pub fn[In, Out] Matcher::exhaustive(self : Matcher[In, Out]) -> (In) -> Out {
  let run = self.result()
  fn(input) {
    match run(input) {
      Ok(out) => out
      Err(_) => abort("Data.Matcher::exhaustive: unmatched value")
    }
  }
}
