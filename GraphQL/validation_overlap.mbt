/// - **Overlay**: c-procedural — The OverlappingFieldsCanBeMerged validation rule, ported from graphql-js 16 with its caching, ordering and complexity budget.

///|
priv struct FieldDetails {
  parent_type : String?
  node : FieldNode
  def : FieldDef?
  is_simple_leaf : Bool
}

///|
priv struct Overlap {
  response_name : String
  fields1 : Array[FieldDetails]
  fields2 : Array[FieldDetails]
}

///|
priv struct CFResult {
  id : Int32
  grouped : Array[(String, Array[FieldDetails])]
  index : Map[String, Int32]
  fragment_names : Array[String]
  compared_fragments : Map[String, Bool]
  overlapping : Map[Int32, Array[Overlap]]
}

///|
priv struct Conflict {
  response_name : String
  reason : String
  fields1 : Array[FieldNode]
  fields2 : Array[FieldNode]
}

///|
priv suberror OverlapAborted

///|
priv struct OverlapCtx {
  ctx : Ctx
  cache : Map[String, CFResult]
  pairs : Map[String, Map[String, Bool]]
  mut budget : Int32
  mut next_id : Int32
  stringified : Map[Int32, String]
}

///|
fn OverlapCtx::spend(
  self : OverlapCtx,
  cost : Int32,
) -> Unit raise OverlapAborted {
  self.budget -= cost
  if self.budget < 0 {
    raise OverlapAborted
  }
}

///|
fn max_detail(text : String) -> String {
  if text.length() > 1000 {
    text.unsafe_substring(start=0, end=1000) + "..."
  } else {
    text
  }
}

///|
fn OverlapCtx::collect_fields(
  self : OverlapCtx,
  parent_type : String?,
  set : SelectionSetNode,
) -> CFResult {
  let key = parent_type.unwrap_or("") + ":" + set.loc.start.to_string()
  if self.cache.get(key) is Some(r) {
    return r
  }
  let grouped : Array[(String, Array[FieldDetails])] = []
  let index : Map[String, Int32] = Map([])
  let names = OrderedNames::new()
  self.collect_impl(parent_type, set, grouped, index, names)
  let id = self.next_id
  self.next_id += 1
  let r = {
    id,
    grouped,
    index,
    fragment_names: names.order,
    compared_fragments: Map([]),
    overlapping: Map([]),
  }
  self.cache[key] = r
  r
}

///|
fn OverlapCtx::collect_impl(
  self : OverlapCtx,
  parent_type : String?,
  set : SelectionSetNode,
  grouped : Array[(String, Array[FieldDetails])],
  index : Map[String, Int32],
  names : OrderedNames,
) -> Unit {
  let schema = self.ctx.sch()
  for sel in set.selections {
    match sel {
      Field(f) => {
        let def = match parent_type {
          Some(p) =>
            match schema.types.get(p) {
              Some(Object(_) | Interface(_) as t) => t.field(f.name.value)
              _ => None
            }
          None => None
        }
        let key = f.response_key()
        let details = {
          parent_type,
          node: f,
          def,
          is_simple_leaf: f.arguments.length() == 0 && f.selection_set is None,
        }
        match index.get(key) {
          Some(i) => grouped[i].1.push(details)
          None => {
            index[key] = grouped.length()
            grouped.push((key, [details]))
          }
        }
      }
      FragmentSpread(s) => names.add(s.name.value)
      InlineFragment(f) => {
        let t = match f.type_condition {
          Some(tc) =>
            if schema.types.contains(tc.value) {
              Some(tc.value)
            } else {
              None
            }
          None => parent_type
        }
        self.collect_impl(t, f.selection_set, grouped, index, names)
      }
    }
  }
}

///|
fn OverlapCtx::fragment_fields(
  self : OverlapCtx,
  fragment : FragmentDefinitionNode,
) -> CFResult {
  let tc = fragment.type_condition.value
  let t = if self.ctx.sch().types.contains(tc) { Some(tc) } else { None }
  self.collect_fields(t, fragment.selection_set)
}

