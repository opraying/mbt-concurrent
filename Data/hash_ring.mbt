/// - **Overlay**: builder-values — Deterministic 64-bit consistent `HashRing[N]` using FNV-1a + SplitMix64 mixing and `O(log V)` binary search.

///|
let fnv1a_offset_basis : UInt64 = 14695981039346656037UL

///|
let fnv1a_prime : UInt64 = 1099511628211UL

///|
fn splitmix64_mix(seed : UInt64) -> UInt64 {
  let mut z = seed
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
fn hash_ring_key_u64(key : StringView) -> UInt64 {
  let mut h = fnv1a_offset_basis
  for c in key {
    let cp = c.to_int().reinterpret_as_uint().to_uint64()
    h = (h ^ (cp & 0xffUL)) * fnv1a_prime
    h = (h ^ ((cp >> 8) & 0xffUL)) * fnv1a_prime
    h = (h ^ ((cp >> 16) & 0xffUL)) * fnv1a_prime
  }
  splitmix64_mix(h)
}

///|
fn hash_ring_vnode_u64(label : String, replica_index : Int32) -> UInt64 {
  let mut h = fnv1a_offset_basis
  for c in label {
    let cp = c.to_int().reinterpret_as_uint().to_uint64()
    h = (h ^ (cp & 0xffUL)) * fnv1a_prime
    h = (h ^ ((cp >> 8) & 0xffUL)) * fnv1a_prime
    h = (h ^ ((cp >> 16) & 0xffUL)) * fnv1a_prime
  }
  // Mix separator and replica index.
  h = (h ^ 0x23UL) * fnv1a_prime
  let idx_u = replica_index.reinterpret_as_uint().to_uint64()
  h = (h ^ (idx_u & 0xffUL)) * fnv1a_prime
  h = (h ^ ((idx_u >> 8) & 0xffUL)) * fnv1a_prime
  h = (h ^ ((idx_u >> 16) & 0xffUL)) * fnv1a_prime
  h = (h ^ ((idx_u >> 24) & 0xffUL)) * fnv1a_prime
  splitmix64_mix(h)
}

///|
priv struct HashRingNode[N] {
  node : N
  label : String
  weight : Int32
}

///|
/// Deterministic consistent-hashing ring mapping arbitrary keys to physical nodes
/// via sorted 64-bit virtual nodes and `O(log V)` binary search.
pub struct HashRing[N] {
  priv default_replicas : Int32
  priv entries : Array[HashRingNode[N]]
  priv mut index_by_node : Map[N, Int32]?
  priv mut ring : Array[(UInt64, Int32)]
}

///|
/// Construct an empty `HashRing[N]` with the given default virtual-node replica count per weight unit (defaults to `128`, minimum `1`).
#alias(new)
pub fn[N] HashRing::make(replicas~ : Int32 = 128) -> HashRing[N] {
  let reps = if replicas <= 0 { 1 } else { replicas }
  { default_replicas: reps, entries: [], index_by_node: None, ring: [], }
}

///|
fn[N] HashRing::rebuild_ring(self : HashRing[N]) -> Unit {
  let next : Array[(UInt64, Int32)] = []
  for idx in 0..<self.entries.length() {
    let entry = self.entries[idx]
    let total_vnodes = self.default_replicas * entry.weight
    for r in 0..<total_vnodes {
      let h = hash_ring_vnode_u64(entry.label, r)
      next.push((h, idx))
    }
  }
  next.sort_by((a, b) => {
    let c = a.0.compare(b.0)
    if c != 0 {
      c
    } else {
      a.1.compare(b.1)
    }
  })
  self.ring = next
}

///|
/// Add a physical node with unit weight (`1`) and deterministic virtual-node `label`.
/// Re-adding an existing node updates its label and resets its weight to `1`.
pub fn[N : Eq + Hash] HashRing::add(
  self : HashRing[N],
  node : N,
  label~ : String,
) -> Unit {
  self.add_weighted(node, label~, weight=1)
}

///|
/// Add a physical node with the given positive `weight` (clamped to `>= 1`) and virtual-node `label`.
/// Re-adding an existing node updates its label and weight cleanly.
pub fn[N : Eq + Hash] HashRing::add_weighted(
  self : HashRing[N],
  node : N,
  label~ : String,
  weight~ : Int32,
) -> Unit {
  let w = if weight <= 0 { 1 } else { weight }
  let idx_map = match self.index_by_node {
    Some(m) => m
    None => {
      let m : Map[N, Int32] = Map([])
      self.index_by_node = Some(m)
      m
    }
  }
  match idx_map.get(node) {
    Some(existing_idx) => {
      self.entries[existing_idx] = { node, label, weight: w, }
      self.rebuild_ring()
    }
    None => {
      let new_idx = self.entries.length()
      self.entries.push({ node, label, weight: w, })
      idx_map[node] = new_idx
      let total_vnodes = self.default_replicas * w
      for r in 0..<total_vnodes {
        let h = hash_ring_vnode_u64(label, r)
        self.ring.push((h, new_idx))
      }
      self.ring.sort_by((a, b) => {
        let c = a.0.compare(b.0)
        if c != 0 {
          c
        } else {
          a.1.compare(b.1)
        }
      })
    }
  }
}

///|
/// Remove a physical node and all its virtual nodes from the ring.
/// Returns `true` if the node was present, `false` otherwise.
pub fn[N : Eq + Hash] HashRing::remove(self : HashRing[N], node : N) -> Bool {
  let idx_map = match self.index_by_node {
    Some(m) => m
    None => return false
  }
  let found = match idx_map.get(node) {
    Some(idx) => idx
    None => return false
  }
  idx_map.remove(node)
  let _ = self.entries.remove(found)
  for i in found..<self.entries.length() {
    idx_map[self.entries[i].node] = i
  }
  let compacted : Array[(UInt64, Int32)] = Array(capacity=self.ring.length())
  for item in self.ring {
    let (h, idx) = item
    if idx < found {
      compacted.push((h, idx))
    } else if idx > found {
      compacted.push((h, idx - 1))
    }
  }
  self.ring = compacted
  true
}

///|
/// Return `true` when `node` is currently registered in this hash ring.
pub fn[N : Eq + Hash] HashRing::contains(self : HashRing[N], node : N) -> Bool {
  match self.index_by_node {
    Some(m) => m.contains(node)
    None => false
  }
}

///|
fn[N] HashRing::lower_bound(self : HashRing[N], target : UInt64) -> Int32 {
  let mut lo = 0
  let mut hi = self.ring.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if self.ring[mid].0 < target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  if lo >= self.ring.length() {
    0
  } else {
    lo
  }
}

///|
/// Look up the primary physical node responsible for `key` in `O(log V)` time.
/// Returns `None` when the ring is empty.
pub fn[N] HashRing::get(self : HashRing[N], key : StringView) -> N? {
  if self.ring.is_empty() {
    return None
  }
  let h = hash_ring_key_u64(key)
  let pos = self.lower_bound(h)
  let node_idx = self.ring[pos].1
  Some(self.entries[node_idx].node)
}

///|
/// Return up to `n` distinct physical nodes walking clockwise around the ring from `key`.
pub fn[N : Eq] HashRing::get_n(
  self : HashRing[N],
  key : StringView,
  n : Int32,
) -> Array[N] {
  if n <= 0 || self.ring.is_empty() {
    return []
  }
  let limit = if n < self.entries.length() { n } else { self.entries.length() }
  let out : Array[N] = Array(capacity=limit)
  let ring_len = self.ring.length()
  let start = self.lower_bound(hash_ring_key_u64(key))
  let mut step = 0
  while step < ring_len && out.length() < limit {
    let pos = (start + step) % ring_len
    let candidate = self.entries[self.ring[pos].1].node
    let mut seen = false
    for existing in out {
      if existing == candidate {
        seen = true
        break
      }
    }
    if !seen {
      out.push(candidate)
    }
    step += 1
  }
  out
}

///|
/// Return all registered physical nodes in insertion order.
pub fn[N] HashRing::nodes(self : HashRing[N]) -> Array[N] {
  let out : Array[N] = Array(capacity=self.entries.length())
  for entry in self.entries {
    out.push(entry.node)
  }
  out
}

///|
/// Return the number of physical nodes currently in the ring.
pub fn[N] HashRing::node_count(self : HashRing[N]) -> Int32 {
  self.entries.length()
}

///|
/// Return the total number of virtual nodes currently indexed on the ring.
pub fn[N] HashRing::ring_size(self : HashRing[N]) -> Int32 {
  self.ring.length()
}

///|
/// Return `true` when no physical nodes are present in the ring.
pub fn[N] HashRing::is_empty(self : HashRing[N]) -> Bool {
  self.entries.is_empty()
}
