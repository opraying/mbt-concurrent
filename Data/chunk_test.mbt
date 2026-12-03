///|
fn[A] chunk_must_pass(report : @Testing.CheckReport[A]) -> Unit raise {
  if !report.is_passed() {
    fail("property falsified")
  }
}

///|
/// Build a chunk that is a strict slice of a larger backing array (non-zero offset).
fn chunk_of(xs : Array[Int32]) -> @Data.Chunk[Int32] {
  let padded : Array[Int32] = [777]
  for x in xs {
    padded.push(x)
  }
  padded.push(888)
  @Data.Chunk::from_view(padded[:]).slice(1, xs.length() + 1)
}

///|
fn chunk_model_dedupe(xs : Array[Int32]) -> Array[Int32] {
  let out : Array[Int32] = []
  for x in xs {
    if !out.contains(x) {
      out.push(x)
    }
  }
  out
}

///|
fn chunk_clamp(n : Int32, len : Int32) -> Int32 {
  if n < 0 {
    0
  } else if n > len {
    len
  } else {
    n
  }
}

///|
test "Chunk constructors: make_by, range, aliases, is_non_empty" {
  assert_eq(@Data.Chunk::make_by(4, i => i * i).to_array(), [0, 1, 4, 9])
  // Effect: a length below 1 counts as 1, so make_by is never empty.
  let one : @Data.Chunk[Int32] = @Data.Chunk::make_by(0, i => i + 7)
  assert_eq(one.to_array(), [7])
  assert_eq(@Data.Chunk::make_by(-3, i => i).to_array(), [0])
  let none : @Data.Chunk[Int32] = @Data.Chunk::empty()
  assert_eq(@Data.Chunk::range(1, 5).to_array(), [1, 2, 3, 4, 5])
  assert_eq(@Data.Chunk::range(-2, 1).to_array(), [-2, -1, 0, 1])
  assert_eq(@Data.Chunk::range(3, 3).to_array(), [3])
  // Effect: start > end yields the single element [start]
  assert_eq(@Data.Chunk::range(4, 3).to_array(), [4])
  assert_eq(@Data.Chunk::range(2147483647, -2147483648).to_array(), [2147483647])
  assert_eq(@Data.Chunk::range(2147483646, 2147483647).to_array(), [
    2147483646, 2147483647,
  ])
  let c = chunk_of([1, 2, 3])
  assert_eq(c.size(), 3)
  assert_true(c.is_non_empty())
  assert_false(none.is_non_empty())
  assert_eq(c.append_all(chunk_of([4, 5])).to_array(), [1, 2, 3, 4, 5])
  assert_eq(c.prepend_all(chunk_of([4, 5])).to_array(), [4, 5, 1, 2, 3])
  assert_eq(c.prepend_all(@Data.Chunk::empty()), c)
  assert_eq(c.reduce(10, (acc, x) => acc + x), 16)
  assert_eq(c.reduce("", (acc, x) => acc + x.to_string()), "123")
  assert_eq(c.reduce_right("", (acc, x) => acc + x.to_string()), "321")
  assert_eq(none.reduce_right(7, (acc, x) => acc + x), 7)
}

///|
test "Chunk reverse, take/drop variants, tail, split and split_where" {
  let c = chunk_of([1, 2, 3, 4, 5])
  let empty : @Data.Chunk[Int32] = @Data.Chunk::empty()
  assert_eq(c.reverse().to_array(), [5, 4, 3, 2, 1])
  assert_eq(empty.reverse(), empty)
  assert_eq(c.take_right(2).to_array(), [4, 5])
  assert_eq(c.take_right(0), empty)
  assert_eq(c.take_right(-1), empty)
  assert_eq(c.take_right(9), c)
  assert_eq(c.drop_right(2).to_array(), [1, 2, 3])
  assert_eq(c.drop_right(0), c)
  assert_eq(c.drop_right(-4), c)
  assert_eq(c.drop_right(5), empty)
  assert_eq(c.drop_right(50), empty)
  assert_eq(c.take_while(x => x < 3).to_array(), [1, 2])
  assert_eq(c.take_while(x => x > 3), empty)
  assert_eq(c.take_while(_ => true), c)
  assert_eq(c.drop_while(x => x < 3).to_array(), [3, 4, 5])
  assert_eq(c.drop_while(_ => true), empty)
  assert_eq(c.drop_while(_ => false), c)
  assert_eq(c.tail(), Some(chunk_of([2, 3, 4, 5])))
  assert_eq(chunk_of([1]).tail(), Some(empty))
  assert_eq(empty.tail(), None)
  // split(n): up to n parts of size ceil(len / n)
  assert_eq(c.split(2).map(x => x.to_array()).to_array(), [[1, 2, 3], [4, 5]])
  assert_eq(c.split(3).map(x => x.to_array()).to_array(), [[1, 2], [3, 4], [5]])
  assert_eq(c.split(5).size(), 5)
  assert_eq(c.split(9).size(), 5)
  assert_eq(c.split(1).to_array(), [c])
  assert_eq(c.split(0).to_array(), [c])
  assert_eq(c.split(-2).to_array(), [c])
  assert_true(empty.split(3).is_empty())
  assert_eq(c.split_where(x => x == 3), (chunk_of([1, 2]), chunk_of([3, 4, 5])))
  assert_eq(c.split_where(x => x == 1), (empty, c))
  assert_eq(c.split_where(x => x > 10), (c, empty))
}

