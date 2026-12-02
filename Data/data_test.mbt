///|
test "ByteSize constructors, arithmetic, parsing, and formatting" {
  assert_true(@Data.ByteSize::zero().is_zero())
  assert_eq(@Data.ByteSize::bytes(-5L), @Data.ByteSize::zero())
  assert_eq(@Data.ByteSize::bytes(512L).to_bytes(), 512L)
  assert_eq(@Data.ByteSize::kib(2L).to_bytes(), 2048L)
  assert_eq(@Data.ByteSize::mib(1L).to_bytes(), 1048576L)
  assert_eq(@Data.ByteSize::gib(1L).to_bytes(), 1073741824L)
  assert_eq(@Data.ByteSize::tib(1L).to_bytes(), 1099511627776L)
  assert_eq(@Data.ByteSize::kb(3L).to_bytes(), 3000L)
  assert_eq(@Data.ByteSize::mb(2L).to_bytes(), 2000000L)
  assert_eq(@Data.ByteSize::gb(1L).to_bytes(), 1000000000L)
  assert_eq(@Data.ByteSize::tb(1L).to_bytes(), 1000000000000L)

  let a = @Data.ByteSize::kib(1L)
  let b = @Data.ByteSize::bytes(512L)
  assert_eq(a.add(b).to_bytes(), 1536L)
  assert_eq(a.sub(b).to_bytes(), 512L)
  assert_eq(b.sub(a), @Data.ByteSize::zero())
  assert_eq(a.scale(1.5).to_bytes(), 1536L)
  assert_eq(a.scale(-2.0), @Data.ByteSize::zero())
  assert_eq(a.min(b), b)
  assert_eq(a.max(b), a)
  assert_true(b < a)

  assert_eq(@Data.ByteSize::zero().format(), "0 B")
  assert_eq(b.format(), "512 B")
  assert_eq(a.format(), "1 KiB")
  assert_eq(a.add(b).format(), "1.5 KiB")
  assert_eq("\{a}", "1 KiB")

  assert_eq(@Data.ByteSize::parse("512B"), Some(@Data.ByteSize::bytes(512L)))
  assert_eq(@Data.ByteSize::parse("  10 kb "), Some(@Data.ByteSize::kb(10L)))
  assert_eq(
    @Data.ByteSize::parse("1.5 MiB"),
    Some(@Data.ByteSize::bytes(1572864L)),
  )
  assert_eq(@Data.ByteSize::parse("2GIB"), Some(@Data.ByteSize::gib(2L)))
  assert_eq(@Data.ByteSize::parse("1 tb"), Some(@Data.ByteSize::tb(1L)))
  assert_eq(@Data.ByteSize::parse("3TiB"), Some(@Data.ByteSize::tib(3L)))
  assert_eq(
    @Data.ByteSize::parse("2.5 MB"),
    Some(@Data.ByteSize::bytes(2500000L)),
  )
  assert_eq(@Data.ByteSize::parse(""), None)
  assert_eq(@Data.ByteSize::parse("-5 KB"), None)
  assert_eq(@Data.ByteSize::parse("12 XB"), None)
  assert_eq(@Data.ByteSize::parse("1. MB"), None)
}

///|
test "Combiner and Reducer algebraic combinators" {
  let sum_i = @Data.Combiner::sum_int()
  assert_eq(sum_i.combine(3, 4), 7)
  assert_eq(sum_i.combine_all_non_empty(1, [2, 3, 4][:]), 10)
  assert_eq(@Data.Combiner::sum_int64().combine(10L, 25L), 35L)
  assert_eq(@Data.Combiner::sum_double().combine(1.5, 2.25), 3.75)
  assert_eq(@Data.Combiner::min().combine_all_non_empty(5, [3, 9, 2, 7][:]), 2)
  assert_eq(@Data.Combiner::max().combine_all_non_empty(5, [3, 9, 2, 7][:]), 9)
  assert_eq(
    @Data.Combiner::concat_string().combine_all_non_empty("a", ["b", "c"][:]),
    "abc",
  )
  assert_eq(@Data.Combiner::concat_array().combine([1, 2], [3, 4]), [1, 2, 3, 4])
  assert_eq(@Data.Combiner::first().combine("x", "y"), "x")
  assert_eq(@Data.Combiner::last().combine("x", "y"), "y")

  let r_int = @Data.Reducer::sum_int()
  assert_eq(r_int.initial(), 0)
  assert_eq(r_int.combine(2, 5), 7)
  assert_eq(r_int.combine_all([][:]), 0)
  assert_eq(r_int.combine_all([1, 2, 3, 4][:]), 10)
  assert_eq(@Data.Reducer::sum_int64().combine_all([10L, 20L][:]), 30L)
  assert_eq(@Data.Reducer::sum_double().combine_all([0.5, 1.5][:]), 2.0)
  assert_eq(
    @Data.Reducer::concat_string().combine_all(["hi", "-", "there"][:]),
    "hi-there",
  )
  let r_prod = @Data.Reducer::from_combiner(
    1,
    @Data.Combiner::make((a, b) => a * b),
  )
  assert_eq(r_prod.combine_all([2, 3, 4][:]), 24)
}

