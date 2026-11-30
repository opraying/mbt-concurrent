/// - **Overlay**: builder-values — Immutable `Chunk[A]` sequence with O(1) slice/len/get and copy-on-write append/prepend/concat.

///|
/// Immutable indexed sequence supporting O(1) slicing, indexing, and length queries
/// with non-mutating copy-on-write append, prepend, and concatenation.
pub struct Chunk[A] {
  priv data : Array[A]
  priv offset : Int32
  priv length : Int32
}

///|
fn[A] chunk_from_owned(data : Array[A]) -> Chunk[A] {
  { data, offset: 0, length: data.length(), }
}

///|
/// Construct an empty `Chunk[A]`.
pub fn[A] Chunk::empty() -> Chunk[A] {
  { data: [], offset: 0, length: 0, }
}

///|
/// Construct a single-element `Chunk[A]`.
#alias(of)
pub fn[A] Chunk::singleton(value : A) -> Chunk[A] {
  { data: [value], offset: 0, length: 1, }
}

///|
/// Construct a `Chunk[A]` by copying elements from an `ArrayView[A]`.
pub fn[A] Chunk::from_view(view : ArrayView[A]) -> Chunk[A] {
  let len = view.length()
  if len == 0 {
    return Chunk::empty()
  }
  let out : Array[A] = Array(capacity=len)
  for item in view {
    out.push(item)
  }
  chunk_from_owned(out)
}

///|
/// Construct a `Chunk[A]` by consuming all elements from an `Iter[A]`.
pub fn[A] Chunk::from_iter(iter : Iter[A]) -> Chunk[A] {
  let out : Array[A] = []
  for item in iter {
    out.push(item)
  }
  if out.is_empty() {
    Chunk::empty()
  } else {
    chunk_from_owned(out)
  }
}

///|
/// Return the number of elements in this `Chunk[A]`.
pub fn[A] Chunk::len(self : Chunk[A]) -> Int32 {
  self.length
}

///|
/// Return `true` when this `Chunk[A]` contains zero elements.
pub fn[A] Chunk::is_empty(self : Chunk[A]) -> Bool {
  self.length == 0
}

///|
/// Return the element at zero-based `index`, or `None` when out of bounds.
#alias("_[_]")
pub fn[A] Chunk::get(self : Chunk[A], index : Int32) -> A? {
  if index < 0 || index >= self.length {
    None
  } else {
    Some(self.data[self.offset + index])
  }
}

///|
/// Return the first element of this `Chunk[A]`, or `None` when empty.
pub fn[A] Chunk::head(self : Chunk[A]) -> A? {
  self.get(0)
}

///|
/// Return the last element of this `Chunk[A]`, or `None` when empty.
pub fn[A] Chunk::last(self : Chunk[A]) -> A? {
  self.get(self.length - 1)
}

///|
/// Return a new `Chunk[A]` with `value` appended at the end without mutating `self`.
pub fn[A] Chunk::append(self : Chunk[A], value : A) -> Chunk[A] {
  let out : Array[A] = Array(capacity=self.length + 1)
  let mut i = 0
  while i < self.length {
    out.push(self.data[self.offset + i])
    i += 1
  }
  out.push(value)
  chunk_from_owned(out)
}

///|
/// Return a new `Chunk[A]` with `value` prepended at the front without mutating `self`.
pub fn[A] Chunk::prepend(self : Chunk[A], value : A) -> Chunk[A] {
  let out : Array[A] = Array(capacity=self.length + 1)
  out.push(value)
  let mut i = 0
  while i < self.length {
    out.push(self.data[self.offset + i])
    i += 1
  }
  chunk_from_owned(out)
}

///|
/// Return a new `Chunk[A]` containing all elements of `self` followed by `other`.
pub fn[A] Chunk::concat(self : Chunk[A], other : Chunk[A]) -> Chunk[A] {
  if self.length == 0 {
    return other
  }
  if other.length == 0 {
    return self
  }
  let out : Array[A] = Array(capacity=self.length + other.length)
  let mut i = 0
  while i < self.length {
    out.push(self.data[self.offset + i])
    i += 1
  }
  let mut j = 0
  while j < other.length {
    out.push(other.data[other.offset + j])
    j += 1
  }
  chunk_from_owned(out)
}

