///|
/// Small random graph description: node count and (source, target, weight) edges
/// without self-loops or duplicate (unordered for undirected) pairs.
fn go_gen(
  directed : Bool,
) -> @Testing.Gen[(Int32, Array[(Int32, Int32, Int32)])] {
  @Testing.Gen::int_between(2, 6).flat_map(n => {
    @Testing.Gen::array_of(
      @Testing.Gen::zip3(
        @Testing.Gen::int_between(0, n - 1),
        @Testing.Gen::int_between(0, n - 1),
        @Testing.Gen::int_between(1, 9),
      ),
      max_len=12,
    ).map(raw => {
      let seen : Map[(Int32, Int32), Bool] = Map([])
      let edges : Array[(Int32, Int32, Int32)] = []
      for e in raw {
        let (u, v, w) = e
        if u == v {
          continue
        }
        let key = if directed || u < v { (u, v) } else { (v, u) }
        if seen.contains(key) {
          continue
        }
        seen[key] = true
        edges.push((u, v, w))
      }
      (n, edges)
    })
  })
}

///|
fn go_build(
  directed : Bool,
  n : Int32,
  edges : Array[(Int32, Int32, Int32)],
) -> @Data.Graph[Int32, Int32] {
  let g : @Data.Graph[Int32, Int32] = @Data.Graph::make(directed~)
  for i in 0..<n {
    g.add_node(i)
  }
  for e in edges {
    g.add_edge(e.0, e.1, e.2)
  }
  g
}

///|
/// Adjacency as (target, weight) lists, symmetric for undirected graphs, skipping
/// the removed node and the removed edge index.
fn go_adj(
  directed : Bool,
  n : Int32,
  edges : Array[(Int32, Int32, Int32)],
  skip_node~ : Int32 = -1,
  skip_edge~ : Int32 = -1,
) -> Array[Array[(Int32, Int32)]] {
  let adj : Array[Array[(Int32, Int32)]] = Array::makei(n, _ => [])
  for i, e in edges {
    let (u, v, w) = e
    if i == skip_edge || u == skip_node || v == skip_node {
      continue
    }
    adj[u].push((v, w))
    if !directed {
      adj[v].push((u, w))
    }
  }
  adj
}

///|
fn go_reach(adj : Array[Array[(Int32, Int32)]], from : Int32) -> Array[Bool] {
  let seen = Array::make(adj.length(), false)
  let stack = [from]
  seen[from] = true
  while stack.pop() is Some(u) {
    for e in adj[u] {
      if !seen[e.0] {
        seen[e.0] = true
        stack.push(e.0)
      }
    }
  }
  seen
}

///|
fn go_components(
  adj : Array[Array[(Int32, Int32)]],
  skip_node~ : Int32 = -1,
) -> Int32 {
  let n = adj.length()
  let seen = Array::make(n, false)
  let mut count = 0
  for s in 0..<n {
    if s == skip_node || seen[s] {
      continue
    }
    count += 1
    let stack = [s]
    seen[s] = true
    while stack.pop() is Some(u) {
      for e in adj[u] {
        if !seen[e.0] {
          seen[e.0] = true
          stack.push(e.0)
        }
      }
    }
  }
  count
}

///|
/// Brute-force minimum simple-path weight by exhaustive DFS.
fn go_brute_shortest(
  adj : Array[Array[(Int32, Int32)]],
  from : Int32,
  to : Int32,
) -> Int32? {
  let best : Ref[Int32?] = { val: None, }
  let on_path = Array::make(adj.length(), false)
  fn go(u : Int32, acc : Int32) -> Unit {
    if u == to {
      match best.val {
        Some(b) if b <= acc => ()
        _ => best.val = Some(acc)
      }
      return
    }
    on_path[u] = true
    for e in adj[u] {
      if !on_path[e.0] {
        go(e.0, acc + e.1)
      }
    }
    on_path[u] = false
  }

  go(from, 0)
  best.val
}

///|
fn go_path_weight(g : @Data.Graph[Int32, Int32], path : Array[Int32]) -> Int32? {
  let mut total = 0
  for i in 1..<path.length() {
    match g.get_edge(path[i - 1], path[i]) {
      Some(w) => total += w
      None => return None
    }
  }
  Some(total)
}