///|
test "HashRing deterministic lookup, get_n distinctness, weighting, and removal" {
  let ring : @Data.HashRing[String] = @Data.HashRing::make(replicas=32)
  assert_true(ring.is_empty())
  assert_eq(ring.get("key-1"), None)
  assert_eq(ring.get_n("key-1", 3), [])

  ring.add("node-a", label="node-a")
  ring.add("node-b", label="node-b")
  ring.add_weighted("node-c", label="node-c", weight=2)

  assert_false(ring.is_empty())
  assert_eq(ring.node_count(), 3)
  assert_eq(ring.ring_size(), 32 + 32 + 64)
  assert_true(ring.contains("node-a"))
  assert_false(ring.contains("node-z"))
  assert_eq(ring.nodes(), ["node-a", "node-b", "node-c"])

  // Determinism check
  let first_hit = ring.get("session-42")
  assert_true(first_hit is Some(_))
  assert_eq(ring.get("session-42"), first_hit)

  // get_n returns distinct physical nodes up to node_count
  let replicas = ring.get_n("session-42", 3)
  assert_eq(replicas.length(), 3)
  assert_true(replicas[0] != replicas[1])
  assert_true(replicas[1] != replicas[2])
  assert_true(replicas[0] != replicas[2])
  assert_eq(ring.get_n("session-42", 10).length(), 3)

  // Removal consistency: keys not mapped to removed node remain stable
  let before_map : Array[(String, String)] = []
  for i in 0..<20 {
    let k = "user-\{i}"
    match ring.get(k) {
      Some(n) => before_map.push((k, n))
      None => ()
    }
  }
  assert_true(ring.remove("node-b"))
  assert_false(ring.remove("node-b"))
  assert_eq(ring.node_count(), 2)
  assert_eq(ring.ring_size(), 32 + 64)
  for pair in before_map {
    let (k, old_node) = pair
    if old_node != "node-b" {
      assert_eq(ring.get(k), Some(old_node))
    } else {
      assert_true(ring.get(k) != Some("node-b"))
    }
  }
}

///|
test "Graph directed/undirected traversals, topo_sort, cycle detection, and Dijkstra" {
  let g : @Data.Graph[String, Double] = @Data.Graph::directed()
  g.add_edge("a", "b", 1.0)
  g.add_edge("a", "c", 4.0)
  g.add_edge("b", "c", 2.0)
  g.add_edge("b", "d", 6.0)
  g.add_edge("c", "d", 1.0)

  assert_eq(g.node_count(), 4)
  assert_eq(g.edge_count(), 5)
  assert_true(g.has_node("a"))
  assert_true(g.has_edge("b", "c"))
  assert_false(g.has_edge("c", "b"))
  assert_eq(g.in_degree("c"), 2)
  assert_eq(g.out_degree("a"), 2)
  assert_eq(g.neighbors("c"), [("d", 1.0)])
  assert_eq(g.bfs("a"), ["a", "b", "c", "d"])
  assert_eq(g.dfs("a"), ["a", "b", "c", "d"])
  assert_false(g.has_cycle())
  assert_eq(g.topo_sort(), Ok(["a", "b", "c", "d"]))
  assert_eq(g.dijkstra("a", "d", w => w), Some((4.0, ["a", "b", "c", "d"])))
  assert_eq(g.dijkstra("d", "a", w => w), None)

  // Introduce cycle c -> a
  g.add_edge("d", "b", 1.0)
  assert_true(g.has_cycle())
  match g.topo_sort() {
    Ok(_) => assert_true(false)
    Err(rem) => assert_eq(rem, ["b", "c", "d"])
  }

  // Undirected graph cycle check
  let ug : @Data.Graph[Int32, Int32] = @Data.Graph::undirected()
  ug.add_edge(1, 2, 1)
  ug.add_edge(2, 3, 1)
  assert_false(ug.has_cycle())
  assert_true(ug.has_edge(3, 2))
  ug.add_edge(3, 1, 1)
  assert_true(ug.has_cycle())
}

