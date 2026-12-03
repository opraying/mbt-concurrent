/// - **Overlay**: builder-values — Value-keyed directed/undirected `Graph[N, E]` with Effect-style node/edge queries and mutation, BFS/DFS/post-order/topological traversals, connectivity, shortest paths (Dijkstra, A*, Bellman-Ford, Floyd-Warshall), spanning forests, set operations, and GraphViz/Mermaid export.

///|
/// Directed or undirected adjacency-list graph with nodes `N` and edge payloads `E`.
///
/// Nodes are identified by their value (`Eq + Hash`) rather than by Effect's numeric
/// `NodeIndex`; edges are addressed by their endpoints and parallel edges are allowed.
/// The graph is mutable in place, so Effect's `mutate`/`beginMutation`/`endMutation`
/// ceremony is not needed (use `copy` to keep a snapshot).
pub struct Graph[N, E] {
  priv is_directed : Bool
  priv mut adj : Map[N, Array[(N, E)]]
  priv mut radj : Map[N, Array[(N, E)]]
  priv mut node_order : Array[N]
  priv mut edge_list : Array[GraphEdge[N, E]]
}

///|
/// One edge of a `Graph[N, E]`: its `source` and `target` nodes and its payload `data`.
/// For undirected graphs the orientation is the one the edge was added with unless stated otherwise.
#derive(Eq, @debug.Debug)
pub struct GraphEdge[N, E] {
  source : N
  target : N
  data : E
}

///|
/// Which edges a query or traversal follows from a node: `Outgoing` (source to target),
/// `Incoming` (target to source) or `Undirected` (both). Undirected graphs treat all three alike.
#derive(Eq, @debug.Debug)
pub(all) enum GraphDirection {
  Outgoing
  Incoming
  Undirected
}

///|
/// Structured error raised by graph algorithms whose input is invalid.
#derive(Eq, @debug.Debug)
pub(all) suberror GraphError {
  /// A negative-weight cycle makes the requested shortest path undefined.
  NegativeCycle
  /// An edge weight was `NaN` or negative infinity.
  InvalidWeight
  /// The operation requires an acyclic graph.
  Cyclic
  /// Two graphs of different kinds (directed vs undirected) were combined, or the
  /// operation does not support this graph's kind (e.g. a minimum spanning forest of a
  /// directed graph, or a maximum flow on an undirected one).
  KindMismatch
}

///|
pub impl Show for GraphError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend GraphError with Show::{output}

///|
let graph_infinity : Double = 0x7FF0000000000000L.reinterpret_as_double()

///|
fn[N : Eq + Hash, E] Graph::with_kind(is_directed : Bool) -> Graph[N, E] {
  { is_directed, adj: Map([]), radj: Map([]), node_order: [], edge_list: [], }
}

///|
/// Construct an empty directed `Graph[N, E]`.
pub fn[N : Eq + Hash, E] Graph::directed() -> Graph[N, E] {
  Graph::with_kind(true)
}

///|
/// Construct an empty undirected `Graph[N, E]`.
pub fn[N : Eq + Hash, E] Graph::undirected() -> Graph[N, E] {
  Graph::with_kind(false)
}

///|
/// Return `true` for a directed graph and `false` for an undirected one.
pub fn[N, E] Graph::is_directed(self : Graph[N, E]) -> Bool {
  self.is_directed
}

///|
/// Return an independent structural copy (same kind, nodes and edges in the same order).
pub fn[N : Eq + Hash, E] Graph::copy(self : Graph[N, E]) -> Graph[N, E] {
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  out.reset(self.node_order, self.edge_list)
  out
}

///|
/// Replace the whole content by `nodes` (deduplicated, in order) and `edges` (in order).
fn[N : Eq + Hash, E] Graph::reset(
  self : Graph[N, E],
  nodes : Array[N],
  edges : Array[GraphEdge[N, E]],
) -> Unit {
  self.adj = Map([])
  self.radj = Map([])
  self.node_order = []
  self.edge_list = []
  for n in nodes {
    self.add_node(n)
  }
  for e in edges {
    self.add_edge(e.source, e.target, e.data)
  }
}

///|
/// Outgoing adjacency of `node` (incident adjacency for undirected graphs); not a copy.
fn[N : Eq + Hash, E] Graph::outs(self : Graph[N, E], node : N) -> Array[(N, E)] {
  match self.adj.get(node) {
    Some(list) => list
    None => []
  }
}

///|
/// Incoming adjacency `(source, edge)` of `node` (incident adjacency for undirected graphs); not a copy.
fn[N : Eq + Hash, E] Graph::ins(self : Graph[N, E], node : N) -> Array[(N, E)] {
  let table = if self.is_directed { self.radj } else { self.adj }
  match table.get(node) {
    Some(list) => list
    None => []
  }
}

///|
/// Primary and secondary adjacency lists followed from `node` for `direction`.
fn[N : Eq + Hash, E] Graph::adjacent(
  self : Graph[N, E],
  node : N,
  direction : GraphDirection,
) -> (Array[(N, E)], Array[(N, E)]) {
  if !self.is_directed {
    return (self.outs(node), [])
  }
  match direction {
    Outgoing => (self.outs(node), [])
    Incoming => (self.ins(node), [])
    Undirected => (self.outs(node), self.ins(node))
  }
}

///|
/// Dense position of every node in insertion order.
fn[N : Eq + Hash, E] Graph::index_map(self : Graph[N, E]) -> Map[N, Int32] {
  let index : Map[N, Int32] = Map([])
  for i in 0..<self.node_order.length() {
    index[self.node_order[i]] = i
  }
  index
}

///|
/// Insert `node` into the graph if it is not already present.
pub fn[N : Eq + Hash, E] Graph::add_node(self : Graph[N, E], node : N) -> Unit {
  if !self.adj.contains(node) {
    self.adj[node] = []
    if self.is_directed {
      self.radj[node] = []
    }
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
  self.outs(from).push((to, edge))
  if self.is_directed {
    self.ins(to).push((from, edge))
  } else if from != to {
    self.outs(to).push((from, edge))
  }
  self.edge_list.push({ source: from, target: to, data: edge, })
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
  for pair in self.outs(from) {
    if pair.0 == to {
      return true
    }
  }
  false
}

///|
/// Return the number of nodes in the graph.
pub fn[N, E] Graph::node_count(self : Graph[N, E]) -> Int32 {
  self.node_order.length()
}

///|
/// Return the number of edges in the graph (an undirected edge counts once).
pub fn[N, E] Graph::edge_count(self : Graph[N, E]) -> Int32 {
  self.edge_list.length()
}

///|
/// Return all nodes in insertion order.
pub fn[N, E] Graph::nodes(self : Graph[N, E]) -> Array[N] {
  self.node_order.copy()
}

///|
/// Return all edges in insertion order, each with the orientation it was added with.
pub fn[N, E] Graph::edges(self : Graph[N, E]) -> Array[GraphEdge[N, E]] {
  self.edge_list.copy()
}

///|
/// Return outgoing neighbors `(target, edge)` for `node` (empty if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::neighbors(
  self : Graph[N, E],
  node : N,
) -> Array[(N, E)] {
  self.outs(node).copy()
}

///|
/// Return the in-degree of `node` (`0` if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::in_degree(
  self : Graph[N, E],
  node : N,
) -> Int32 {
  self.ins(node).length()
}

///|
/// Return the out-degree of `node` (`0` if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::out_degree(
  self : Graph[N, E],
  node : N,
) -> Int32 {
  self.outs(node).length()
}

///|
/// Return the degree of `node`: the number of incident edge ends for undirected graphs, and
/// `in_degree + out_degree` for directed graphs (`0` if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::degree(self : Graph[N, E], node : N) -> Int32 {
  if self.is_directed {
    self.outs(node).length() + self.ins(node).length()
  } else {
    self.outs(node).length()
  }
}

///|
fn[N : Eq + Hash, E] graph_unique_nodes(
  first : Array[(N, E)],
  second : Array[(N, E)],
) -> Array[N] {
  let seen : Map[N, Bool] = Map([])
  let out : Array[N] = []
  for pair in first {
    if !seen.contains(pair.0) {
      seen[pair.0] = true
      out.push(pair.0)
    }
  }
  for pair in second {
    if !seen.contains(pair.0) {
      seen[pair.0] = true
      out.push(pair.0)
    }
  }
  out
}

///|
/// Return the distinct nodes reachable from `node` over one edge in `direction`
/// (parallel edges collapse; empty if `node` is absent).
pub fn[N : Eq + Hash, E] Graph::neighbors_directed(
  self : Graph[N, E],
  node : N,
  direction : GraphDirection,
) -> Array[N] {
  let (primary, secondary) = self.adjacent(node, direction)
  graph_unique_nodes(primary, secondary)
}

///|
/// Return the distinct targets of the edges leaving `node` (all neighbors for undirected graphs).
pub fn[N : Eq + Hash, E] Graph::successors(
  self : Graph[N, E],
  node : N,
) -> Array[N] {
  self.neighbors_directed(node, Outgoing)
}

///|
/// Return the distinct sources of the edges entering `node` (all neighbors for undirected graphs).
pub fn[N : Eq + Hash, E] Graph::predecessors(
  self : Graph[N, E],
  node : N,
) -> Array[N] {
  self.neighbors_directed(node, Incoming)
}

///|
/// Return the edges leaving `node` as `{ source: node, target, data }`, in insertion order.
/// For undirected graphs these are the incident edges oriented away from `node`.
pub fn[N : Eq + Hash, E] Graph::outgoing_edges(
  self : Graph[N, E],
  node : N,
) -> Array[GraphEdge[N, E]] {
  let list = self.outs(node)
  let out : Array[GraphEdge[N, E]] = Array(capacity=list.length())
  for pair in list {
    out.push({ source: node, target: pair.0, data: pair.1, })
  }
  out
}

///|
/// Return the edges entering `node` as `{ source, target: node, data }`, in insertion order.
/// For undirected graphs these are the incident edges oriented toward `node`.
pub fn[N : Eq + Hash, E] Graph::incoming_edges(
  self : Graph[N, E],
  node : N,
) -> Array[GraphEdge[N, E]] {
  let list = self.ins(node)
  let out : Array[GraphEdge[N, E]] = Array(capacity=list.length())
  for pair in list {
    out.push({ source: pair.0, target: node, data: pair.1, })
  }
  out
}

///|
/// Return every edge touching `node` (as source or target) once, in insertion order and with
/// its original orientation; a self-loop is listed once.
pub fn[N : Eq, E] Graph::incident_edges(
  self : Graph[N, E],
  node : N,
) -> Array[GraphEdge[N, E]] {
  let out : Array[GraphEdge[N, E]] = []
  for e in self.edge_list {
    if e.source == node || e.target == node {
      out.push(e)
    }
  }
  out
}

