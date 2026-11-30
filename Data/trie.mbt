/// - **Overlay**: builder-values — Character-indexed prefix `Trie[V]` with exact lookup, removal pruning, longest-prefix match, and lexicographical prefix scans.

///|
priv struct TrieNode[V] {
  children : Map[Char, TrieNode[V]]
  mut value : V?
}

///|
fn[V] trie_node_empty() -> TrieNode[V] {
  { children: Map([]), value: None, }
}

///|
/// Character-indexed prefix tree mapping string keys to values of type `V`.
pub struct Trie[V] {
  priv root : TrieNode[V]
  priv mut count : Int32
}

///|
/// Construct an empty `Trie[V]`.
pub fn[V] Trie::empty() -> Trie[V] {
  { root: trie_node_empty(), count: 0, }
}

///|
/// Construct an empty `Trie[V]`.
#alias(make)
pub fn[V] Trie::new() -> Trie[V] {
  Trie::empty()
}

///|
/// Insert `key` -> `value` into the trie, returning any previously associated value.
pub fn[V] Trie::insert(self : Trie[V], key : StringView, value : V) -> V? {
  let mut node = self.root
  for c in key {
    match node.children.get(c) {
      Some(child) => node = child
      None => {
        let created = trie_node_empty()
        node.children[c] = created
        node = created
      }
    }
  }
  let prev = node.value
  node.value = Some(value)
  if prev is None {
    self.count += 1
  }
  prev
}

///|
fn[V] Trie::find_node(self : Trie[V], key : StringView) -> TrieNode[V]? {
  let mut node = self.root
  for c in key {
    match node.children.get(c) {
      Some(child) => node = child
      None => return None
    }
  }
  Some(node)
}

///|
/// Retrieve the value stored at `key`, or `None` if absent.
pub fn[V] Trie::get(self : Trie[V], key : StringView) -> V? {
  match self.find_node(key) {
    Some(node) => node.value
    None => None
  }
}

///|
/// Return `true` when `key` has a value stored in the trie.
pub fn[V] Trie::contains(self : Trie[V], key : StringView) -> Bool {
  self.get(key) is Some(_)
}

///|
/// Remove `key` from the trie and prune any empty ancestor nodes, returning the removed value if present.
pub fn[V] Trie::remove(self : Trie[V], key : StringView) -> V? {
  let path : Array[(TrieNode[V], Char)] = []
  let mut node = self.root
  for c in key {
    match node.children.get(c) {
      Some(child) => {
        path.push((node, c))
        node = child
      }
      None => return None
    }
  }
  match node.value {
    None => None
    Some(removed) => {
      node.value = None
      self.count -= 1
      let mut child = node
      let mut i = path.length() - 1
      while i >= 0 {
        if child.value is None && child.children.is_empty() {
          let (parent, ch) = path[i]
          parent.children.remove(ch)
          child = parent
          i -= 1
        } else {
          break
        }
      }
      Some(removed)
    }
  }
}

///|
/// Return the number of stored key-value entries in the trie.
pub fn[V] Trie::size(self : Trie[V]) -> Int32 {
  self.count
}

///|
/// Return `true` when the trie contains zero entries.
pub fn[V] Trie::is_empty(self : Trie[V]) -> Bool {
  self.count == 0
}

///|
/// Find the longest stored key that is a prefix of `query`, returning `(matched_key, value)`.
pub fn[V] Trie::longest_prefix(
  self : Trie[V],
  query : StringView,
) -> (String, V)? {
  let sb = StringBuilder()
  let mut best : (String, V)? = match self.root.value {
    Some(v) => Some(("", v))
    None => None
  }
  let mut node = self.root
  for c in query {
    match node.children.get(c) {
      None => break
      Some(child) => {
        sb.write_char(c)
        node = child
        match node.value {
          Some(v) => best = Some((sb.to_string(), v))
          None => ()
        }
      }
    }
  }
  best
}

///|
fn[V] trie_collect(
  node : TrieNode[V],
  prefix : String,
  out : Array[(String, V)],
) -> Unit {
  match node.value {
    Some(v) => out.push((prefix, v))
    None => ()
  }
  let keys : Array[Char] = []
  node.children.each((ch, _child) => keys.push(ch))
  keys.sort()
  for ch in keys {
    match node.children.get(ch) {
      Some(child) => {
        let sb = StringBuilder()
        sb.write_string(prefix)
        sb.write_char(ch)
        trie_collect(child, sb.to_string(), out)
      }
      None => ()
    }
  }
}

///|
/// Return all keys sharing `prefix` in lexicographical order.
pub fn[V] Trie::keys_with_prefix(
  self : Trie[V],
  prefix : StringView,
) -> Array[String] {
  let entries = self.entries_with_prefix(prefix)
  let out : Array[String] = Array(capacity=entries.length())
  for pair in entries {
    out.push(pair.0)
  }
  out
}

///|
/// Return all `(key, value)` entries sharing `prefix` in lexicographical key order.
pub fn[V] Trie::entries_with_prefix(
  self : Trie[V],
  prefix : StringView,
) -> Array[(String, V)] {
  match self.find_node(prefix) {
    None => []
    Some(node) => {
      let out : Array[(String, V)] = []
      trie_collect(node, prefix.to_owned(), out)
      out
    }
  }
}

///|
/// Return all `(key, value)` entries in the trie in lexicographical key order.
pub fn[V] Trie::to_array(self : Trie[V]) -> Array[(String, V)] {
  self.entries_with_prefix("")
}