///|
test "Trie insert, get, remove pruning, longest_prefix, and prefix scans" {
  let empty : @Data.Trie[Int32] = @Data.Trie::new()
  assert_true(empty.is_empty())
  assert_eq(empty.size(), 0)
  assert_eq(empty.longest_prefix("/api/v1/users"), None)

  let trie = empty
    .insert("/api", 1)
    .insert("/api/v1", 2)
    .insert("/api/v1/users", 3)
    .insert("/api/v2", 4)
    .insert("/health", 5)
    .insert("/api", 10)

  assert_true(empty.is_empty())
  assert_eq(trie.size(), 5)
  assert_true(trie.contains("/api/v1"))
  assert_eq(trie.get("/api"), Some(10))
  assert_eq(trie.get("/missing"), None)
  assert_eq(trie.longest_prefix("/api/v1/users/42"), Some(("/api/v1/users", 3)))
  assert_eq(trie.longest_prefix("/api/v1/orders"), Some(("/api/v1", 2)))
  assert_eq(trie.longest_prefix("/other"), None)

  assert_eq(trie.keys_with_prefix("/api/v"), [
    "/api/v1", "/api/v1/users", "/api/v2",
  ])
  assert_eq(trie.entries_with_prefix("/api/v1"), [
    ("/api/v1", 2),
    ("/api/v1/users", 3),
  ])
  assert_eq(trie.to_array().length(), 5)

  let after_remove = trie.remove("/api/v1/users")
  assert_eq(trie.size(), 5)
  assert_true(trie.contains("/api/v1/users"))
  assert_eq(after_remove.remove("/api/v1/users"), after_remove)
  assert_eq(after_remove.size(), 4)
  assert_false(after_remove.contains("/api/v1/users"))
  assert_eq(
    after_remove.longest_prefix("/api/v1/users/42"),
    Some(("/api/v1", 2)),
  )
}