///|
test "graph oracle (property): dijkstra, astar and bellman_ford match brute-force shortest paths" {
  for directed in [true, false] {
    let report = @Testing.check_result(
      go_gen(directed).zip(@Testing.Gen::int_between(0, 5)),
      input => {
        let ((n, edges), pick) = input
        let g = go_build(directed, n, edges)
        let adj = go_adj(directed, n, edges)
        let src = 0
        let dst = pick % n
        let expected = go_brute_shortest(adj, src, dst)
        let actual = g.dijkstra(src, dst, w => w.to_double())
        let astar = g.astar(src, dst, w => w.to_double(), (_, _) => 0.0)
        let bf = g.bellman_ford(src, dst, w => w.to_double()) catch {
          _ => return Err("bellman_ford raised on non-negative weights")
        }
        for candidate in [actual, astar, bf] {
          match (expected, candidate) {
            (None, None) => ()
            (Some(d), Some((dist, path))) => {
              if dist != d.to_double() {
                return Err("distance \{dist} != brute force \{d}")
              }
              if path.length() == 0 ||
                path[0] != src ||
                path[path.length() - 1] != dst {
                return Err("path endpoints wrong: \{@debug.to_string(path)}")
              }
              if go_path_weight(g, path) != Some(d) {
                return Err(
                  "returned path \{@debug.to_string(path)} does not weigh \{d}",
                )
              }
            }
            _ =>
              return Err(
                "reachability mismatch: brute \{@debug.to_string(expected)}",
              )
          }
        }
        Ok(())
      },
      runs=300,
      seed=41UL,
    )
    assert_true(report.is_passed(), msg=@debug.to_string(report))
  }
}

///|
test "graph oracle (property): has_path, components and SCCs match brute-force reachability" {
  for directed in [true, false] {
    let report = @Testing.check_result(
      go_gen(directed),
      input => {
        let (n, edges) = input
        let g = go_build(directed, n, edges)
        let adj = go_adj(directed, n, edges)
        let reach = Array::makei(n, i => go_reach(adj, i))
        for u in 0..<n {
          for v in 0..<n {
            if g.has_path(u, v) != reach[u][v] {
              return Err("has_path(\{u}, \{v}) disagrees with brute force")
            }
          }
        }
        let comp_of = Array::make(n, -1)
        for ci, comp in g.strongly_connected_components() {
          for v in comp {
            if comp_of[v] != -1 {
              return Err("node \{v} in two SCCs")
            }
            comp_of[v] = ci
          }
        }
        for u in 0..<n {
          if comp_of[u] == -1 {
            return Err("node \{u} in no SCC")
          }
          for v in 0..<n {
            let same = reach[u][v] && reach[v][u]
            if same != (comp_of[u] == comp_of[v]) {
              return Err(
                "SCC membership of \{u}, \{v} disagrees with mutual reachability",
              )
            }
          }
        }
        let weak = go_components(go_adj(false, n, edges))
        if g.connected_components().length() != weak {
          return Err("connected_components count != \{weak}")
        }
        if g.is_connected() != (weak == 1) {
          return Err("is_connected disagrees with brute force")
        }
        Ok(())
      },
      runs=300,
      seed=42UL,
    )
    assert_true(report.is_passed(), msg=@debug.to_string(report))
  }
}

///|
test "graph oracle (property): articulation points and bridges match brute-force removal" {
  let report = @Testing.check_result(
    go_gen(false),
    input => {
      let (n, edges) = input
      let g = go_build(false, n, edges)
      let base = go_components(go_adj(false, n, edges))
      let expected_aps : Array[Int32] = []
      for v in 0..<n {
        let without = go_components(
          go_adj(false, n, edges, skip_node=v),
          skip_node=v,
        )
        if without > base {
          expected_aps.push(v)
        }
      }
      let aps = g.articulation_points()
      aps.sort()
      if aps != expected_aps {
        return Err(
          "articulation_points \{@debug.to_string(aps)} != brute \{@debug.to_string(expected_aps)}",
        )
      }
      let expected_bridges : Array[(Int32, Int32)] = []
      for i, e in edges {
        if go_components(go_adj(false, n, edges, skip_edge=i)) > base {
          expected_bridges.push(if e.0 < e.1 { (e.0, e.1) } else { (e.1, e.0) })
        }
      }
      expected_bridges.sort()
      let bridges = g
        .bridges()
        .map(b => {
          if b.source < b.target {
            (b.source, b.target)
          } else {
            (b.target, b.source)
          }
        })
      bridges.sort()
      if bridges != expected_bridges {
        return Err(
          "bridges \{@debug.to_string(bridges)} != brute \{@debug.to_string(expected_bridges)}",
        )
      }
      Ok(())
    },
    runs=300,
    seed=43UL,
  )
  assert_true(report.is_passed(), msg=@debug.to_string(report))
}

