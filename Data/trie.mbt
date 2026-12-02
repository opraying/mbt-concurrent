/// - **Overlay**: builder-values — Character-indexed prefix `Trie[V]` with exact lookup, removal pruning, longest-prefix match, and lexicographical prefix scans.

///|
priv struct TrieNode[V] {
  children : Map[Char, TrieNode[V]]
  value : V?
}

///|
fn[V] trie_node_empty() -> TrieNode[V] {
  { children: Map([]), value: None, }
}

///|
fn trie_chars(s : StringView) -> Array[Char] {
  let out : Array[Char] = []
  for c in s {
    out.push(c)
  }
  out
}

///|
/// Persistent character-indexed prefix tree mapping string keys to values of type `V`.
/// Structural updates (`insert`, `remove`, `modify`, `insert_many`, `remove_many`) copy only
/// the modified path nodes, leaving previous versions untouched.
pub struct Trie[V] {
  priv root : TrieNode[V]
  priv count : Int32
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
fn[V] trie_node_insert(
  node : TrieNode[V],
  chars : Array[Char],
  idx : Int32,
  value : V,
) -> (TrieNode[V], Bool) {
  if idx == chars.length() {
    let inserted_new = node.value is None
    ({ children: node.children, value: Some(value), }, inserted_new)
  } else {
    let ch = chars[idx]
    let child = match node.children.get(ch) {
      Some(c) => c
      None => trie_node_empty()
    }
    let (new_child, inserted_new) = trie_node_insert(
      child,
      chars,
      idx + 1,
      value,
    )
    let new_children = node.children.copy()
    new_children[ch] = new_child
    ({ children: new_children, value: node.value, }, inserted_new)
  }
}

///|
/// Return a new trie with `key` mapped to `value` without mutating `self`.
pub fn[V] Trie::insert(self : Trie[V], key : StringView, value : V) -> Trie[V] {
  let chars = trie_chars(key)
  let (root, inserted_new) = trie_node_insert(self.root, chars, 0, value)
  { root, count: if inserted_new { self.count + 1 } else { self.count }, }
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
#alias(has)
pub fn[V] Trie::contains(self : Trie[V], key : StringView) -> Bool {
  self.get(key) is Some(_)
}

///|
fn[V] trie_node_remove(
  node : TrieNode[V],
  chars : Array[Char],
  idx : Int32,
) -> (TrieNode[V], Bool) {
  if idx == chars.length() {
    match node.value {
      None => (node, false)
      Some(_) => ({ children: node.children, value: None, }, true)
    }
  } else {
    let ch = chars[idx]
    match node.children.get(ch) {
      None => (node, false)
      Some(child) => {
        let (new_child, removed) = trie_node_remove(child, chars, idx + 1)
        if !removed {
          return (node, false)
        }
        let new_children = node.children.copy()
        if new_child.value is None && new_child.children.is_empty() {
          new_children.remove(ch)
        } else {
          new_children[ch] = new_child
        }
        ({ children: new_children, value: node.value, }, true)
      }
    }
  }
}

///|
/// Return a new trie with `key` removed and any empty ancestor branches pruned, without mutating `self`.
pub fn[V] Trie::remove(self : Trie[V], key : StringView) -> Trie[V] {
  let chars = trie_chars(key)
  let (root, removed) = trie_node_remove(self.root, chars, 0)
  if !removed {
    self
  } else {
    { root, count: self.count - 1, }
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
#alias(longest_prefix_of)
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
#alias(to_entries_with_prefix)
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
#alias(to_entries)
#alias(entries)
pub fn[V] Trie::to_array(self : Trie[V]) -> Array[(String, V)] {
  self.entries_with_prefix("")
}

///|
/// Build a trie from an iterator of `(key, value)` pairs; later duplicates of a key win.
pub fn[V] Trie::from_iter(iter : Iter[(String, V)]) -> Trie[V] {
  let mut trie : Trie[V] = Trie::empty()
  for pair in iter {
    trie = trie.insert(pair.0, pair.1)
  }
  trie
}

///|
/// Build a trie from an array of `(key, value)` pairs; later duplicates of a key win.
pub fn[V] Trie::from_array(entries : ArrayView[(String, V)]) -> Trie[V] {
  Trie::empty().insert_many(entries)
}

///|
/// Return a new trie with every `(key, value)` pair inserted in order (later duplicates win),
/// without mutating `self`.
pub fn[V] Trie::insert_many(
  self : Trie[V],
  entries : ArrayView[(String, V)],
) -> Trie[V] {
  let mut trie = self
  for pair in entries {
    trie = trie.insert(pair.0, pair.1)
  }
  trie
}

///|
/// Return a new trie with every listed key removed (absent keys ignored), pruning emptied branches,
/// without mutating `self`.
pub fn[V] Trie::remove_many(
  self : Trie[V],
  keys : ArrayView[String],
) -> Trie[V] {
  let mut trie = self
  for key in keys {
    trie = trie.remove(key)
  }
  trie
}

///|
fn[V] trie_node_modify(
  node : TrieNode[V],
  chars : Array[Char],
  idx : Int32,
  f : (V) -> V,
) -> (TrieNode[V], Bool) {
  if idx == chars.length() {
    match node.value {
      None => (node, false)
      Some(v) => ({ children: node.children, value: Some(f(v)), }, true)
    }
  } else {
    let ch = chars[idx]
    match node.children.get(ch) {
      None => (node, false)
      Some(child) => {
        let (new_child, changed) = trie_node_modify(child, chars, idx + 1, f)
        if !changed {
          return (node, false)
        }
        let new_children = node.children.copy()
        new_children[ch] = new_child
        ({ children: new_children, value: node.value, }, true)
      }
    }
  }
}

///|
/// Return a new trie with the value stored at `key` replaced by `f(value)` without mutating `self`;
/// returns `self` unchanged when `key` is absent.
pub fn[V] Trie::modify(
  self : Trie[V],
  key : StringView,
  f : (V) -> V,
) -> Trie[V] {
  let chars = trie_chars(key)
  let (root, changed) = trie_node_modify(self.root, chars, 0, f)
  if !changed {
    self
  } else {
    { root, count: self.count, }
  }
}

///|
/// Return all keys in lexicographical order.
pub fn[V] Trie::keys(self : Trie[V]) -> Array[String] {
  self.keys_with_prefix("")
}

///|
/// Return all values ordered by their key in lexicographical order.
pub fn[V] Trie::values(self : Trie[V]) -> Array[V] {
  self.values_with_prefix("")
}

///|
/// Return the values of all keys sharing `prefix` (the entry for `prefix` itself included),
/// ordered by key in lexicographical order.
pub fn[V] Trie::values_with_prefix(
  self : Trie[V],
  prefix : StringView,
) -> Array[V] {
  let entries = self.entries_with_prefix(prefix)
  let out : Array[V] = Array(capacity=entries.length())
  for pair in entries {
    out.push(pair.1)
  }
  out
}

///|
/// Call `f(key, value)` for every entry in lexicographical key order.
pub fn[V] Trie::each(self : Trie[V], f : (String, V) -> Unit) -> Unit {
  for pair in self.to_array() {
    f(pair.0, pair.1)
  }
}

///|
/// Fold `f(acc, key, value)` over every entry in lexicographical key order, starting from `init`.
pub fn[V, Z] Trie::reduce(
  self : Trie[V],
  init : Z,
  f : (Z, String, V) -> Z,
) -> Z {
  let mut acc = init
  for pair in self.to_array() {
    acc = f(acc, pair.0, pair.1)
  }
  acc
}

///|
/// Return a new trie with the same keys whose values are `f(key, value)`.
pub fn[V, A] Trie::map(self : Trie[V], f : (String, V) -> A) -> Trie[A] {
  let mut out : Trie[A] = Trie::empty()
  for pair in self.to_array() {
    out = out.insert(pair.0, f(pair.0, pair.1))
  }
  out
}

///|
/// Return a new trie keeping only the entries for which `f(key, value)` is `true`.
pub fn[V] Trie::filter(self : Trie[V], f : (String, V) -> Bool) -> Trie[V] {
  let mut out : Trie[V] = Trie::empty()
  for pair in self.to_array() {
    if f(pair.0, pair.1) {
      out = out.insert(pair.0, pair.1)
    }
  }
  out
}

///|
/// Return a new trie holding `b` for every entry where `f(key, value)` is `Some(b)`.
pub fn[V, A] Trie::filter_map(self : Trie[V], f : (String, V) -> A?) -> Trie[A] {
  let mut out : Trie[A] = Trie::empty()
  for pair in self.to_array() {
    match f(pair.0, pair.1) {
      Some(b) => out = out.insert(pair.0, b)
      None => ()
    }
  }
  out
}

///|
/// Drop the `None` values of a trie of options, unwrapping the remaining ones into a new trie.
pub fn[A] Trie::compact(self : Trie[A?]) -> Trie[A] {
  self.filter_map((_key, value) => value)
}

///|
pub impl[V : Eq] Eq for Trie[V] with fn equal(self, other) {
  self.count == other.count && self.to_array() == other.to_array()
}

///|
pub impl[V : @debug.Debug] @debug.Debug for Trie[V] with fn to_repr(self) {
  @debug.Repr::ctor("Trie", [(None, @debug.Repr(self.to_array()))])
}