///|
/// Return an O(1) prefix view of at most `n` elements (clamped to `[0, len]`).
pub fn[A] Chunk::take(self : Chunk[A], n : Int32) -> Chunk[A] {
  if n <= 0 || self.length == 0 {
    Chunk::empty()
  } else if n >= self.length {
    self
  } else {
    { data: self.data, offset: self.offset, length: n, }
  }
}

///|
/// Return an O(1) suffix view skipping the first `n` elements (clamped to `[0, len]`).
pub fn[A] Chunk::drop(self : Chunk[A], n : Int32) -> Chunk[A] {
  if n <= 0 || self.length == 0 {
    self
  } else if n >= self.length {
    Chunk::empty()
  } else {
    { data: self.data, offset: self.offset + n, length: self.length - n, }
  }
}

///|
/// Return an O(1) sub-chunk covering `[start, end)` with bounds clamped to `[0, len]`.
pub fn[A] Chunk::slice(self : Chunk[A], start : Int32, end : Int32) -> Chunk[A] {
  let s = if start < 0 {
    0
  } else if start > self.length {
    self.length
  } else {
    start
  }
  let e = if end < s {
    s
  } else if end > self.length {
    self.length
  } else {
    end
  }
  if s == e {
    Chunk::empty()
  } else {
    { data: self.data, offset: self.offset + s, length: e - s, }
  }
}

///|
/// Transform every element of this `Chunk[A]` using `f`, returning a new `Chunk[B]`.
pub fn[A, B] Chunk::map(self : Chunk[A], f : (A) -> B) -> Chunk[B] {
  if self.length == 0 {
    return Chunk::empty()
  }
  let out : Array[B] = Array(capacity=self.length)
  let mut i = 0
  while i < self.length {
    out.push(f(self.data[self.offset + i]))
    i += 1
  }
  chunk_from_owned(out)
}

///|
/// Transform each element into a `Chunk[B]` and concatenate all resulting chunks.
pub fn[A, B] Chunk::flat_map(self : Chunk[A], f : (A) -> Chunk[B]) -> Chunk[B] {
  if self.length == 0 {
    return Chunk::empty()
  }
  let out : Array[B] = []
  let mut i = 0
  while i < self.length {
    let sub = f(self.data[self.offset + i])
    let mut j = 0
    while j < sub.length {
      out.push(sub.data[sub.offset + j])
      j += 1
    }
    i += 1
  }
  if out.is_empty() {
    Chunk::empty()
  } else {
    chunk_from_owned(out)
  }
}

///|
/// Return a new `Chunk[A]` retaining only elements satisfying `pred`.
pub fn[A] Chunk::filter(self : Chunk[A], pred : (A) -> Bool) -> Chunk[A] {
  if self.length == 0 {
    return Chunk::empty()
  }
  let out : Array[A] = []
  let mut i = 0
  while i < self.length {
    let item = self.data[self.offset + i]
    if pred(item) {
      out.push(item)
    }
    i += 1
  }
  if out.is_empty() {
    Chunk::empty()
  } else {
    chunk_from_owned(out)
  }
}

///|
/// Map and filter elements in a single pass, keeping `Some(b)` results.
pub fn[A, B] Chunk::filter_map(self : Chunk[A], f : (A) -> B?) -> Chunk[B] {
  if self.length == 0 {
    return Chunk::empty()
  }
  let out : Array[B] = []
  let mut i = 0
  while i < self.length {
    match f(self.data[self.offset + i]) {
      Some(v) => out.push(v)
      None => ()
    }
    i += 1
  }
  if out.is_empty() {
    Chunk::empty()
  } else {
    chunk_from_owned(out)
  }
}

///|
/// Fold all elements left-to-right starting from `init`.
pub fn[A, B] Chunk::fold(self : Chunk[A], init : B, f : (B, A) -> B) -> B {
  let mut acc = init
  let mut i = 0
  while i < self.length {
    acc = f(acc, self.data[self.offset + i])
    i += 1
  }
  acc
}

