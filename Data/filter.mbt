/// - **Overlay**: higher-order — `Filter[I, P, F]`: a predicate that also transforms, returning `Ok(pass)` or `Err(fail)`, with composition and array partitioning.

///|
/// A filter from input `I` to either a passing value `P` (`Ok`) or a failing
/// value `F` (`Err`). Unlike a `Bool` predicate it can refine or transform the
/// value while it tests it.
pub struct Filter[I, P, F] {
  priv run_fn : (I) -> Result[P, F]
}

///|
/// Build a filter from a function returning `Ok(pass)` or `Err(fail)`.
pub fn[I, P, F] Filter::make(f : (I) -> Result[P, F]) -> Filter[I, P, F] {
  { run_fn: f, }
}

///|
/// Filter that passes the input unchanged when `predicate` holds and fails with
/// the input otherwise.
pub fn[A] Filter::from_predicate(predicate : (A) -> Bool) -> Filter[A, A, A] {
  { run_fn: input => if predicate(input) { Ok(input) } else { Err(input) }, }
}

///|
/// Filter that passes with the `Some` payload of `f(input)` and fails with the
/// original input on `None`.
pub fn[A, B] Filter::from_predicate_option(f : (A) -> B?) -> Filter[A, B, A] {
  {
    run_fn: input => {
      match f(input) {
        Some(b) => Ok(b)
        None => Err(input)
      }
    },
  }
}

///|
/// Filter that passes with `f(input)` and fails with the original input when
/// `f` raises.
pub fn[I, O, E : Error] Filter::try_(f : (I) -> O raise E) -> Filter[I, O, I] {
  { run_fn: input => Ok(f(input)) catch { _ => Err(input) }, }
}

///|
/// Filter that passes (with `value`) only for inputs equal to `value`.
pub fn[A : Eq] Filter::equals(value : A) -> Filter[A, A, A] {
  { run_fn: input => if input == value { Ok(value) } else { Err(input) }, }
}

///|
/// Filter that passes maps containing `key`.
pub fn[K : Hash + Eq, V] Filter::has(
  key : K,
) -> Filter[Map[K, V], Map[K, V], Map[K, V]] {
  { run_fn: input => if input.contains(key) { Ok(input) } else { Err(input) }, }
}

///|
/// Apply the filter to `input`: `Ok(pass)` or `Err(fail)`.
#alias(apply)
pub fn[I, P, F] Filter::to_result(
  self : Filter[I, P, F],
  input : I,
) -> Result[P, F] {
  (self.run_fn)(input)
}

///|
/// Apply the filter to `input`, keeping only the passing value.
pub fn[I, P, F] Filter::to_option(self : Filter[I, P, F], input : I) -> P? {
  match (self.run_fn)(input) {
    Ok(p) => Some(p)
    Err(_) => None
  }
}

///|
/// View the filter as a plain predicate: `true` when the input passes.
pub fn[I, P, F] Filter::to_predicate(self : Filter[I, P, F]) -> (I) -> Bool {
  let run = self.run_fn
  input => run(input) is Ok(_)
}

///|
/// Transform the passing value; failures are untouched (Effect `Filter.map`).
pub fn[I, P, P2, F] Filter::map(
  self : Filter[I, P, F],
  f : (P) -> P2,
) -> Filter[I, P2, F] {
  let run = self.run_fn
  {
    run_fn: input => {
      match run(input) {
        Ok(p) => Ok(f(p))
        Err(e) => Err(e)
      }
    },
  }
}

///|
/// Transform the failing value; passing values are untouched.
pub fn[I, P, F, F2] Filter::map_fail(
  self : Filter[I, P, F],
  f : (F) -> F2,
) -> Filter[I, P, F2] {
  let run = self.run_fn
  {
    run_fn: input => {
      match run(input) {
        Ok(p) => Ok(p)
        Err(e) => Err(f(e))
      }
    },
  }
}

///|
/// Try `self`; if it fails, try `that` on the same input. The failure of the
/// combined filter is the failure of `that`.
pub fn[I, P, F, F2] Filter::or(
  self : Filter[I, P, F],
  that : Filter[I, P, F2],
) -> Filter[I, P, F2] {
  let left = self.run_fn
  let right = that.run_fn
  {
    run_fn: input => {
      match left(input) {
        Ok(p) => Ok(p)
        Err(_) => right(input)
      }
    },
  }
}

///|
/// Run both filters on the same input and combine their passing values with
/// `f`. Fails with the first failure (`right` is not run when `self` fails).
pub fn[I, P, P2, F, A] Filter::zip_with(
  self : Filter[I, P, F],
  right : Filter[I, P2, F],
  f : (P, P2) -> A,
) -> Filter[I, A, F] {
  let l = self.run_fn
  let r = right.run_fn
  {
    run_fn: input => {
      match l(input) {
        Err(e) => Err(e)
        Ok(a) =>
          match r(input) {
            Err(e) => Err(e)
            Ok(b) => Ok(f(a, b))
          }
      }
    },
  }
}

