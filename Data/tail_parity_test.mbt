///|
test "Bytes: concat, equivalence, and lexicographic order" {
  let empty = @Data.bytes_concat([][:])
  assert_eq(empty.length(), 0)
  let a = Bytes::from_array([b'\x01', b'\x02'])
  let b = Bytes::from_array([b'\x03'])
  let joined = @Data.bytes_concat([a, b][:])
  assert_eq(joined, Bytes::from_array([b'\x01', b'\x02', b'\x03']))
  let single = @Data.bytes_concat([a][:])
  assert_eq(single, a)
  let eq = @Data.bytes_equivalence()
  assert_true(eq.equals(joined, Bytes::from_array([b'\x01', b'\x02', b'\x03'])))
  assert_false(eq.equals(a, joined))
  let ord = @Data.bytes_order()
  assert_true(
    ord.compare(
      Bytes::from_array([b'\x01', b'\x02']),
      Bytes::from_array([b'\x01', b'\x03']),
    ) <
    0,
  )
  assert_true(
    ord.compare(
      Bytes::from_array([b'\x02']),
      Bytes::from_array([b'\x01', b'\x09']),
    ) >
    0,
  )
  assert_true(
    ord.compare(
      Bytes::from_array([b'\x01']),
      Bytes::from_array([b'\x01', b'\x00']),
    ) <
    0,
  )
  assert_eq(ord.compare(a, a), 0)
}

///|
test "Graph: make, snapshot roundtrip, index/value views, and sum" {
  let g : @Data.Graph[String, Int32] = @Data.Graph::make(directed=true)
  g.add_node("A")
  g.add_node("B")
  g.add_edge("A", "B", 10)
  assert_eq(g.get_node(0), Some("A"))
  assert_eq(g.get_node(1), Some("B"))
  assert_eq(g.get_node(2), None)
  assert_eq(g.get_node(-1), None)
  assert_eq(g.indices(), [0, 1])
  assert_eq(g.values(), ["A", "B"])
  assert_eq(g.entries(), [(0, "A"), (1, "B")])

  let snap = g.to_snapshot()
  let restored = @Data.Graph::from_snapshot(snap)
  assert_true(restored is Some(_))
  let r = restored.unwrap()
  assert_true(r.is_directed())
  assert_eq(r.nodes(), ["A", "B"])
  assert_eq(r.edge_count(), 1)

  // Invalid snapshot with missing endpoint returns None
  let bad_snap : @Data.GraphSnapshot[String, Int32] = {
    is_directed: true,
    nodes: ["A"],
    edges: snap.edges,
  }
  assert_true(@Data.Graph::from_snapshot(bad_snap) is None)

  // Disjoint sum preserves parallel edges and checks kind mismatch
  let g2 : @Data.Graph[String, Int32] = @Data.Graph::make(directed=true)
  g2.add_edge("A", "B", 20)
  g2.add_edge("B", "C", 30)
  let summed = g.sum(g2)
  assert_eq(summed.node_count(), 3)
  assert_eq(summed.edge_count(), 3)

  let undir : @Data.Graph[String, Int32] = @Data.Graph::make(directed=false)
  let mismatch = try {
    ignore(g.sum(undir))
    false
  } catch {
    @Data.GraphError::KindMismatch => true
    _ => false
  }
  assert_true(mismatch)
}

///|
test "Graph: Tarjan bridges, articulation_points, and biconnected_components" {
  // Two triangles (0-1-2) and (3-4-5) connected by a bridge (2-3)
  let g : @Data.Graph[Int32, String] = @Data.Graph::undirected()
  for i in 0..<6 {
    g.add_node(i)
  }
  g.add_edge(0, 1, "e01")
  g.add_edge(1, 2, "e12")
  g.add_edge(2, 0, "e20")
  g.add_edge(2, 3, "bridge")
  g.add_edge(3, 4, "e34")
  g.add_edge(4, 5, "e45")
  g.add_edge(5, 3, "e53")

  let br = g.bridges()
  assert_eq(br.length(), 1)
  assert_eq(br[0].data, "bridge")
  assert_eq(g.articulation_points(), [2, 3])
  let bcc = g.biconnected_components()
  assert_eq(bcc.length(), 3)

  // Adding a parallel edge along the bridge removes it as a bridge
  g.add_edge(2, 3, "bridge2")
  assert_eq(g.bridges().length(), 0)
}