///|
test "Chunk immutability, O(1) slicing, transformations, and traits" {
  let empty : @Data.Chunk[Int32] = @Data.Chunk::empty()
  assert_true(empty.is_empty())
  assert_eq(empty.len(), 0)
  assert_eq(empty.head(), None)
  assert_eq(empty.last(), None)
  assert_eq(empty.get(0), None)
  assert_eq(empty[0], None)
  assert_eq(empty.to_array(), [])

  let one = @Data.Chunk::singleton(42)
  let one_alias = @Data.Chunk::of(42)
  assert_eq(one, one_alias)
  assert_eq(one.len(), 1)
  assert_eq(one.head(), Some(42))
  assert_eq(one.last(), Some(42))
  assert_eq(one[0], Some(42))
  assert_eq(one[-1], None)
  assert_eq(one[1], None)

  // from_view copies so mutating source array never affects Chunk
  let src = [1, 2, 3, 4, 5]
  let c = @Data.Chunk::from_view(src[:])
  src[0] = 999
  assert_eq(c[0], Some(1))
  assert_eq(c.to_array(), [1, 2, 3, 4, 5])

  // from_iter & iter roundtrip
  let c_iter = @Data.Chunk::from_iter(c.iter())
  assert_eq(c_iter, c)

  // Copy-on-write append, prepend, concat never mutate original
  let c_app1 = c.append(6)
  let c_app2 = c.append(99)
  assert_eq(c.to_array(), [1, 2, 3, 4, 5])
  assert_eq(c_app1.to_array(), [1, 2, 3, 4, 5, 6])
  assert_eq(c_app2.to_array(), [1, 2, 3, 4, 5, 99])
  let c_pre = c.prepend(0)
  assert_eq(c_pre.to_array(), [0, 1, 2, 3, 4, 5])
  assert_eq(c.to_array(), [1, 2, 3, 4, 5])
  let c_cat = c.concat(@Data.Chunk::from_view([6, 7][:]))
  assert_eq(c_cat.to_array(), [1, 2, 3, 4, 5, 6, 7])
  assert_eq(empty.concat(c), c)
  assert_eq(c.concat(empty), c)

  // take, drop, slice, split_at and logical Eq across different offsets
  let mid = c.slice(1, 4)
  assert_eq(mid, @Data.Chunk::from_view([2, 3, 4][:]))
  assert_eq(mid.head(), Some(2))
  assert_eq(mid.last(), Some(4))
  assert_eq(mid.take(2), @Data.Chunk::from_view([2, 3][:]))
  assert_eq(mid.drop(1), @Data.Chunk::from_view([3, 4][:]))
  assert_eq(mid.take(-5), @Data.Chunk::empty())
  assert_eq(mid.drop(10), @Data.Chunk::empty())
  assert_eq(mid.slice(3, 1), @Data.Chunk::empty())
  let (left, right) = c.split_at(2)
  assert_eq(left.to_array(), [1, 2])
  assert_eq(right.to_array(), [3, 4, 5])

  // map, flat_map, filter, filter_map, fold
  assert_eq(mid.map(x => x * 10).to_array(), [20, 30, 40])
  assert_eq(mid.flat_map(x => @Data.Chunk::from_view([x, -x][:])).to_array(), [
    2, -2, 3, -3, 4, -4,
  ])
  assert_eq(c.filter(x => x % 2 == 0).to_array(), [2, 4])
  assert_eq(
    c.filter_map(x => if x % 2 == 1 { Some(x * 2) } else { None }).to_array(),
    [2, 6, 10],
  )
  assert_eq(c.fold(0, (acc, x) => acc + x), 15)

  // dedupe_adjacent, partition, chunks_of
  let dup = @Data.Chunk::from_view([1, 1, 2, 2, 2, 3, 1, 1][:])
  assert_eq(dup.dedupe_adjacent().to_array(), [1, 2, 3, 1])
  let (evens, odds) = c.partition(x => x % 2 == 0)
  assert_eq(evens.to_array(), [2, 4])
  assert_eq(odds.to_array(), [1, 3, 5])
  let grouped = c.chunks_of(2)
  assert_eq(grouped.len(), 3)
  assert_eq(grouped[0], Some(@Data.Chunk::from_view([1, 2][:])))
  assert_eq(grouped[1], Some(@Data.Chunk::from_view([3, 4][:])))
  assert_eq(grouped[2], Some(@Data.Chunk::from_view([5][:])))
  assert_eq(c.chunks_of(0).len(), 0)

  // Show & Debug
  assert_eq("\{mid}", "Chunk(2, 3, 4)")
}

