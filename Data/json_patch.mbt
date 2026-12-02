/// - **Overlay**: builder-values — RFC 6902 `JsonPatch` documents over core `Json`: structural diff (`get`), non-mutating `apply`, and JSON (de)serialisation.

///|
/// One JSON Patch operation. Paths are RFC 6901 JSON Pointer strings; `""` is
/// the whole document and a final `-` token appends to an array on `Add`.
///
/// `Add`, `Remove` and `Replace` are the operations Effect's `JsonPatch` models
/// (and the only ones `JsonPatch::get` emits); `Move`, `Copy` and `Test` complete
/// the RFC 6902 operation set for `apply`.
#derive(Eq, @debug.Debug)
pub(all) enum JsonPatchOperation {
  Add(path~ : String, value~ : Json)
  Remove(path~ : String)
  Replace(path~ : String, value~ : Json)
  Move(from~ : String, path~ : String)
  Copy(from~ : String, path~ : String)
  Test(path~ : String, value~ : Json)
}

///|
/// Error raised when a patch cannot be applied or decoded.
///
/// - `InvalidPointer(pointer)`: a `path`/`from` is not a valid JSON Pointer.
/// - `RootRemove`: `remove` addressed the whole document (unsupported, as in Effect).
/// - `ParentNotFound(op, path)`: the parent of `path` is missing or not a container.
/// - `PathNotFound(op, pointer)`: the value read by `test`/`move`/`copy` does not exist.
/// - `InvalidIndex(path, token)`: an array was addressed with a non-index token
///   (including `-` for anything but `add`, and indexes with leading zeros).
/// - `IndexOutOfBounds(path)`: an array index is past the end.
/// - `MissingProperty(path, token)`: `remove`/`replace` of an absent object member.
/// - `TestFailed(path)`: a `test` operation found a different value.
/// - `MoveIntoDescendant(from, path)`: `move` whose `from` is a proper prefix of `path`.
/// - `InvalidDocument(message)`: `JsonPatch::from_json` got a malformed patch document.
#derive(Eq, @debug.Debug)
pub(all) suberror JsonPatchError {
  InvalidPointer(String)
  RootRemove
  ParentNotFound(String, String)
  PathNotFound(String, String)
  InvalidIndex(String, String)
  IndexOutOfBounds(String)
  MissingProperty(String, String)
  TestFailed(String)
  MoveIntoDescendant(String, String)
  InvalidDocument(String)
}

///|
pub impl Show for JsonPatchError with fn output(self, logger) {
  let message = match self {
    InvalidPointer(pointer) => "Invalid JSON Pointer: \{pointer.escape()}"
    RootRemove => "Unsupported operation at the root"
    ParentNotFound(op, path) =>
      "Cannot \{op} at \{path.escape()} (parent not found or not a container)."
    PathNotFound(op, path) => "Cannot \{op}: no value at \{path.escape()}."
    InvalidIndex(path, token) =>
      "Invalid array index \{token.escape()} at \{path.escape()}."
    IndexOutOfBounds(path) => "Array index out of bounds at \{path.escape()}."
    MissingProperty(path, token) =>
      "Property \{token.escape()} does not exist at \{path.escape()}."
    TestFailed(path) => "Test failed at \{path.escape()}."
    MoveIntoDescendant(from, path) =>
      "Cannot move \{from.escape()} into its own child \{path.escape()}."
    InvalidDocument(message) => "Invalid JSON Patch document: \{message}"
  }
  logger.write_string(message)
}

///|
pub extend JsonPatchError with Show::{output, to_string}

///|
/// The RFC 6902 operation name: `add`, `remove`, `replace`, `move`, `copy` or `test`.
pub fn JsonPatchOperation::op(self : JsonPatchOperation) -> String {
  match self {
    Add(..) => "add"
    Remove(..) => "remove"
    Replace(..) => "replace"
    Move(..) => "move"
    Copy(..) => "copy"
    Test(..) => "test"
  }
}

///|
/// The target location (`path`) of the operation, as a JSON Pointer string.
pub fn JsonPatchOperation::path(self : JsonPatchOperation) -> String {
  match self {
    Add(path~, ..)
    | Remove(path~)
    | Replace(path~, ..)
    | Move(path~, ..)
    | Copy(path~, ..)
    | Test(path~, ..) => path
  }
}

///|
pub impl ToJson for JsonPatchOperation with fn to_json(self) {
  let members : Map[String, Json] = { "op": Json::string(self.op()) }
  match self {
    Add(path~, value~) | Replace(path~, value~) | Test(path~, value~) => {
      members["path"] = Json::string(path)
      members["value"] = value
    }
    Remove(path~) => members["path"] = Json::string(path)
    Move(from~, path~) | Copy(from~, path~) => {
      members["from"] = Json::string(from)
      members["path"] = Json::string(path)
    }
  }
  Json::object(members)
}

