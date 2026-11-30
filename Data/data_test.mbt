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
  let trie : @Data.Trie[Int32] = @Data.Trie::new()
  assert_true(trie.is_empty())
  assert_eq(trie.size(), 0)
  assert_eq(trie.longest_prefix("/api/v1/users"), None)

  assert_eq(trie.insert("/api", 1), None)
  assert_eq(trie.insert("/api/v1", 2), None)
  assert_eq(trie.insert("/api/v1/users", 3), None)
  assert_eq(trie.insert("/api/v2", 4), None)
  assert_eq(trie.insert("/health", 5), None)
  assert_eq(trie.insert("/api", 10), Some(1))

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

  assert_eq(trie.remove("/api/v1/users"), Some(3))
  assert_eq(trie.remove("/api/v1/users"), None)
  assert_eq(trie.size(), 4)
  assert_false(trie.contains("/api/v1/users"))
  assert_eq(trie.longest_prefix("/api/v1/users/42"), Some(("/api/v1", 2)))
}
