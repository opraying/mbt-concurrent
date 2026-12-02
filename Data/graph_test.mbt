///|
fn[N, E] graph_test_tuples(
  edges : Array[@Data.GraphEdge[N, E]],
) -> Array[(N, N, E)] {
  edges.map(e => (e.source, e.target, e.data))
}

///|
fn[A] graph_test_error(f : () -> A raise @Data.GraphError) -> @Data.GraphError? {
  try {
    ignore(f())
    None
  } catch {
    e => Some(e)
  }
}

///|
fn graph_test_diamond() -> @Data.Graph[String, Double] {
  let g : @Data.Graph[String, Double] = @Data.Graph::directed()
  g.add_edge("a", "b", 1.0)
  g.add_edge("a", "c", 4.0)
  g.add_edge("b", "c", 2.0)
  g.add_edge("b", "d", 6.0)
  g.add_edge("c", "d", 1.0)
  g
}

///|
test "Graph directed node and edge queries" {
  let g = graph_test_diamond()
  g.add_edge("a", "b", 9.0) // parallel edge
  g.add_node("z")
  assert_true(g.is_directed())
  assert_eq(g.edge_count(), 6)
  assert_eq(graph_test_tuples(g.edges()), [
    ("a", "b", 1.0),
    ("a", "c", 4.0),
    ("b", "c", 2.0),
    ("b", "d", 6.0),
    ("c", "d", 1.0),
    ("a", "b", 9.0),
  ])
  assert_eq(g.successors("a"), ["b", "c"])
  assert_eq(g.predecessors("d"), ["b", "c"])
  assert_eq(g.predecessors("a"), [])
  assert_eq(g.neighbors_directed("b", Outgoing), ["c", "d"])
  assert_eq(g.neighbors_directed("b", Incoming), ["a"])
  assert_eq(g.neighbors_directed("b", Undirected), ["c", "d", "a"])
  assert_eq(g.successors("missing"), [])
  assert_eq(g.in_degree("b"), 2)
  assert_eq(g.out_degree("b"), 2)
  assert_eq(g.degree("b"), 4)
  assert_eq(g.degree("z"), 0)
  assert_eq(g.degree("missing"), 0)
  assert_eq(graph_test_tuples(g.outgoing_edges("b")), [
    ("b", "c", 2.0),
    ("b", "d", 6.0),
  ])
  assert_eq(graph_test_tuples(g.incoming_edges("c")), [
    ("a", "c", 4.0),
    ("b", "c", 2.0),
  ])
  assert_eq(graph_test_tuples(g.incident_edges("c")), [
    ("a", "c", 4.0),
    ("b", "c", 2.0),
    ("c", "d", 1.0),
  ])
  assert_eq(graph_test_tuples(g.edges_between("a", "b")), [
    ("a", "b", 1.0),
    ("a", "b", 9.0),
  ])
  assert_eq(g.edges_between("b", "a").length(), 0)
  assert_eq(g.get_edge("a", "b"), Some(1.0))
  assert_eq(g.get_edge("b", "a"), None)
  assert_eq(g.get_edge("missing", "a"), None)
  assert_eq(g.find_node(n => n > "b"), Some("c"))
  assert_eq(g.find_node(n => n == "q"), None)
  assert_eq(g.find_nodes(n => n != "a" && n != "z"), ["b", "c", "d"])
  assert_eq(
    g.find_edge(e => e.data > 3.0).map(e => (e.source, e.target)),
    Some(("a", "c")),
  )
  assert_true(g.find_edge(e => e.data > 100.0) is None)
  assert_eq(graph_test_tuples(g.find_edges(e => e.target == "d")), [
    ("b", "d", 6.0),
    ("c", "d", 1.0),
  ])
  assert_eq(g.externals(), ["d", "z"])
  assert_eq(g.externals(direction=Incoming), ["a", "z"])
  assert_eq(g.externals(direction=Undirected), ["z"])
  // A self-loop is incident once and counts in both degrees.
  g.add_edge("z", "z", 0.0)
  assert_eq(g.incident_edges("z").length(), 1)
  assert_eq(g.degree("z"), 2)
  assert_eq(g.externals(direction=Undirected), [])
}

///|
test "Graph undirected node and edge queries" {
  let g : @Data.Graph[Int32, String] = @Data.Graph::undirected()
  g.add_edge(1, 2, "x")
  g.add_edge(3, 2, "y")
  g.add_edge(1, 2, "z")
  assert_false(g.is_directed())
  assert_eq(g.edge_count(), 3)
  assert_eq(g.degree(2), 3)
  assert_eq(g.in_degree(2), 3)
  assert_eq(g.successors(2), [1, 3])
  assert_eq(g.predecessors(2), [1, 3])
  assert_eq(g.neighbors_directed(1, Undirected), [2])
  // edges keep their insertion orientation; per-node views are re-oriented.
  assert_eq(graph_test_tuples(g.edges()), [
    (1, 2, "x"),
    (3, 2, "y"),
    (1, 2, "z"),
  ])
  assert_eq(graph_test_tuples(g.outgoing_edges(2)), [
    (2, 1, "x"),
    (2, 3, "y"),
    (2, 1, "z"),
  ])
  assert_eq(graph_test_tuples(g.incoming_edges(2)), [
    (1, 2, "x"),
    (3, 2, "y"),
    (1, 2, "z"),
  ])
  assert_eq(graph_test_tuples(g.incident_edges(3)), [(3, 2, "y")])
  assert_eq(graph_test_tuples(g.edges_between(2, 1)), [(2, 1, "x"), (2, 1, "z")])
  assert_eq(g.get_edge(2, 3), Some("y"))
  assert_eq(g.externals(), [])
}