///|
test "Differ update, zip, map_diff, set_diff, and array_diff" {
  // update differ
  let du : @Data.Differ[Int32, Int32?] = @Data.Differ::update()
  assert_eq(du.empty_patch(), None)
  assert_eq(du.diff(5, 5), None)
  assert_eq(du.diff(5, 9), Some(9))
  assert_eq(du.combine(Some(7), None), Some(7))
  assert_eq(du.combine(Some(7), Some(11)), Some(11))
  assert_eq(du.patch(None, 5), 5)
  assert_eq(du.patch(Some(11), 5), 11)

  // zip differ
  let dz = du.zip(@Data.Differ::update())
  let p_zip = dz.diff((1, "a"), (1, "b"))
  assert_eq(p_zip, (None, Some("b")))
  assert_eq(dz.patch(p_zip, (1, "a")), (1, "b"))
  let p_zip2 = dz.combine(p_zip, (Some(2), None))
  assert_eq(dz.patch(p_zip2, (1, "a")), (2, "b"))

  // map_diff (non-mutating)
  let dm : @Data.Differ[Map[String, Int32], @Data.MapPatch[String, Int32]] = @Data.Differ::map_diff()
  let m1 : Map[String, Int32] = Map([("a", 1), ("b", 2)])
  let m2 : Map[String, Int32] = Map([("a", 1), ("b", 20), ("c", 3)])
  let mp = dm.diff(m1, m2)
  let m_patched = dm.patch(mp, m1)
  assert_eq(m1.get("b"), Some(2))
  assert_eq(m1.get("c"), None)
  assert_eq(m_patched.get("a"), Some(1))
  assert_eq(m_patched.get("b"), Some(20))
  assert_eq(m_patched.get("c"), Some(3))
  let mp_rm = dm.combine(mp, @Data.MapPatch::Remove("a"))
  let m_patched2 = dm.patch(mp_rm, m1)
  assert_eq(m_patched2.get("a"), None)
  assert_eq(m_patched2.get("b"), Some(20))
  assert_eq(m_patched2.get("c"), Some(3))
  assert_eq(dm.diff(m1, m1), @Data.MapPatch::Empty)
  assert_eq("\{dm.empty_patch()}", "Empty")

  // set_diff (including Remove then re-Add without duplicates)
  let ds : @Data.Differ[Array[String], @Data.SetPatch[String]] = @Data.Differ::set_diff()
  let s1 = ["a", "b", "c"]
  let s2 = ["b", "c", "d"]
  let sp = ds.diff(s1, s2)
  assert_eq(ds.patch(sp, s1), ["b", "c", "d"])
  assert_eq(s1, ["a", "b", "c"])
  let sp_readd = ds.combine(
    @Data.SetPatch::Remove("b"),
    @Data.SetPatch::Add("b"),
  )
  assert_eq(ds.patch(sp_readd, s1), ["a", "c", "b"])
  assert_eq(ds.diff(s1, s1), @Data.SetPatch::Empty)
  assert_eq("\{ds.empty_patch()}", "Empty")

  // array_diff (Empty, Append, Replace, combine)
  let da : @Data.Differ[Array[Int32], @Data.ArrayPatch[Int32]] = @Data.Differ::array_diff()
  assert_eq(da.diff([1, 2], [1, 2]), @Data.ArrayPatch::Empty)
  assert_eq(da.diff([1, 2], [1, 2, 3, 4]), @Data.ArrayPatch::Append([3, 4]))
  assert_eq(da.diff([1, 2], [1, 9]), @Data.ArrayPatch::Replace([1, 9]))
  let ap1 = da.diff([1, 2], [1, 2, 3])
  let ap2 = da.diff([1, 2, 3], [1, 2, 3, 4, 5])
  let ap_comb = da.combine(ap1, ap2)
  assert_eq(ap_comb, @Data.ArrayPatch::Append([3, 4, 5]))
  assert_eq(da.patch(ap_comb, [1, 2]), [1, 2, 3, 4, 5])
  let ap_rep_app = da.combine(
    @Data.ArrayPatch::Replace([9]),
    @Data.ArrayPatch::Append([8, 7]),
  )
  assert_eq(da.patch(ap_rep_app, [1, 2]), [9, 8, 7])
  assert_eq("\{da.empty_patch()}", "Empty")
}