///|
test "Chunk filter_map_while, compact, flatten, separate, map_accum, each" {
  let c = chunk_of([1, 2, 3, 4, 1])
  assert_eq(
    c.filter_map_while(x => if x < 3 { Some(x * 10) } else { None }).to_array(),
    [10, 20],
  )
  assert_true(c.filter_map_while(_ => (None : String?)).is_empty())
  let opts : @Data.Chunk[Int32?] = @Data.Chunk::from_view(
    [Some(1), None, Some(3), None][:],
  )
  assert_eq(opts.compact().to_array(), [1, 3])
  let nested = @Data.Chunk::from_view(
    [chunk_of([1, 2]), @Data.Chunk::empty(), chunk_of([3])][:],
  )
  assert_eq(nested.flatten().to_array(), [1, 2, 3])
  let results : @Data.Chunk[Result[Int32, String]] = @Data.Chunk::from_view(
    [Ok(1), Err("a"), Ok(2), Err("b")][:],
  )
  let (oks, errs) = results.separate()
  assert_eq(oks.to_array(), [1, 2])
  assert_eq(errs.to_array(), ["a", "b"])
  let (total, running) = c.map_accum(0, (acc, x) => (acc + x, acc + x))
  assert_eq(total, 11)
  assert_eq(running.to_array(), [1, 3, 6, 10, 11])
  let empty : @Data.Chunk[Int32] = @Data.Chunk::empty()
  let (state, out) = empty.map_accum("s", (acc, x) => (acc, x))
  assert_eq(state, "s")
  assert_true(out.is_empty())
  let seen : Array[Int32] = []
  c.each(x => seen.push(x))
  assert_eq(seen, [1, 2, 3, 4, 1])
  let indexed : Array[(Int32, Int32)] = []
  c.eachi((i, x) => indexed.push((i, x)))
  assert_eq(indexed, [(0, 1), (1, 2), (2, 3), (3, 4), (4, 1)])
  // each propagates errors raised by the callback and stops there.
  let visited : Array[Int32] = []
  let outcome : Result[Unit, Error] = try {
    c.each(x => {
      if x == 3 {
        fail("boom")
      }
      visited.push(x)
    })
    Ok(())
  } catch {
    err => Err(err)
  }
  assert_true(outcome is Err(_))
  assert_eq(visited, [1, 2])
}

///|
test "Chunk sort, sort_by, sort_with are stable and non-mutating" {
  let c = chunk_of([3, 1, 2, 3, 1])
  assert_eq(c.sort().to_array(), [1, 1, 2, 3, 3])
  assert_eq(c.to_array(), [3, 1, 2, 3, 1])
  assert_eq(c.sort_by((a, b) => b.compare(a)).to_array(), [3, 3, 2, 1, 1])
  let words = @Data.Chunk::from_view(
    ["pear", "fig", "apple", "kiwi", "plum", "nut"][:],
  )
  // Equal keys keep their original relative order.
  assert_eq(words.sort_with(w => w.length()).to_array(), [
    "fig", "nut", "pear", "kiwi", "plum", "apple",
  ])
  let empty : @Data.Chunk[Int32] = @Data.Chunk::empty()
  assert_true(empty.sort().is_empty())
  assert_eq(chunk_of([9]).sort().to_array(), [9])
}