///|
test "Graph remove_node, remove_nodes, remove_edge and remove_edges" {
  let g = graph_test_diamond()
  assert_false(g.remove_node("missing"))
  assert_true(g.remove_node("c"))
  assert_eq(g.nodes(), ["a", "b", "d"])
  assert_eq(graph_test_tuples(g.edges()), [("a", "b", 1.0), ("b", "d", 6.0)])
  assert_eq(g.in_degree("d"), 1)
  assert_eq(g.out_degree("a"), 1)
  assert_false(g.has_node("c"))
  assert_eq(g.neighbors("b"), [("d", 6.0)])
  assert_eq(g.dijkstra("a", "d", w => w), Some((7.0, ["a", "b", "d"])))

  let h = graph_test_diamond()
  h.remove_nodes(["a", "d", "missing"])
  assert_eq(h.nodes(), ["b", "c"])
  assert_eq(graph_test_tuples(h.edges()), [("b", "c", 2.0)])
  h.remove_nodes([])
  assert_eq(h.node_count(), 2)

  let k = graph_test_diamond()
  k.add_edge("a", "b", 9.0)
  assert_false(k.remove_edge("b", "a"))
  assert_true(k.remove_edge("a", "b")) // removes both parallel edges
  assert_eq(k.edge_count(), 4)
  assert_false(k.has_edge("a", "b"))
  assert_true(k.has_node("b"))
  assert_eq(k.in_degree("b"), 0)
  k.remove_edges([("b", "c"), ("c", "d"), ("x", "y")])
  assert_eq(graph_test_tuples(k.edges()), [("a", "c", 4.0), ("b", "d", 6.0)])
  k.remove_edges([("x", "y")])
  assert_eq(k.edge_count(), 2)

  // Undirected edges are removed in either orientation.
  let u : @Data.Graph[Int32, Int32] = @Data.Graph::undirected()
  u.add_edge(1, 2, 10)
  u.add_edge(2, 3, 20)
  assert_true(u.remove_edge(2, 1))
  assert_false(u.has_edge(1, 2))
  assert_false(u.has_edge(2, 1))
  assert_eq(u.degree(2), 1)
  assert_eq(u.nodes(), [1, 2, 3])
}

///|
test "Graph update, map, filter and filter_map mutate in place" {
  let g = graph_test_diamond()
  g.update_node("b", n => n + "!")
  assert_eq(g.nodes(), ["a", "b!", "c", "d"])
  assert_true(g.has_edge("a", "b!"))
  assert_true(g.has_edge("b!", "d"))
  assert_false(g.has_node("b"))
  g.update_node("missing", n => n + "?")
  assert_eq(g.node_count(), 4)
  // Updating a node to an existing value merges the two nodes.
  g.update_node("b!", _n => "c")
  assert_eq(g.nodes(), ["a", "c", "d"])
  assert_eq(graph_test_tuples(g.edges()), [
    ("a", "c", 1.0),
    ("a", "c", 4.0),
    ("c", "c", 2.0),
    ("c", "d", 6.0),
    ("c", "d", 1.0),
  ])

  let h = graph_test_diamond()
  h.add_edge("a", "b", 9.0)
  h.update_edge("a", "b", w => w * 10.0)
  assert_eq(graph_test_tuples(h.edges_between("a", "b")), [
    ("a", "b", 10.0),
    ("a", "b", 90.0),
  ])
  h.update_edge("d", "a", w => w * 10.0)
  assert_eq(h.edge_count(), 6)
  h.map_edges(w => w + 0.5)
  assert_eq(h.get_edge("c", "d"), Some(1.5))
  assert_eq(h.neighbors("c"), [("d", 1.5)])
  h.map_nodes(n => n.to_upper())
  assert_eq(h.nodes(), ["A", "B", "C", "D"])
  assert_eq(h.get_edge("C", "D"), Some(1.5))
  h.filter_edges(w => w < 5.0)
  assert_eq(graph_test_tuples(h.edges()), [
    ("A", "C", 4.5),
    ("B", "C", 2.5),
    ("C", "D", 1.5),
  ])
  assert_eq(h.node_count(), 4)
  h.filter_map_edges(w => if w > 2.0 { Some(w * 2.0) } else { None })
  assert_eq(graph_test_tuples(h.edges()), [("A", "C", 9.0), ("B", "C", 5.0)])
  h.filter_nodes(n => n != "A")
  assert_eq(h.nodes(), ["B", "C", "D"])
  assert_eq(graph_test_tuples(h.edges()), [("B", "C", 5.0)])
  h.filter_map_nodes(n => if n == "D" { None } else { Some(n + n) })
  assert_eq(h.nodes(), ["BB", "CC"])
  assert_eq(graph_test_tuples(h.edges()), [("BB", "CC", 5.0)])
  assert_eq(h.in_degree("CC"), 1)
}

///|
test "Graph copy is independent and reverse flips directed edges" {
  let g = graph_test_diamond()
  let c = g.copy()
  c.add_edge("d", "a", 0.0)
  ignore(c.remove_node("b"))
  assert_eq(g.edge_count(), 5)
  assert_eq(g.nodes(), ["a", "b", "c", "d"])
  assert_eq(c.nodes(), ["a", "c", "d"])
  let r = g.reverse()
  assert_true(r.is_directed())
  assert_eq(r.nodes(), g.nodes())
  assert_eq(r.successors("d"), ["b", "c"])
  assert_eq(r.predecessors("a"), ["b", "c"])
  assert_eq(r.in_degree("a"), 2)
  assert_eq(r.reverse().successors("a"), ["b", "c"])
}