///|
/// Return a new `Chunk[A]` with consecutive duplicate elements collapsed to a single element.
pub fn[A : Eq] Chunk::dedupe_adjacent(self : Chunk[A]) -> Chunk[A] {
  if self.length <= 1 {
    return self
  }
  let out : Array[A] = Array(capacity=self.length)
  let mut prev = self.data[self.offset]
  out.push(prev)
  let mut i = 1
  while i < self.length {
    let cur = self.data[self.offset + i]
    if cur != prev {
      out.push(cur)
      prev = cur
    }
    i += 1
  }
  chunk_from_owned(out)
}

///|
/// Partition elements into `(matching, non_matching)` chunks according to `pred`.
pub fn[A] Chunk::partition(
  self : Chunk[A],
  pred : (A) -> Bool,
) -> (Chunk[A], Chunk[A]) {
  if self.length == 0 {
    return (Chunk::empty(), Chunk::empty())
  }
  let yes : Array[A] = []
  let no : Array[A] = []
  let mut i = 0
  while i < self.length {
    let item = self.data[self.offset + i]
    if pred(item) {
      yes.push(item)
    } else {
      no.push(item)
    }
    i += 1
  }
  (
    if yes.is_empty() {
      Chunk::empty()
    } else {
      chunk_from_owned(yes)
    },
    if no.is_empty() {
      Chunk::empty()
    } else {
      chunk_from_owned(no)
    },
  )
}

///|
/// Split this `Chunk[A]` at `index` into `(take(index), drop(index))` in O(1).
pub fn[A] Chunk::split_at(
  self : Chunk[A],
  index : Int32,
) -> (Chunk[A], Chunk[A]) {
  (self.take(index), self.drop(index))
}

///|
/// Split this `Chunk[A]` into consecutive sub-chunks of length `size` (last chunk may be shorter).
/// Returns an empty chunk when `size <= 0` or `self` is empty.
pub fn[A] Chunk::chunks_of(self : Chunk[A], size : Int32) -> Chunk[Chunk[A]] {
  if size <= 0 || self.length == 0 {
    return Chunk::empty()
  }
  let count = (self.length + size - 1) / size
  let out : Array[Chunk[A]] = Array(capacity=count)
  let mut i = 0
  while i < self.length {
    let next = if i + size > self.length { self.length } else { i + size }
    out.push(self.slice(i, next))
    i = next
  }
  chunk_from_owned(out)
}

///|
/// Copy all elements of this `Chunk[A]` into a fresh `Array[A]`.
pub fn[A] Chunk::to_array(self : Chunk[A]) -> Array[A] {
  let out : Array[A] = Array(capacity=self.length)
  let mut i = 0
  while i < self.length {
    out.push(self.data[self.offset + i])
    i += 1
  }
  out
}

///|
/// Return a zero-copy `Iter[A]` yielding elements of this `Chunk[A]` in order.
pub fn[A] Chunk::iter(self : Chunk[A]) -> Iter[A] {
  self.data[self.offset:self.offset + self.length].iter()
}

///|
pub impl[A : Eq] Eq for Chunk[A] with fn equal(self, other) {
  if self.length != other.length {
    return false
  }
  let mut i = 0
  while i < self.length {
    if self.data[self.offset + i] != other.data[other.offset + i] {
      return false
    }
    i += 1
  }
  true
}

///|
pub impl[A : @debug.Debug] @debug.Debug for Chunk[A] with fn to_repr(self) {
  @debug.Repr(self.data[self.offset:self.offset + self.length])
}

///|
pub impl[A : @debug.Debug] Show for Chunk[A] with fn output(self, logger) {
  logger.write_string("Chunk(")
  let mut i = 0
  while i < self.length {
    if i > 0 {
      logger.write_string(", ")
    }
    logger.write_string(@debug.to_string(self.data[self.offset + i]))
    i += 1
  }
  logger.write_string(")")
}

///|
pub extend Chunk with Show::{output}