///|
test "Chunk zip, zip_with, unzip, remove, modify, replace" {
  let a = chunk_of([1, 2, 3])
  let b = @Data.Chunk::from_view(["x", "y"][:])
  assert_eq(a.zip(b).to_array(), [(1, "x"), (2, "y")])
  assert_eq(b.zip(a).to_array(), [("x", 1), ("y", 2)])
  assert_eq(a.zip_with(a.reverse(), (x, y) => x * y).to_array(), [3, 4, 3])
  let nothing : @Data.Chunk[String] = @Data.Chunk::empty()
  assert_true(a.zip(nothing).is_empty())
  let (ls, rs) = a.zip(b).unzip()
  assert_eq(ls.to_array(), [1, 2])
  assert_eq(rs.to_array(), ["x", "y"])
  assert_eq(a.remove(1).to_array(), [1, 3])
  assert_eq(a.remove(0).to_array(), [2, 3])
  assert_eq(a.remove(2).to_array(), [1, 2])
  assert_eq(a.remove(3), a)
  assert_eq(a.remove(-1), a)
  assert_true(chunk_of([5]).remove(0).is_empty())
  assert_eq(a.modify(1, x => x * 10), Some(chunk_of([1, 20, 3])))
  assert_eq(a.modify(3, x => x * 10), None)
  assert_eq(a.modify(-1, x => x * 10), None)
  assert_eq(a.replace(0, 9), Some(chunk_of([9, 2, 3])))
  assert_eq(a.replace(5, 9), None)
  // The original is untouched.
  assert_eq(a.to_array(), [1, 2, 3])
}

///|
test "Chunk searching: contains, find_*, every, some, join" {
  let c = chunk_of([4, 7, 10, 7, 3])
  let empty : @Data.Chunk[Int32] = @Data.Chunk::empty()
  assert_true(c.contains(10))
  assert_false(c.contains(5))
  assert_false(empty.contains(0))
  assert_true(c.contains_with(17, (x, y) => x % 10 == y % 10))
  assert_false(c.contains_with(18, (x, y) => x % 10 == y % 10))
  assert_eq(c.find_first(x => x > 5), Some(7))
  assert_eq(c.find_first(x => x > 50), None)
  assert_eq(c.find_first_index(x => x == 7), Some(1))
  assert_eq(c.find_first_index(x => x == 8), None)
  assert_eq(c.find_last(x => x > 5), Some(7))
  assert_eq(c.find_last(x => x % 2 == 0), Some(10))
  assert_eq(c.find_last_index(x => x == 7), Some(3))
  assert_eq(c.find_last_index(x => x == 8), None)
  assert_eq(empty.find_last(_ => true), None)
  assert_true(c.every(x => x > 2))
  assert_false(c.every(x => x > 3))
  assert_true(empty.every(_ => false))
  assert_true(c.some(x => x == 3))
  assert_false(c.some(x => x > 10))
  assert_false(empty.some(_ => true))
  let words = @Data.Chunk::from_view(["a", "b", "c"][:])
  assert_eq(words.join(", "), "a, b, c")
  assert_eq(words.join(""), "abc")
  assert_eq(words.take(1).join("-"), "a")
  assert_eq(words.take(0).join("-"), "")
}

///|
test "Chunk set-like operations and Hash" {
  let a = chunk_of([1, 2, 2, 3, 1, 4])
  let b = chunk_of([3, 5, 1, 5])
  let empty : @Data.Chunk[Int32] = @Data.Chunk::empty()
  assert_eq(a.dedupe().to_array(), [1, 2, 3, 4])
  assert_eq(empty.dedupe(), empty)
  assert_eq(a.union(b).to_array(), [1, 2, 3, 4, 5])
  assert_eq(b.union(a).to_array(), [3, 5, 1, 2, 4])
  // Effect: an empty side returns the other unchanged, duplicates included.
  assert_eq(a.union(empty).to_array(), [1, 2, 2, 3, 1, 4])
  assert_eq(empty.union(a).to_array(), [1, 2, 2, 3, 1, 4])
  assert_eq(a.intersection(b).to_array(), [1, 3, 1])
  assert_eq(b.intersection(a).to_array(), [3, 1])
  assert_eq(a.intersection(empty), empty)
  assert_eq(a.difference(b).to_array(), [2, 2, 4])
  assert_eq(b.difference(a).to_array(), [5, 5])
  assert_eq(a.difference(empty), a)
  assert_eq(
    chunk_of([1, 12, 23, 34])
    .difference_with(chunk_of([2, 4]), (x, y) => x % 10 == y)
    .to_array(),
    [1, 23],
  )
  // Hash agrees with Eq regardless of the backing slice.
  let direct = @Data.Chunk::from_view([1, 2, 3][:])
  assert_eq(Hash::hash(chunk_of([1, 2, 3])), Hash::hash(direct))
  assert_true(
    Hash::hash(chunk_of([1, 2, 3])) != Hash::hash(chunk_of([3, 2, 1])),
  )
  let set : Map[@Data.Chunk[Int32], String] = Map([])
  set[direct] = "x"
  assert_eq(set.get(chunk_of([1, 2, 3])), Some("x"))
}