///|
test "Graph bfs and dfs honour direction, radius and extra start nodes" {
  //  1 -> 2 -> 4 -> 6
  //  1 -> 3 -> 5      7 -> 5
  let g : @Data.Graph[Int32, Unit] = @Data.Graph::directed()
  g.add_edge(1, 2, ())
  g.add_edge(1, 3, ())
  g.add_edge(2, 4, ())
  g.add_edge(3, 5, ())
  g.add_edge(4, 6, ())
  g.add_edge(7, 5, ())
  assert_eq(g.bfs(1), [1, 2, 3, 4, 5, 6])
  assert_eq(g.dfs(1), [1, 2, 4, 6, 3, 5])
  assert_eq(g.bfs_with(1, radius=0), [1])
  assert_eq(g.bfs_with(1, radius=1), [1, 2, 3])
  assert_eq(g.bfs_with(1, radius=2), [1, 2, 3, 4, 5])
  assert_eq(g.bfs_with(1, radius=-3), [1])
  assert_eq(g.dfs_with(1, radius=2), [1, 2, 4, 3, 5])
  assert_eq(g.dfs_with(1, radius=0), [1])
  assert_eq(g.bfs_with(5, direction=Incoming), [5, 3, 7, 1])
  assert_eq(g.dfs_with(5, direction=Incoming), [5, 3, 1, 7])
  assert_eq(g.bfs(5), [5])
  assert_eq(g.bfs_with(5, direction=Undirected), [5, 3, 7, 1, 2, 4, 6])
  assert_eq(g.dfs_with(5, direction=Undirected), [5, 3, 1, 2, 4, 6, 7])
  assert_eq(g.bfs_with(6, more_starts=[7, 99, 6]), [6, 7, 5])
  assert_eq(g.dfs_with(4, more_starts=[3]), [4, 6, 3, 5])
  assert_eq(g.bfs_with(4, more_starts=[3], radius=1), [4, 3, 6, 5])
  assert_eq(g.bfs(99), [])
  assert_eq(g.dfs(99), [])
  // Radius is the shortest distance: 4 is at distance 1 through the shortcut.
  g.add_edge(1, 4, ())
  assert_eq(g.dfs_with(1, radius=2), [1, 2, 4, 6, 3, 5])
  assert_eq(g.dfs_with(1, radius=1), [1, 2, 4, 3])
}

///|
test "Graph dfs_post_order emits children before parents" {
  let g = graph_test_diamond()
  assert_eq(g.dfs_post_order(["a"]), ["d", "c", "b", "a"])
  assert_eq(g.dfs_post_order(["c", "a"]), ["d", "c", "b", "a"])
  assert_eq(g.dfs_post_order(["d"], direction=Incoming), ["a", "b", "c", "d"])
  assert_eq(g.dfs_post_order(["a"], radius=1), ["c", "b", "a"])
  assert_eq(g.dfs_post_order([]), [])
  assert_eq(g.dfs_post_order(["missing"]), [])
  // Cycles terminate: every node is emitted once.
  g.add_edge("d", "a", 1.0)
  assert_eq(g.dfs_post_order(["a"]), ["d", "c", "b", "a"])
  let u : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  u.add_edge(1, 2, ())
  u.add_edge(2, 3, ())
  u.add_edge(4, 5, ())
  assert_eq(u.dfs_post_order([1, 4]), [3, 2, 1, 5, 4])
}

///|
test "Graph topo orders a DAG, honours initials and reports cycles" {
  let g : @Data.Graph[String, Unit] = @Data.Graph::directed()
  g.add_edge("shirt", "tie", ())
  g.add_edge("tie", "jacket", ())
  g.add_edge("trousers", "shoes", ())
  g.add_edge("trousers", "belt", ())
  g.add_edge("belt", "jacket", ())
  g.add_node("watch")
  assert_eq(
    g.topo(),
    Ok(["shirt", "trousers", "watch", "tie", "shoes", "belt", "jacket"]),
  )
  assert_eq(g.topo_sort(), g.topo())
  assert_eq(
    g.topo_with(initials=["watch", "trousers"]),
    Ok(["watch", "trousers", "shirt", "shoes", "belt", "tie", "jacket"]),
  )
  // Initials with incoming edges, duplicates or unknown nodes are ignored.
  assert_eq(
    g.topo_with(initials=["jacket", "nope", "watch", "watch"]),
    Ok(["watch", "shirt", "trousers", "tie", "shoes", "belt", "jacket"]),
  )
  assert_true(g.is_acyclic())
  g.add_edge("jacket", "shirt", ())
  assert_false(g.is_acyclic())
  assert_eq(g.topo(), Err(["shirt", "tie", "jacket"]))
  let empty : @Data.Graph[Int32, Unit] = @Data.Graph::directed()
  assert_eq(empty.topo(), Ok([]))
  assert_true(empty.is_acyclic())
  let self_loop : @Data.Graph[Int32, Unit] = @Data.Graph::directed()
  self_loop.add_edge(1, 1, ())
  assert_false(self_loop.is_acyclic())
  assert_eq(self_loop.topo(), Err([1]))
}

