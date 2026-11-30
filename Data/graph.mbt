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

///|
/// Return a new graph with all directed edge orientations reversed, preserving nodes and insertion order.
/// For undirected graphs, returns an equivalent copy.
pub fn[N : Eq + Hash, E] Graph::reverse(self : Graph[N, E]) -> Graph[N, E] {
  if !self.is_directed {
    let adj_copy : Map[N, Array[(N, E)]] = Map([])
    for u in self.node_order {
      adj_copy[u] = match self.adj.get(u) {
        Some(list) => list.copy()
        None => []
      }
    }
    return {
      is_directed: false,
      adj: adj_copy,
      node_order: self.node_order.copy(),
      num_edges: self.num_edges,
    }
  }
  let rev : Graph[N, E] = Graph::directed()
  for u in self.node_order {
    rev.add_node(u)
  }
  for u in self.node_order {
    match self.adj.get(u) {
      Some(list) =>
        for pair in list {
          rev.add_edge(pair.0, u, pair.1)
        }
      None => ()
    }
  }
  rev
}

///|
/// Find a cycle using three-color DFS back-edge detection, returning an explicit closed cycle path
/// `[u, ..., u]` if a cycle exists, or `None` when the graph is acyclic.
pub fn[N : Eq + Hash, E] Graph::find_cycle(self : Graph[N, E]) -> Array[N]? {
  // Colors: 0 = white (unvisited), 1 = gray (on active path), 2 = black (done).
  let color : Map[N, Int32] = Map([])
  let path : Array[N] = []
  let path_pos : Map[N, Int32] = Map([])
  for start in self.node_order {
    if color.get(start).unwrap_or(0) != 0 {
      continue
    }
    color[start] = 1
    path_pos[start] = path.length()
    path.push(start)
    // Stack frames: (node, next_neighbor_idx, parent_opt, skipped_parent)
    let frames : Array[(N, Int32, N?, Bool)] = [(start, 0, None, false)]
    while !frames.is_empty() {
      let top = frames.length() - 1
      let (u, idx, parent, skipped_parent) = frames[top]
      let neighbors = match self.adj.get(u) {
        Some(list) => list
        None => []
      }
      if idx < neighbors.length() {
        let v = neighbors[idx].0
        if !self.is_directed {
          match parent {
            Some(p) if v == p && !skipped_parent => {
              frames[top] = (u, idx + 1, parent, true)
              continue
            }
            _ => ()
          }
        }
        frames[top] = (u, idx + 1, parent, skipped_parent)
        let c = color.get(v).unwrap_or(0)
        if c == 1 {
          let start_pos = path_pos.get(v).unwrap_or(0)
          let cycle : Array[N] = Array(capacity=path.length() - start_pos + 1)
          let mut i = start_pos
          while i < path.length() {
            cycle.push(path[i])
            i += 1
          }
          cycle.push(v)
          return Some(cycle)
        } else if c == 0 {
          color[v] = 1
          path_pos[v] = path.length()
          path.push(v)
          frames.push((v, 0, Some(u), false))
        }
      } else {
        ignore(frames.pop())
        ignore(path.pop())
        path_pos.remove(u)
        color[u] = 2
      }
    }
  }
  None
}

///|
/// Compute all strongly connected components using iterative Tarjan's linear-time algorithm.
pub fn[N : Eq + Hash, E] Graph::strongly_connected_components(
  self : Graph[N, E],
) -> Array[Array[N]] {
  let mut next_index = 0
  let disc : Map[N, Int32] = Map([])
  let low : Map[N, Int32] = Map([])
  let on_stack : Map[N, Bool] = Map([])
  let tarjan_stack : Array[N] = []
  let sccs : Array[Array[N]] = []
  let call_stack : Array[(N, Int32)] = []
  for start in self.node_order {
    if disc.contains(start) {
      continue
    }
    disc[start] = next_index
    low[start] = next_index
    next_index += 1
    tarjan_stack.push(start)
    on_stack[start] = true
    call_stack.push((start, 0))
    while !call_stack.is_empty() {
      let top = call_stack.length() - 1
      let (u, idx) = call_stack[top]
      let neighbors = match self.adj.get(u) {
        Some(list) => list
        None => []
      }
      if idx < neighbors.length() {
        call_stack[top] = (u, idx + 1)
        let v = neighbors[idx].0
        if !disc.contains(v) {
          disc[v] = next_index
          low[v] = next_index
          next_index += 1
          tarjan_stack.push(v)
          on_stack[v] = true
          call_stack.push((v, 0))
        } else if on_stack.get(v).unwrap_or(false) {
          let lu = low.get(u).unwrap_or(0)
          let dv = disc.get(v).unwrap_or(0)
          if dv < lu {
            low[u] = dv
          }
        }
      } else {
        ignore(call_stack.pop())
        if low.get(u) == disc.get(u) {
          let comp : Array[N] = []
          while !tarjan_stack.is_empty() {
            match tarjan_stack.pop() {
              None => break
              Some(w) => {
                on_stack[w] = false
                comp.push(w)
                if w == u {
                  break
                }
              }
            }
          }
          sccs.push(comp)
        }
        if !call_stack.is_empty() {
          let p = call_stack[call_stack.length() - 1].0
          let lp = low.get(p).unwrap_or(0)
          let lu = low.get(u).unwrap_or(0)
          if lu < lp {
            low[p] = lu
          }
        }
      }
    }
  }
  sccs
}