///|
test "property: Chunk slicing ops agree with the Array model" {
  let gen = @Testing.Gen::array_of(@Testing.Gen::int_between(-4, 4), max_len=12).zip(
    @Testing.Gen::int_between(-3, 15),
  )
  chunk_must_pass(
    @Testing.check_result(
      gen,
      case => {
        let (xs, n) = case
        let len = xs.length()
        let c = chunk_of(xs)
        let k = chunk_clamp(n, len)
        if c.take_right(n).to_array() != xs[len - k:].to_owned() {
          return Err("take_right")
        }
        if c.drop_right(n).to_array() != xs[:len - k].to_owned() {
          return Err("drop_right")
        }
        if c.reverse().to_array() != xs.rev() || c.reverse().reverse() != c {
          return Err("reverse")
        }
        let prefix = c.take_while(x => x > 0)
        let rest = c.drop_while(x => x > 0)
        if prefix.concat(rest) != c ||
          !prefix.every(x => x > 0) ||
          rest.head().map(x => x > 0) == Some(true) {
          return Err("take_while/drop_while")
        }
        let (before, from) = c.split_where(x => x == n)
        if before.concat(from) != c ||
          before.contains(n) ||
          (from.is_non_empty() && from.head() != Some(n)) ||
          (from.is_empty() && c.contains(n)) {
          return Err("split_where")
        }
        let parts = c.split(n)
        if parts.flatten() != c ||
          parts.size() > (if n < 1 { 1 } else { n }) ||
          parts.some(p => p.is_empty()) {
          return Err("split")
        }
        if c.tail().map(t => t.to_array()) !=
          (if len == 0 { None } else { Some(xs[1:].to_owned()) }) {
          return Err("tail")
        }
        let removed = xs.copy()
        if n >= 0 && n < len {
          ignore(removed.remove(n))
        }
        if c.remove(n).to_array() != removed {
          return Err("remove")
        }
        let replaced = c.replace(n, 99)
        if n >= 0 && n < len {
          let model = xs.copy()
          model[n] = 99
          if replaced.map(r => r.to_array()) != Some(model) ||
            c.modify(n, x => x + 1).bind(m => m.get(n)) != Some(xs[n] + 1) {
            return Err("replace/modify")
          }
        } else if replaced is Some(_) || c.modify(n, x => x) is Some(_) {
          return Err("replace/modify out of bounds")
        }
        if @Data.Chunk::make_by(n, i => i * 2).size() !=
          (if n < 1 { 1 } else { n }) ||
          (if n >= 1 {
            @Data.Chunk::range(0, n - 1) != @Data.Chunk::make_by(n, i => i)
          } else {
            // Effect: an empty range (start > end) is the single element [start]
            @Data.Chunk::range(0, n - 1).to_array() != [0]
          }) {
          return Err("make_by/range")
        }
        Ok(())
      },
      runs=400,
      seed=21UL,
    ),
  )
}

