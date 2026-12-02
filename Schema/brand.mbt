/// - **Overlay**: builder-values — Effect-v4-aligned Brand validated refinement constructors and BrandError.

///|
/// Error raised or returned when constructing a branded value fails validation
/// (Effect `Brand.BrandError`). Wraps a `Schema.Issue` and formats as
/// `BrandError(<message>)`.
#derive(Eq)
pub(all) suberror BrandError {
  BrandError(Issue)
}

///|
/// Extract the underlying `Issue` carried by a `BrandError`.
pub fn BrandError::issue(self : BrandError) -> Issue {
  let BrandError(issue) = self
  issue
}

///|
/// Render the validation issue using the default issue formatter
/// (Effect `BrandError.message`).
pub fn BrandError::message(self : BrandError) -> String {
  self.issue().format()
}

///|
/// Format a `BrandError` as `BrandError(<message>)` (Effect `BrandError.toString`).
pub fn BrandError::to_string(self : BrandError) -> String {
  "BrandError(\{self.message()})"
}

///|
/// Write `BrandError(<message>)` to `logger`.
pub fn BrandError::output(self : BrandError, logger : &Logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
pub impl Show for BrandError with fn output(self, logger) {
  self.output(logger)
}

///|
pub impl @debug.Debug for BrandError with fn to_repr(self) {
  @debug.Repr::string(self.to_string())
}

///|
/// A branded value pairing an unbranded payload `A` with a nominal or validated
/// brand tag (Effect `Brand.Brand` / `Brand.Branded`).
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Brand[A] {
  priv tag : String
  priv value : A
}

///|
/// Extract the underlying unbranded value from a `Brand[A]`.
pub fn[A] Brand::value(self : Brand[A]) -> A {
  self.value
}

///|
/// Return the brand identifier tag carried by this `Brand[A]`.
pub fn[A] Brand::tag(self : Brand[A]) -> String {
  self.tag
}

///|
/// Format a branded value by delegating to its payload's `Show` implementation.
pub fn[A : Show] Brand::to_string(self : Brand[A]) -> String {
  self.value.to_string()
}

///|
/// Write a branded value to `logger` by delegating to its payload's `Show` implementation.
pub fn[A : Show] Brand::output(self : Brand[A], logger : &Logger) -> Unit {
  self.value.output(logger)
}

///|
pub impl[A : Show] Show for Brand[A] with fn output(self, logger) {
  self.output(logger)
}

///|
/// A constructor for branded values of base type `A` carrying optional runtime
/// validation checks (Effect `Brand.Constructor`).
pub struct BrandConstructor[A] {
  priv tag : String
  priv checks : Array[Check[A]]
}

///|
/// Return the brand identifier tag for this constructor.
pub fn[A] BrandConstructor::tag(self : BrandConstructor[A]) -> String {
  self.tag
}

///|
/// Return a copy of the schema checks enforced by this brand constructor
/// (Effect `Brand.Constructor.checks`).
pub fn[A] BrandConstructor::checks(
  self : BrandConstructor[A],
) -> Array[Check[A]] {
  self.checks.copy()
}

///|
/// Validate `input` and construct a `Brand[A]`, returning `Ok(branded)` on success
/// or `Err(BrandError)` with accumulated check failures (Effect `Constructor.result`).
#warnings("-result_error_return")
pub fn[A] BrandConstructor::result(
  self : BrandConstructor[A],
  input : A,
) -> Result[Brand[A], BrandError] {
  if self.checks.length() == 0 {
    return Ok({ tag: self.tag, value: input, })
  }
  let issues : Array[Issue] = []
  for c in self.checks {
    let found = (c.run)(input, () => None)
    if found.length() > 0 {
      issues.append(found)
      if c.aborts {
        break
      }
    }
  }
  match issues.length() {
    0 => Ok({ tag: self.tag, value: input, })
    1 => Err(BrandError(issues[0]))
    _ => Err(BrandError(Composite(expected=self.tag, actual=None, issues~)))
  }
}

///|
/// Validate `input` and construct a `Brand[A]`, raising `BrandError` on failure
/// (Effect `Constructor(input)`).
pub fn[A] BrandConstructor::make_unsafe(
  self : BrandConstructor[A],
  input : A,
) -> Brand[A] raise BrandError {
  match self.result(input) {
    Ok(b) => b
    Err(e) => raise e
  }
}

///|
/// Validate `input` and return `Some(branded)` if valid or `None` otherwise
/// (Effect `Constructor.option`).
pub fn[A] BrandConstructor::option(
  self : BrandConstructor[A],
  input : A,
) -> Brand[A]? {
  match self.result(input) {
    Ok(b) => Some(b)
    Err(_) => None
  }
}

///|
/// Return `true` when `input` satisfies every check of this brand constructor
/// (Effect `Constructor.is`).
pub fn[A] BrandConstructor::is_valid(
  self : BrandConstructor[A],
  input : A,
) -> Bool {
  self.result(input) is Ok(_)
}

///|
/// Build a `Schema[Brand[A]]` from `base` by applying this constructor's checks
/// and wrapping/unwrapping `Brand[A]` (delegates to `Schema::from_brand`).
pub fn[A] BrandConstructor::schema(
  self : BrandConstructor[A],
  base : Schema[A],
) -> Schema[Brand[A]] {
  base.from_brand(self)
}

///|
/// Create a nominal `BrandConstructor[A]` that performs no runtime checks and
/// wraps every input value directly (Effect `Brand.nominal`).
pub fn[A] Brand::nominal(tag~ : String = "Brand") -> BrandConstructor[A] {
  { tag, checks: [], }
}

///|
/// Create a validating `BrandConstructor[A]` from a predicate function and optional
/// failure message or dynamic formatter (Effect `Brand.make`).
pub fn[A] Brand::make(
  predicate : (A) -> Bool,
  tag~ : String = "Brand",
  expected~ : String = "<brand>",
  message? : String,
  on_fail? : (A) -> String,
) -> BrandConstructor[A] {
  let check : Check[A] = match on_fail {
    Some(fmt) =>
      make_filter_issues(
        a => {
          if predicate(a) {
            []
          } else {
            [InvalidValue(actual=None, message=fmt(a))]
          }
        },
        expected~,
      )
    None => make_filter(predicate, expected~, message?)
  }
  { tag, checks: [check], }
}

///|
/// Create a validating `BrandConstructor[A]` from one or more schema checks
/// (Effect `Brand.check`). Multiple failures are accumulated unless a failing
/// check was marked with `Check::abort`.
pub fn[A] Brand::check(
  checks : ArrayView[Check[A]],
  tag~ : String = "Brand",
) -> BrandConstructor[A] {
  { tag, checks: checks.to_owned(), }
}

///|
/// Combine multiple `BrandConstructor[A]` values so inputs must satisfy every
/// runtime check collected from all constructors (Effect `Brand.all`).
pub fn[A] Brand::all(
  brands : ArrayView[BrandConstructor[A]],
  tag? : String,
) -> BrandConstructor[A] {
  let combined_checks : Array[Check[A]] = []
  let tags : Array[String] = []
  for b in brands {
    for c in b.checks {
      combined_checks.push(c)
    }
    if b.tag != "" && !tags.contains(b.tag) {
      tags.push(b.tag)
    }
  }
  let resolved_tag = match tag {
    Some(t) => t
    None => if tags.length() == 0 { "Brand" } else { tags.join("&") }
  }
  if combined_checks.length() == 0 {
    Brand::nominal(tag=resolved_tag)
  } else {
    Brand::check(combined_checks[:], tag=resolved_tag)
  }
}

///|
/// Refine a `Schema[A]` using a `BrandConstructor[A]` (Effect `Schema.fromBrand`):
/// applies every check carried by the constructor, validates on decode, encode, and
/// `make`/`validate`, and wraps/unwraps `Brand[A]`.
pub fn[A] Schema::from_brand(
  self : Schema[A],
  ctor : BrandConstructor[A],
) -> Schema[Brand[A]] {
  let mut checked = self
  for c in ctor.checks {
    checked = checked.check(c)
  }
  let tag = ctor.tag
  {
    node: checked.node,
    dec0: (j, ctx) => { tag, value: checked.dec(j, ctx), },
    enc0: (b, ctx) => checked.enc(b.value, ctx),
    val0: (b, ctx) => checked.val(b.value, ctx),
    arb0: g => { tag, value: checked.arb(g), },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Attach a nominal brand `tag` to this `Schema[A]` (Effect `Schema.brand`):
/// validates values with `self` and wraps/unwraps `Brand[A]` via `Brand::nominal(tag~)`.
pub fn[A] Schema::brand(self : Schema[A], tag : String) -> Schema[Brand[A]] {
  self.from_brand(Brand::nominal(tag~))
}