///|
/// Run both filters on the same input and pass with the pair of their results.
pub fn[I, P, P2, F] Filter::zip(
  self : Filter[I, P, F],
  right : Filter[I, P2, F],
) -> Filter[I, (P, P2), F] {
  self.zip_with(right, (a, b) => (a, b))
}

///|
/// Require both filters to pass, keeping the result of `self`.
pub fn[I, P, P2, F] Filter::and_left(
  self : Filter[I, P, F],
  right : Filter[I, P2, F],
) -> Filter[I, P, F] {
  self.zip_with(right, (a, _b) => a)
}

///|
/// Require both filters to pass, keeping the result of `right`.
pub fn[I, P, P2, F] Filter::and_right(
  self : Filter[I, P, F],
  right : Filter[I, P2, F],
) -> Filter[I, P2, F] {
  self.zip_with(right, (_a, b) => b)
}

///|
/// Sequential composition: feed the passing value of `self` into `right`.
/// Fails with whichever filter fails first.
pub fn[I, P, P2, F] Filter::compose(
  self : Filter[I, P, F],
  right : Filter[P, P2, F],
) -> Filter[I, P2, F] {
  let l = self.run_fn
  let r = right.run_fn
  {
    run_fn: input => {
      match l(input) {
        Err(e) => Err(e)
        Ok(a) => r(a)
      }
    },
  }
}

///|
/// Sequential composition that fails with the ORIGINAL input whenever either
/// filter fails.
pub fn[I, P, P2, F, F2] Filter::compose_passthrough(
  self : Filter[I, P, F],
  right : Filter[P, P2, F2],
) -> Filter[I, P2, I] {
  let l = self.run_fn
  let r = right.run_fn
  {
    run_fn: input => {
      match l(input) {
        Err(_) => Err(input)
        Ok(a) =>
          match r(a) {
            Err(_) => Err(input)
            Ok(b) => Ok(b)
          }
      }
    },
  }
}

///|
/// Split `items` in one pass into `(passes, fails)`, preserving order.
pub fn[I, P, F] Filter::partition(
  self : Filter[I, P, F],
  items : ArrayView[I],
) -> (Array[P], Array[F]) {
  let passes : Array[P] = []
  let fails : Array[F] = []
  for item in items {
    match (self.run_fn)(item) {
      Ok(p) => passes.push(p)
      Err(e) => fails.push(e)
    }
  }
  (passes, fails)
}

///|
/// Keep the passing values of `items`, in order, dropping the failures.
pub fn[I, P, F] Filter::filter_map(
  self : Filter[I, P, F],
  items : ArrayView[I],
) -> Array[P] {
  let out : Array[P] = []
  for item in items {
    if (self.run_fn)(item) is Ok(p) {
      out.push(p)
    }
  }
  out
}

///|
/// Filter that passes `Json` string values with their inner `String` payload.
pub fn Filter::string() -> Filter[Json, String, Json] {
  {
    run_fn: input => {
      match input {
        String(s) => Ok(s)
        _ => Err(input)
      }
    },
  }
}

///|
/// Filter that passes `Json` number values with their `Double` payload.
pub fn Filter::number() -> Filter[Json, Double, Json] {
  {
    run_fn: input => {
      match input {
        Number(n, ..) => Ok(n)
        _ => Err(input)
      }
    },
  }
}

///|
/// Filter that passes `Json` boolean values with their `Bool` payload.
pub fn Filter::boolean() -> Filter[Json, Bool, Json] {
  {
    run_fn: input => {
      match input {
        True => Ok(true)
        False => Ok(false)
        _ => Err(input)
      }
    },
  }
}

///|
/// Filter that passes `Json` objects whose `_tag` string property equals `tag`.
pub fn Filter::tagged(tag : StringView) -> Filter[Json, Json, Json] {
  let expected = tag.to_owned()
  {
    run_fn: input => {
      match input {
        Object(obj) =>
          match obj.get("_tag") {
            Some(String(actual)) if actual == expected => Ok(input)
            _ => Err(input)
          }
        _ => Err(input)
      }
    },
  }
}

///|
/// Filter that matches a `Json` object tagged with `tag` having a nested `reason`
/// object tagged with `reason_tag`, passing with the nested `reason` object.
pub fn Filter::reason(
  tag : StringView,
  reason_tag : StringView,
) -> Filter[Json, Json, Json] {
  let expected_tag = tag.to_owned()
  let expected_reason = reason_tag.to_owned()
  {
    run_fn: input => {
      match input {
        Object(obj) =>
          match (obj.get("_tag"), obj.get("reason")) {
            (Some(String(t)), Some(Object(reason_obj) as reason_val)) if t ==
              expected_tag =>
              match reason_obj.get("_tag") {
                Some(String(rt)) if rt == expected_reason => Ok(reason_val)
                _ => Err(input)
              }
            _ => Err(input)
          }
        _ => Err(input)
      }
    },
  }
}