///|
test "Graph is_bipartite, unweighted_distances and has_path" {
  let square : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  square.add_edge(1, 2, ())
  square.add_edge(2, 3, ())
  square.add_edge(3, 4, ())
  square.add_edge(4, 1, ())
  square.add_node(9)
  assert_true(square.is_bipartite())
  assert_false(square.is_acyclic())
  square.add_edge(1, 3, ())
  assert_false(square.is_bipartite()) // odd cycle 1-2-3
  let loop_ : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  loop_.add_edge(1, 1, ())
  assert_false(loop_.is_bipartite())
  let empty : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  assert_true(empty.is_bipartite())
  // Direction is ignored: a directed 3-cycle is still an odd cycle.
  let tri : @Data.Graph[Int32, Unit] = @Data.Graph::directed()
  tri.add_edge(1, 2, ())
  tri.add_edge(2, 3, ())
  assert_true(tri.is_bipartite())
  tri.add_edge(1, 3, ())
  assert_false(tri.is_bipartite())

  let g = graph_test_diamond()
  g.add_node("z")
  assert_eq(g.unweighted_distances("a").to_array(), [
    ("a", 0),
    ("b", 1),
    ("c", 1),
    ("d", 2),
  ])
  assert_eq(g.unweighted_distances("d").to_array(), [("d", 0)])
  assert_eq(g.unweighted_distances("d", direction=Incoming).to_array(), [
    ("a", 2),
    ("b", 1),
    ("c", 1),
    ("d", 0),
  ])
  assert_eq(g.unweighted_distances("c", direction=Undirected).get("a"), Some(1))
  assert_eq(g.unweighted_distances("missing").length(), 0)
  assert_true(g.has_path("a", "d"))
  assert_false(g.has_path("d", "a"))
  assert_true(g.has_path("d", "a", direction=Incoming))
  assert_true(g.has_path("d", "a", direction=Undirected))
  assert_true(g.has_path("z", "z"))
  assert_false(g.has_path("a", "z"))
  assert_false(g.has_path("a", "z", direction=Undirected))
  assert_false(g.has_path("a", "missing"))
  assert_false(g.has_path("missing", "missing"))
}

///|
test "Graph connectivity: components, connected, strongly connected, tree" {
  let u : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  u.add_edge(1, 2, ())
  u.add_edge(2, 3, ())
  u.add_edge(4, 5, ())
  u.add_node(6)
  let comps = u.connected_components()
  assert_eq(comps.length(), 3)
  assert_eq(comps[0], [1, 2, 3])
  assert_eq(comps[1], [4, 5])
  assert_eq(comps[2], [6])
  assert_false(u.is_connected())
  assert_false(u.is_tree())
  ignore(u.remove_node(6))
  u.add_edge(3, 4, ())
  assert_true(u.is_connected())
  assert_true(u.is_tree())
  assert_true(u.is_strongly_connected())
  u.add_edge(5, 1, ())
  assert_true(u.is_connected())
  assert_false(u.is_tree()) // one edge too many
  let empty : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  assert_true(empty.is_connected())
  assert_true(empty.is_strongly_connected())
  assert_false(empty.is_tree())
  assert_eq(empty.connected_components().length(), 0)
  let single : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  single.add_node(1)
  assert_true(single.is_tree())

  let d : @Data.Graph[Int32, Unit] = @Data.Graph::directed()
  d.add_edge(1, 2, ())
  d.add_edge(3, 2, ())
  d.add_edge(4, 5, ())
  let weak = d.weakly_connected_components()
  assert_eq(weak.length(), 2)
  assert_eq(weak[0].length(), 3)
  assert_eq(weak[1], [4, 5])
  assert_false(d.is_weakly_connected())
  d.add_edge(5, 1, ())
  assert_true(d.is_weakly_connected())
  assert_true(d.is_connected())
  assert_false(d.is_strongly_connected())
  assert_eq(d.strongly_connected_components().length(), 5)
  let ring : @Data.Graph[Int32, Unit] = @Data.Graph::directed()
  ring.add_edge(1, 2, ())
  ring.add_edge(2, 3, ())
  assert_false(ring.is_strongly_connected())
  ring.add_edge(3, 1, ())
  assert_true(ring.is_strongly_connected())
  assert_eq(ring.strongly_connected_components().length(), 1)
}

///|
test "Graph astar finds the optimal grid path and rejects bad input" {
  // 4x4 grid, nodes are (x, y), unit moves, wall at x = 1 for y in 0..=2.
  let g : @Data.Graph[(Int32, Int32), Double] = @Data.Graph::undirected()
  let blocked = (p : (Int32, Int32)) => p.0 == 1 && p.1 <= 2
  for x in 0..<4 {
    for y in 0..<4 {
      if blocked((x, y)) {
        continue
      }
      g.add_node((x, y))
      if x + 1 < 4 && !blocked((x + 1, y)) {
        g.add_edge((x, y), (x + 1, y), 1.0)
      }
      if y + 1 < 4 {
        g.add_edge((x, y), (x, y + 1), 1.0)
      }
    }
  }
  let manhattan = (a : (Int32, Int32), b : (Int32, Int32)) => {
    ((a.0 - b.0).abs() + (a.1 - b.1).abs()).to_double()
  }
  let found = g.astar((0, 0), (2, 0), w => w, manhattan)
  let (cost, path) = found.unwrap()
  assert_eq(cost, 8.0)
  assert_eq(path.length(), 9)
  assert_eq(path[0], (0, 0))
  assert_eq(path[8], (2, 0))
  assert_true(path.contains((1, 3)))
  // Same optimum as Dijkstra, also with the zero heuristic.
  assert_eq(g.dijkstra((0, 0), (2, 0), w => w).map(r => r.0), Some(8.0))
  assert_eq(
    g.astar((0, 0), (2, 0), w => w, (_a, _b) => 0.0).map(r => r.0),
    Some(8.0),
  )
  assert_eq(g.astar((0, 0), (0, 0), w => w, manhattan), Some((0.0, [(0, 0)])))
  assert_eq(g.astar((0, 0), (9, 9), w => w, manhattan), None)
  assert_eq(g.astar((0, 0), (2, 0), w => -w, manhattan), None)
  assert_eq(g.astar((0, 0), (2, 0), w => w, (_a, _b) => 0.0 / 0.0), None)
  g.add_node((7, 7))
  assert_eq(g.astar((0, 0), (7, 7), w => w, manhattan), None)
}