///|
test "SemVer 2.0.0 parsing, ordering, prerelease, build_meta, and bumps" {
  let v1 = @Data.SemVer::parse("v1.2.3-alpha.1+build.42").unwrap()
  assert_eq(v1.major(), 1)
  assert_eq(v1.minor(), 2)
  assert_eq(v1.patch(), 3)
  assert_eq(v1.prerelease(), ["alpha", "1"])
  assert_eq(v1.build_meta(), ["build", "42"])
  assert_true(v1.is_prerelease())
  assert_eq(v1.format(), "1.2.3-alpha.1+build.42")
  assert_eq(v1.to_string(), "1.2.3-alpha.1+build.42")
  assert_eq("\{v1}", "1.2.3-alpha.1+build.42")

  assert_eq(v1.bump_patch(), @Data.SemVer::make(1, 2, 3))
  assert_eq(v1.bump_patch().bump_patch(), @Data.SemVer::make(1, 2, 4))
  assert_eq(v1.bump_minor(), @Data.SemVer::make(1, 3, 0))
  assert_eq(v1.bump_major(), @Data.SemVer::make(2, 0, 0))

  // SemVer 2.0.0 canonical precedence chain:
  // 1.0.0-alpha < 1.0.0-alpha.1 < 1.0.0-alpha.beta < 1.0.0-beta < 1.0.0-beta.2 < 1.0.0-beta.11 < 1.0.0-rc.1 < 1.0.0
  let chain = [
    "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
    "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0",
  ]
  let mut i = 0
  while i + 1 < chain.length() {
    let a = @Data.SemVer::parse(chain[i]).unwrap()
    let b = @Data.SemVer::parse(chain[i + 1]).unwrap()
    assert_true(a < b)
    assert_true(b > a)
    i += 1
  }

  // Build metadata is ignored in precedence Compare
  let bm1 = @Data.SemVer::parse("1.0.0+001").unwrap()
  let bm2 = @Data.SemVer::parse("1.0.0+20130313144700").unwrap()
  assert_eq(bm1.compare(bm2), 0)
  assert_true(bm1 != bm2)

  // Reject invalid tokens
  assert_eq(@Data.SemVer::parse(""), None)
  assert_eq(@Data.SemVer::parse("1.2"), None)
  assert_eq(@Data.SemVer::parse("1.2.3.4"), None)
  assert_eq(@Data.SemVer::parse("-1.2.3"), None)
  assert_eq(@Data.SemVer::parse("01.2.3"), None)
  assert_eq(@Data.SemVer::parse("1.2.3-"), None)
  assert_eq(@Data.SemVer::parse("1.2.3-01"), None)
  assert_eq(@Data.SemVer::parse("1.2.3-alpha..1"), None)
  assert_eq(@Data.SemVer::parse("1.2.3+"), None)
  assert_eq(@Data.SemVer::parse("1.2.3+bad$meta"), None)
}

///|
test "SemVerRange caret, tilde, comparators, AND/OR unions, and formatting" {
  let v123 = @Data.SemVer::make(1, 2, 3)
  let v129 = @Data.SemVer::make(1, 2, 9)
  let v130 = @Data.SemVer::make(1, 3, 0)
  let v200 = @Data.SemVer::make(2, 0, 0)
  let v200_pre = @Data.SemVer::parse("2.0.0-alpha.1").unwrap()
  let v023 = @Data.SemVer::make(0, 2, 3)
  let v029 = @Data.SemVer::make(0, 2, 9)
  let v030 = @Data.SemVer::make(0, 3, 0)
  let v003 = @Data.SemVer::make(0, 0, 3)
  let v004 = @Data.SemVer::make(0, 0, 4)

  // any & exact
  assert_true(@Data.SemVerRange::any().matches(v123))
  // node-semver pre-release rule: `*` matches no pre-release unless asked to
  assert_false(@Data.SemVerRange::any().matches(v200_pre))
  assert_true(
    @Data.SemVerRange::any().matches(v200_pre, include_prerelease=true),
  )
  let ex = @Data.SemVerRange::exact(v123)
  assert_true(ex.matches(v123))
  assert_true(ex.matches(@Data.SemVer::parse("1.2.3+meta").unwrap()))
  assert_false(ex.matches(v129))

  // caret (^1.2.3, ^0.2.3, ^0.0.3)
  let r_c1 = @Data.SemVerRange::caret(v123)
  assert_true(r_c1.matches(v123))
  assert_true(r_c1.matches(v130))
  assert_false(r_c1.matches(v200))
  assert_false(r_c1.matches(v200_pre))
  let r_c02 = @Data.SemVerRange::caret(v023)
  assert_true(r_c02.matches(v023))
  assert_true(r_c02.matches(v029))
  assert_false(r_c02.matches(v030))
  let r_c003 = @Data.SemVerRange::caret(v003)
  assert_true(r_c003.matches(v003))
  assert_false(r_c003.matches(v004))

  // tilde (~1.2.3)
  let r_t1 = @Data.SemVerRange::tilde(v123)
  assert_true(r_t1.matches(v123))
  assert_true(r_t1.matches(v129))
  assert_false(r_t1.matches(v130))

  // parse AND + OR unions
  let r_and = @Data.SemVerRange::parse(">=1.2.3 <2.0.0").unwrap()
  assert_true(r_and.matches(v123))
  assert_true(r_and.matches(v130))
  assert_false(r_and.matches(v200))
  assert_eq(r_and.format(), ">=1.2.3 <2.0.0")
  assert_eq(r_and.to_string(), ">=1.2.3 <2.0.0")

  let r_or = @Data.SemVerRange::parse("^1.2.3 || >=3.0.0 <=3.5.0").unwrap()
  assert_true(r_or.matches(v130))
  assert_false(r_or.matches(v200))
  assert_true(r_or.matches(@Data.SemVer::make(3, 2, 0)))
  assert_false(r_or.matches(@Data.SemVer::make(3, 6, 0)))
  assert_eq(@Data.SemVerRange::parse(r_or.format()), Some(r_or))

  let r_star = @Data.SemVerRange::parse("*").unwrap()
  assert_eq(r_star, @Data.SemVerRange::any())
  // An empty range reads as `*`, as in Effect.
  assert_eq(@Data.SemVerRange::parse(""), Some(@Data.SemVerRange::any()))
  assert_eq(@Data.SemVerRange::parse("^1.0.0 || "), None)
  assert_eq(@Data.SemVerRange::parse(">="), None)
}