///|
test "Graph: simple_paths, all_shortest_paths, and maximum_bipartite_matching" {
  let g : @Data.Graph[String, Double] = @Data.Graph::directed()
  g.add_edge("S", "A", 1.0)
  g.add_edge("A", "T", 2.0)
  g.add_edge("S", "B", 2.0)
  g.add_edge("B", "T", 1.0)
  g.add_edge("S", "C", 5.0)
  g.add_edge("C", "T", 1.0)
  // Cycle back-edge to ensure simple_paths avoids revisiting nodes
  g.add_edge("A", "S", 1.0)

  let all_paths = g.simple_paths("S", "T")
  assert_eq(all_paths.length(), 3)
  let limited = g.simple_paths("S", "T", limit=2)
  assert_eq(limited.length(), 2)

  let shortest = g.all_shortest_paths("S", "T", w => w)
  assert_eq(shortest.length(), 2)
  assert_eq(shortest[0].0, 3.0)
  assert_eq(shortest[1].0, 3.0)

  // Negative weight raises InvalidWeight
  let neg : @Data.Graph[String, Double] = @Data.Graph::directed()
  neg.add_edge("S", "T", -1.0)
  let bad = try {
    ignore(neg.all_shortest_paths("S", "T", w => w))
    false
  } catch {
    @Data.GraphError::InvalidWeight => true
    _ => false
  }
  assert_true(bad)

  // Bipartite matching: L={L1,L2,L3}, R={R1,R2,R3}
  let bip : @Data.Graph[String, Unit] = @Data.Graph::undirected()
  bip.add_edge("L1", "R1", ())
  bip.add_edge("L1", "R2", ())
  bip.add_edge("L2", "R2", ())
  bip.add_edge("L3", "R2", ())
  bip.add_edge("L3", "R3", ())
  let matching = bip.maximum_bipartite_matching()
  assert_true(matching is Some(_))
  assert_eq(matching.unwrap().length(), 3)

  // Odd cycle is not bipartite -> None
  let tri : @Data.Graph[Int32, Unit] = @Data.Graph::undirected()
  tri.add_edge(0, 1, ())
  tri.add_edge(1, 2, ())
  tri.add_edge(2, 0, ())
  assert_true(tri.maximum_bipartite_matching() is None)
}

///|
test "Graph: Edmonds-Karp maximum_flow and minimum_cut" {
  let g : @Data.Graph[String, Double] = @Data.Graph::directed()
  g.add_edge("S", "A", 10.0)
  g.add_edge("S", "B", 5.0)
  g.add_edge("A", "B", 15.0)
  g.add_edge("A", "T", 5.0)
  g.add_edge("B", "T", 10.0)

  let flow = g.maximum_flow("S", "T", c => c)
  assert_eq(flow.value, 15.0)
  assert_eq(flow.flows.length(), 5)

  let cut = g.minimum_cut("S", "T", c => c)
  assert_eq(cut.value, 15.0)
  assert_true(cut.source.contains("S"))
  assert_true(cut.target.contains("T"))
  let mut cut_sum = 0.0
  for e in cut.edges {
    cut_sum += e.data
  }
  assert_eq(cut_sum, 15.0)

  // Undirected graph raises KindMismatch
  let ug : @Data.Graph[String, Double] = @Data.Graph::undirected()
  ug.add_edge("S", "T", 5.0)
  let mismatch = try {
    ignore(ug.maximum_flow("S", "T", c => c))
    false
  } catch {
    @Data.GraphError::KindMismatch => true
    _ => false
  }
  assert_true(mismatch)
}

///|
test "SemVer: invalid, try_parse, parse_component, prerelease_identifier, same_core, compare_core" {
  let raised = try {
    let _ : Int32 = @Data.SemVer::invalid("bad version")
    false
  } catch {
    @Data.SemVerError::InvalidSemVer(msg) => msg == "bad version"
  }
  assert_true(raised)

  assert_eq(@Data.SemVer::parse_component("42", "major"), 42)
  let bad_comp = try {
    ignore(@Data.SemVer::parse_component("01", "minor"))
    false
  } catch {
    @Data.SemVerError::InvalidSemVer(_) => true
  }
  assert_true(bad_comp)

  assert_eq(@Data.SemVer::prerelease_identifier("alpha-1"), "alpha-1")
  let bad_pre = try {
    ignore(@Data.SemVer::prerelease_identifier("01"))
    false
  } catch {
    @Data.SemVerError::InvalidSemVer(_) => true
  }
  assert_true(bad_pre)

  let ok_parsed = @Data.SemVer::try_parse("major", "7", s => {
    @Data.SemVer::parse_component(s, "major")
  })
  assert_eq(ok_parsed, 7)
  let err_wrapped = try {
    ignore(
      @Data.SemVer::try_parse("version", "01", s => {
        @Data.SemVer::parse_component(s, "major")
      }),
    )
    false
  } catch {
    @Data.SemVerError::InvalidSemVer(msg) => msg.contains("Invalid version")
  }
  assert_true(err_wrapped)

  let v1 = @Data.SemVer::make(
    1,
    2,
    3,
    prerelease=["alpha"][:],
    build_meta=["b1"][:],
  )
  let v2 = @Data.SemVer::make(
    1,
    2,
    3,
    prerelease=["alpha"][:],
    build_meta=["b2"][:],
  )
  let v3 = @Data.SemVer::make(1, 2, 3)
  assert_true(v1.same_core(v3))
  assert_eq(v1.compare_core(v2), 0)
  assert_eq(v1.compare_core(v3), -1)
  assert_eq(v3.compare_core(v1), 1)
}

