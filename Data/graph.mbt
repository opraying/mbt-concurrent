/// - **Overlay**: builder-values — Adjacency-list directed/undirected `Graph[N, E]` with BFS, DFS, Kahn topological sort, cycle detection, and Dijkstra shortest paths.

///|
/// Directed or undirected adjacency-list graph with nodes `N` and edge payloads `E`.
pub struct Graph[N, E] {
  priv is_directed : Bool
  priv adj : Map[N, Array[(N, E)]]
  priv node_order : Array[N]
  priv mut num_edges : Int32
}

///|
/// Construct an empty directed `Graph[N, E]`.
pub fn[N : Eq + Hash, E] Graph::directed() -> Graph[N, E] {
  { is_directed: true, adj: Map([]), node_order: [], num_edges: 0, }
}

///|
/// Construct an empty undirected `Graph[N, E]`.
pub fn[N : Eq + Hash, E] Graph::undirected() -> Graph[N, E] {
  { is_directed: false, adj: Map([]), node_order: [], num_edges: 0, }
}

///|
/// Insert `node` into the graph if it is not already present.
pub fn[N : Eq + Hash, E] Graph::add_node(self : Graph[N, E], node : N) -> Unit {
  if !self.adj.contains(node) {
    self.adj[node] = []
    self.node_order.push(node)
  }
}

///|
/// Insert an edge from `from` to `to` carrying payload `edge`, auto-creating endpoints if absent.
/// In undirected graphs, the symmetric reverse edge is also recorded.
pub fn[N : Eq + Hash, E] Graph::add_edge(
  self : Graph[N, E],
  from : N,
  to : N,
  edge : E,
) -> Unit {
  self.add_node(from)
  self.add_node(to)
  match self.adj.get(from) {
    Some(list) => list.push((to, edge))
    None => ()
  }
  if !self.is_directed && from != to {
    match self.adj.get(to) {
      Some(list) => list.push((from, edge))
      None => ()
    }
  }
  self.num_edges += 1
}

///|
/// Return `true` when `node` exists in the graph.
pub fn[N : Eq + Hash, E] Graph::has_node(self : Graph[N, E], node : N) -> Bool {
  self.adj.contains(node)
}

///|
/// Return `true` when an edge from `from` to `to` exists in the graph.
pub fn[N : Eq + Hash, E] Graph::has_edge(
  self : Graph[N, E],
  from : N,
  to : N,
) -> Bool {
  match self.adj.get(from) {
    None => false
    Some(list) => {
      for pair in list {
        if pair.0 == to {
          return true
        }
      }
      false
    }
  }
}

///|
/// Return the number of nodes in the graph.
pub fn[N, E] Graph::node_count(self : Graph[N, E]) -> Int32 {
  self.node_order.length()
}

///|
/// Return the number of edges added to the graph.
pub fn[N, E] Graph::edge_count(self : Graph[N, E]) -> Int32 {
  self.num_edges
}

///|
/// Return all nodes in insertion order.
pub fn[N, E] Graph::nodes(self : Graph[N, E]) -> Array[N] {
  self.node_order.copy()
}

///|
/// Return outgoing neighbors `(target, edge)` for `node` (empty if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::neighbors(
  self : Graph[N, E],
  node : N,
) -> Array[(N, E)] {
  match self.adj.get(node) {
    Some(list) => list.copy()
    None => []
  }
}

///|
/// Return the in-degree of `node` (`0` if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::in_degree(
  self : Graph[N, E],
  node : N,
) -> Int32 {
  if !self.adj.contains(node) {
    return 0
  }
  if !self.is_directed {
    return self.out_degree(node)
  }
  let mut deg = 0
  for u in self.node_order {
    match self.adj.get(u) {
      Some(list) =>
        for pair in list {
          if pair.0 == node {
            deg += 1
          }
        }
      None => ()
    }
  }
  deg
}

