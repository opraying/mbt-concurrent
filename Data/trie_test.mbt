///|
test "Trie: constructors, has/contains, prefix queries, and longest_prefix_of" {
  let empty : @Data.Trie[Int32] = @Data.Trie::empty()
  assert_true(empty.is_empty())
  assert_eq(empty.size(), 0)
  assert_false(empty.has("app"))
  assert_eq(empty.longest_prefix_of("application"), None)

  let t = empty.insert_many(
    [("app", 1), ("apple", 2), ("apply", 3), ("apt", 4), ("banana", 5)][:],
  )
  // Persistence: empty remains untouched.
  assert_true(empty.is_empty())
  assert_eq(t.size(), 5)
  assert_false(t.is_empty())
  assert_true(t.has("app"))
  assert_true(t.contains("apple"))
  assert_false(t.has("ap"))
  assert_eq(t.get("apply"), Some(3))

  // Lexicographical ordering for keys, values, and prefix queries.
  assert_eq(t.keys(), ["app", "apple", "apply", "apt", "banana"])
  assert_eq(t.values(), [1, 2, 3, 4, 5])
  assert_eq(t.keys_with_prefix("app"), ["app", "apple", "apply"])
  assert_eq(t.values_with_prefix("app"), [1, 2, 3])
  assert_eq(t.entries_with_prefix("ap"), [
    ("app", 1),
    ("apple", 2),
    ("apply", 3),
    ("apt", 4),
  ])
  assert_eq(t.entries_with_prefix("zzz"), [])
  assert_eq(t.to_array(), [
    ("app", 1),
    ("apple", 2),
    ("apply", 3),
    ("apt", 4),
    ("banana", 5),
  ])

  // longest_prefix / longest_prefix_of.
  assert_eq(t.longest_prefix_of("applesauce"), Some(("apple", 2)))
  assert_eq(t.longest_prefix_of("application"), Some(("app", 1)))
  assert_eq(t.longest_prefix_of("ap"), None)
  // Root empty-string key acts as fallback longest prefix (without mutating `t`).
  let with_root = t.insert("", 0)
  assert_eq(t.longest_prefix_of("zzz"), None)
  assert_eq(with_root.longest_prefix_of("zzz"), Some(("", 0)))
  assert_eq(with_root.longest_prefix_of("applesauce"), Some(("apple", 2)))

  // from_array and from_iter keep the last value on duplicate keys.
  let from_arr = @Data.Trie::from_array([("k", 1), ("k", 9), ("a", 2)][:])
  assert_eq(from_arr.to_array(), [("a", 2), ("k", 9)])
  let from_it = @Data.Trie::from_iter([("x", 10), ("y", 20), ("x", 30)].iter())
  assert_eq(from_it.to_array(), [("x", 30), ("y", 20)])
}

///|
test "Trie: modify, remove_many, each, reduce, map, filter, filter_map, compact" {
  let base = @Data.Trie::from_array(
    [("a", 1), ("ab", 2), ("abc", 3), ("b", 4)][:],
  )

  // modify updates existing keys and ignores absent keys without mutating `base`.
  let t = base.modify("ab", v => v * 10).modify("missing", v => v + 99)
  assert_eq(base.get("ab"), Some(2))
  assert_eq(t.get("ab"), Some(20))
  assert_eq(t.size(), 4)

  // each & reduce visit in lexicographical key order.
  let visited : Array[String] = []
  t.each((k, v) => visited.push("\{k}=\{v}"))
  assert_eq(visited, ["a=1", "ab=20", "abc=3", "b=4"])
  let total = t.reduce(0, (acc, _k, v) => acc + v)
  assert_eq(total, 28)

  // map, filter, filter_map return fresh tries without mutating the original.
  let mapped = t.map((k, v) => "\{k}:\{v}")
  assert_eq(mapped.to_array(), [
    ("a", "a:1"),
    ("ab", "ab:20"),
    ("abc", "abc:3"),
    ("b", "b:4"),
  ])
  let filtered = t.filter((_k, v) => v >= 3)
  assert_eq(filtered.to_array(), [("ab", 20), ("abc", 3), ("b", 4)])
  assert_eq(t.size(), 4)

  let fm = t.filter_map((k, v) => {
    if v % 2 == 0 {
      Some(k.length() + v)
    } else {
      None
    }
  })
  assert_eq(fm.to_array(), [("ab", 22), ("b", 5)])

  // compact unwraps Some and drops None.
  let opts : @Data.Trie[Int32?] = @Data.Trie::from_array(
    [("keep1", Some(10)), ("drop", None), ("keep2", Some(20))][:],
  )
  let compacted = opts.compact()
  assert_eq(compacted.to_array(), [("keep1", 10), ("keep2", 20)])

  // remove_many removes listed keys and prunes empty branches without mutating `t`.
  let pruned = t.remove_many(["abc", "ab", "nope"][:])
  assert_eq(t.size(), 4)
  assert_eq(pruned.to_array(), [("a", 1), ("b", 4)])
  assert_eq(pruned.size(), 2)
  assert_eq(pruned.keys_with_prefix("ab"), [])
}

///|
test "Trie (property): matches Map model on insert, remove, prefix, and longest_prefix" {
  let key_gen = @Testing.Gen::one_of(
    ["", "a", "ab", "abc", "abd", "b", "ba", "bc", "c"][:],
  )
  let op_gen = @Testing.Gen::zip3(
    @Testing.Gen::bool(),
    key_gen,
    @Testing.Gen::int_between(0, 50),
  )
  let rep = @Testing.check(
    @Testing.Gen::array_of(op_gen, max_len=30),
    ops => {
      let mut trie : @Data.Trie[Int32] = @Data.Trie::new()
      let model : Map[String, Int32] = Map([])
      for op in ops {
        let (is_insert, k, v) = op
        if is_insert {
          let prev_t = trie.get(k)
          let prev_m = model.get(k)
          let next_trie = trie.insert(k, v)
          if trie.get(k) != prev_t {
            return false
          }
          trie = next_trie
          model[k] = v
          if prev_t != prev_m {
            return false
          }
        } else {
          let rem_t = trie.get(k)
          let rem_m = model.get(k)
          let next_trie = trie.remove(k)
          if trie.get(k) != rem_t {
            return false
          }
          trie = next_trie
          model.remove(k)
          if rem_t != rem_m {
            return false
          }
        }
      }
      if trie.size() != model.length() {
        return false
      }
      for k in ["", "a", "ab", "abc", "abd", "b", "ba", "bc", "c", "abcd"] {
        if trie.get(k) != model.get(k) || trie.has(k) != model.contains(k) {
          return false
        }
        // Check longest_prefix_of against model.
        let mut best_k : String? = None
        for mk, _ in model {
          if k.has_prefix(mk) {
            match best_k {
              None => best_k = Some(mk)
              Some(cur) => if mk.length() > cur.length() { best_k = Some(mk) }
            }
          }
        }
        let expected = best_k.map(bk => (bk, model.get(bk).unwrap()))
        if trie.longest_prefix_of(k) != expected {
          return false
        }
      }
      // Check keys_with_prefix("a") agrees with model.
      let model_a : Array[String] = []
      for mk, _ in model {
        if mk.has_prefix("a") {
          model_a.push(mk)
        }
      }
      model_a.sort()
      trie.keys_with_prefix("a") == model_a
    },
    runs=300,
    seed=91UL,
  )
  assert_true(rep.is_passed())
}