///|
fn OverlapCtx::within_selection_set(
  self : OverlapCtx,
  parent_type : String?,
  set : SelectionSetNode,
) -> Array[Conflict] raise OverlapAborted {
  let conflicts = []
  let r = self.collect_fields(parent_type, set)
  self.conflicts_within(conflicts, r.grouped)
  let names = r.fragment_names
  if names.length() != 0 && (r.grouped.length() != 0 || names.length() > 1) {
    for i in 0..<names.length() {
      self.between_fields_and_fragment(conflicts, false, r, names[i])
      for j in (i + 1)..<names.length() {
        self.between_fragments(conflicts, false, names[i], names[j])
      }
    }
  }
  conflicts
}

///|
fn OverlapCtx::between_fields_and_fragment(
  self : OverlapCtx,
  conflicts : Array[Conflict],
  mutually_exclusive : Bool,
  r : CFResult,
  fragment_name : String,
) -> Unit raise OverlapAborted {
  self.spend(1)
  if r.grouped.length() == 0 {
    return
  }
  let compared = r.compared_fragments.get(fragment_name)
  if compared is Some(false) || (mutually_exclusive && compared is Some(true)) {
    return
  }
  r.compared_fragments[fragment_name] = mutually_exclusive
  guard self.ctx.fragments.get(fragment_name) is Some(fragment) else { return }
  let r2 = self.fragment_fields(fragment)
  if r.id == r2.id {
    return
  }
  self.conflicts_between(conflicts, mutually_exclusive, r, r2)
  for name in r2.fragment_names {
    self.between_fields_and_fragment(conflicts, mutually_exclusive, r, name)
  }
}

///|
fn OverlapCtx::pair_has(
  self : OverlapCtx,
  a : String,
  b : String,
  weak : Bool,
) -> Bool {
  let has = (x : String, y : String) => {
    match self.pairs.get(x) {
      Some(m) =>
        match m.get(y) {
          Some(v) => weak || v == weak
          None => false
        }
      None => false
    }
  }
  has(a, b) || has(b, a)
}

///|
fn OverlapCtx::between_fragments(
  self : OverlapCtx,
  conflicts : Array[Conflict],
  mutually_exclusive : Bool,
  name1 : String,
  name2 : String,
) -> Unit raise OverlapAborted {
  self.spend(2)
  if name1 == name2 {
    return
  }
  if self.pair_has(name1, name2, mutually_exclusive) {
    return
  }
  match self.pairs.get(name1) {
    Some(m) => m[name2] = mutually_exclusive
    None => self.pairs[name1] = Map([(name2, mutually_exclusive)])
  }
  guard self.ctx.fragments.get(name1) is Some(f1) &&
    self.ctx.fragments.get(name2) is Some(f2) else {
    return
  }
  let r1 = self.fragment_fields(f1)
  let r2 = self.fragment_fields(f2)
  self.conflicts_between(conflicts, mutually_exclusive, r1, r2)
  for n2 in r2.fragment_names {
    self.between_fragments(conflicts, mutually_exclusive, name1, n2)
  }
  for n1 in r1.fragment_names {
    self.between_fragments(conflicts, mutually_exclusive, n1, name2)
  }
}

///|
fn OverlapCtx::between_sub_selection_sets(
  self : OverlapCtx,
  mutually_exclusive : Bool,
  parent1 : String?,
  set1 : SelectionSetNode,
  parent2 : String?,
  set2 : SelectionSetNode,
) -> Array[Conflict] raise OverlapAborted {
  let conflicts = []
  let r1 = self.collect_fields(parent1, set1)
  let r2 = self.collect_fields(parent2, set2)
  self.conflicts_between(conflicts, mutually_exclusive, r1, r2)
  for n2 in r2.fragment_names {
    self.between_fields_and_fragment(conflicts, mutually_exclusive, r1, n2)
  }
  for n1 in r1.fragment_names {
    self.between_fields_and_fragment(conflicts, mutually_exclusive, r2, n1)
  }
  for n1 in r1.fragment_names {
    for n2 in r2.fragment_names {
      self.between_fragments(conflicts, mutually_exclusive, n1, n2)
    }
  }
  conflicts
}

///|
fn OverlapCtx::conflicts_within(
  self : OverlapCtx,
  conflicts : Array[Conflict],
  grouped : Array[(String, Array[FieldDetails])],
) -> Unit raise OverlapAborted {
  for g in grouped {
    let fields = g.1
    if fields.length() > 1 {
      for i in 0..<fields.length() {
        for j in (i + 1)..<fields.length() {
          if self.find_conflict(false, g.0, fields[i], fields[j]) is Some(c) {
            conflicts.push(c)
          }
        }
      }
    }
  }
}