///|
/// Return the out-degree of `node` (`0` if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::out_degree(
  self : Graph[N, E],
  node : N,
) -> Int32 {
  match self.adj.get(node) {
    Some(list) => list.length()
    None => 0
  }
}

///|
/// Perform breadth-first traversal starting from `start`, returning visited nodes in discovery order.
pub fn[N : Eq + Hash, E] Graph::bfs(self : Graph[N, E], start : N) -> Array[N] {
  if !self.adj.contains(start) {
    return []
  }
  let visited : Map[N, Bool] = Map([])
  let queue : @deque.Deque[N] = @deque.Deque([])
  let out : Array[N] = []
  visited[start] = true
  queue.push_back(start)
  while !queue.is_empty() {
    match queue.pop_front() {
      None => break
      Some(cur) => {
        out.push(cur)
        match self.adj.get(cur) {
          Some(list) =>
            for pair in list {
              let next = pair.0
              if !visited.contains(next) {
                visited[next] = true
                queue.push_back(next)
              }
            }
          None => ()
        }
      }
    }
  }
  out
}

///|
/// Perform depth-first traversal starting from `start`, returning visited nodes in discovery order.
pub fn[N : Eq + Hash, E] Graph::dfs(self : Graph[N, E], start : N) -> Array[N] {
  if !self.adj.contains(start) {
    return []
  }
  let visited : Map[N, Bool] = Map([])
  let stack : Array[N] = [start]
  let out : Array[N] = []
  while !stack.is_empty() {
    match stack.pop() {
      None => break
      Some(cur) =>
        if !visited.contains(cur) {
          visited[cur] = true
          out.push(cur)
          match self.adj.get(cur) {
            Some(list) => {
              let mut i = list.length() - 1
              while i >= 0 {
                let next = list[i].0
                if !visited.contains(next) {
                  stack.push(next)
                }
                i -= 1
              }
            }
            None => ()
          }
        }
    }
  }
  out
}

///|
/// Compute a topological ordering using Kahn's algorithm.
/// Returns `Ok(sorted_nodes)` for acyclic graphs, or `Err(remaining_cycle_nodes)` when a cycle exists.
pub fn[N : Eq + Hash, E] Graph::topo_sort(
  self : Graph[N, E],
) -> Result[Array[N], Array[N]] {
  let in_deg : Map[N, Int32] = Map([])
  for n in self.node_order {
    in_deg[n] = 0
  }
  for u in self.node_order {
    match self.adj.get(u) {
      Some(list) =>
        for pair in list {
          let v = pair.0
          in_deg[v] = in_deg.get(v).unwrap_or(0) + 1
        }
      None => ()
    }
  }
  let queue : @deque.Deque[N] = @deque.Deque([])
  for n in self.node_order {
    if in_deg.get(n).unwrap_or(0) == 0 {
      queue.push_back(n)
    }
  }
  let sorted : Array[N] = []
  let emitted : Map[N, Bool] = Map([])
  while !queue.is_empty() {
    match queue.pop_front() {
      None => break
      Some(u) => {
        sorted.push(u)
        emitted[u] = true
        match self.adj.get(u) {
          Some(list) =>
            for pair in list {
              let v = pair.0
              let next_deg = in_deg.get(v).unwrap_or(0) - 1
              in_deg[v] = next_deg
              if next_deg == 0 {
                queue.push_back(v)
              }
            }
          None => ()
        }
      }
    }
  }
  if sorted.length() == self.node_order.length() {
    Ok(sorted)
  } else {
    let remaining : Array[N] = []
    for n in self.node_order {
      if !emitted.contains(n) {
        remaining.push(n)
      }
    }
    Err(remaining)
  }
}