///|
pub extend JsonPatchOperation with ToJson::{to_json}

///|
pub impl Show for JsonPatchOperation with fn output(self, logger) {
  logger.write_string(self.to_json().stringify())
}

///|
pub extend JsonPatchOperation with Show::{output, to_string}

///|
fn json_patch_string_member(
  members : Map[String, Json],
  key : String,
  index : Int32,
) -> String raise JsonPatchError {
  match members.get(key) {
    Some(String(value)) => value
    _ =>
      raise InvalidDocument(
        "operation \{index} needs a string member \{key.escape()}",
      )
  }
}

///|
fn json_patch_value_member(
  members : Map[String, Json],
  index : Int32,
) -> Json raise JsonPatchError {
  match members.get("value") {
    Some(value) => value
    None => raise InvalidDocument("operation \{index} needs a member \"value\"")
  }
}

///|
fn json_patch_operation_from_json(
  json : Json,
  index : Int32,
) -> JsonPatchOperation raise JsonPatchError {
  guard json is Object(members) else {
    raise InvalidDocument("operation \{index} is not an object")
  }
  let op = json_patch_string_member(members, "op", index)
  let path = json_patch_string_member(members, "path", index)
  match op {
    "add" => Add(path~, value=json_patch_value_member(members, index))
    "remove" => Remove(path~)
    "replace" => Replace(path~, value=json_patch_value_member(members, index))
    "move" => Move(from=json_patch_string_member(members, "from", index), path~)
    "copy" => Copy(from=json_patch_string_member(members, "from", index), path~)
    "test" => Test(path~, value=json_patch_value_member(members, index))
    _ =>
      raise InvalidDocument("operation \{index} has unknown op \{op.escape()}")
  }
}

///|
/// Decode one RFC 6902 operation object such as `{"op":"add","path":"/a","value":1}`.
/// Unknown members (for example Effect's `description`) are ignored.
pub fn JsonPatchOperation::from_json(
  json : Json,
) -> JsonPatchOperation raise JsonPatchError {
  json_patch_operation_from_json(json, 0)
}

///|
/// A JSON Patch document: an ordered list of operations applied first to last,
/// each one seeing the document produced by the previous ones.
#derive(Eq, @debug.Debug)
pub struct JsonPatch {
  priv ops : Array[JsonPatchOperation]
}

///|
pub impl ToJson for JsonPatch with fn to_json(self) {
  Json::array(self.ops.map(op => op.to_json()))
}

///|
pub extend JsonPatch with ToJson::{to_json}

///|
pub impl Show for JsonPatch with fn output(self, logger) {
  logger.write_string(self.to_json().stringify())
}

///|
pub extend JsonPatch with Show::{output, to_string}

///|
/// The empty (no-op) patch.
pub fn JsonPatch::empty() -> JsonPatch {
  { ops: [], }
}

///|
/// Build a patch from operations (copied, applied in order).
#alias(make)
pub fn JsonPatch::from_array(ops : ArrayView[JsonPatchOperation]) -> JsonPatch {
  { ops: ops.to_owned(), }
}

///|
/// Decode an RFC 6902 patch document (a JSON array of operation objects).
pub fn JsonPatch::from_json(json : Json) -> JsonPatch raise JsonPatchError {
  guard json is Array(items) else {
    raise InvalidDocument("a patch must be a JSON array")
  }
  let ops : Array[JsonPatchOperation] = []
  for i, item in items {
    ops.push(json_patch_operation_from_json(item, i))
  }
  { ops, }
}

///|
/// Return a copy of the operations, in application order.
pub fn JsonPatch::operations(self : JsonPatch) -> Array[JsonPatchOperation] {
  self.ops.copy()
}

///|
/// Number of operations in the patch.
pub fn JsonPatch::length(self : JsonPatch) -> Int32 {
  self.ops.length()
}

///|
/// Return `true` for a patch without operations.
pub fn JsonPatch::is_empty(self : JsonPatch) -> Bool {
  self.ops.is_empty()
}

///|
/// Return a patch that applies `self` and then `other`.
pub fn JsonPatch::concat(self : JsonPatch, other : JsonPatch) -> JsonPatch {
  let ops = self.ops.copy()
  for op in other.ops {
    ops.push(op)
  }
  { ops, }
}