///|
test "Graph bellman_ford handles negative weights and negative cycles" {
  let g : @Data.Graph[String, Double] = @Data.Graph::directed()
  g.add_edge("s", "a", 4.0)
  g.add_edge("s", "b", 5.0)
  g.add_edge("b", "a", -3.0)
  g.add_edge("a", "t", 2.0)
  g.add_node("island")
  assert_eq(g.bellman_ford("s", "t", w => w), Some((4.0, ["s", "b", "a", "t"])))
  assert_eq(g.bellman_ford("s", "s", w => w), Some((0.0, ["s"])))
  assert_eq(g.bellman_ford("s", "island", w => w), None)
  assert_eq(g.bellman_ford("t", "s", w => w), None)
  assert_eq(g.bellman_ford("s", "missing", w => w), None)
  assert_eq(
    graph_test_error(() => g.bellman_ford("s", "t", _w => 0.0 / 0.0)),
    Some(InvalidWeight),
  )
  // A negative cycle x -> y -> x reachable from s but not leading to t is harmless for t ...
  g.add_edge("s", "x", 1.0)
  g.add_edge("x", "y", 1.0)
  g.add_edge("y", "x", -2.0)
  assert_eq(g.bellman_ford("s", "t", w => w), Some((4.0, ["s", "b", "a", "t"])))
  // ... but makes the distance to x, y undefined.
  assert_eq(
    graph_test_error(() => g.bellman_ford("s", "y", w => w)),
    Some(NegativeCycle),
  )
  assert_eq(
    graph_test_error(() => g.bellman_ford("s", "x", w => w)),
    Some(NegativeCycle),
  )
  // Not reachable from the source: no error.
  assert_eq(g.bellman_ford("a", "t", w => w), Some((2.0, ["a", "t"])))
  // Once the cycle can reach t, t is affected too.
  g.add_edge("y", "t", 100.0)
  assert_eq(
    graph_test_error(() => g.bellman_ford("s", "t", w => w)),
    Some(NegativeCycle),
  )
  // Infinite weights make an edge unusable.
  let inf = 1.0e308 * 10.0
  let h : @Data.Graph[Int32, Double] = @Data.Graph::directed()
  h.add_edge(1, 2, inf)
  assert_eq(h.bellman_ford(1, 2, w => w), None)
  assert_eq(
    graph_test_error(() => h.bellman_ford(1, 2, w => -w)),
    Some(InvalidWeight),
  )
  // Undirected: non-negative works both ways, any reachable negative edge is a negative cycle.
  let u : @Data.Graph[Int32, Double] = @Data.Graph::undirected()
  u.add_edge(1, 2, 2.0)
  u.add_edge(3, 2, 1.0)
  assert_eq(u.bellman_ford(3, 1, w => w), Some((3.0, [3, 2, 1])))
  u.add_edge(3, 4, -1.0)
  assert_eq(
    graph_test_error(() => u.bellman_ford(1, 2, w => w)),
    Some(NegativeCycle),
  )
  inspect(@Data.GraphError::NegativeCycle, content="NegativeCycle")
}

///|
test "Graph floyd_warshall computes all-pairs distances and paths" {
  let g : @Data.Graph[String, Double] = @Data.Graph::directed()
  g.add_edge("a", "b", 3.0)
  g.add_edge("b", "c", -2.0)
  g.add_edge("a", "c", 2.0)
  g.add_edge("c", "d", 2.0)
  g.add_edge("a", "b", 9.0) // dominated parallel edge
  g.add_node("z")
  let all = g.floyd_warshall(w => w)
  assert_eq(all.nodes(), ["a", "b", "c", "d", "z"])
  assert_eq(all.distance("a", "a"), Some(0.0))
  assert_eq(all.distance("a", "b"), Some(3.0))
  assert_eq(all.distance("a", "c"), Some(1.0))
  assert_eq(all.distance("a", "d"), Some(3.0))
  assert_eq(all.distance("d", "a"), None)
  assert_eq(all.distance("a", "z"), None)
  assert_eq(all.distance("a", "missing"), None)
  assert_eq(all.path("a", "d"), Some(["a", "b", "c", "d"]))
  assert_eq(all.path("b", "d"), Some(["b", "c", "d"]))
  assert_eq(all.path("z", "z"), Some(["z"]))
  assert_eq(all.path("d", "a"), None)
  assert_eq(all.path("missing", "a"), None)
  // Agrees with Bellman-Ford on the negative-weight graph.
  assert_eq(g.bellman_ford("a", "d", w => w), Some((3.0, ["a", "b", "c", "d"])))
  g.add_edge("c", "b", 1.0) // b -> c -> b has weight -1
  assert_eq(
    graph_test_error(() => g.floyd_warshall(w => w)),
    Some(NegativeCycle),
  )
  assert_eq(
    graph_test_error(() => g.floyd_warshall(_w => 0.0 / 0.0)),
    Some(InvalidWeight),
  )
  let u : @Data.Graph[Int32, Double] = @Data.Graph::undirected()
  u.add_edge(1, 2, 7.0)
  u.add_edge(2, 3, 1.0)
  u.add_edge(1, 3, 3.0)
  let ua = u.floyd_warshall(w => w)
  assert_eq(ua.distance(2, 1), Some(4.0))
  assert_eq(ua.path(2, 1), Some([2, 3, 1]))
  assert_eq(ua.path(1, 2), Some([1, 3, 2]))
  u.add_edge(3, 4, -1.0)
  assert_eq(
    graph_test_error(() => u.floyd_warshall(w => w)),
    Some(NegativeCycle),
  )
  let empty : @Data.Graph[Int32, Double] = @Data.Graph::directed()
  assert_eq(empty.floyd_warshall(w => w).nodes(), [])
}

