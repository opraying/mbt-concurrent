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
/// Construct a `Chunk[A]` from `items` (Effect `Chunk.make`).
pub fn[A] Chunk::make(items : ArrayView[A]) -> Chunk[A] {
  Chunk::from_view(items)
}

///|
/// Construct a `Chunk[A]` from `items` (Effect `Chunk.fromArrayUnsafe`).
pub fn[A] Chunk::from_array_unsafe(items : ArrayView[A]) -> Chunk[A] {
  Chunk::from_view(items)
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
#alias(size)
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
#alias(append_all)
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
#alias(reduce)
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

///|
pub impl[A : Hash] Hash for Chunk[A] with fn hash_combine(self, hasher) {
  hasher.combine(self.length)
  let mut i = 0
  while i < self.length {
    hasher.combine(self.data[self.offset + i])
    i += 1
  }
}

///|
fn[A] chunk_from_array(data : Array[A]) -> Chunk[A] {
  if data.is_empty() {
    Chunk::empty()
  } else {
    chunk_from_owned(data)
  }
}

///|
fn[A] Chunk::chunk_at(self : Chunk[A], index : Int32) -> A {
  self.data[self.offset + index]
}

///|
/// Return `true` when this `Chunk[A]` contains at least one element.
pub fn[A] Chunk::is_non_empty(self : Chunk[A]) -> Bool {
  self.length > 0
}

///|
/// Construct a non-empty `Chunk[A]` of length `n` whose element `i` is `f(i)`
/// (Effect `Chunk.makeBy`). Like Effect, a length below `1` counts as `1`, so the
/// result is always `[f(0), ...]`.
pub fn[A] Chunk::make_by(n : Int32, f : (Int32) -> A) -> Chunk[A] {
  let n = if n < 1 { 1 } else { n }
  let out : Array[A] = Array(capacity=n)
  for i in 0..<n {
    out.push(f(i))
  }
  chunk_from_owned(out)
}

///|
/// Construct the non-empty chunk of consecutive integers from `start` through `end`,
/// both inclusive (Effect `Chunk.range`). When `start > end` the result is the single
/// element `[start]`, as in Effect.
pub fn Chunk::range(start : Int32, end : Int32) -> Chunk[Int32] {
  if start > end {
    return Chunk::singleton(start)
  }
  let out : Array[Int32] = []
  let mut i = start
  while true {
    out.push(i)
    if i == end {
      break
    }
    i += 1
  }
  chunk_from_owned(out)
}

///|
/// Return a new `Chunk[A]` with the elements in reverse order.
pub fn[A] Chunk::reverse(self : Chunk[A]) -> Chunk[A] {
  if self.length <= 1 {
    return self
  }
  let out : Array[A] = Array(capacity=self.length)
  let mut i = self.length - 1
  while i >= 0 {
    out.push(self.chunk_at(i))
    i -= 1
  }
  chunk_from_owned(out)
}

///|
/// Return a new `Chunk[A]` containing all elements of `prefix` followed by `self`.
pub fn[A] Chunk::prepend_all(self : Chunk[A], prefix : Chunk[A]) -> Chunk[A] {
  prefix.concat(self)
}

///|
/// Return an O(1) view of the last `n` elements (clamped to `[0, len]`).
pub fn[A] Chunk::take_right(self : Chunk[A], n : Int32) -> Chunk[A] {
  if n <= 0 {
    Chunk::empty()
  } else if n >= self.length {
    self
  } else {
    self.drop(self.length - n)
  }
}

///|
/// Return an O(1) view without the last `n` elements (clamped to `[0, len]`).
pub fn[A] Chunk::drop_right(self : Chunk[A], n : Int32) -> Chunk[A] {
  if n <= 0 {
    self
  } else if n >= self.length {
    Chunk::empty()
  } else {
    self.take(self.length - n)
  }
}

///|
fn[A] Chunk::chunk_prefix_len(self : Chunk[A], pred : (A) -> Bool) -> Int32 {
  let mut i = 0
  while i < self.length && pred(self.chunk_at(i)) {
    i += 1
  }
  i
}

///|
/// Return the longest prefix whose elements all satisfy `pred` (an O(1) view).
pub fn[A] Chunk::take_while(self : Chunk[A], pred : (A) -> Bool) -> Chunk[A] {
  self.take(self.chunk_prefix_len(pred))
}

///|
/// Drop the longest prefix whose elements all satisfy `pred` (an O(1) view of the rest).
pub fn[A] Chunk::drop_while(self : Chunk[A], pred : (A) -> Bool) -> Chunk[A] {
  self.drop(self.chunk_prefix_len(pred))
}

///|
/// Return every element after the first, or `None` when the chunk is empty.
pub fn[A] Chunk::tail(self : Chunk[A]) -> Chunk[A]? {
  if self.length == 0 {
    None
  } else {
    Some(self.drop(1))
  }
}

///|
/// Split this chunk into up to `n` consecutive sub-chunks of equal size
/// `ceil(len / n)` (the last one may be shorter; `n <= 0` is treated as `1`).
/// Returns an empty chunk when `self` is empty.
pub fn[A] Chunk::split(self : Chunk[A], n : Int32) -> Chunk[Chunk[A]] {
  let parts = if n <= 0 { 1 } else { n }
  let size = self.length / parts +
    (if self.length % parts == 0 { 0 } else { 1 })
  self.chunks_of(size)
}

///|
/// Split at the first element satisfying `pred`: `(before_match, from_match)`.
/// When nothing matches the result is `(self, empty)`.
pub fn[A] Chunk::split_where(
  self : Chunk[A],
  pred : (A) -> Bool,
) -> (Chunk[A], Chunk[A]) {
  self.split_at(self.chunk_prefix_len(x => !pred(x)))
}

///|
/// Map elements with `f` for as long as it returns `Some`, stopping at the first `None`.
pub fn[A, B] Chunk::filter_map_while(
  self : Chunk[A],
  f : (A) -> B?,
) -> Chunk[B] {
  let out : Array[B] = []
  let mut i = 0
  while i < self.length {
    match f(self.chunk_at(i)) {
      Some(v) => out.push(v)
      None => break
    }
    i += 1
  }
  chunk_from_array(out)
}

///|
/// Keep the payloads of all `Some` elements, dropping every `None`.
pub fn[A] Chunk::compact(self : Chunk[A?]) -> Chunk[A] {
  self.filter_map(x => x)
}

///|
/// Concatenate a chunk of chunks into a single chunk.
pub fn[A] Chunk::flatten(self : Chunk[Chunk[A]]) -> Chunk[A] {
  self.flat_map(x => x)
}

///|
/// Call `f` on every element in order.
pub fn[A] Chunk::each(self : Chunk[A], f : (A) -> Unit raise?) -> Unit raise? {
  let mut i = 0
  while i < self.length {
    f(self.chunk_at(i))
    i += 1
  }
}

///|
/// Call `f` with the zero-based index and the element, for every element in order.
pub fn[A] Chunk::eachi(
  self : Chunk[A],
  f : (Int32, A) -> Unit raise?,
) -> Unit raise? {
  let mut i = 0
  while i < self.length {
    f(i, self.chunk_at(i))
    i += 1
  }
}

///|
/// Map over the chunk statefully: `f` receives the current state and an element and returns
/// the next state and an output element. Returns the final state and the outputs.
pub fn[A, B, S] Chunk::map_accum(
  self : Chunk[A],
  init : S,
  f : (S, A) -> (S, B),
) -> (S, Chunk[B]) {
  let out : Array[B] = Array(capacity=self.length)
  let mut state = init
  let mut i = 0
  while i < self.length {
    let (next, b) = f(state, self.chunk_at(i))
    state = next
    out.push(b)
    i += 1
  }
  (state, chunk_from_array(out))
}

///|
/// Separate a chunk of `Result` values into `(successes, failures)`, preserving order.
pub fn[A, E] Chunk::separate(
  self : Chunk[Result[A, E]],
) -> (Chunk[A], Chunk[E]) {
  let oks : Array[A] = []
  let errs : Array[E] = []
  let mut i = 0
  while i < self.length {
    match self.chunk_at(i) {
      Ok(a) => oks.push(a)
      Err(e) => errs.push(e)
    }
    i += 1
  }
  (chunk_from_array(oks), chunk_from_array(errs))
}

///|
fn[A] chunk_merge_sort(items : Array[A], cmp : (A, A) -> Int32) -> Array[A] {
  let n = items.length()
  if n <= 1 {
    return items
  }
  // Bottom-up stable merge sort.
  let mut src = items
  let mut dst : Array[A] = items.copy()
  let mut width = 1
  while width < n {
    let mut lo = 0
    while lo < n {
      let mid = if lo + width < n { lo + width } else { n }
      let hi = if mid + width < n { mid + width } else { n }
      let mut i = lo
      let mut j = mid
      let mut k = lo
      while i < mid && j < hi {
        if cmp(src[j], src[i]) < 0 {
          dst[k] = src[j]
          j += 1
        } else {
          dst[k] = src[i]
          i += 1
        }
        k += 1
      }
      while i < mid {
        dst[k] = src[i]
        i += 1
        k += 1
      }
      while j < hi {
        dst[k] = src[j]
        j += 1
        k += 1
      }
      lo = hi
    }
    let swap = src
    src = dst
    dst = swap
    width = width * 2
  }
  src
}

///|
/// Return a new `Chunk[A]` sorted in increasing order (stable).
pub fn[A : Compare] Chunk::sort(self : Chunk[A]) -> Chunk[A] {
  self.sort_by((a, b) => a.compare(b))
}

///|
/// Return a new `Chunk[A]` sorted with the comparator `cmp` (negative: first argument
/// sorts first). The sort is stable: elements comparing equal keep their relative order.
pub fn[A] Chunk::sort_by(self : Chunk[A], cmp : (A, A) -> Int32) -> Chunk[A] {
  if self.length <= 1 {
    return self
  }
  chunk_from_owned(chunk_merge_sort(self.to_array(), cmp))
}

///|
/// Return a new `Chunk[A]` sorted in increasing order of the key projected by `f` (stable).
pub fn[A, B : Compare] Chunk::sort_with(
  self : Chunk[A],
  f : (A) -> B,
) -> Chunk[A] {
  self.sort_by((a, b) => f(a).compare(f(b)))
}

///|
/// Zip two chunks pointwise with `f`, truncating to the shorter one.
pub fn[A, B, C] Chunk::zip_with(
  self : Chunk[A],
  that : Chunk[B],
  f : (A, B) -> C,
) -> Chunk[C] {
  let n = if self.length < that.length { self.length } else { that.length }
  let out : Array[C] = Array(capacity=n)
  for i in 0..<n {
    out.push(f(self.chunk_at(i), that.chunk_at(i)))
  }
  chunk_from_array(out)
}

///|
/// Zip two chunks pointwise into pairs, truncating to the shorter one.
pub fn[A, B] Chunk::zip(self : Chunk[A], that : Chunk[B]) -> Chunk[(A, B)] {
  self.zip_with(that, (a, b) => (a, b))
}

///|
/// Split a chunk of pairs into a pair of chunks (the inverse of `zip`).
pub fn[A, B] Chunk::unzip(self : Chunk[(A, B)]) -> (Chunk[A], Chunk[B]) {
  let left : Array[A] = Array(capacity=self.length)
  let right : Array[B] = Array(capacity=self.length)
  let mut i = 0
  while i < self.length {
    let (a, b) = self.chunk_at(i)
    left.push(a)
    right.push(b)
    i += 1
  }
  (chunk_from_array(left), chunk_from_array(right))
}

///|
/// Return a new `Chunk[A]` without the element at `index`;
/// an out-of-bounds index returns the chunk unchanged.
pub fn[A] Chunk::remove(self : Chunk[A], index : Int32) -> Chunk[A] {
  if index < 0 || index >= self.length {
    return self
  }
  let out : Array[A] = Array(capacity=self.length - 1)
  let mut i = 0
  while i < self.length {
    if i != index {
      out.push(self.chunk_at(i))
    }
    i += 1
  }
  chunk_from_array(out)
}

///|
/// Return a new `Chunk[A]` with the element at `index` replaced by `f(element)`,
/// or `None` when `index` is out of bounds.
pub fn[A] Chunk::modify(
  self : Chunk[A],
  index : Int32,
  f : (A) -> A,
) -> Chunk[A]? {
  if index < 0 || index >= self.length {
    return None
  }
  let out = self.to_array()
  out[index] = f(out[index])
  Some(chunk_from_owned(out))
}

///|
/// Return a new `Chunk[A]` with the element at `index` replaced by `value`,
/// or `None` when `index` is out of bounds.
pub fn[A] Chunk::replace(
  self : Chunk[A],
  index : Int32,
  value : A,
) -> Chunk[A]? {
  self.modify(index, _ => value)
}

///|
/// Return `true` when some element equals `value`.
pub fn[A : Eq] Chunk::contains(self : Chunk[A], value : A) -> Bool {
  self.some(x => x == value)
}

///|
/// Return `true` when some element is equivalent to `value` according to `is_equivalent(element, value)`.
pub fn[A] Chunk::contains_with(
  self : Chunk[A],
  value : A,
  is_equivalent : (A, A) -> Bool,
) -> Bool {
  self.some(x => is_equivalent(x, value))
}

///|
/// Return the zero-based index of the first element satisfying `pred`, if any.
pub fn[A] Chunk::find_first_index(
  self : Chunk[A],
  pred : (A) -> Bool,
) -> Int32? {
  let mut i = 0
  while i < self.length {
    if pred(self.chunk_at(i)) {
      return Some(i)
    }
    i += 1
  }
  None
}

///|
/// Return the zero-based index of the last element satisfying `pred`, if any.
pub fn[A] Chunk::find_last_index(self : Chunk[A], pred : (A) -> Bool) -> Int32? {
  let mut i = self.length - 1
  while i >= 0 {
    if pred(self.chunk_at(i)) {
      return Some(i)
    }
    i -= 1
  }
  None
}

///|
/// Return the first element satisfying `pred`, if any.
pub fn[A] Chunk::find_first(self : Chunk[A], pred : (A) -> Bool) -> A? {
  self.find_first_index(pred).map(i => self.chunk_at(i))
}

///|
/// Return the last element satisfying `pred`, if any.
pub fn[A] Chunk::find_last(self : Chunk[A], pred : (A) -> Bool) -> A? {
  self.find_last_index(pred).map(i => self.chunk_at(i))
}

///|
/// Return `true` when every element satisfies `pred` (vacuously `true` when empty).
pub fn[A] Chunk::every(self : Chunk[A], pred : (A) -> Bool) -> Bool {
  self.find_first_index(x => !pred(x)) is None
}

///|
/// Return `true` when at least one element satisfies `pred`.
pub fn[A] Chunk::some(self : Chunk[A], pred : (A) -> Bool) -> Bool {
  self.find_first_index(pred) is Some(_)
}

///|
/// Join the strings of this chunk with `separator` between consecutive elements.
pub fn Chunk::join(self : Chunk[String], separator : StringView) -> String {
  let sb = StringBuilder()
  let mut i = 0
  while i < self.length {
    if i > 0 {
      sb.write_view(separator)
    }
    sb.write_string(self.chunk_at(i))
    i += 1
  }
  sb.to_string()
}

///|
/// Fold all elements right-to-left starting from `init`.
pub fn[A, B] Chunk::reduce_right(
  self : Chunk[A],
  init : B,
  f : (B, A) -> B,
) -> B {
  let mut acc = init
  let mut i = self.length - 1
  while i >= 0 {
    acc = f(acc, self.chunk_at(i))
    i -= 1
  }
  acc
}

///|
fn[A] chunk_dedupe_into(
  out : Array[A],
  source : Chunk[A],
  is_equivalent : (A, A) -> Bool,
) -> Unit {
  let mut i = 0
  while i < source.length {
    let item = source.chunk_at(i)
    let mut seen = false
    for existing in out {
      if is_equivalent(existing, item) {
        seen = true
        break
      }
    }
    if !seen {
      out.push(item)
    }
    i += 1
  }
}

///|
/// Remove duplicate elements, keeping the first occurrence of each value (`O(n^2)` comparisons).
pub fn[A : Eq] Chunk::dedupe(self : Chunk[A]) -> Chunk[A] {
  if self.length <= 1 {
    return self
  }
  let out : Array[A] = []
  chunk_dedupe_into(out, self, (a, b) => a == b)
  chunk_from_array(out)
}

///|
/// Return the distinct values of `self` followed by the distinct values of `that` not already
/// present, in first-occurrence order (Effect `Chunk.union`). Like Effect, when either side
/// is empty the other is returned unchanged, duplicates included.
pub fn[A : Eq] Chunk::union(self : Chunk[A], that : Chunk[A]) -> Chunk[A] {
  if self.length == 0 {
    return that
  }
  if that.length == 0 {
    return self
  }
  let out : Array[A] = []
  chunk_dedupe_into(out, self, (a, b) => a == b)
  chunk_dedupe_into(out, that, (a, b) => a == b)
  chunk_from_array(out)
}

///|
/// Return the elements of `self` that also occur in `that`, in the order of `self`.
pub fn[A : Eq] Chunk::intersection(
  self : Chunk[A],
  that : Chunk[A],
) -> Chunk[A] {
  self.filter(x => that.contains(x))
}

///|
/// Return the elements of `self` that do not occur in `that`, in the order of `self`.
pub fn[A : Eq] Chunk::difference(self : Chunk[A], that : Chunk[A]) -> Chunk[A] {
  self.filter(x => !that.contains(x))
}

///|
/// Return the elements of `self` with no `is_equivalent(element, other)` counterpart in `that`,
/// in the order of `self`.
pub fn[A] Chunk::difference_with(
  self : Chunk[A],
  that : Chunk[A],
  is_equivalent : (A, A) -> Bool,
) -> Chunk[A] {
  self.filter(x => !that.some(y => is_equivalent(x, y)))
}

///|
/// Lift an element `Equivalence[A]` to an element-wise `Equivalence[Chunk[A]]`.
pub fn[A] Chunk::make_equivalence(
  elem_eq : Equivalence[A],
) -> Equivalence[Chunk[A]] {
  Equivalence::make(fn(left, right) {
    if left.length != right.length {
      return false
    }
    for i in 0..<left.length {
      if !elem_eq.equals(
          left.data[left.offset + i],
          right.data[right.offset + i],
        ) {
        return false
      }
    }
    true
  })
}

///|
/// Construct a `Chunk[A]` from a non-empty `ArrayView[A]`, aborting if `view` is empty.
pub fn[A] Chunk::from_non_empty_array_unsafe(view : ArrayView[A]) -> Chunk[A] {
  if view.is_empty() {
    abort("Chunk::from_non_empty_array_unsafe: empty array")
  }
  Chunk::from_view(view)
}

///|
/// Return the first element of a non-empty `Chunk[A]`, aborting if empty.
pub fn[A] Chunk::head_non_empty(self : Chunk[A]) -> A {
  if self.length == 0 {
    abort("Chunk::head_non_empty: empty chunk")
  }
  self.data[self.offset]
}

///|
/// Return the last element of a non-empty `Chunk[A]`, aborting if empty.
pub fn[A] Chunk::last_non_empty(self : Chunk[A]) -> A {
  if self.length == 0 {
    abort("Chunk::last_non_empty: empty chunk")
  }
  self.data[self.offset + self.length - 1]
}

///|
/// Return every element after the first of a non-empty `Chunk[A]`, aborting if empty.
pub fn[A] Chunk::tail_non_empty(self : Chunk[A]) -> Chunk[A] {
  if self.length == 0 {
    abort("Chunk::tail_non_empty: empty chunk")
  }
  self.drop(1)
}

///|
/// Split a non-empty `Chunk[A]` at `index` (clamped to at least `1`), returning a
/// non-empty prefix and the remaining suffix; aborts if `self` is empty.
pub fn[A] Chunk::split_non_empty_at(
  self : Chunk[A],
  index : Int32,
) -> (Chunk[A], Chunk[A]) {
  if self.length == 0 {
    abort("Chunk::split_non_empty_at: empty chunk")
  }
  let n = if index < 1 { 1 } else { index }
  (self.take(n), self.drop(n))
}
