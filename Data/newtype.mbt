/// - **Overlay**: builder-values — Type-safe phantom-keyed `Newtype[Key, Carrier]` wrapper with `Iso`, `Equivalence`, `Order`, `Combiner`, and `Reducer` lifting.

///|
/// Compile-time-distinct wrapper around `Carrier` tagged with phantom type `Key`
/// (Effect `Newtype.Newtype`).
#warnings("-unused_type_variable")
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Newtype[Key, Carrier] {
  priv value_ : Carrier
}

///|
/// Write the wrapped carrier value to `logger`.
pub fn[Key, Carrier : Show] Newtype::output(
  self : Newtype[Key, Carrier],
  logger : &Logger,
) -> Unit {
  self.value_.output(logger)
}

///|
pub impl[Key, Carrier : Show] Show for Newtype[Key, Carrier] with fn output(
  self,
  logger,
) {
  self.output(logger)
}

///|
/// Wrap `value` in a `Newtype[Key, Carrier]`.
pub fn[Key, Carrier] Newtype::make(value : Carrier) -> Newtype[Key, Carrier] {
  { value_: value, }
}

///|
/// Unwrap the underlying `Carrier` value from a `Newtype[Key, Carrier]`
/// (Effect `Newtype.value`).
pub fn[Key, Carrier] Newtype::value(self : Newtype[Key, Carrier]) -> Carrier {
  self.value_
}

///|
/// Create an `Iso` converting between `Newtype[Key, Carrier]` and `Carrier`
/// (Effect `Newtype.makeIso`).
pub fn[Key, Carrier] Newtype::make_iso() -> Iso[Newtype[Key, Carrier], Carrier] {
  Iso::make(nt => nt.value_, v => { value_: v, })
}

///|
/// Lift an `Equivalence[Carrier]` to an `Equivalence[Newtype[Key, Carrier]]`
/// (Effect `Newtype.makeEquivalence`).
pub fn[Key, Carrier] Newtype::make_equivalence(
  eq : Equivalence[Carrier],
) -> Equivalence[Newtype[Key, Carrier]] {
  eq.map_input(nt => nt.value_)
}

///|
/// Lift an `Order[Carrier]` to an `Order[Newtype[Key, Carrier]]`
/// (Effect `Newtype.makeOrder`).
pub fn[Key, Carrier] Newtype::make_order(
  ord : Order[Carrier],
) -> Order[Newtype[Key, Carrier]] {
  ord.map_input(nt => nt.value_)
}

///|
/// Lift a `Combiner[Carrier]` to a `Combiner[Newtype[Key, Carrier]]`
/// (Effect `Newtype.makeCombiner`).
pub fn[Key, Carrier] Newtype::make_combiner(
  comb : Combiner[Carrier],
) -> Combiner[Newtype[Key, Carrier]] {
  Combiner::make((a, b) => { value_: comb.combine(a.value_, b.value_), })
}

///|
/// Lift a `Reducer[Carrier]` to a `Reducer[Newtype[Key, Carrier]]`
/// (Effect `Newtype.makeReducer`).
pub fn[Key, Carrier] Newtype::make_reducer(
  red : Reducer[Carrier],
) -> Reducer[Newtype[Key, Carrier]] {
  Reducer::make({ value_: red.initial(), }, (a, b) => {
    value_: red.combine(a.value_, b.value_),
  })
}