///|
fn OverlapCtx::conflicts_between(
  self : OverlapCtx,
  conflicts : Array[Conflict],
  mutually_exclusive : Bool,
  r1 : CFResult,
  r2 : CFResult,
) -> Unit raise OverlapAborted {
  if r1.grouped.length() == 0 || r2.grouped.length() == 0 {
    return
  }
  for o in self.overlapping_fields(r1, r2) {
    for f1 in o.fields1 {
      for f2 in o.fields2 {
        if self.find_conflict(mutually_exclusive, o.response_name, f1, f2)
          is Some(c) {
          conflicts.push(c)
        }
      }
    }
  }
}

///|
fn OverlapCtx::overlapping_fields(
  self : OverlapCtx,
  r1 : CFResult,
  r2 : CFResult,
) -> Array[Overlap] raise OverlapAborted {
  if r1.overlapping.get(r2.id) is Some(o) {
    return o
  }
  let out = []
  for g in r1.grouped {
    self.spend(1)
    if r2.index.get(g.0) is Some(i) {
      out.push({ response_name: g.0, fields1: g.1, fields2: r2.grouped[i].1, })
    }
  }
  r1.overlapping[r2.id] = out
  out
}

///|
fn stringify_value(v : ValueNode) -> String {
  match v {
    Variable(n, ..) => "[\"Variable\",\{Json::string(n.value).stringify()}]"
    Object(fields, ..) => {
      let sorted = fields.copy()
      sorted.sort_by((a, b) => a.name.value.compare(b.name.value))
      let parts = sorted.map(f => {
        "[\{Json::string(f.name.value).stringify()},\{stringify_value(f.value)}]"
      })
      "[\"ObjectValue\",[" + parts.join(",") + "]]"
    }
    List(vs, ..) =>
      "[\"ListValue\",[" + vs.map(stringify_value).join(",") + "]]"
    String(s, block~, ..) =>
      "[\"StringValue\",\{Json::string(s).stringify()},\{block}]"
    Int(s, ..) => "[\"IntValue\",\{Json::string(s).stringify()}]"
    Float(s, ..) => "[\"FloatValue\",\{Json::string(s).stringify()}]"
    Boolean(b, ..) => "[\"BooleanValue\",\{b}]"
    Null(..) => "[\"NullValue\",null]"
    Enum(s, ..) => "[\"EnumValue\",\{Json::string(s).stringify()}]"
  }
}

///|
fn OverlapCtx::same_arguments(
  self : OverlapCtx,
  a1 : Array[ArgumentNode],
  a2 : Array[ArgumentNode],
) -> Bool raise OverlapAborted {
  if a1.length() == 0 {
    return a2.length() == 0
  }
  if a1.length() != a2.length() {
    return false
  }
  let values2 : Map[String, ValueNode] = Map([])
  for a in a2 {
    values2[a.name.value] = a.value
  }
  for a in a1 {
    self.spend(1)
    guard values2.get(a.name.value) is Some(v2) else { return false }
    if self.stringify(a.value) != self.stringify(v2) {
      return false
    }
  }
  true
}

///|
fn OverlapCtx::stringify(self : OverlapCtx, v : ValueNode) -> String {
  let key = v.loc().start
  if key > 0 || v.loc().end_ > 0 {
    if self.stringified.get(key) is Some(s) {
      return s
    }
  }
  let s = stringify_value(v)
  self.stringified[key] = s
  s
}

///|
fn OverlapCtx::types_conflict(
  self : OverlapCtx,
  t1 : TypeRef,
  t2 : TypeRef,
) -> Bool raise OverlapAborted {
  if t1 == t2 {
    return false
  }
  self.spend(1)
  match (t1, t2) {
    (List(a), List(b)) => self.types_conflict(a, b)
    (List(_), _) | (_, List(_)) => true
    (NonNull(a), NonNull(b)) => self.types_conflict(a, b)
    (NonNull(_), _) | (_, NonNull(_)) => true
    (Named(a), Named(b)) => {
      let schema = self.ctx.sch()
      let leaf = (n : String) => schema.types.get(n) is Some(t) && t.is_leaf()
      if leaf(a) || leaf(b) {
        a != b
      } else {
        false
      }
    }
  }
}