///|
// Structural JSON equality: numbers by value (ignoring their textual `repr`),
// objects regardless of member order.
fn json_patch_json_equal(a : Json, b : Json) -> Bool {
  match (a, b) {
    (Null, Null) | (True, True) | (False, False) => true
    (Number(x, ..), Number(y, ..)) => x == y
    (String(x), String(y)) => x == y
    (Array(xs), Array(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i in 0..<xs.length() {
        if !json_patch_json_equal(xs[i], ys[i]) {
          return false
        }
      }
      true
    }
    (Object(xs), Object(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for key, x in xs {
        match ys.get(key) {
          Some(y) => if !json_patch_json_equal(x, y) { return false }
          None => return false
        }
      }
      true
    }
    _ => false
  }
}

///|
// UTF-16 code unit order, the order of JavaScript's default `sort` (core's
// `String::compare` orders by length first).
fn json_patch_compare_keys(a : String, b : String) -> Int32 {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<n {
    let x = a.unsafe_get(i)
    let y = b.unsafe_get(i)
    if x != y {
      return if x < y { -1 } else { 1 }
    }
  }
  a.length().compare(b.length())
}

///|
fn json_patch_get_loop(
  old_value : Json,
  new_value : Json,
  path : String,
  out : Array[JsonPatchOperation],
) -> Unit {
  match (old_value, new_value) {
    (Array(xs), Array(ys)) => {
      let len1 = xs.length()
      let len2 = ys.length()
      let shared = if len1 < len2 { len1 } else { len2 }
      for i in 0..<shared {
        json_patch_get_loop(xs[i], ys[i], "\{path}/\{i}", out)
      }
      // Remove from the end so earlier indexes do not shift.
      let mut i = len1 - 1
      while i >= len2 {
        out.push(Remove(path="\{path}/\{i}"))
        i -= 1
      }
      for i in len1..<len2 {
        out.push(Add(path="\{path}/\{i}", value=ys[i]))
      }
    }
    (Object(xs), Object(ys)) => {
      let keys : Array[String] = []
      for key, _ in xs {
        keys.push(key)
      }
      for key, _ in ys {
        if !xs.contains(key) {
          keys.push(key)
        }
      }
      keys.sort_by(json_patch_compare_keys)
      for key in keys {
        let key_path = "\{path}/\{JsonPointer::escape_token(key)}"
        match (xs.get(key), ys.get(key)) {
          (Some(x), Some(y)) => json_patch_get_loop(x, y, key_path, out)
          (None, Some(y)) => out.push(Add(path=key_path, value=y))
          _ => out.push(Remove(path=key_path))
        }
      }
    }
    _ =>
      if !json_patch_json_equal(old_value, new_value) {
        out.push(Replace(path~, value=new_value))
      }
  }
}

///|
/// Compute a structural patch that turns `old_value` into `new_value`
/// (Effect's `JsonPatch.get`). Identical values give the empty patch; arrays
/// are compared index by index (no move detection; surplus elements are removed
/// from the highest index down, new ones appended in order); object keys are
/// visited in sorted (UTF-16 code unit) order; anything else that differs
/// becomes a `Replace`. Only `Add`/`Remove`/`Replace` are emitted. The result is
/// deterministic but not guaranteed minimal.
#alias(diff)
pub fn JsonPatch::get(old_value : Json, new_value : Json) -> JsonPatch {
  let ops : Array[JsonPatchOperation] = []
  json_patch_get_loop(old_value, new_value, "", ops)
  { ops, }
}

///|
fn json_patch_tokens(pointer : String) -> Array[String] raise JsonPatchError {
  JsonPointer::parse(pointer).tokens catch {
    _ => raise InvalidPointer(pointer)
  }
}

///|
fn json_patch_index(
  token : String,
  path : String,
) -> Int32 raise JsonPatchError {
  match json_pointer_array_index(token) {
    Some(index) => index
    None => raise InvalidIndex(path, token)
  }
}

///|
// kind: 0 = add, 1 = remove, 2 = replace. `tokens` is non-empty. Copies every
// container on the way down, so `doc` is never mutated.
fn json_patch_modify(
  doc : Json,
  tokens : Array[String],
  depth : Int32,
  kind : Int32,
  value : Json,
  op : String,
  path : String,
) -> Json raise JsonPatchError {
  let token = tokens[depth]
  if depth < tokens.length() - 1 {
    return match doc {
      Array(items) => {
        let index = json_patch_index(token, path)
        if index >= items.length() {
          raise ParentNotFound(op, path)
        }
        let child = json_patch_modify(
          items[index],
          tokens,
          depth + 1,
          kind,
          value,
          op,
          path,
        )
        let updated = items.copy()
        updated[index] = child
        Json::array(updated)
      }
      Object(members) =>
        match members.get(token) {
          Some(inner) => {
            let child = json_patch_modify(
              inner,
              tokens,
              depth + 1,
              kind,
              value,
              op,
              path,
            )
            let updated = members.copy()
            updated[token] = child
            Json::object(updated)
          }
          None => raise ParentNotFound(op, path)
        }
      _ => raise ParentNotFound(op, path)
    }
  }
  match doc {
    Array(items) => {
      if token == "-" && kind != 0 {
        raise InvalidIndex(path, token)
      }
      let index = if token == "-" {
        items.length()
      } else {
        json_patch_index(token, path)
      }
      let max_index = if kind == 0 {
        items.length()
      } else {
        items.length() - 1
      }
      if index > max_index {
        raise IndexOutOfBounds(path)
      }
      let updated = items.copy()
      if kind == 0 {
        updated.insert(index, value)
      } else if kind == 1 {
        updated.remove(index) |> ignore
      } else {
        updated[index] = value
      }
      Json::array(updated)
    }
    Object(members) => {
      if kind != 0 && !members.contains(token) {
        raise MissingProperty(path, token)
      }
      let updated = members.copy()
      if kind == 1 {
        updated.remove(token)
      } else {
        updated[token] = value
      }
      Json::object(updated)
    }
    _ => raise ParentNotFound(op, path)
  }
}

///|
fn json_patch_lookup(
  doc : Json,
  pointer : String,
  op : String,
) -> Json raise JsonPatchError {
  let tokens = json_patch_tokens(pointer)
  let mut cur = doc
  for token in tokens {
    match cur {
      Array(items) => {
        if token == "-" {
          raise InvalidIndex(pointer, token)
        }
        match json_pointer_array_index(token) {
          Some(index) if index >= 0 && index < items.length() =>
            cur = items[index]
          _ => raise PathNotFound(op, pointer)
        }
      }
      Object(members) =>
        match members.get(token) {
          Some(next) => cur = next
          None => raise PathNotFound(op, pointer)
        }
      _ => raise PathNotFound(op, pointer)
    }
  }
  cur
}

///|
fn json_patch_add(
  doc : Json,
  path : String,
  value : Json,
  op : String,
) -> Json raise JsonPatchError {
  let tokens = json_patch_tokens(path)
  if tokens.is_empty() {
    value
  } else {
    json_patch_modify(doc, tokens, 0, 0, value, op, path)
  }
}

///|
/// Apply this single operation to `document` and return the new document.
/// `document` is never mutated: containers along the path are copied (untouched
/// subtrees are shared with the input).
pub fn JsonPatchOperation::apply(
  self : JsonPatchOperation,
  document : Json,
) -> Json raise JsonPatchError {
  match self {
    Add(path~, value~) => json_patch_add(document, path, value, "add")
    Remove(path~) => {
      let tokens = json_patch_tokens(path)
      if tokens.is_empty() {
        raise RootRemove
      }
      json_patch_modify(document, tokens, 0, 1, Json::null(), "remove", path)
    }
    Replace(path~, value~) => {
      let tokens = json_patch_tokens(path)
      if tokens.is_empty() {
        value
      } else {
        json_patch_modify(document, tokens, 0, 2, value, "replace", path)
      }
    }
    Test(path~, value~) => {
      let actual = json_patch_lookup(document, path, "test")
      if !json_patch_json_equal(actual, value) {
        raise TestFailed(path)
      }
      document
    }
    Copy(from~, path~) => {
      let value = json_patch_lookup(document, from, "copy")
      json_patch_add(document, path, value, "copy")
    }
    Move(from~, path~) => {
      let value = json_patch_lookup(document, from, "move")
      let from_tokens = json_patch_tokens(from)
      let path_tokens = json_patch_tokens(path)
      if from_tokens == path_tokens {
        return document
      }
      if JsonPointer::from_tokens(from_tokens).is_prefix_of(
          JsonPointer::from_tokens(path_tokens),
        ) {
        raise MoveIntoDescendant(from, path)
      }
      let removed = json_patch_modify(
        document,
        from_tokens,
        0,
        1,
        Json::null(),
        "move",
        from,
      )
      json_patch_add(removed, path, value, "move")
    }
  }
}

///|
/// Apply every operation in order to `document` and return the result
/// (Effect's `JsonPatch.apply`, extended to the full RFC 6902 operation set).
/// The input is never mutated and an empty patch returns it unchanged; a root
/// `Add`/`Replace` (`path = ""`) returns the operation's value. Raises on invalid
/// pointers, missing parents or members, out-of-bounds indexes, a root `Remove`,
/// and failed `Test`s; nothing is applied partially since the input is untouched.
pub fn JsonPatch::apply(
  self : JsonPatch,
  document : Json,
) -> Json raise JsonPatchError {
  let mut doc = document
  for op in self.ops {
    doc = op.apply(doc)
  }
  doc
}