///|
test "Graph minimum_spanning_forest and transitive_reduction" {
  let u : @Data.Graph[String, Double] = @Data.Graph::undirected()
  u.add_edge("a", "b", 4.0)
  u.add_edge("b", "c", 1.0)
  u.add_edge("a", "c", 3.0)
  u.add_edge("c", "d", 2.0)
  u.add_edge("b", "d", 5.0)
  u.add_edge("x", "y", 7.0)
  u.add_node("lonely")
  let msf = u.minimum_spanning_forest(w => w)
  assert_false(msf.is_directed())
  assert_eq(msf.nodes(), u.nodes())
  assert_eq(graph_test_tuples(msf.edges()), [
    ("b", "c", 1.0),
    ("a", "c", 3.0),
    ("c", "d", 2.0),
    ("x", "y", 7.0),
  ])
  assert_true(msf.is_acyclic())
  assert_eq(
    msf.connected_components().length(),
    u.connected_components().length(),
  )
  assert_eq(
    graph_test_error(() => u.minimum_spanning_forest(_w => 0.0 / 0.0)),
    Some(InvalidWeight),
  )
  // Infinite-cost edges are never selected.
  let inf = 1.0e308 * 10.0
  assert_eq(
    u.minimum_spanning_forest(w => if w == 7.0 { inf } else { w }).edge_count(),
    3,
  )

  let g : @Data.Graph[String, Int32] = @Data.Graph::directed()
  g.add_edge("a", "b", 1)
  g.add_edge("b", "c", 2)
  g.add_edge("a", "c", 3) // implied by a -> b -> c
  g.add_edge("c", "d", 4)
  g.add_edge("a", "d", 5) // implied
  g.add_edge("a", "b", 6) // parallel
  let tr = g.transitive_reduction()
  assert_eq(graph_test_tuples(tr.edges()), [
    ("a", "b", 1),
    ("b", "c", 2),
    ("c", "d", 4),
  ])
  assert_eq(tr.nodes(), g.nodes())
  for n in g.nodes() {
    for m in g.nodes() {
      assert_eq(tr.has_path(n, m), g.has_path(n, m))
    }
  }
  g.add_edge("d", "a", 7)
  assert_eq(graph_test_error(() => g.transitive_reduction()), Some(Cyclic))
}

///|
test "Graph induced_subgraph, neighborhood and complement" {
  let g = graph_test_diamond()
  let sub = g.induced_subgraph(["d", "b", "c", "nope"])
  assert_eq(sub.nodes(), ["b", "c", "d"])
  assert_eq(graph_test_tuples(sub.edges()), [
    ("b", "c", 2.0),
    ("b", "d", 6.0),
    ("c", "d", 1.0),
  ])
  assert_eq(g.induced_subgraph([]).node_count(), 0)
  let near = g.neighborhood("b")
  assert_eq(near.nodes(), ["b", "c", "d"])
  assert_eq(near.edge_count(), 3)
  assert_eq(g.neighborhood("b", radius=0).nodes(), ["b"])
  assert_eq(g.neighborhood("b", direction=Incoming).nodes(), ["b", "a"])
  assert_eq(g.neighborhood("b", direction=Undirected).nodes(), [
    "b", "c", "d", "a",
  ])
  assert_eq(g.neighborhood("a", radius=2).edge_count(), 5)
  assert_eq(g.neighborhood("missing").node_count(), 0)

  let d : @Data.Graph[Int32, String] = @Data.Graph::directed()
  d.add_edge(1, 2, "e")
  d.add_node(3)
  let dc = d.complement((a, b) => "\{a}>\{b}")
  assert_eq(dc.nodes(), [1, 2, 3])
  assert_eq(graph_test_tuples(dc.edges()), [
    (1, 3, "1>3"),
    (2, 1, "2>1"),
    (2, 3, "2>3"),
    (3, 1, "3>1"),
    (3, 2, "3>2"),
  ])
  let u : @Data.Graph[Int32, String] = @Data.Graph::undirected()
  u.add_edge(1, 2, "e")
  u.add_node(3)
  let uc = u.complement((a, b) => "\{a}-\{b}")
  assert_eq(graph_test_tuples(uc.edges()), [(1, 3, "1-3"), (2, 3, "2-3")])
  assert_eq(uc.complement((_a, _b) => "e").edge_count(), 1)
}

///|
test "Graph set operations: compose, intersection, difference, symmetric_difference" {
  let a : @Data.Graph[String, Int32] = @Data.Graph::directed()
  a.add_edge("x", "y", 1)
  a.add_edge("y", "z", 2)
  a.add_edge("x", "y", 1) // duplicate identity
  a.add_node("only-a")
  let b : @Data.Graph[String, Int32] = @Data.Graph::directed()
  b.add_edge("y", "z", 2)
  b.add_edge("x", "y", 5) // same endpoints, different payload
  b.add_edge("z", "w", 3)
  let union = a.compose(b)
  assert_eq(union.nodes(), ["x", "y", "z", "only-a", "w"])
  assert_eq(graph_test_tuples(union.edges()), [
    ("x", "y", 1),
    ("y", "z", 2),
    ("x", "y", 5),
    ("z", "w", 3),
  ])
  let inter = a.intersection(b)
  assert_eq(inter.nodes(), ["x", "y", "z"])
  assert_eq(graph_test_tuples(inter.edges()), [("y", "z", 2)])
  let diff = a.difference(b)
  assert_eq(diff.nodes(), a.nodes())
  assert_eq(graph_test_tuples(diff.edges()), [("x", "y", 1), ("x", "y", 1)])
  let sym = a.symmetric_difference(b)
  assert_eq(sym.nodes(), ["x", "y", "z", "only-a", "w"])
  assert_eq(graph_test_tuples(sym.edges()), [
    ("x", "y", 1),
    ("x", "y", 5),
    ("z", "w", 3),
  ])
  // Undirected edges match in either orientation.
  let u1 : @Data.Graph[Int32, Int32] = @Data.Graph::undirected()
  u1.add_edge(1, 2, 0)
  let u2 : @Data.Graph[Int32, Int32] = @Data.Graph::undirected()
  u2.add_edge(2, 1, 0)
  assert_eq(u1.compose(u2).edge_count(), 1)
  assert_eq(u1.intersection(u2).edge_count(), 1)
  assert_eq(u1.difference(u2).edge_count(), 0)
  assert_eq(u1.symmetric_difference(u2).edge_count(), 0)
  // Mixing kinds is an error.
  let d1 : @Data.Graph[Int32, Int32] = @Data.Graph::directed()
  assert_eq(graph_test_error(() => u1.compose(d1)), Some(KindMismatch))
  assert_eq(graph_test_error(() => d1.intersection(u1)), Some(KindMismatch))
  assert_eq(graph_test_error(() => d1.difference(u1)), Some(KindMismatch))
  assert_eq(
    graph_test_error(() => u1.symmetric_difference(d1)),
    Some(KindMismatch),
  )
}