///|
fn OverlapCtx::find_conflict(
  self : OverlapCtx,
  parent_exclusive : Bool,
  response_name : String,
  d1 : FieldDetails,
  d2 : FieldDetails,
) -> Conflict? raise OverlapAborted {
  let schema = self.ctx.sch()
  let is_object = (p : String?) => {
    match p {
      Some(n) => schema.types.get(n) is Some(Object(_))
      None => false
    }
  }
  let exclusive = parent_exclusive ||
    (
      d1.parent_type != d2.parent_type &&
      is_object(d1.parent_type) &&
      is_object(d2.parent_type)
    )
  self.spend(2)
  let type1 = d1.def.map(d => d.type_)
  let type2 = d2.def.map(d => d.type_)
  if d1.is_simple_leaf &&
    d2.is_simple_leaf &&
    type1 == type2 &&
    d1.node.name.value == d2.node.name.value {
    return None
  }
  let node1 = d1.node
  let node2 = d2.node
  if !exclusive {
    let name1 = node1.name.value
    let name2 = node2.name.value
    let reason = if name1 != name2 {
      Some(
        "\"\{max_detail(name1)}\" and \"\{max_detail(name2)}\" are different fields",
      )
    } else if self.same_arguments(node1.arguments, node2.arguments) {
      None
    } else {
      Some("they have differing arguments")
    }
    if reason is Some(r) {
      return Some({
        response_name,
        reason: r,
        fields1: [node1],
        fields2: [node2],
      })
    }
  }
  if type1 is Some(t1) && type2 is Some(t2) && self.types_conflict(t1, t2) {
    return Some({
      response_name,
      reason: "they return conflicting types \"\{t1}\" and \"\{t2}\"",
      fields1: [node1],
      fields2: [node2],
    })
  }
  if node1.selection_set is Some(s1) && node2.selection_set is Some(s2) {
    let conflicts = self.between_sub_selection_sets(
      exclusive,
      type1.map(t => t.name()),
      s1,
      type2.map(t => t.name()),
      s2,
    )
    if conflicts.length() > 0 {
      let mut message = ""
      for c in conflicts {
        message = message +
          (if message == "" { "" } else { " and " }) +
          "subfields \"\{max_detail(c.response_name)}\" conflict because \{c.reason}"
        if message.length() > 1000 {
          break
        }
      }
      let nodes_of = (node : FieldNode, first : Bool) => {
        let nodes = [node]
        for c in conflicts {
          let remaining = 20 - nodes.length()
          let side = if first { c.fields1 } else { c.fields2 }
          let start = if side.length() > remaining {
            side.length() - remaining
          } else {
            0
          }
          for i in start..<side.length() {
            nodes.push(side[i])
          }
          if nodes.length() == 20 {
            break
          }
        }
        nodes
      }
      return Some({
        response_name,
        reason: max_detail(message),
        fields1: nodes_of(node1, true),
        fields2: nodes_of(node2, false),
      })
    }
  }
  None
}

///|
fn overlapping_fields_can_be_merged_rule(ctx : Ctx) -> Rule {
  let oc : OverlapCtx = {
    ctx,
    cache: Map([]),
    pairs: Map([]),
    budget: 500000,
    next_id: 0,
    stringified: Map([]),
  }
  rule(enter=n => {
    guard n is SelectionSet(set) else { return true }
    if ctx.ancestors.last() is Some(InlineFragment(_)) {
      return true
    }
    if set.selections.length() <= 1 &&
      !(set.selections.get(0) is Some(InlineFragment(_))) {
      return true
    }
    let conflicts = oc.within_selection_set(ctx.parent_type(), set) catch {
      OverlapAborted => {
        ctx.errors.push(GraphQLError::make("Validation aborted."))
        ctx.aborted = true
        return false
      }
    }
    for c in conflicts {
      ctx.report(
        "Fields \"\{max_detail(c.response_name)}\" conflict because \{c.reason}. Use different aliases on the fields to fetch both if this was intentional.",
        (c.fields1 + c.fields2).map(f => f.loc),
      )
    }
    true
  })
}