///|
/// Return `true` when the graph contains at least one cycle.
pub fn[N : Eq + Hash, E] Graph::has_cycle(self : Graph[N, E]) -> Bool {
  if self.is_directed {
    return self.topo_sort() is Err(_)
  }
  // Undirected cycle detection via iterative DFS with parent tracking.
  let visited : Map[N, Bool] = Map([])
  for start in self.node_order {
    if visited.contains(start) {
      continue
    }
    let stack : Array[(N, N?)] = [(start, None)]
    while !stack.is_empty() {
      match stack.pop() {
        None => break
        Some((cur, parent)) => {
          if visited.contains(cur) {
            continue
          }
          visited[cur] = true
          match self.adj.get(cur) {
            Some(list) => {
              let mut skipped_parent = false
              for pair in list {
                let next = pair.0
                if next == cur {
                  return true
                }
                match parent {
                  Some(p) if next == p && !skipped_parent =>
                    skipped_parent = true
                  _ =>
                    if visited.contains(next) {
                      return true
                    } else {
                      stack.push((next, Some(cur)))
                    }
                }
              }
            }
            None => ()
          }
        }
      }
    }
  }
  false
}

///|
fn[N] heap_push(heap : Array[(Double, N)], item : (Double, N)) -> Unit {
  heap.push(item)
  let mut idx = heap.length() - 1
  while idx > 0 {
    let parent = (idx - 1) / 2
    if heap[idx].0 < heap[parent].0 {
      let tmp = heap[parent]
      heap[parent] = heap[idx]
      heap[idx] = tmp
      idx = parent
    } else {
      break
    }
  }
}

///|
fn[N] heap_pop(heap : Array[(Double, N)]) -> (Double, N)? {
  if heap.is_empty() {
    return None
  }
  let top = heap[0]
  let last = heap.pop()
  match last {
    None => Some(top)
    Some(tail) => {
      if !heap.is_empty() {
        heap[0] = tail
        let n = heap.length()
        let mut idx = 0
        while true {
          let left = idx * 2 + 1
          let right = left + 1
          let mut smallest = idx
          if left < n && heap[left].0 < heap[smallest].0 {
            smallest = left
          }
          if right < n && heap[right].0 < heap[smallest].0 {
            smallest = right
          }
          if smallest != idx {
            let tmp = heap[idx]
            heap[idx] = heap[smallest]
            heap[smallest] = tmp
            idx = smallest
          } else {
            break
          }
        }
      }
      Some(top)
    }
  }
}

///|
/// Compute the shortest path and total distance from `start` to `goal` using Dijkstra's algorithm
/// with non-negative edge weights extracted by `weight`. Returns `None` if unreachable or if a negative/NaN weight is encountered.
pub fn[N : Eq + Hash, E] Graph::dijkstra(
  self : Graph[N, E],
  start : N,
  goal : N,
  weight : (E) -> Double,
) -> (Double, Array[N])? {
  if !self.adj.contains(start) || !self.adj.contains(goal) {
    return None
  }
  if start == goal {
    return Some((0.0, [start]))
  }
  let dist : Map[N, Double] = Map([])
  let prev : Map[N, N] = Map([])
  let heap : Array[(Double, N)] = []
  dist[start] = 0.0
  heap_push(heap, (0.0, start))
  while !heap.is_empty() {
    match heap_pop(heap) {
      None => break
      Some((d, u)) => {
        match dist.get(u) {
          Some(best) if d > best => continue
          _ => ()
        }
        if u == goal {
          let rev : Array[N] = []
          let mut cur = goal
          rev.push(cur)
          while cur != start {
            match prev.get(cur) {
              Some(p) => {
                rev.push(p)
                cur = p
              }
              None => return None
            }
          }
          rev.rev_in_place()
          return Some((d, rev))
        }
        match self.adj.get(u) {
          Some(list) =>
            for pair in list {
              let (v, edge) = pair
              let w = weight(edge)
              if w != w || w < 0.0 {
                return None
              }
              let nd = d + w
              let better = match dist.get(v) {
                None => true
                Some(old) => nd < old
              }
              if better {
                dist[v] = nd
                prev[v] = u
                heap_push(heap, (nd, v))
              }
            }
          None => ()
        }
      }
    }
  }
  None
}