///|
test "Graph to_graph_viz renders DOT with escaping" {
  let g : @Data.Graph[String, Int32] = @Data.Graph::directed()
  g.add_edge("A", "B", 1)
  g.add_edge("B", "say \"hi\"\n\\", 2)
  inspect(
    g.to_graph_viz(),
    content=(
      #|digraph "G" {
      #|  "0" [label="A"];
      #|  "1" [label="B"];
      #|  "2" [label="say \"hi\"\n\\"];
      #|  "0" -> "1" [label="1"];
      #|  "1" -> "2" [label="2"];
      #|}
    ),
  )
  let u : @Data.Graph[Int32, Double] = @Data.Graph::undirected()
  u.add_edge(10, 20, 1.5)
  inspect(
    u.to_graph_viz(
      node_label=n => "n\{n}",
      edge_label=_e => "w",
      graph_name="My \"G\"",
    ),
    content=(
      #|graph "My \"G\"" {
      #|  "0" [label="n10"];
      #|  "1" [label="n20"];
      #|  "0" -- "1" [label="w"];
      #|}
    ),
  )
  let empty : @Data.Graph[Int32, Int32] = @Data.Graph::directed()
  assert_eq(empty.to_graph_viz(), "digraph \"G\" {\n}")
}

///|
test "Graph to_mermaid renders shapes, directions, diagram types and escapes labels" {
  let g : @Data.Graph[String, String] = @Data.Graph::directed()
  g.add_edge("Start", "a[1] & <b>", "go")
  g.add_edge("a[1] & <b>", "End", "")
  inspect(
    g.to_mermaid(),
    content=(
      #|flowchart TD
      #|  0["Start"]
      #|  1["a#91;1#93; #amp; #lt;b#gt;"]
      #|  2["End"]
      #|  0 -->|"go"| 1
      #|  1 --> 2
    ),
  )
  let shape = (n : String) => {
    match n {
      "Start" => @Data.GraphMermaidNodeShape::Stadium
      "End" => Circle
      _ => Diamond
    }
  }
  inspect(
    g.to_mermaid(direction=LR, node_shape=shape, node_label=n => n.to_upper(), edge_label=_e => {
      "x|y"
    }),
    content=(
      #|flowchart LR
      #|  0(["START"])
      #|  1{"A#91;1#93; #amp; #lt;B#gt;"}
      #|  2(("END"))
      #|  0 -->|"x#124;y"| 1
      #|  1 -->|"x#124;y"| 2
    ),
  )
  let u : @Data.Graph[Int32, Int32] = @Data.Graph::undirected()
  u.add_edge(1, 2, 7)
  assert_eq(
    u.to_mermaid(),
    "graph TD\n  0[\"1\"]\n  1[\"2\"]\n  0 ---|\"7\"| 1",
  )
  assert_eq(
    u.to_mermaid(diagram_type=Flowchart, direction=BT),
    "flowchart BT\n  0[\"1\"]\n  1[\"2\"]\n  0 -->|\"7\"| 1",
  )
  assert_eq(
    g
    .to_mermaid(diagram_type=Plain, direction=RL, edge_label=_e => "")
    .split("\n")
    .to_array()[0].to_owned(),
    "graph RL",
  )
  let shapes : @Data.Graph[Int32, Int32] = @Data.Graph::directed()
  for i in 0..<8 {
    shapes.add_node(i)
  }
  let all_shapes : Array[@Data.GraphMermaidNodeShape] = [
    Rectangle,
    Rounded,
    Circle,
    Diamond,
    Hexagon,
    Stadium,
    Subroutine,
    Cylindrical,
  ]
  inspect(
    shapes.to_mermaid(direction=TB, node_shape=n => all_shapes[n], node_label=_n => {
      "a\r\nb#\"\\(c)"
    }),
    content=(
      #|flowchart TB
      #|  0["a<br/>b#35;#quot;#92;#40;c#41;"]
      #|  1("a<br/>b#35;#quot;#92;#40;c#41;")
      #|  2(("a<br/>b#35;#quot;#92;#40;c#41;"))
      #|  3{"a<br/>b#35;#quot;#92;#40;c#41;"}
      #|  4{{"a<br/>b#35;#quot;#92;#40;c#41;"}}
      #|  5(["a<br/>b#35;#quot;#92;#40;c#41;"])
      #|  6[["a<br/>b#35;#quot;#92;#40;c#41;"]]
      #|  7[("a<br/>b#35;#quot;#92;#40;c#41;")]
    ),
  )
}

///|
/// Random edge lists over nodes `0..<8` with integer weights `1..=9`.
fn graph_test_edge_gen() -> @Testing.Gen[Array[(Int32, Int32, Int32)]] {
  @Testing.Gen::zip3(
    @Testing.Gen::int_between(0, 7),
    @Testing.Gen::int_between(0, 7),
    @Testing.Gen::int_between(1, 9),
  ).array_of(max_len=24)
}