///|
test "graph oracle (property): cycles and topological order match brute force" {
  let report = @Testing.check_result(
    go_gen(true),
    input => {
      let (n, edges) = input
      let g = go_build(true, n, edges)
      let adj = go_adj(true, n, edges)
      // a directed cycle exists iff some edge u -> v has v reaching u
      let cyclic = edges.iter().any(e => go_reach(adj, e.1)[e.0])
      if g.has_cycle() != cyclic || g.is_acyclic() == cyclic {
        return Err("has_cycle/is_acyclic disagree with brute force (\{cyclic})")
      }
      match g.topo_sort() {
        Ok(order) => {
          if cyclic {
            return Err("topo_sort succeeded on a cyclic graph")
          }
          if order.length() != n {
            return Err("topo order misses nodes: \{@debug.to_string(order)}")
          }
          let pos = Array::make(n, -1)
          for i, v in order {
            pos[v] = i
          }
          for e in edges {
            if pos[e.0] >= pos[e.1] {
              return Err(
                "topo order \{@debug.to_string(order)} violates \{e.0} -> \{e.1}",
              )
            }
          }
        }
        Err(_) => if !cyclic { return Err("topo_sort failed on a DAG") }
      }
      match g.find_cycle() {
        Some(cycle) => {
          // documented closed form [u, ..., u]
          if !cyclic ||
            cycle.length() < 2 ||
            cycle[0] != cycle[cycle.length() - 1] {
            return Err(
              "find_cycle returned \{@debug.to_string(cycle)} for an acyclic graph",
            )
          }
          for i in 0..<(cycle.length() - 1) {
            let a = cycle[i]
            let b = cycle[i + 1]
            if !g.has_edge(a, b) {
              return Err(
                "find_cycle \{@debug.to_string(cycle)} uses missing edge \{a} -> \{b}",
              )
            }
          }
        }
        None => if cyclic { return Err("find_cycle missed a cycle") }
      }
      Ok(())
    },
    runs=300,
    seed=44UL,
  )
  assert_true(report.is_passed(), msg=@debug.to_string(report))
}

///|
test "graph oracle (property): is_bipartite and maximum_bipartite_matching match brute force" {
  let report = @Testing.check_result(
    go_gen(false),
    input => {
      let (n, edges) = input
      let g = go_build(false, n, edges)
      let mut brute = false
      for mask in 0..<(1 << n) {
        if edges.iter().all(e => ((mask >> e.0) & 1) != ((mask >> e.1) & 1)) {
          brute = true
          break
        }
      }
      if g.is_bipartite() != brute {
        return Err("is_bipartite disagrees with brute force (\{brute})")
      }
      match g.maximum_bipartite_matching() {
        None => if brute { return Err("matching None on a bipartite graph") }
        Some(pairs) => {
          if !brute {
            return Err("matching returned for a non-bipartite graph")
          }
          let mut best = 0
          for mask in 0..<(1 << edges.length()) {
            let used = Array::make(n, false)
            let mut ok = true
            let mut size = 0
            for i, e in edges {
              if ((mask >> i) & 1) == 1 {
                if used[e.0] || used[e.1] {
                  ok = false
                  break
                }
                used[e.0] = true
                used[e.1] = true
                size += 1
              }
            }
            if ok && size > best {
              best = size
            }
          }
          if pairs.length() != best {
            return Err("matching size \{pairs.length()} != brute \{best}")
          }
          let used = Array::make(n, false)
          for p in pairs {
            if !g.has_edge(p.0, p.1) || used[p.0] || used[p.1] {
              return Err("invalid matching \{@debug.to_string(pairs)}")
            }
            used[p.0] = true
            used[p.1] = true
          }
        }
      }
      Ok(())
    },
    runs=300,
    seed=45UL,
  )
  assert_true(report.is_passed(), msg=@debug.to_string(report))
}