///|
/// Return all (parallel) edges from `source` to `target`, oriented `source -> target`.
/// Undirected graphs match either orientation.
pub fn[N : Eq + Hash, E] Graph::edges_between(
  self : Graph[N, E],
  source : N,
  target : N,
) -> Array[GraphEdge[N, E]] {
  let out : Array[GraphEdge[N, E]] = []
  for pair in self.outs(source) {
    if pair.0 == target {
      out.push({ source, target, data: pair.1, })
    }
  }
  out
}

///|
/// Return the payload of the first edge from `from` to `to`, or `None` when there is none.
pub fn[N : Eq + Hash, E] Graph::get_edge(
  self : Graph[N, E],
  from : N,
  to : N,
) -> E? {
  for pair in self.outs(from) {
    if pair.0 == to {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Return the first node (in insertion order) satisfying `predicate`.
pub fn[N, E] Graph::find_node(
  self : Graph[N, E],
  predicate : (N) -> Bool,
) -> N? {
  for n in self.node_order {
    if predicate(n) {
      return Some(n)
    }
  }
  None
}

///|
/// Return every node satisfying `predicate`, in insertion order.
pub fn[N, E] Graph::find_nodes(
  self : Graph[N, E],
  predicate : (N) -> Bool,
) -> Array[N] {
  let out : Array[N] = []
  for n in self.node_order {
    if predicate(n) {
      out.push(n)
    }
  }
  out
}

///|
/// Return the first edge (in insertion order) satisfying `predicate`.
pub fn[N, E] Graph::find_edge(
  self : Graph[N, E],
  predicate : (GraphEdge[N, E]) -> Bool,
) -> GraphEdge[N, E]? {
  for e in self.edge_list {
    if predicate(e) {
      return Some(e)
    }
  }
  None
}

///|
/// Return every edge satisfying `predicate`, in insertion order.
pub fn[N, E] Graph::find_edges(
  self : Graph[N, E],
  predicate : (GraphEdge[N, E]) -> Bool,
) -> Array[GraphEdge[N, E]] {
  let out : Array[GraphEdge[N, E]] = []
  for e in self.edge_list {
    if predicate(e) {
      out.push(e)
    }
  }
  out
}

///|
/// Return the nodes without edges in `direction` (default `Outgoing`: sinks; `Incoming`:
/// sources; `Undirected`: isolated nodes), in insertion order.
pub fn[N : Eq + Hash, E] Graph::externals(
  self : Graph[N, E],
  direction~ : GraphDirection = Outgoing,
) -> Array[N] {
  let out : Array[N] = []
  for n in self.node_order {
    let (primary, secondary) = self.adjacent(n, direction)
    if primary.is_empty() && secondary.is_empty() {
      out.push(n)
    }
  }
  out
}

// ---------------------------------------------------------------------------
// In-place mutation (O(V + E) rebuilds; node and edge insertion order is kept)
// ---------------------------------------------------------------------------

///|
/// Rebuild the graph mapping every node through `f` (called once per node, in order):
/// `None` drops the node with its incident edges, equal results merge.
fn[N : Eq + Hash, E] Graph::rebuild_nodes(
  self : Graph[N, E],
  f : (N) -> N?,
) -> Unit {
  let mapping : Map[N, N?] = Map([])
  let nodes : Array[N] = []
  for n in self.node_order {
    let mapped = f(n)
    mapping[n] = mapped
    match mapped {
      Some(m) => nodes.push(m)
      None => ()
    }
  }
  let edges : Array[GraphEdge[N, E]] = []
  for e in self.edge_list {
    match (mapping.get(e.source), mapping.get(e.target)) {
      (Some(Some(source)), Some(Some(target))) =>
        edges.push({ source, target, data: e.data, })
      _ => ()
    }
  }
  self.reset(nodes, edges)
}

///|
/// Rebuild the graph mapping every edge through `f` (called once per edge, in order);
/// `None` drops the edge. Nodes are kept.
fn[N : Eq + Hash, E] Graph::rebuild_edges(
  self : Graph[N, E],
  f : (GraphEdge[N, E]) -> E?,
) -> Unit {
  let edges : Array[GraphEdge[N, E]] = []
  for e in self.edge_list {
    match f(e) {
      Some(data) => edges.push({ source: e.source, target: e.target, data, })
      None => ()
    }
  }
  self.reset(self.node_order, edges)
}

///|
fn[N : Eq, E] Graph::edge_joins(
  self : Graph[N, E],
  e : GraphEdge[N, E],
  from : N,
  to : N,
) -> Bool {
  (e.source == from && e.target == to) ||
  (!self.is_directed && e.source == to && e.target == from)
}

///|
/// Remove `node` and all its incident edges; returns `true` when the node was present.
pub fn[N : Eq + Hash, E] Graph::remove_node(
  self : Graph[N, E],
  node : N,
) -> Bool {
  if !self.adj.contains(node) {
    return false
  }
  self.rebuild_nodes(n => if n == node { None } else { Some(n) })
  true
}

///|
/// Remove every listed node (absent ones are ignored) together with their incident edges.
pub fn[N : Eq + Hash, E] Graph::remove_nodes(
  self : Graph[N, E],
  nodes : ArrayView[N],
) -> Unit {
  let doomed : Map[N, Bool] = Map([])
  for n in nodes {
    if self.adj.contains(n) {
      doomed[n] = true
    }
  }
  if !doomed.is_empty() {
    self.rebuild_nodes(n => if doomed.contains(n) { None } else { Some(n) })
  }
}

///|
/// Remove all (parallel) edges from `from` to `to` (either orientation for undirected graphs),
/// keeping the endpoints; returns `true` when at least one edge was removed.
pub fn[N : Eq + Hash, E] Graph::remove_edge(
  self : Graph[N, E],
  from : N,
  to : N,
) -> Bool {
  if !self.has_edge(from, to) {
    return false
  }
  self.rebuild_edges(e => {
    if self.edge_joins(e, from, to) {
      None
    } else {
      Some(e.data)
    }
  })
  true
}

///|
/// Remove the edges joining each listed `(from, to)` pair (see `remove_edge`); unknown pairs are ignored.
pub fn[N : Eq + Hash, E] Graph::remove_edges(
  self : Graph[N, E],
  pairs : ArrayView[(N, N)],
) -> Unit {
  let mut any = false
  for pair in pairs {
    if self.has_edge(pair.0, pair.1) {
      any = true
      break
    }
  }
  if !any {
    return
  }
  self.rebuild_edges(e => {
    for pair in pairs {
      if self.edge_joins(e, pair.0, pair.1) {
        return None
      }
    }
    Some(e.data)
  })
}

///|
/// Replace `node` by `f(node)`, keeping its position and edges; a no-op when `node` is absent.
/// If the new value equals another existing node the two are merged.
pub fn[N : Eq + Hash, E] Graph::update_node(
  self : Graph[N, E],
  node : N,
  f : (N) -> N,
) -> Unit {
  if self.adj.contains(node) {
    self.rebuild_nodes(n => if n == node { Some(f(n)) } else { Some(n) })
  }
}

///|
/// Replace the payload of every (parallel) edge from `from` to `to` by `f(payload)`
/// (either orientation for undirected graphs); a no-op when no such edge exists.
pub fn[N : Eq + Hash, E] Graph::update_edge(
  self : Graph[N, E],
  from : N,
  to : N,
  f : (E) -> E,
) -> Unit {
  if self.has_edge(from, to) {
    self.rebuild_edges(e => {
      if self.edge_joins(e, from, to) {
        Some(f(e.data))
      } else {
        Some(e.data)
      }
    })
  }
}

///|
/// Replace every node `n` by `f(n)` in place, keeping order and edges.
/// Nodes mapped to equal values are merged (their edges are kept and may become self-loops).
pub fn[N : Eq + Hash, E] Graph::map_nodes(
  self : Graph[N, E],
  f : (N) -> N,
) -> Unit {
  self.rebuild_nodes(n => Some(f(n)))
}

///|
/// Replace every edge payload `e` by `f(e)` in place.
pub fn[N : Eq + Hash, E] Graph::map_edges(
  self : Graph[N, E],
  f : (E) -> E,
) -> Unit {
  self.rebuild_edges(e => Some(f(e.data)))
}

///|
/// Keep the nodes satisfying `predicate`; the others are removed with their incident edges.
pub fn[N : Eq + Hash, E] Graph::filter_nodes(
  self : Graph[N, E],
  predicate : (N) -> Bool,
) -> Unit {
  self.rebuild_nodes(n => if predicate(n) { Some(n) } else { None })
}

///|
/// Keep the edges whose payload satisfies `predicate`; nodes are kept even when isolated.
pub fn[N : Eq + Hash, E] Graph::filter_edges(
  self : Graph[N, E],
  predicate : (E) -> Bool,
) -> Unit {
  self.rebuild_edges(e => if predicate(e.data) { Some(e.data) } else { None })
}

///|
/// Replace every node `n` by `m` when `f(n)` is `Some(m)` and remove it (with its incident
/// edges) when `f(n)` is `None`. Nodes mapped to equal values are merged.
pub fn[N : Eq + Hash, E] Graph::filter_map_nodes(
  self : Graph[N, E],
  f : (N) -> N?,
) -> Unit {
  self.rebuild_nodes(f)
}

///|
/// Replace every edge payload `e` by `d` when `f(e)` is `Some(d)` and remove the edge when
/// `f(e)` is `None`; nodes are kept even when isolated.
pub fn[N : Eq + Hash, E] Graph::filter_map_edges(
  self : Graph[N, E],
  f : (E) -> E?,
) -> Unit {
  self.rebuild_edges(e => f(e.data))
}

///|
/// Return a new graph with all directed edge orientations reversed, preserving nodes and insertion order.
/// For undirected graphs, returns an equivalent copy.
pub fn[N : Eq + Hash, E] Graph::reverse(self : Graph[N, E]) -> Graph[N, E] {
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for u in self.node_order {
    out.add_node(u)
  }
  for e in self.edge_list {
    if self.is_directed {
      out.add_edge(e.target, e.source, e.data)
    } else {
      out.add_edge(e.source, e.target, e.data)
    }
  }
  out
}

// ---------------------------------------------------------------------------
// Traversals
// ---------------------------------------------------------------------------

///|
/// Existing start nodes, deduplicated, in the given order.
fn[N : Eq + Hash, E] Graph::start_nodes(
  self : Graph[N, E],
  first : N?,
  more : ArrayView[N],
) -> Array[N] {
  let seen : Map[N, Bool] = Map([])
  let out : Array[N] = []
  match first {
    Some(n) =>
      if self.adj.contains(n) {
        seen[n] = true
        out.push(n)
      }
    None => ()
  }
  for n in more {
    if self.adj.contains(n) && !seen.contains(n) {
      seen[n] = true
      out.push(n)
    }
  }
  out
}

///|
fn graph_radius_limit(radius : Int32?) -> Int32 {
  match radius {
    None => -1
    Some(r) => if r < 0 { 0 } else { r }
  }
}

///|
/// Breadth-first order from `starts`; `limit < 0` means unbounded depth.
fn[N : Eq + Hash, E] Graph::bfs_order(
  self : Graph[N, E],
  starts : Array[N],
  direction : GraphDirection,
  limit : Int32,
) -> Array[N] {
  let visited : Map[N, Bool] = Map([])
  let queue : @deque.Deque[(N, Int32)] = @deque.Deque([])
  let out : Array[N] = []
  for s in starts {
    if !visited.contains(s) {
      visited[s] = true
      queue.push_back((s, 0))
    }
  }
  while queue.pop_front() is Some((cur, depth)) {
    out.push(cur)
    if limit >= 0 && depth >= limit {
      continue
    }
    let (primary, secondary) = self.adjacent(cur, direction)
    for pair in primary {
      if !visited.contains(pair.0) {
        visited[pair.0] = true
        queue.push_back((pair.0, depth + 1))
      }
    }
    for pair in secondary {
      if !visited.contains(pair.0) {
        visited[pair.0] = true
        queue.push_back((pair.0, depth + 1))
      }
    }
  }
  out
}

///|
/// Nodes within `limit` edges of `starts`, or `None` when unbounded.
fn[N : Eq + Hash, E] Graph::reach_set(
  self : Graph[N, E],
  starts : Array[N],
  direction : GraphDirection,
  limit : Int32,
) -> Map[N, Bool]? {
  if limit < 0 {
    return None
  }
  let reached : Map[N, Bool] = Map([])
  for n in self.bfs_order(starts, direction, limit) {
    reached[n] = true
  }
  Some(reached)
}

///|
/// Perform breadth-first traversal starting from `start`, returning visited nodes in discovery order.
pub fn[N : Eq + Hash, E] Graph::bfs(self : Graph[N, E], start : N) -> Array[N] {
  self.bfs_with(start)
}

///|
/// Perform breadth-first traversal starting from `start`, returning visited nodes in discovery order.
///
/// `more_starts` adds further start nodes (queued after `start`), `direction` selects which edges
/// are followed (default `Outgoing`) and `radius` bounds the edge distance from the start nodes
/// (negative values count as `0`). Start nodes absent from the graph are ignored.
pub fn[N : Eq + Hash, E] Graph::bfs_with(
  self : Graph[N, E],
  start : N,
  more_starts~ : ArrayView[N] = [],
  direction~ : GraphDirection = Outgoing,
  radius? : Int32,
) -> Array[N] {
  self.bfs_order(
    self.start_nodes(Some(start), more_starts),
    direction,
    graph_radius_limit(radius),
  )
}

///|
/// Perform depth-first traversal starting from `start`, returning visited nodes in discovery order.
pub fn[N : Eq + Hash, E] Graph::dfs(self : Graph[N, E], start : N) -> Array[N] {
  self.dfs_with(start)
}

///|
/// Perform depth-first traversal starting from `start`, returning visited nodes in discovery order.
///
/// `more_starts` adds further start nodes (explored after `start`), `direction` selects which
/// edges are followed (default `Outgoing`) and `radius` restricts the traversal to nodes within
/// that edge distance of the start nodes (negative values count as `0`). Start nodes absent from
/// the graph are ignored.
pub fn[N : Eq + Hash, E] Graph::dfs_with(
  self : Graph[N, E],
  start : N,
  more_starts~ : ArrayView[N] = [],
  direction~ : GraphDirection = Outgoing,
  radius? : Int32,
) -> Array[N] {
  let starts = self.start_nodes(Some(start), more_starts)
  let reached = self.reach_set(starts, direction, graph_radius_limit(radius))
  let allowed = (n : N) => {
    match reached {
      Some(set) => set.contains(n)
      None => true
    }
  }
  let visited : Map[N, Bool] = Map([])
  let stack : Array[N] = starts.rev()
  let out : Array[N] = []
  while stack.pop() is Some(cur) {
    if visited.contains(cur) {
      continue
    }
    visited[cur] = true
    out.push(cur)
    let (primary, secondary) = self.adjacent(cur, direction)
    for list in [secondary, primary] {
      let mut i = list.length() - 1
      while i >= 0 {
        let next = list[i].0
        if !visited.contains(next) && allowed(next) {
          stack.push(next)
        }
        i -= 1
      }
    }
  }
  out
}

///|
/// Perform depth-first traversal from `starts` (one after the other), returning nodes in
/// post-order: every node appears after the nodes first discovered through it.
///
/// `direction` selects which edges are followed (default `Outgoing`) and `radius` restricts the
/// traversal to nodes within that edge distance of the start nodes. Start nodes absent from the
/// graph are ignored. On an acyclic graph, the reverse of the post-order from all sources is a
/// topological order.
pub fn[N : Eq + Hash, E] Graph::dfs_post_order(
  self : Graph[N, E],
  starts : ArrayView[N],
  direction~ : GraphDirection = Outgoing,
  radius? : Int32,
) -> Array[N] {
  let starts = self.start_nodes(None, starts)
  let reached = self.reach_set(starts, direction, graph_radius_limit(radius))
  let discovered : Map[N, Bool] = Map([])
  let frames : Array[(N, Array[(N, E)], Array[(N, E)], Int32)] = []
  let out : Array[N] = []
  let push = (n : N) => {
    let allowed = match reached {
      Some(set) => set.contains(n)
      None => true
    }
    if allowed && !discovered.contains(n) {
      discovered[n] = true
      let (primary, secondary) = self.adjacent(n, direction)
      frames.push((n, primary, secondary, 0))
    }
  }
  for s in starts {
    push(s)
    while !frames.is_empty() {
      let top = frames.length() - 1
      let (node, primary, secondary, idx) = frames[top]
      if idx < primary.length() {
        frames[top] = (node, primary, secondary, idx + 1)
        push(primary[idx].0)
      } else if idx - primary.length() < secondary.length() {
        frames[top] = (node, primary, secondary, idx + 1)
        push(secondary[idx - primary.length()].0)
      } else {
        ignore(frames.pop())
        out.push(node)
      }
    }
  }
  out
}

///|
/// Compute a topological ordering using Kahn's algorithm.
/// Returns `Ok(sorted_nodes)` for acyclic graphs, or `Err(remaining_cycle_nodes)` when a cycle exists.
#alias(topo)
pub fn[N : Eq + Hash, E] Graph::topo_sort(
  self : Graph[N, E],
) -> Result[Array[N], Array[N]] {
  self.topo_sort_with()
}

///|
/// Compute a topological ordering using Kahn's algorithm with optional preferred `initials`.
/// Returns `Ok(sorted_nodes)` for acyclic graphs, or `Err(remaining_cycle_nodes)` when a cycle exists.
///
/// `initials` lists zero in-degree nodes to emit first (in that order) before the remaining
/// sources in insertion order; entries that are absent or have incoming edges are ignored.
#alias(topo_with)
pub fn[N : Eq + Hash, E] Graph::topo_sort_with(
  self : Graph[N, E],
  initials~ : ArrayView[N] = [],
) -> Result[Array[N], Array[N]] {
  let in_deg : Map[N, Int32] = Map([])
  for n in self.node_order {
    in_deg[n] = 0
  }
  for u in self.node_order {
    for pair in self.outs(u) {
      let v = pair.0
      in_deg[v] = in_deg.get(v).unwrap_or(0) + 1
    }
  }
  let queue : @deque.Deque[N] = @deque.Deque([])
  let queued : Map[N, Bool] = Map([])
  for n in initials {
    if in_deg.get(n) == Some(0) && !queued.contains(n) {
      queued[n] = true
      queue.push_back(n)
    }
  }
  for n in self.node_order {
    if in_deg.get(n).unwrap_or(0) == 0 && !queued.contains(n) {
      queue.push_back(n)
    }
  }
  let sorted : Array[N] = []
  let emitted : Map[N, Bool] = Map([])
  while queue.pop_front() is Some(u) {
    sorted.push(u)
    emitted[u] = true
    for pair in self.outs(u) {
      let v = pair.0
      let next_deg = in_deg.get(v).unwrap_or(0) - 1
      in_deg[v] = next_deg
      if next_deg == 0 {
        queue.push_back(v)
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

///|
/// Return `true` when the graph contains no cycle (a self-loop is a cycle; in undirected graphs
/// parallel edges form a cycle too).
pub fn[N : Eq + Hash, E] Graph::is_acyclic(self : Graph[N, E]) -> Bool {
  !self.has_cycle()
}

///|
/// Return `true` when the nodes can be split into two sets with no edge inside a set
/// (edge direction is ignored; a self-loop makes the graph non-bipartite).
pub fn[N : Eq + Hash, E] Graph::is_bipartite(self : Graph[N, E]) -> Bool {
  let color : Map[N, Bool] = Map([])
  let queue : @deque.Deque[N] = @deque.Deque([])
  for start in self.node_order {
    if color.contains(start) {
      continue
    }
    color[start] = false
    queue.push_back(start)
    while queue.pop_front() is Some(cur) {
      let cur_color = color.get(cur).unwrap_or(false)
      let (primary, secondary) = self.adjacent(cur, Undirected)
      for list in [primary, secondary] {
        for pair in list {
          match color.get(pair.0) {
            None => {
              color[pair.0] = !cur_color
              queue.push_back(pair.0)
            }
            Some(c) => if c == cur_color { return false }
          }
        }
      }
    }
  }
  true
}

///|
/// Return the minimum number of edges from `source` to every node reachable in `direction`
/// (default `Outgoing`), `source` itself included with distance `0`. Keys follow node insertion
/// order; the map is empty when `source` is absent.
pub fn[N : Eq + Hash, E] Graph::unweighted_distances(
  self : Graph[N, E],
  source : N,
  direction~ : GraphDirection = Outgoing,
) -> Map[N, Int32] {
  let out : Map[N, Int32] = Map([])
  if !self.adj.contains(source) {
    return out
  }
  let dist : Map[N, Int32] = Map([])
  let queue : @deque.Deque[N] = @deque.Deque([])
  dist[source] = 0
  queue.push_back(source)
  while queue.pop_front() is Some(cur) {
    let d = dist.get(cur).unwrap_or(0)
    let (primary, secondary) = self.adjacent(cur, direction)
    for list in [primary, secondary] {
      for pair in list {
        if !dist.contains(pair.0) {
          dist[pair.0] = d + 1
          queue.push_back(pair.0)
        }
      }
    }
  }
  for n in self.node_order {
    match dist.get(n) {
      Some(d) => out[n] = d
      None => ()
    }
  }
  out
}

///|
/// Return `true` when `target` is reachable from `source` following edges in `direction`
/// (default `Outgoing`). A node always reaches itself; absent nodes are never reachable.
pub fn[N : Eq + Hash, E] Graph::has_path(
  self : Graph[N, E],
  source : N,
  target : N,
  direction~ : GraphDirection = Outgoing,
) -> Bool {
  if !self.adj.contains(source) || !self.adj.contains(target) {
    return false
  }
  if source == target {
    return true
  }
  let visited : Map[N, Bool] = Map([])
  let queue : @deque.Deque[N] = @deque.Deque([])
  visited[source] = true
  queue.push_back(source)
  while queue.pop_front() is Some(cur) {
    let (primary, secondary) = self.adjacent(cur, direction)
    for list in [primary, secondary] {
      for pair in list {
        if pair.0 == target {
          return true
        }
        if !visited.contains(pair.0) {
          visited[pair.0] = true
          queue.push_back(pair.0)
        }
      }
    }
  }
  false
}

///|
/// Return the connected components, ignoring edge direction (so for directed graphs these are
/// the weakly connected components). Components are ordered by their first node in insertion order.
#alias(weakly_connected_components)
pub fn[N : Eq + Hash, E] Graph::connected_components(
  self : Graph[N, E],
) -> Array[Array[N]] {
  let visited : Map[N, Bool] = Map([])
  let components : Array[Array[N]] = []
  for start in self.node_order {
    if visited.contains(start) {
      continue
    }
    let component : Array[N] = []
    let stack : Array[N] = [start]
    while stack.pop() is Some(cur) {
      if visited.contains(cur) {
        continue
      }
      visited[cur] = true
      component.push(cur)
      let (primary, secondary) = self.adjacent(cur, Undirected)
      for list in [primary, secondary] {
        for pair in list {
          if !visited.contains(pair.0) {
            stack.push(pair.0)
          }
        }
      }
    }
    components.push(component)
  }
  components
}

///|
/// Number of nodes reachable from the first node following `direction`.
fn[N : Eq + Hash, E] Graph::reach_count(
  self : Graph[N, E],
  direction : GraphDirection,
) -> Int32 {
  if self.node_order.is_empty() {
    return 0
  }
  self.bfs_order([self.node_order[0]], direction, -1).length()
}

///|
/// Return `true` when the graph has at most one connected component, ignoring edge direction
/// (weak connectivity for directed graphs). The empty graph is connected.
#alias(is_weakly_connected)
pub fn[N : Eq + Hash, E] Graph::is_connected(self : Graph[N, E]) -> Bool {
  self.reach_count(Undirected) == self.node_order.length()
}

///|
/// Return `true` when every node reaches every other node following edge directions
/// (same as `is_connected` for undirected graphs). The empty graph is strongly connected.
pub fn[N : Eq + Hash, E] Graph::is_strongly_connected(
  self : Graph[N, E],
) -> Bool {
  let n = self.node_order.length()
  self.reach_count(Outgoing) == n && self.reach_count(Incoming) == n
}

///|
/// Return `true` when the graph is a tree: non-empty, connected (ignoring edge direction) and
/// with exactly `node_count - 1` edges.
pub fn[N : Eq + Hash, E] Graph::is_tree(self : Graph[N, E]) -> Bool {
  let n = self.node_order.length()
  n > 0 && self.edge_list.length() == n - 1 && self.is_connected()
}

// ---------------------------------------------------------------------------
// Subgraphs and set operations
// ---------------------------------------------------------------------------

///|
/// Return the subgraph induced by `nodes`: the listed nodes present in the graph (in graph
/// order) and every edge whose endpoints are both listed.
pub fn[N : Eq + Hash, E] Graph::induced_subgraph(
  self : Graph[N, E],
  nodes : ArrayView[N],
) -> Graph[N, E] {
  let selected : Map[N, Bool] = Map([])
  for n in nodes {
    selected[n] = true
  }
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for n in self.node_order {
    if selected.contains(n) {
      out.add_node(n)
    }
  }
  for e in self.edge_list {
    if out.has_node(e.source) && out.has_node(e.target) {
      out.add_edge(e.source, e.target, e.data)
    }
  }
  out
}

///|
/// Return the subgraph induced by the nodes within `radius` edges (default `1`) of `node`,
/// following `direction` (default `Outgoing`). Nodes appear in breadth-first order; the result
/// is empty when `node` is absent.
pub fn[N : Eq + Hash, E] Graph::neighborhood(
  self : Graph[N, E],
  node : N,
  radius~ : Int32 = 1,
  direction~ : GraphDirection = Outgoing,
) -> Graph[N, E] {
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for n in self.bfs_with(node, direction~, radius~) {
    out.add_node(n)
  }
  for e in self.edge_list {
    if out.has_node(e.source) && out.has_node(e.target) {
      out.add_edge(e.source, e.target, e.data)
    }
  }
  out
}

///|
/// `true` when an edge `source -> target` with payload equal to `data` exists.
fn[N : Eq + Hash, E : Eq] Graph::has_edge_data(
  self : Graph[N, E],
  source : N,
  target : N,
  data : E,
) -> Bool {
  for pair in self.outs(source) {
    if pair.0 == target && pair.1 == data {
      return true
    }
  }
  false
}

///|
fn[N, E] Graph::same_kind(
  self : Graph[N, E],
  that : Graph[N, E],
) -> Unit raise GraphError {
  if self.is_directed != that.is_directed {
    raise KindMismatch
  }
}

///|
/// Return the union of two graphs of the same kind: all nodes of `self` then the new nodes of
/// `that`, and every distinct edge (same endpoints and equal payload) of either graph once.
/// Raises `KindMismatch` when one graph is directed and the other is not.
pub fn[N : Eq + Hash, E : Eq] Graph::compose(
  self : Graph[N, E],
  that : Graph[N, E],
) -> Graph[N, E] raise GraphError {
  self.same_kind(that)
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for g in [self, that] {
    for n in g.node_order {
      out.add_node(n)
    }
  }
  for g in [self, that] {
    for e in g.edge_list {
      if !out.has_edge_data(e.source, e.target, e.data) {
        out.add_edge(e.source, e.target, e.data)
      }
    }
  }
  out
}

///|
/// Return the intersection of two graphs of the same kind: the nodes present in both (in
/// `self` order) and every distinct edge (same endpoints and equal payload) present in both.
/// Raises `KindMismatch` when one graph is directed and the other is not.
pub fn[N : Eq + Hash, E : Eq] Graph::intersection(
  self : Graph[N, E],
  that : Graph[N, E],
) -> Graph[N, E] raise GraphError {
  self.same_kind(that)
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for n in self.node_order {
    if that.has_node(n) {
      out.add_node(n)
    }
  }
  for e in that.edge_list {
    if self.has_edge_data(e.source, e.target, e.data) &&
      !out.has_edge_data(e.source, e.target, e.data) {
      out.add_edge(e.source, e.target, e.data)
    }
  }
  out
}

///|
/// Return `self` without the edges also present in `that` (same endpoints and equal payload);
/// all nodes of `self` are kept. Raises `KindMismatch` when the graph kinds differ.
pub fn[N : Eq + Hash, E : Eq] Graph::difference(
  self : Graph[N, E],
  that : Graph[N, E],
) -> Graph[N, E] raise GraphError {
  self.same_kind(that)
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for n in self.node_order {
    out.add_node(n)
  }
  for e in self.edge_list {
    if !that.has_edge_data(e.source, e.target, e.data) {
      out.add_edge(e.source, e.target, e.data)
    }
  }
  out
}

///|
/// Return the graph with the nodes of both graphs and the distinct edges (same endpoints and
/// equal payload) present in exactly one of them. Raises `KindMismatch` when the graph kinds differ.
pub fn[N : Eq + Hash, E : Eq] Graph::symmetric_difference(
  self : Graph[N, E],
  that : Graph[N, E],
) -> Graph[N, E] raise GraphError {
  self.same_kind(that)
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for g in [self, that] {
    for n in g.node_order {
      out.add_node(n)
    }
  }
  for pair in [(self, that), (that, self)] {
    let (mine, other) = pair
    for e in mine.edge_list {
      if !other.has_edge_data(e.source, e.target, e.data) &&
        !out.has_edge_data(e.source, e.target, e.data) {
        out.add_edge(e.source, e.target, e.data)
      }
    }
  }
  out
}

///|
/// Return the complement over the same node set: an edge `create_edge(a, b)` joins every pair
/// of distinct nodes that is not adjacent in `self` (ordered pairs for directed graphs, each
/// unordered pair once for undirected graphs). Self-loops are never created.
pub fn[N : Eq + Hash, E] Graph::complement(
  self : Graph[N, E],
  create_edge : (N, N) -> E,
) -> Graph[N, E] {
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for n in self.node_order {
    out.add_node(n)
  }
  let count = self.node_order.length()
  for i in 0..<count {
    let a = self.node_order[i]
    let start = if self.is_directed { 0 } else { i + 1 }
    for j in start..<count {
      let b = self.node_order[j]
      if i != j && !self.has_edge(a, b) {
        out.add_edge(a, b, create_edge(a, b))
      }
    }
  }
  out
}

///|
/// Return a minimum spanning forest computed with Kruskal's algorithm: all nodes, plus the
/// cheapest edges (by `cost`, ties broken by insertion order) joining each connected component
/// without cycles. Edges of infinite cost are never selected. Like Effect, the graph must be
/// undirected: a directed graph raises `KindMismatch`. Raises `InvalidWeight` when a cost
/// is `NaN` or negative infinity.
pub fn[N : Eq + Hash, E] Graph::minimum_spanning_forest(
  self : Graph[N, E],
  cost : (E) -> Double,
) -> Graph[N, E] raise GraphError {
  if self.is_directed {
    raise KindMismatch
  }
  let index = self.index_map()
  let weighted : Array[(Double, Int32)] = []
  for i in 0..<self.edge_list.length() {
    let w = cost(self.edge_list[i].data)
    if w.is_nan() || w == -graph_infinity {
      raise InvalidWeight
    }
    if w != graph_infinity {
      weighted.push((w, i))
    }
  }
  weighted.sort_by((a, b) => {
    let c = a.0.compare(b.0)
    if c != 0 {
      c
    } else {
      a.1.compare(b.1)
    }
  })
  let parents : Array[Int32] = Array::makei(self.node_order.length(), i => i)
  let find = (node : Int32) => {
    let mut root = node
    while parents[root] != root {
      root = parents[root]
    }
    let mut cur = node
    while parents[cur] != cur {
      let parent = parents[cur]
      parents[cur] = root
      cur = parent
    }
    root
  }
  let selected : Array[Bool] = Array::make(self.edge_list.length(), false)
  for item in weighted {
    let e = self.edge_list[item.1]
    let a = find(index.get(e.source).unwrap_or(0))
    let b = find(index.get(e.target).unwrap_or(0))
    if a != b {
      parents[b] = a
      selected[item.1] = true
    }
  }
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for n in self.node_order {
    out.add_node(n)
  }
  for i in 0..<self.edge_list.length() {
    if selected[i] {
      let e = self.edge_list[i]
      out.add_edge(e.source, e.target, e.data)
    }
  }
  out
}

///|
/// Return the transitive reduction of an acyclic graph: the same nodes with the fewest edges
/// preserving reachability. An edge is dropped when its target is reachable from its source
/// through another path; parallel edges collapse to the first one. Raises `Cyclic` when the
/// graph has a cycle.
pub fn[N : Eq + Hash, E] Graph::transitive_reduction(
  self : Graph[N, E],
) -> Graph[N, E] raise GraphError {
  if self.has_cycle() {
    raise Cyclic
  }
  let out : Graph[N, E] = Graph::with_kind(self.is_directed)
  for n in self.node_order {
    out.add_node(n)
  }
  for e in self.edge_list {
    if out.has_edge(e.source, e.target) {
      continue
    }
    // Is the target reachable from the source without the direct edge(s)?
    let visited : Map[N, Bool] = Map([])
    let queue : @deque.Deque[N] = @deque.Deque([])
    visited[e.source] = true
    queue.push_back(e.source)
    let mut reachable = false
    while !reachable && queue.pop_front() is Some(cur) {
      for pair in self.outs(cur) {
        if pair.0 == e.target {
          if cur == e.source {
            continue
          }
          reachable = true
          break
        }
        if !visited.contains(pair.0) {
          visited[pair.0] = true
          queue.push_back(pair.0)
        }
      }
    }
    if !reachable {
      out.add_edge(e.source, e.target, e.data)
    }
  }
  out
}

// ---------------------------------------------------------------------------
// Shortest paths
// ---------------------------------------------------------------------------

///|
/// Compute the shortest path and total distance from `start` to `goal` with the A* algorithm:
/// non-negative edge weights come from `weight` and `heuristic(node, goal)` estimates the
/// remaining distance (it must never overestimate, and be consistent, for the result to be
/// optimal). Returns `None` if `goal` is unreachable, an endpoint is absent, a weight is
/// negative/NaN, or the heuristic yields a non-finite value.
pub fn[N : Eq + Hash, E] Graph::astar(
  self : Graph[N, E],
  start : N,
  goal : N,
  weight : (E) -> Double,
  heuristic : (N, N) -> Double,
) -> (Double, Array[N])? {
  if !self.adj.contains(start) || !self.adj.contains(goal) {
    return None
  }
  let h_start = heuristic(start, goal)
  if h_start.is_nan() || h_start.is_inf() {
    return None
  }
  if start == goal {
    return Some((0.0, [start]))
  }
  let score : Map[N, Double] = Map([])
  let prev : Map[N, N] = Map([])
  let closed : Map[N, Bool] = Map([])
  let heap : Array[(Double, N)] = []
  score[start] = 0.0
  heap_push(heap, (h_start, start))
  while heap_pop(heap) is Some((_, u)) {
    if closed.contains(u) {
      continue
    }
    closed[u] = true
    let d = score.get(u).unwrap_or(0.0)
    if u == goal {
      let rev : Array[N] = [goal]
      let mut cur = goal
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
    for pair in self.outs(u) {
      let (v, edge) = pair
      let w = weight(edge)
      if w.is_nan() || w < 0.0 {
        return None
      }
      if closed.contains(v) {
        continue
      }
      let nd = d + w
      let better = match score.get(v) {
        None => true
        Some(old) => nd < old
      }
      if better {
        let h = heuristic(v, goal)
        if h.is_nan() || h.is_inf() {
          return None
        }
        score[v] = nd
        prev[v] = u
        heap_push(heap, (nd + h, v))
      }
    }
  }
  None
}

///|
fn graph_add_weight(distance : Double, weight : Double) -> Double {
  if distance == graph_infinity || weight == graph_infinity {
    graph_infinity
  } else {
    distance + weight
  }
}

///|
/// Compute the shortest path and total distance from `start` to `goal` with the Bellman-Ford
/// algorithm, which supports negative edge weights. Returns `None` if `goal` is unreachable or
/// an endpoint is absent. Raises `NegativeCycle` when a negative cycle reachable from `start`
/// affects the path to `goal` (in undirected graphs every negative edge is such a cycle), and
/// `InvalidWeight` when a weight is `NaN` or negative infinity. Edges of infinite weight are unusable.
pub fn[N : Eq + Hash, E] Graph::bellman_ford(
  self : Graph[N, E],
  start : N,
  goal : N,
  weight : (E) -> Double,
) -> (Double, Array[N])? raise GraphError {
  let index = self.index_map()
  let (source, target) = match (index.get(start), index.get(goal)) {
    (Some(s), Some(t)) => (s, t)
    _ => return None
  }
  let size = self.node_order.length()
  // Directed relaxation arcs (from, to, weight); undirected edges yield both orientations.
  let arcs : Array[(Int32, Int32, Double)] = []
  for e in self.edge_list {
    let w = weight(e.data)
    if w.is_nan() || w == -graph_infinity {
      raise InvalidWeight
    }
    let a = index.get(e.source).unwrap_or(0)
    let b = index.get(e.target).unwrap_or(0)
    arcs.push((a, b, w))
    if !self.is_directed && a != b {
      arcs.push((b, a, w))
    }
  }
  let dist : Array[Double] = Array::make(size, graph_infinity)
  let prev : Array[Int32] = Array::make(size, -1)
  dist[source] = 0.0
  for _ in 0..<(size - 1) {
    let mut updated = false
    for arc in arcs {
      let candidate = graph_add_weight(dist[arc.0], arc.2)
      if candidate < dist[arc.1] {
        dist[arc.1] = candidate
        prev[arc.1] = arc.0
        updated = true
      }
    }
    if !updated {
      break
    }
  }
  // Any arc still relaxable lies on or after a reachable negative cycle: propagate.
  let affected : Array[Bool] = Array::make(size, false)
  let queue : @deque.Deque[Int32] = @deque.Deque([])
  for arc in arcs {
    if graph_add_weight(dist[arc.0], arc.2) < dist[arc.1] && !affected[arc.1] {
      affected[arc.1] = true
      queue.push_back(arc.1)
    }
  }
  while queue.pop_front() is Some(node) {
    for arc in arcs {
      if arc.0 == node && arc.2 != graph_infinity && !affected[arc.1] {
        affected[arc.1] = true
        queue.push_back(arc.1)
      }
    }
  }
  if affected[target] {
    raise NegativeCycle
  }
  if dist[target] == graph_infinity {
    return None
  }
  let path : Array[N] = []
  let mut cur = target
  let mut remaining = size
  while cur != -1 {
    if remaining == 0 {
      raise NegativeCycle
    }
    remaining -= 1
    path.push(self.node_order[cur])
    cur = prev[cur]
  }
  path.rev_in_place()
  Some((dist[target], path))
}

///|
/// All-pairs shortest distances and paths computed by `Graph::floyd_warshall`.
pub struct GraphAllPairs[N] {
  priv index : Map[N, Int32]
  priv nodes : Array[N]
  priv dist : Array[Double]
  priv next : Array[Int32]
}

///|
/// Return the shortest distance from `from` to `to` (`0` for a node to itself), or `None`
/// when `to` is unreachable or either node is unknown.
pub fn[N : Eq + Hash] GraphAllPairs::distance(
  self : GraphAllPairs[N],
  from : N,
  to : N,
) -> Double? {
  match (self.index.get(from), self.index.get(to)) {
    (Some(i), Some(j)) => {
      let d = self.dist[i * self.nodes.length() + j]
      if d == graph_infinity {
        None
      } else {
        Some(d)
      }
    }
    _ => None
  }
}

///|
/// Return the nodes of a shortest path from `from` to `to`, both included (`[from]` for a node
/// to itself), or `None` when `to` is unreachable or either node is unknown.
pub fn[N : Eq + Hash] GraphAllPairs::path(
  self : GraphAllPairs[N],
  from : N,
  to : N,
) -> Array[N]? {
  let size = self.nodes.length()
  let (i, j) = match (self.index.get(from), self.index.get(to)) {
    (Some(i), Some(j)) => (i, j)
    _ => return None
  }
  if i == j {
    return Some([from])
  }
  if self.dist[i * size + j] == graph_infinity {
    return None
  }
  let path : Array[N] = [from]
  let mut cur = i
  while cur != j {
    cur = self.next[cur * size + j]
    if cur < 0 || path.length() > size {
      return None
    }
    path.push(self.nodes[cur])
  }
  Some(path)
}

///|
/// Return the nodes covered by this result, in graph insertion order.
pub fn[N] GraphAllPairs::nodes(self : GraphAllPairs[N]) -> Array[N] {
  self.nodes.copy()
}

///|
/// Compute shortest distances and paths between all pairs of nodes with the Floyd-Warshall
/// algorithm (`O(V^3)`), supporting negative edge weights. Raises `NegativeCycle` when the
/// graph contains a negative cycle (in undirected graphs every negative edge is one) and
/// `InvalidWeight` when a weight is `NaN` or negative infinity. Edges of infinite weight are unusable.
pub fn[N : Eq + Hash, E] Graph::floyd_warshall(
  self : Graph[N, E],
  weight : (E) -> Double,
) -> GraphAllPairs[N] raise GraphError {
  let index = self.index_map()
  let size = self.node_order.length()
  let dist : Array[Double] = Array::make(size * size, graph_infinity)
  let next : Array[Int32] = Array::make(size * size, -1)
  for i in 0..<size {
    dist[i * size + i] = 0.0
  }
  for e in self.edge_list {
    let w = weight(e.data)
    if w.is_nan() || w == -graph_infinity {
      raise InvalidWeight
    }
    let a = index.get(e.source).unwrap_or(0)
    let b = index.get(e.target).unwrap_or(0)
    if w < dist[a * size + b] {
      dist[a * size + b] = w
      next[a * size + b] = b
    }
    if !self.is_directed && w < dist[b * size + a] {
      dist[b * size + a] = w
      next[b * size + a] = a
    }
  }
  for k in 0..<size {
    for i in 0..<size {
      let d_ik = dist[i * size + k]
      if d_ik == graph_infinity {
        continue
      }
      for j in 0..<size {
        let d_kj = dist[k * size + j]
        if d_kj == graph_infinity {
          continue
        }
        let candidate = d_ik + d_kj
        if candidate < dist[i * size + j] {
          dist[i * size + j] = candidate
          next[i * size + j] = next[i * size + k]
        }
      }
    }
    if dist[k * size + k] < 0.0 {
      raise NegativeCycle
    }
  }
  for i in 0..<size {
    if dist[i * size + i] < 0.0 {
      raise NegativeCycle
    }
  }
  { index, nodes: self.node_order.copy(), dist, next, }
}

// ---------------------------------------------------------------------------
// Export
// ---------------------------------------------------------------------------

///|
fn graph_escape_dot(value : String) -> String {
  let sb = StringBuilder()
  let mut after_cr = false
  for c in value {
    match c {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\r' => sb.write_string("\\n")
      '\n' => if !after_cr { sb.write_string("\\n") }
      _ => sb.write_char(c)
    }
    after_cr = c == '\r'
  }
  sb.to_string()
}

///|
/// Export the graph in GraphViz DOT format (`digraph` with `->` for directed graphs, `graph`
/// with `--` for undirected ones). Nodes are identified by their insertion position and
/// labelled with `node_label` (default `Show`); edges are labelled with `edge_label`
/// (default `Show`). `graph_name` defaults to `"G"`. Backslashes, quotes and newlines are escaped.
pub fn[N : Eq + Hash + Show, E : Show] Graph::to_graph_viz(
  self : Graph[N, E],
  node_label? : (N) -> String,
  edge_label? : (E) -> String,
  graph_name~ : String = "G",
) -> String {
  let node_label = node_label.unwrap_or(n => Show::to_string(n))
  let edge_label = edge_label.unwrap_or(e => e.to_string())
  let index = self.index_map()
  let sb = StringBuilder()
  sb.write_string(if self.is_directed { "digraph" } else { "graph" })
  sb.write_string(" \"\{graph_escape_dot(graph_name)}\" {")
  for i in 0..<self.node_order.length() {
    let label = graph_escape_dot(node_label(self.node_order[i]))
    sb.write_string("\n  \"\{i}\" [label=\"\{label}\"];")
  }
  let operator = if self.is_directed { "->" } else { "--" }
  for e in self.edge_list {
    let source = index.get(e.source).unwrap_or(0)
    let target = index.get(e.target).unwrap_or(0)
    let label = graph_escape_dot(edge_label(e.data))
    sb.write_string(
      "\n  \"\{source}\" \{operator} \"\{target}\" [label=\"\{label}\"];",
    )
  }
  sb.write_string("\n}")
  sb.to_string()
}

///|
/// Node shapes of a Mermaid diagram (`Graph::to_mermaid`).
#derive(Eq, @debug.Debug)
pub(all) enum GraphMermaidNodeShape {
  Rectangle
  Rounded
  Circle
  Diamond
  Hexagon
  Stadium
  Subroutine
  Cylindrical
}

///|
/// Layout direction of a Mermaid diagram: top-bottom (`TB`/`TD`), bottom-top, right-left or left-right.
#derive(Eq, @debug.Debug)
pub(all) enum GraphMermaidDirection {
  TB
  TD
  BT
  RL
  LR
}

///|
/// Mermaid diagram header: `Flowchart` (arrows, default for directed graphs) or `Plain`
/// (the Mermaid `graph` type with plain lines, default for undirected graphs).
#derive(Eq, @debug.Debug)
pub(all) enum GraphMermaidDiagramType {
  Flowchart
  Plain
}

///|
fn graph_escape_mermaid(label : String) -> String {
  let sb = StringBuilder()
  let mut after_cr = false
  for c in label {
    match c {
      '#' => sb.write_string("#35;")
      '"' => sb.write_string("#quot;")
      '<' => sb.write_string("#lt;")
      '>' => sb.write_string("#gt;")
      '&' => sb.write_string("#amp;")
      '[' => sb.write_string("#91;")
      ']' => sb.write_string("#93;")
      '{' => sb.write_string("#123;")
      '}' => sb.write_string("#125;")
      '(' => sb.write_string("#40;")
      ')' => sb.write_string("#41;")
      '|' => sb.write_string("#124;")
      '\\' => sb.write_string("#92;")
      '\r' => sb.write_string("<br/>")
      '\n' => if !after_cr { sb.write_string("<br/>") }
      _ => sb.write_char(c)
    }
    after_cr = c == '\r'
  }
  sb.to_string()
}

///|
/// Export the graph as a Mermaid diagram. Nodes are identified by their insertion position and
/// rendered with `node_label` (default `Show`) inside the shape chosen by `node_shape` (default
/// `Rectangle`); edges use `-->` in a `Flowchart` and `---` in a `Plain` graph, with
/// `edge_label` (default `Show`) attached when non-empty. `diagram_type` defaults to `Flowchart`
/// for directed graphs and `Plain` for undirected ones; `direction` defaults to `TD`.
/// Mermaid-special characters in labels are escaped as entity codes.
pub fn[N : Eq + Hash + Show, E : Show] Graph::to_mermaid(
  self : Graph[N, E],
  node_label? : (N) -> String,
  edge_label? : (E) -> String,
  diagram_type? : GraphMermaidDiagramType,
  direction~ : GraphMermaidDirection = TD,
  node_shape? : (N) -> GraphMermaidNodeShape,
) -> String {
  let node_label = node_label.unwrap_or(n => Show::to_string(n))
  let edge_label = edge_label.unwrap_or(e => e.to_string())
  let node_shape = node_shape.unwrap_or(_n => Rectangle)
  let diagram_type = match diagram_type {
    Some(t) => t
    None => if self.is_directed { Flowchart } else { Plain }
  }
  let index = self.index_map()
  let sb = StringBuilder()
  sb.write_string(
    match diagram_type {
      Flowchart => "flowchart"
      Plain => "graph"
    },
  )
  sb.write_char(' ')
  sb.write_string(
    match direction {
      TB => "TB"
      TD => "TD"
      BT => "BT"
      RL => "RL"
      LR => "LR"
    },
  )
  for i in 0..<self.node_order.length() {
    let node = self.node_order[i]
    let label = graph_escape_mermaid(node_label(node))
    let (open, close) = match node_shape(node) {
      Rectangle => ("[", "]")
      Rounded => ("(", ")")
      Circle => ("((", "))")
      Diamond => ("{", "}")
      Hexagon => ("{{", "}}")
      Stadium => ("([", "])")
      Subroutine => ("[[", "]]")
      Cylindrical => ("[(", ")]")
    }
    sb.write_string("\n  \{i}\{open}\"\{label}\"\{close}")
  }
  let operator = match diagram_type {
    Flowchart => "-->"
    Plain => "---"
  }
  for e in self.edge_list {
    let source = index.get(e.source).unwrap_or(0)
    let target = index.get(e.target).unwrap_or(0)
    let label = graph_escape_mermaid(edge_label(e.data))
    if label == "" {
      sb.write_string("\n  \{source} \{operator} \{target}")
    } else {
      sb.write_string("\n  \{source} \{operator}|\"\{label}\"| \{target}")
    }
  }
  sb.to_string()
}

// ---------------------------------------------------------------------------
// Snapshot, index/value views, disjoint sum, connectivity & flow algorithms
// ---------------------------------------------------------------------------

///|
/// Serializable snapshot of a `Graph[N, E]` preserving its kind, node insertion order,
/// and edge list.
#derive(Eq, @debug.Debug)
pub(all) struct GraphSnapshot[N, E] {
  is_directed : Bool
  nodes : Array[N]
  edges : Array[GraphEdge[N, E]]
}

///|
/// Result of `Graph::maximum_flow`: total flow value, per-edge flow assignment
/// in graph edge order, and crossing edges of a corresponding minimum cut.
#derive(Eq, @debug.Debug)
pub(all) struct GraphFlowResult[N, E] {
  value : Double
  flows : Array[(GraphEdge[N, E], Double)]
  cut : Array[GraphEdge[N, E]]
}

///|
/// Result of `Graph::minimum_cut`: cut capacity value, crossing edges in graph
/// edge order, and the residual-reachability `source` / `target` node partitions.
#derive(Eq, @debug.Debug)
pub(all) struct GraphMinCutResult[N, E] {
  value : Double
  edges : Array[GraphEdge[N, E]]
  source : Array[N]
  target : Array[N]
}

///|
/// Construct an empty `Graph[N, E]` with dynamically chosen kind (`directed` defaults to `true`).
pub fn[N : Eq + Hash, E] Graph::make(directed~ : Bool = true) -> Graph[N, E] {
  Graph::with_kind(directed)
}

///|
/// Capture a `GraphSnapshot[N, E]` containing this graph's kind, nodes, and edges.
pub fn[N, E] Graph::to_snapshot(self : Graph[N, E]) -> GraphSnapshot[N, E] {
  {
    is_directed: self.is_directed,
    nodes: self.node_order.copy(),
    edges: self.edge_list.copy(),
  }
}

///|
/// Reconstruct a `Graph[N, E]` from `snapshot`, returning `None` if any edge
/// references a node absent from `snapshot.nodes`.
pub fn[N : Eq + Hash, E] Graph::from_snapshot(
  snapshot : GraphSnapshot[N, E],
) -> Graph[N, E]? {
  let out : Graph[N, E] = Graph::with_kind(snapshot.is_directed)
  for n in snapshot.nodes {
    out.add_node(n)
  }
  for e in snapshot.edges {
    if !out.has_node(e.source) || !out.has_node(e.target) {
      return None
    }
    out.add_edge(e.source, e.target, e.data)
  }
  Some(out)
}

///|
/// Return the node at 0-based insertion index `index`, or `None` when out of bounds.
pub fn[N, E] Graph::get_node(self : Graph[N, E], index : Int32) -> N? {
  if index < 0 || index >= self.node_order.length() {
    None
  } else {
    Some(self.node_order[index])
  }
}

///|
/// Return all active 0-based node indices (`0..<node_count`) in insertion order.
pub fn[N, E] Graph::indices(self : Graph[N, E]) -> Array[Int32] {
  let out : Array[Int32] = Array(capacity=self.node_order.length())
  for i in 0..<self.node_order.length() {
    out.push(i)
  }
  out
}

///|
/// Return all node values in insertion order (alias-compatible view of `nodes`).
pub fn[N, E] Graph::values(self : Graph[N, E]) -> Array[N] {
  self.node_order.copy()
}

///|
/// Return all `(index, node)` pairs in insertion order.
pub fn[N, E] Graph::entries(self : Graph[N, E]) -> Array[(Int32, N)] {
  let out : Array[(Int32, N)] = Array(capacity=self.node_order.length())
  for i in 0..<self.node_order.length() {
    out.push((i, self.node_order[i]))
  }
  out
}

///|
/// Combine all nodes and edges from `self` and `that` (preserving parallel edges from both graphs).
/// Raises `KindMismatch` when one graph is directed and the other is undirected.
pub fn[N : Eq + Hash, E] Graph::sum(
  self : Graph[N, E],
  that : Graph[N, E],
) -> Graph[N, E] raise GraphError {
  if self.is_directed != that.is_directed {
    raise KindMismatch
  }
  let out = self.copy()
  for n in that.node_order {
    out.add_node(n)
  }
  for e in that.edge_list {
    out.add_edge(e.source, e.target, e.data)
  }
  out
}

///|
priv struct GraphLowLinks[N, E] {
  bridges : Array[GraphEdge[N, E]]
  articulation_points : Array[N]
  biconnected_components : Array[Array[N]]
}

///|
/// Iterative Tarjan low-link analysis over the underlying undirected graph,
/// tracking parent edges by index so parallel edges and self-loops are handled accurately.
fn[N : Eq + Hash, E] Graph::analyze_low_links(
  self : Graph[N, E],
) -> GraphLowLinks[N, E] {
  let n = self.node_order.length()
  let m = self.edge_list.length()
  let idx = self.index_map()
  let adj : Array[Array[(Int32, Int32)]] = Array::makei(n, _ => [])
  let edge_u : Array[Int32] = Array::make(m, 0)
  let edge_v : Array[Int32] = Array::make(m, 0)
  let has_loop : Array[Bool] = Array::make(n, false)
  for ei in 0..<m {
    let e = self.edge_list[ei]
    let u = idx.get(e.source).unwrap_or(-1)
    let v = idx.get(e.target).unwrap_or(-1)
    edge_u[ei] = u
    edge_v[ei] = v
    if u < 0 || v < 0 {
      continue
    }
    if u == v {
      has_loop[u] = true
    } else {
      adj[u].push((v, ei))
      adj[v].push((u, ei))
    }
  }
  let disc : Array[Int32] = Array::make(n, -1)
  let low : Array[Int32] = Array::make(n, 0)
  let parent_node : Array[Int32] = Array::make(n, -1)
  let parent_edge : Array[Int32] = Array::make(n, -1)
  let child_count : Array[Int32] = Array::make(n, 0)
  let bridge_marks : Array[Bool] = Array::make(m, false)
  let art_marks : Array[Bool] = Array::make(n, false)
  let components : Array[Array[Int32]] = []
  let edge_stack : Array[Int32] = []
  let mut time = 0

  fn pop_component(stop_edge : Int32) -> Unit {
    let seen : Map[Int32, Bool] = Map([])
    let comp : Array[Int32] = []
    while edge_stack.pop() is Some(ei) {
      let u = edge_u[ei]
      let v = edge_v[ei]
      if !seen.contains(u) {
        seen[u] = true
        comp.push(u)
      }
      if !seen.contains(v) {
        seen[v] = true
        comp.push(v)
      }
      if ei == stop_edge {
        break
      }
    }
    comp.sort()
    if !comp.is_empty() {
      components.push(comp)
    }
  }

  for start in 0..<n {
    if disc[start] != -1 {
      continue
    }
    disc[start] = time
    low[start] = time
    time += 1
    let stack_node : Array[Int32] = [start]
    let stack_pos : Array[Int32] = [0]
    while !stack_node.is_empty() {
      let top = stack_node.length() - 1
      let u = stack_node[top]
      let pos = stack_pos[top]
      if pos < adj[u].length() {
        stack_pos[top] = pos + 1
        let (v, ei) = adj[u][pos]
        if ei == parent_edge[u] {
          continue
        }
        if disc[v] == -1 {
          child_count[u] += 1
          parent_node[v] = u
          parent_edge[v] = ei
          disc[v] = time
          low[v] = time
          time += 1
          edge_stack.push(ei)
          stack_node.push(v)
          stack_pos.push(0)
        } else if disc[v] < disc[u] {
          if disc[v] < low[u] {
            low[u] = disc[v]
          }
          edge_stack.push(ei)
        }
        continue
      }
      ignore(stack_node.pop())
      ignore(stack_pos.pop())
      let p = parent_node[u]
      if p == -1 {
        if child_count[u] > 1 {
          art_marks[u] = true
        }
      } else {
        if low[u] < low[p] {
          low[p] = low[u]
        }
        if low[u] > disc[p] {
          bridge_marks[parent_edge[u]] = true
        }
        if low[u] >= disc[p] {
          if parent_node[p] != -1 {
            art_marks[p] = true
          }
          pop_component(parent_edge[u])
        }
      }
    }
  }
  for u in 0..<n {
    if has_loop[u] && adj[u].is_empty() {
      components.push([u])
    }
  }
  let bridges : Array[GraphEdge[N, E]] = []
  for ei in 0..<m {
    if bridge_marks[ei] {
      bridges.push(self.edge_list[ei])
    }
  }
  let articulation_points : Array[N] = []
  for u in 0..<n {
    if art_marks[u] {
      articulation_points.push(self.node_order[u])
    }
  }
  let biconnected_components : Array[Array[N]] = []
  for comp in components {
    let nodes : Array[N] = Array(capacity=comp.length())
    for u in comp {
      nodes.push(self.node_order[u])
    }
    biconnected_components.push(nodes)
  }
  { bridges, articulation_points, biconnected_components, }
}

///|
/// Find all bridge edges (cut edges) whose removal increases the number of connected
/// components of the underlying undirected graph. Parallel edges are never bridges;
/// results follow graph edge order.
pub fn[N : Eq + Hash, E] Graph::bridges(
  self : Graph[N, E],
) -> Array[GraphEdge[N, E]] {
  self.analyze_low_links().bridges
}

///|
/// Find all articulation points (cut vertices) whose removal increases the number of
/// connected components of the underlying undirected graph, in node insertion order.
pub fn[N : Eq + Hash, E] Graph::articulation_points(
  self : Graph[N, E],
) -> Array[N] {
  self.analyze_low_links().articulation_points
}

///|
/// Decompose the underlying undirected graph into its maximal biconnected components
/// (each returned as an array of nodes in insertion order).
pub fn[N : Eq + Hash, E] Graph::biconnected_components(
  self : Graph[N, E],
) -> Array[Array[N]] {
  self.analyze_low_links().biconnected_components
}

///|
/// Enumerate all simple (vertex-disjoint) paths from `source` to `target` following
/// outgoing edges (or undirected edges for undirected graphs). Pass `limit` to cap
/// the number of returned paths.
pub fn[N : Eq + Hash, E] Graph::simple_paths(
  self : Graph[N, E],
  source : N,
  target : N,
  limit? : Int32,
) -> Array[Array[N]] {
  let results : Array[Array[N]] = []
  if !self.adj.contains(source) || !self.adj.contains(target) {
    return results
  }
  let max_paths = match limit {
    Some(l) => if l <= 0 { return results } else { l }
    None => 2147483647
  }
  let path : Array[N] = [source]
  let visited : Map[N, Bool] = Map([(source, true)])
  let stack_node : Array[N] = [source]
  let stack_pos : Array[Int32] = [0]
  while !stack_node.is_empty() && results.length() < max_paths {
    let top = stack_node.length() - 1
    let u = stack_node[top]
    if u == target {
      results.push(path.copy())
      ignore(stack_node.pop())
      ignore(stack_pos.pop())
      if !stack_node.is_empty() {
        visited.remove(u)
        ignore(path.pop())
      }
      continue
    }
    let neighbors = self.outs(u)
    let pos = stack_pos[top]
    if pos >= neighbors.length() {
      ignore(stack_node.pop())
      ignore(stack_pos.pop())
      if !stack_node.is_empty() {
        visited.remove(u)
        ignore(path.pop())
      }
      continue
    }
    stack_pos[top] = pos + 1
    let (v, _) = neighbors[pos]
    if visited.contains(v) {
      continue
    }
    visited[v] = true
    path.push(v)
    stack_node.push(v)
    stack_pos.push(0)
  }
  results
}

///|
/// Enumerate all simple paths tied for minimum total weight from `source` to `target`
/// under non-negative edge weights computed by `weight`. Raises `InvalidWeight` if
/// any reachable edge weight is negative or `NaN`. Pass `limit` to cap results.
pub fn[N : Eq + Hash, E] Graph::all_shortest_paths(
  self : Graph[N, E],
  source : N,
  target : N,
  weight : (E) -> Double,
  limit? : Int32,
) -> Array[(Double, Array[N])] raise GraphError {
  let results : Array[(Double, Array[N])] = []
  if !self.adj.contains(source) || !self.adj.contains(target) {
    return results
  }
  for e in self.edge_list {
    let w = weight(e.data)
    if w.is_nan() || w < 0.0 {
      raise InvalidWeight
    }
  }
  let max_paths = match limit {
    Some(l) => if l <= 0 { return results } else { l }
    None => 2147483647
  }
  let dist : Map[N, Double] = Map([(source, 0.0)])
  let heap : Array[(Double, N)] = []
  heap_push(heap, (0.0, source))
  while heap_pop(heap) is Some((d, u)) {
    let cur = dist.get(u).unwrap_or(graph_infinity)
    if d > cur {
      continue
    }
    for pair in self.outs(u) {
      let (v, edge) = pair
      let w = weight(edge)
      if w.is_inf() {
        continue
      }
      let nd = d + w
      let old = dist.get(v).unwrap_or(graph_infinity)
      if nd < old {
        dist[v] = nd
        heap_push(heap, (nd, v))
      }
    }
  }
  let target_dist = match dist.get(target) {
    Some(d) => if d.is_inf() { return results } else { d }
    None => return results
  }
  let path : Array[N] = [source]
  let visited : Map[N, Bool] = Map([(source, true)])
  let stack_node : Array[N] = [source]
  let stack_pos : Array[Int32] = [0]
  while !stack_node.is_empty() && results.length() < max_paths {
    let top = stack_node.length() - 1
    let u = stack_node[top]
    if u == target {
      results.push((target_dist, path.copy()))
      ignore(stack_node.pop())
      ignore(stack_pos.pop())
      if !stack_node.is_empty() {
        visited.remove(u)
        ignore(path.pop())
      }
      continue
    }
    let neighbors = self.outs(u)
    let pos = stack_pos[top]
    if pos >= neighbors.length() {
      ignore(stack_node.pop())
      ignore(stack_pos.pop())
      if !stack_node.is_empty() {
        visited.remove(u)
        ignore(path.pop())
      }
      continue
    }
    stack_pos[top] = pos + 1
    let (v, edge) = neighbors[pos]
    if visited.contains(v) {
      continue
    }
    let du = dist.get(u).unwrap_or(graph_infinity)
    let dv = dist.get(v).unwrap_or(graph_infinity)
    let w = weight(edge)
    if dv > target_dist || du + w != dv {
      continue
    }
    visited[v] = true
    path.push(v)
    stack_node.push(v)
    stack_pos.push(0)
  }
  results
}

///|
/// Compute a maximum-cardinality matching of a bipartite graph using the Hopcroft-Karp
/// algorithm on the underlying undirected graph. Returns `None` when the graph is not
/// bipartite (contains an odd cycle or self-loop), or `Some(pairs)` otherwise.
pub fn[N : Eq + Hash, E] Graph::maximum_bipartite_matching(
  self : Graph[N, E],
) -> Array[(N, N)]? {
  let n = self.node_order.length()
  let idx = self.index_map()
  let undir : Array[Array[Int32]] = Array::makei(n, _ => [])
  for e in self.edge_list {
    let u = idx.get(e.source).unwrap_or(-1)
    let v = idx.get(e.target).unwrap_or(-1)
    if u < 0 || v < 0 {
      continue
    }
    if u == v {
      return None
    }
    undir[u].push(v)
    undir[v].push(u)
  }
  let color : Array[Int32] = Array::make(n, -1)
  let queue : @deque.Deque[Int32] = @deque.Deque([])
  for start in 0..<n {
    if color[start] != -1 {
      continue
    }
    color[start] = 0
    queue.push_back(start)
    while queue.pop_front() is Some(u) {
      let next_color = 1 - color[u]
      for v in undir[u] {
        if color[v] == -1 {
          color[v] = next_color
          queue.push_back(v)
        } else if color[v] == color[u] {
          return None
        }
      }
    }
  }
  let left_adj : Array[Array[Int32]] = Array::makei(n, _ => [])
  for u in 0..<n {
    if color[u] != 0 {
      continue
    }
    let seen : Map[Int32, Bool] = Map([])
    for v in undir[u] {
      if !seen.contains(v) {
        seen[v] = true
        left_adj[u].push(v)
      }
    }
  }
  let inf = 2147483647
  let match_l : Array[Int32] = Array::make(n, -1)
  let match_r : Array[Int32] = Array::make(n, -1)
  let dist : Array[Int32] = Array::make(n, inf)
  let bfs_q : @deque.Deque[Int32] = @deque.Deque([])

  fn has_augmenting_layer() -> Bool {
    let mut found = false
    for u in 0..<n {
      if color[u] == 0 {
        if match_l[u] == -1 {
          dist[u] = 0
          bfs_q.push_back(u)
        } else {
          dist[u] = inf
        }
      }
    }
    while bfs_q.pop_front() is Some(u) {
      for v in left_adj[u] {
        let next = match_r[v]
        if next == -1 {
          found = true
        } else if dist[next] == inf {
          dist[next] = dist[u] + 1
          bfs_q.push_back(next)
        }
      }
    }
    found
  }

  fn dfs_augment(u : Int32) -> Bool {
    for v in left_adj[u] {
      let next = match_r[v]
      if next == -1 || (dist[next] == dist[u] + 1 && dfs_augment(next)) {
        match_l[u] = v
        match_r[v] = u
        return true
      }
    }
    dist[u] = inf
    false
  }

  while has_augmenting_layer() {
    for u in 0..<n {
      if color[u] == 0 && match_l[u] == -1 {
        ignore(dfs_augment(u))
      }
    }
  }
  let pairs : Array[(N, N)] = []
  for u in 0..<n {
    if color[u] == 0 && match_l[u] != -1 {
      pairs.push((self.node_order[u], self.node_order[match_l[u]]))
    }
  }
  Some(pairs)
}

///|
priv struct FlowResidualArc {
  to : Int32
  rev : Int32
  cap : Double
  mut flow : Double
}

///|
priv struct FlowSolution[N, E] {
  value : Double
  flows : Array[(GraphEdge[N, E], Double)]
  cut : Array[GraphEdge[N, E]]
  source_nodes : Array[N]
  target_nodes : Array[N]
}

///|
fn[N : Eq + Hash, E] Graph::solve_edmonds_karp(
  self : Graph[N, E],
  source : N,
  target : N,
  capacity : (E) -> Double,
) -> FlowSolution[N, E] raise GraphError {
  if !self.is_directed {
    raise KindMismatch
  }
  let m = self.edge_list.length()
  let caps : Array[Double] = Array::make(m, 0.0)
  for i in 0..<m {
    let c = capacity(self.edge_list[i].data)
    if c.is_nan() || c < 0.0 || c.is_inf() {
      raise InvalidWeight
    }
    caps[i] = c
  }
  let n = self.node_order.length()
  let idx = self.index_map()
  let s_opt = idx.get(source)
  let t_opt = idx.get(target)
  guard s_opt is Some(s) && t_opt is Some(t) && s != t else {
    let zero_flows : Array[(GraphEdge[N, E], Double)] = Array(capacity=m)
    for e in self.edge_list {
      zero_flows.push((e, 0.0))
    }
    let src_nodes : Array[N] = []
    let tgt_nodes : Array[N] = []
    for node in self.node_order {
      if s_opt is Some(_) && node == source {
        src_nodes.push(node)
      } else {
        tgt_nodes.push(node)
      }
    }
    return {
      value: 0.0,
      flows: zero_flows,
      cut: [],
      source_nodes: src_nodes,
      target_nodes: tgt_nodes,
    }
  }
  let adj : Array[Array[FlowResidualArc]] = Array::makei(n, _ => [])
  let orig_arc_loc : Array[(Int32, Int32)] = Array::make(m, (-1, -1))
  for ei in 0..<m {
    let e = self.edge_list[ei]
    let u = idx.get(e.source).unwrap_or(-1)
    let v = idx.get(e.target).unwrap_or(-1)
    if u < 0 || v < 0 || u == v {
      continue
    }
    let fwd_idx = adj[u].length()
    let rev_idx = adj[v].length()
    adj[u].push({ to: v, rev: rev_idx, cap: caps[ei], flow: 0.0, })
    adj[v].push({ to: u, rev: fwd_idx, cap: 0.0, flow: 0.0, })
    orig_arc_loc[ei] = (u, fwd_idx)
  }
  let mut total_flow = 0.0
  while true {
    let parent_node : Array[Int32] = Array::make(n, -1)
    let parent_arc : Array[Int32] = Array::make(n, -1)
    parent_node[s] = s
    let q : @deque.Deque[Int32] = @deque.Deque([])
    q.push_back(s)
    while q.pop_front() is Some(u) {
      if u == t {
        break
      }
      for ai in 0..<adj[u].length() {
        let arc = adj[u][ai]
        if parent_node[arc.to] == -1 && arc.cap - arc.flow > 0.0 {
          parent_node[arc.to] = u
          parent_arc[arc.to] = ai
          q.push_back(arc.to)
        }
      }
    }
    if parent_node[t] == -1 {
      break
    }
    let mut bottleneck = graph_infinity
    let mut cur = t
    while cur != s {
      let p = parent_node[cur]
      let ai = parent_arc[cur]
      let rem = adj[p][ai].cap - adj[p][ai].flow
      if rem < bottleneck {
        bottleneck = rem
      }
      cur = p
    }
    if bottleneck <= 0.0 || bottleneck.is_inf() {
      break
    }
    cur = t
    while cur != s {
      let p = parent_node[cur]
      let ai = parent_arc[cur]
      let arc = adj[p][ai]
      arc.flow += bottleneck
      adj[cur][arc.rev].flow -= bottleneck
      cur = p
    }
    total_flow += bottleneck
  }
  let reachable : Array[Bool] = Array::make(n, false)
  reachable[s] = true
  let rq : @deque.Deque[Int32] = @deque.Deque([])
  rq.push_back(s)
  while rq.pop_front() is Some(u) {
    for arc in adj[u] {
      if !reachable[arc.to] && arc.cap - arc.flow > 0.0 {
        reachable[arc.to] = true
        rq.push_back(arc.to)
      }
    }
  }
  let flows : Array[(GraphEdge[N, E], Double)] = Array(capacity=m)
  let cut : Array[GraphEdge[N, E]] = []
  for ei in 0..<m {
    let e = self.edge_list[ei]
    let (u, ai) = orig_arc_loc[ei]
    let f = if u >= 0 && ai >= 0 { adj[u][ai].flow } else { 0.0 }
    flows.push((e, f))
    let eu = idx.get(e.source).unwrap_or(-1)
    let ev = idx.get(e.target).unwrap_or(-1)
    if eu >= 0 && ev >= 0 && reachable[eu] && !reachable[ev] {
      cut.push(e)
    }
  }
  let source_nodes : Array[N] = []
  let target_nodes : Array[N] = []
  for u in 0..<n {
    if reachable[u] {
      source_nodes.push(self.node_order[u])
    } else {
      target_nodes.push(self.node_order[u])
    }
  }
  { value: total_flow, flows, cut, source_nodes, target_nodes, }
}

///|
/// Compute the maximum s-t flow and corresponding minimum cut of a directed graph
/// using the Edmonds-Karp algorithm (`O(V * E^2)`). Raises `KindMismatch` on
/// undirected graphs and `InvalidWeight` on negative, `NaN`, or infinite capacities.
pub fn[N : Eq + Hash, E] Graph::maximum_flow(
  self : Graph[N, E],
  source : N,
  target : N,
  capacity : (E) -> Double,
) -> GraphFlowResult[N, E] raise GraphError {
  let sol = self.solve_edmonds_karp(source, target, capacity)
  { value: sol.value, flows: sol.flows, cut: sol.cut, }
}

///|
/// Compute a minimum s-t cut and its residual-reachability `(source, target)` node
/// partitions for a directed graph using Edmonds-Karp. Raises `KindMismatch` on
/// undirected graphs and `InvalidWeight` on negative, `NaN`, or infinite capacities.
pub fn[N : Eq + Hash, E] Graph::minimum_cut(
  self : Graph[N, E],
  source : N,
  target : N,
  capacity : (E) -> Double,
) -> GraphMinCutResult[N, E] raise GraphError {
  let sol = self.solve_edmonds_karp(source, target, capacity)
  {
    value: sol.value,
    edges: sol.cut,
    source: sol.source_nodes,
    target: sol.target_nodes,
  }
}

///|
/// Open a mutation scope by returning an independent mutable copy of `self`
/// (Effect `Graph.beginMutation` parity).
pub fn[N : Eq + Hash, E] Graph::begin_mutation(
  self : Graph[N, E],
) -> Graph[N, E] {
  self.copy()
}

///|
/// Finalize a mutable working graph into an independent snapshot copy
/// (Effect `Graph.endMutation` parity).
pub fn[N : Eq + Hash, E] Graph::end_mutation(self : Graph[N, E]) -> Graph[N, E] {
  self.copy()
}

///|
/// Apply scoped mutations `f` to a structural copy of `self` and return the
/// resulting graph, leaving `self` unchanged (Effect `Graph.mutate` parity).
pub fn[N : Eq + Hash, E] Graph::mutate(
  self : Graph[N, E],
  f : (Graph[N, E]) -> Unit raise?,
) -> Graph[N, E] raise? {
  let draft = self.begin_mutation()
  f(draft)
  draft.end_mutation()
}