///|
test "property: topo and reversed dfs_post_order respect every edge of a random DAG" {
  let report = @Testing.check(
    graph_test_edge_gen(),
    edges => {
      let g : @Data.Graph[Int32, Int32] = @Data.Graph::directed()
      for i in 0..<8 {
        g.add_node(i)
      }
      for e in edges {
        // Orient low -> high so the graph is acyclic.
        if e.0 < e.1 {
          g.add_edge(e.0, e.1, e.2)
        } else if e.1 < e.0 {
          g.add_edge(e.1, e.0, e.2)
        }
      }
      let respects = (order : Array[Int32]) => {
        if order.length() != 8 {
          return false
        }
        let pos : Array[Int32] = Array::make(8, -1)
        for i in 0..<order.length() {
          pos[order[i]] = i
        }
        for e in g.edges() {
          if pos[e.source] < 0 || pos[e.source] >= pos[e.target] {
            return false
          }
        }
        true
      }
      let post = g.dfs_post_order(g.nodes())
      post.rev_in_place()
      g.is_acyclic() &&
      g.find_cycle() is None &&
      (match g.topo() {
        Ok(order) => respects(order)
        Err(_) => false
      }) &&
      respects(post)
    },
    runs=200,
    seed=20261201UL,
  )
  assert_true(report.is_passed())
}

///|
test "property: dijkstra, bellman_ford, astar and floyd_warshall agree on random graphs" {
  let check_kind = (directed : Bool) => {
    @Testing.check(
      graph_test_edge_gen(),
      edges => {
        let g : @Data.Graph[Int32, Int32] = if directed {
          @Data.Graph::directed()
        } else {
          @Data.Graph::undirected()
        }
        for i in 0..<8 {
          g.add_node(i)
        }
        for e in edges {
          g.add_edge(e.0, e.1, e.2)
        }
        let w = (e : Int32) => e.to_double()
        let all = g.floyd_warshall(w) catch { _ => return false }
        for s in 0..<8 {
          let hops = g.unweighted_distances(s)
          for t in 0..<8 {
            let expected = all.distance(s, t)
            let dj = g.dijkstra(s, t, w)
            let bf = g.bellman_ford(s, t, w) catch { _ => return false }
            let astar = g.astar(s, t, w, (_a, _b) => 0.0)
            if dj.map(r => r.0) != expected ||
              bf.map(r => r.0) != expected ||
              astar.map(r => r.0) != expected ||
              g.has_path(s, t) != (expected is Some(_)) ||
              hops.contains(t) != (expected is Some(_)) {
              return false
            }
            // Every returned path is a real walk whose cheapest edges sum to the distance.
            let paths : Array[Array[Int32]?] = [
              all.path(s, t),
              dj.map(r => r.1),
              bf.map(r => r.1),
              astar.map(r => r.1),
            ]
            for candidate in paths {
              match (candidate, expected) {
                (None, None) => ()
                (Some(path), Some(distance)) => {
                  if path[0] != s || path[path.length() - 1] != t {
                    return false
                  }
                  let mut total = 0.0
                  for i in 1..<path.length() {
                    let between = g.edges_between(path[i - 1], path[i])
                    if between.is_empty() {
                      return false
                    }
                    let mut best = between[0].data
                    for e in between {
                      if e.data < best {
                        best = e.data
                      }
                    }
                    total += best.to_double()
                  }
                  if total != distance {
                    return false
                  }
                }
                _ => return false
              }
            }
          }
        }
        true
      },
      runs=60,
      seed=if directed { 11UL } else { 12UL },
    )
  }
  assert_true(check_kind(true).is_passed())
  assert_true(check_kind(false).is_passed())
}

///|
test "property: components, has_path and in-place removal stay consistent on random graphs" {
  let report = @Testing.check(
    graph_test_edge_gen(),
    edges => {
      let g : @Data.Graph[Int32, Int32] = @Data.Graph::undirected()
      let d : @Data.Graph[Int32, Int32] = @Data.Graph::directed()
      for i in 0..<8 {
        g.add_node(i)
        d.add_node(i)
      }
      for e in edges {
        g.add_edge(e.0, e.1, e.2)
        d.add_edge(e.0, e.1, e.2)
      }
      // Components partition the nodes and coincide with reachability.
      let component_of : Array[Int32] = Array::make(8, -1)
      let comps = g.connected_components()
      for i in 0..<comps.length() {
        for n in comps[i] {
          if component_of[n] != -1 {
            return false
          }
          component_of[n] = i
        }
      }
      for s in 0..<8 {
        for t in 0..<8 {
          if g.has_path(s, t) != (component_of[s] == component_of[t]) {
            return false
          }
          if d.has_path(s, t, direction=Undirected) != g.has_path(s, t) {
            return false
          }
        }
      }
      if d.weakly_connected_components().length() != comps.length() {
        return false
      }
      // Degree bookkeeping survives a rebuild: sum(in) == sum(out) == edge_count.
      ignore(d.remove_node(0))
      d.filter_edges(w => w % 2 == 1)
      let mut ins = 0
      let mut outs = 0
      for n in d.nodes() {
        ins += d.in_degree(n)
        outs += d.out_degree(n)
        if d.predecessors(n).contains(0) || d.successors(n).contains(0) {
          return false
        }
      }
      ins == d.edge_count() &&
      outs == d.edge_count() &&
      d.find_edge(e => e.data % 2 == 0) is None &&
      // The reverse of the reverse has the same edges.
      d.reverse().reverse().edges() == d.edges()
    },
    runs=200,
    seed=99UL,
  )
  assert_true(report.is_passed())
}