///|
test "ByteSize: saturating Int64 constructors for ZB/YB/RB/QB/ZiB/YiB" {
  let max = 9223372036854775807L
  assert_eq(@Data.ByteSize::zettabytes(0L).to_bytes(), 0L)
  assert_eq(@Data.ByteSize::zettabytes(-5L).to_bytes(), 0L)
  assert_eq(@Data.ByteSize::zettabytes(1L).to_bytes(), max)
  assert_eq(@Data.ByteSize::yottabytes(1L).to_bytes(), max)
  assert_eq(@Data.ByteSize::ronnabytes(1L).to_bytes(), max)
  assert_eq(@Data.ByteSize::quettabytes(1L).to_bytes(), max)
  assert_eq(@Data.ByteSize::zebibytes(1L).to_bytes(), max)
  assert_eq(@Data.ByteSize::yobibytes(1L).to_bytes(), max)
  assert_eq(@Data.ByteSize::yobibytes(0L).to_bytes(), 0L)
}

///|
test "BigDecimal: make_normalized_unsafe, round_terminal, digit_at" {
  let norm = @Data.BigDecimal::make_normalized_unsafe(123N, 2)
  assert_eq(norm.to_string(), "1.23")
  let zero_norm = @Data.BigDecimal::make_normalized_unsafe(0N, 5)
  assert_eq(zero_norm.scale, 0)

  assert_eq(@Data.BigDecimal::round_terminal(499N), 0N)
  assert_eq(@Data.BigDecimal::round_terminal(500N), 1N)
  assert_eq(@Data.BigDecimal::round_terminal(-51N), 1N)
  assert_eq(@Data.BigDecimal::round_terminal(-49N), 0N)

  let d = @Data.BigDecimal::make(12345N, 3) // 12.345
  assert_eq(d.digit_at(0), 2N)
  assert_eq(d.digit_at(1), 3N)
  assert_eq(d.digit_at(2), 4N)
  assert_eq(d.digit_at(3), 5N)
  assert_eq(d.digit_at(4), 0N)
}

///|
test "JsonPointer: format_uri_fragment_token and decode_uri_fragment" {
  assert_eq(@Data.JsonPointer::format_uri_fragment_token("a/b"), "a~1b")
  assert_eq(@Data.JsonPointer::format_uri_fragment_token("c~d#1"), "c~0d%231")
  assert_eq(@Data.JsonPointer::decode_uri_fragment(""), Some(""))
  assert_eq(@Data.JsonPointer::decode_uri_fragment("#"), Some(""))
  assert_eq(
    @Data.JsonPointer::decode_uri_fragment("#/users/a~1b"),
    Some("/users/a~1b"),
  )
  assert_eq(
    @Data.JsonPointer::decode_uri_fragment("#/caf%C3%A9"),
    Some("/café"),
  )
  assert_eq(@Data.JsonPointer::decode_uri_fragment("/no-hash"), None)
  assert_eq(@Data.JsonPointer::decode_uri_fragment("#/a#b"), None)
  assert_eq(@Data.JsonPointer::decode_uri_fragment("#/bad~2"), None)
}

///|
priv struct TailKeyedItem {
  id : String
}

///|
impl @Data.PrimaryKey for TailKeyedItem with fn primary_key(self) {
  "item:\{self.id}"
}

///|
impl @Data.Redactable for TailKeyedItem with fn redact(_self) {
  "item:***"
}

///|
test "Chunk::make_equivalence, primary_key_value, and redact_value" {
  let mod10 = @Data.Equivalence::make((a : Int32, b : Int32) => a % 10 == b % 10)
  let ceq = @Data.Chunk::make_equivalence(mod10)
  let c1 = @Data.Chunk::from_view([1, 2, 3][:])
  let c2 = @Data.Chunk::from_view([11, 22, 33][:])
  let c3 = @Data.Chunk::from_view([11, 22][:])
  assert_true(ceq.equals(c1, c2))
  assert_false(ceq.equals(c1, c3))

  let item = TailKeyedItem::{ id: "secret-42", }
  assert_eq(@Data.primary_key_value(item), "item:secret-42")
  assert_eq(@Data.redact_value(item), "item:***")
}