///|
test "graph oracle (property): maximum_flow equals the brute-force minimum s-t cut" {
  let report = @Testing.check_result(
    go_gen(true),
    input => {
      let (n, edges) = input
      let g = go_build(true, n, edges)
      let s = 0
      let t = n - 1
      let mut best : Int32? = None
      for mask in 0..<(1 << n) {
        if ((mask >> s) & 1) == 0 || ((mask >> t) & 1) == 1 {
          continue
        }
        let mut cap = 0
        for e in edges {
          if ((mask >> e.0) & 1) == 1 && ((mask >> e.1) & 1) == 0 {
            cap += e.2
          }
        }
        match best {
          Some(b) if b <= cap => ()
          _ => best = Some(cap)
        }
      }
      let expected = best.unwrap_or(0).to_double()
      let flow = g.maximum_flow(s, t, w => w.to_double()) catch {
        e => return Err("maximum_flow raised \{e}")
      }
      if flow.value != expected {
        return Err(
          "max flow \{flow.value} != brute min cut \{@debug.to_string(expected)}",
        )
      }
      let cut = g.minimum_cut(s, t, w => w.to_double()) catch {
        e => return Err("minimum_cut raised \{e}")
      }
      if cut.value != expected {
        return Err(
          "minimum_cut value \{cut.value} != \{@debug.to_string(expected)}",
        )
      }
      let cut_sum = cut.edges.fold(init=0.0, (acc, e) => {
        acc + e.data.to_double()
      })
      if cut_sum != expected {
        return Err(
          "minimum_cut edges sum \{cut_sum} != \{@debug.to_string(expected)}",
        )
      }
      if !cut.source.contains(s) ||
        cut.source.contains(t) ||
        !cut.target.contains(t) {
        return Err("minimum_cut partition misplaces s/t")
      }
      let net = Array::make(n, 0.0)
      for fe in flow.flows {
        let (edge, f) = fe
        if f < 0.0 || f > edge.data.to_double() {
          return Err("flow \{f} violates capacity \{edge.data}")
        }
        net[edge.source] -= f
        net[edge.target] += f
      }
      for v in 0..<n {
        if v != s && v != t && net[v] != 0.0 {
          return Err("flow not conserved at \{v}")
        }
      }
      if net[t] != expected {
        return Err("flow into sink \{net[t]} != \{@debug.to_string(expected)}")
      }
      Ok(())
    },
    runs=300,
    seed=46UL,
  )
  assert_true(report.is_passed(), msg=@debug.to_string(report))
}

///|
test "graph oracle (property): simple_paths and all_shortest_paths match exhaustive search" {
  for directed in [true, false] {
    let report = @Testing.check_result(
      go_gen(directed),
      input => {
        let (n, edges) = input
        let g = go_build(directed, n, edges)
        let adj = go_adj(directed, n, edges)
        let src = 0
        let dst = n - 1
        let all : Array[(Int32, Array[Int32])] = []
        let path : Array[Int32] = []
        let on_path = Array::make(n, false)
        fn go(u : Int32, acc : Int32) -> Unit {
          path.push(u)
          on_path[u] = true
          if u == dst {
            all.push((acc, path.copy()))
          } else {
            for e in adj[u] {
              if !on_path[e.0] {
                go(e.0, acc + e.1)
              }
            }
          }
          on_path[u] = false
          ignore(path.pop())
        }

        go(src, 0)
        let simple = g.simple_paths(src, dst)
        let expected_paths = all.map(p => p.1)
        expected_paths.sort_by((a, b) => a.compare(b))
        simple.sort_by((a, b) => a.compare(b))
        if simple != expected_paths {
          return Err(
            "simple_paths \{@debug.to_string(simple)} != brute \{@debug.to_string(expected_paths)}",
          )
        }
        let shortest = g.all_shortest_paths(src, dst, w => w.to_double()) catch {
          e => return Err("all_shortest_paths raised \{e}")
        }
        if all.is_empty() {
          if !shortest.is_empty() {
            return Err("all_shortest_paths found a path to an unreachable node")
          }
          return Ok(())
        }
        let min = all.fold(init=all[0].0, (m, p) => {
          if p.0 < m {
            p.0
          } else {
            m
          }
        })
        let expected_short = all.filter(p => p.0 == min).map(p => p.1)
        expected_short.sort_by((a, b) => a.compare(b))
        let got = shortest.map(p => p.1)
        got.sort_by((a, b) => a.compare(b))
        if got != expected_short ||
          shortest.iter().any(p => p.0 != min.to_double()) {
          return Err(
            "all_shortest_paths \{@debug.to_string(shortest)} != brute \{@debug.to_string(expected_short)}",
          )
        }
        Ok(())
      },
      runs=200,
      seed=47UL,
    )
    assert_true(report.is_passed(), msg=@debug.to_string(report))
  }
}