///|
test "Graph reverse, find_cycle, and strongly_connected_components" {
  // Acyclic graph: reverse & find_cycle -> None & singleton SCCs
  let dag : @Data.Graph[String, Int32] = @Data.Graph::directed()
  dag.add_edge("a", "b", 1)
  dag.add_edge("b", "c", 2)
  dag.add_node("isolated")
  assert_eq(dag.find_cycle(), None)

  let rev = dag.reverse()
  assert_eq(rev.nodes(), ["a", "b", "c", "isolated"])
  assert_eq(rev.edge_count(), 2)
  assert_true(rev.has_edge("b", "a"))
  assert_true(rev.has_edge("c", "b"))
  assert_false(rev.has_edge("a", "b"))
  assert_eq(rev.neighbors("b"), [("a", 1)])
  assert_eq(dag.strongly_connected_components().length(), 4)

  // Directed graph with multiple SCCs: {a,b,c}, {d,e}, {f}
  let g : @Data.Graph[String, Int32] = @Data.Graph::directed()
  g.add_edge("a", "b", 1)
  g.add_edge("b", "c", 1)
  g.add_edge("c", "a", 1)
  g.add_edge("b", "d", 1)
  g.add_edge("d", "e", 1)
  g.add_edge("e", "d", 1)
  g.add_edge("e", "f", 1)

  match g.find_cycle() {
    None => assert_true(false)
    Some(cycle) => {
      assert_true(cycle.length() >= 2)
      assert_eq(cycle[0], cycle[cycle.length() - 1])
      let mut i = 0
      while i + 1 < cycle.length() {
        assert_true(g.has_edge(cycle[i], cycle[i + 1]))
        i += 1
      }
    }
  }

  let sccs = g.strongly_connected_components()
  assert_eq(sccs.length(), 3)
  let sizes : Array[Int32] = []
  for comp in sccs {
    sizes.push(comp.length())
  }
  sizes.sort()
  assert_eq(sizes, [1, 2, 3])

  // Self-loop cycle
  let sl : @Data.Graph[Int32, Unit] = @Data.Graph::directed()
  sl.add_edge(7, 7, ())
  assert_eq(sl.find_cycle(), Some([7, 7]))

  // Undirected reverse and find_cycle
  let ug : @Data.Graph[Int32, Int32] = @Data.Graph::undirected()
  ug.add_edge(1, 2, 10)
  ug.add_edge(2, 3, 20)
  assert_eq(ug.find_cycle(), None)
  let ug_rev = ug.reverse()
  assert_eq(ug_rev.edge_count(), 2)
  assert_true(ug_rev.has_edge(2, 1))
  ug.add_edge(3, 1, 30)
  match ug.find_cycle() {
    None => assert_true(false)
    Some(cycle) => {
      assert_eq(cycle.length(), 4)
      assert_eq(cycle[0], cycle[cycle.length() - 1])
    }
  }
}