///|
test "property: Chunk search, fold and sort agree with the Array model" {
  let gen = @Testing.Gen::array_of(@Testing.Gen::int_between(-4, 4), max_len=14).zip(
    @Testing.Gen::int_between(-4, 4),
  )
  chunk_must_pass(
    @Testing.check_result(
      gen,
      case => {
        let (xs, v) = case
        let c = chunk_of(xs)
        let mut first : Int32? = None
        let mut last : Int32? = None
        for i, x in xs {
          if x == v {
            if first is None {
              first = Some(i)
            }
            last = Some(i)
          }
        }
        if c.find_first_index(x => x == v) != first ||
          c.find_last_index(x => x == v) != last ||
          c.contains(v) != (first is Some(_)) ||
          c.some(x => x == v) != (first is Some(_)) ||
          c.every(x => x != v) != (first is None) ||
          c.find_first(x => x == v) != first.map(_ => v) ||
          c.find_last(x => x >= v) != xs.rev().iter().find_first(x => x >= v) {
          return Err("search")
        }
        let sorted = xs.copy()
        sorted.sort()
        if c.sort().to_array() != sorted ||
          c.sort_by((a, b) => b.compare(a)).to_array() != sorted.rev() {
          return Err("sort")
        }
        // Stability: sort (value, index) pairs by |value| only.
        let tagged = c.map_accum(0, (i, x) => (i + 1, (x.abs(), i))).1
        let by_key = tagged.sort_with(p => p.0).to_array()
        for i in 1..<by_key.length() {
          let (k0, i0) = by_key[i - 1]
          let (k1, i1) = by_key[i]
          if k0 > k1 || (k0 == k1 && i0 > i1) {
            return Err("sort_with stability")
          }
        }
        let mut sum = 0
        let digits = StringBuilder()
        for x in xs {
          sum += x
          digits.write_string(x.to_string())
        }
        let texts = c.map(x => x.to_string())
        if c.reduce(0, (acc, x) => acc + x) != sum ||
          c.reduce_right(0, (acc, x) => acc + x) != sum ||
          texts.join("") != digits.to_string() ||
          texts.reduce_right("", (acc, x) => acc + x) !=
          texts.reverse().join("") {
          return Err("reduce/join")
        }
        let (final_state, sums) = c.map_accum(0, (acc, x) => (acc + x, acc + x))
        if final_state != sum ||
          sums.size() != c.size() ||
          (c.is_non_empty() && sums.last() != Some(sum)) {
          return Err("map_accum")
        }
        let collected : Array[Int32] = []
        c.each(x => collected.push(x))
        if collected != xs {
          return Err("each")
        }
        Ok(())
      },
      runs=400,
      seed=22UL,
    ),
  )
}

///|
test "property: Chunk set-like ops and zips agree with the Array model" {
  let ints = @Testing.Gen::array_of(@Testing.Gen::int_between(0, 6), max_len=10)
  chunk_must_pass(
    @Testing.check_result(
      ints.zip(ints),
      case => {
        let (xs, ys) = case
        let a = chunk_of(xs)
        let b = chunk_of(ys)
        if a.dedupe().to_array() != chunk_model_dedupe(xs) {
          return Err("dedupe")
        }
        let both = xs.copy()
        both.append(ys)
        // Effect returns the other side unchanged when one side is empty.
        let union_model = if xs.is_empty() {
          ys
        } else if ys.is_empty() {
          xs
        } else {
          chunk_model_dedupe(both)
        }
        if a.union(b).to_array() != union_model {
          return Err("union")
        }
        if a.intersection(b).to_array() != xs.filter(x => ys.contains(x)) {
          return Err("intersection")
        }
        if a.difference(b).to_array() != xs.filter(x => !ys.contains(x)) ||
          a.difference_with(b, (x, y) => x == y) != a.difference(b) {
          return Err("difference")
        }
        // Every element is in exactly one of intersection / difference.
        if a.intersection(b).size() + a.difference(b).size() != a.size() {
          return Err("partition by membership")
        }
        let m = if xs.length() < ys.length() {
          xs.length()
        } else {
          ys.length()
        }
        let zipped = a.zip(b)
        if zipped.size() != m || zipped.unzip() != (a.take(m), b.take(m)) {
          return Err("zip/unzip")
        }
        if a.zip_with(b, (x, y) => x - y) != zipped.map(p => p.0 - p.1) {
          return Err("zip_with")
        }
        if a.prepend_all(b) != b.append_all(a) ||
          a.append_all(b).to_array() != both {
          return Err("append_all/prepend_all")
        }
        let opts = a.map(x => if x % 2 == 0 { Some(x) } else { None })
        if opts.compact() != a.filter(x => x % 2 == 0) ||
          a.filter_map_while(x => if x % 2 == 0 { Some(x) } else { None }) !=
          a.take_while(x => x % 2 == 0) {
          return Err("compact/filter_map_while")
        }
        let results : @Data.Chunk[Result[Int32, Int32]] = a.map(x => {
          if x % 2 == 0 {
            Ok(x)
          } else {
            Err(x)
          }
        })
        if results.separate() != a.partition(x => x % 2 == 0) {
          return Err("separate")
        }
        if a == b && Hash::hash(a) != Hash::hash(b) {
          return Err("hash")
        }
        Ok(())
      },
      runs=400,
      seed=23UL,
    ),
  )
}
