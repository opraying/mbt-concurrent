/// - **Overlay**: builder-values — Effect-v4 `PathFilter`: ordered exclusion and inclusion rules (`barrier`/`inherit`/`self` subtrees, scopes, restrictions) that decide root-relative `/`-separated paths, `.gitignore`/`.dockerignore` parsing, and an incremental walk cursor; no file system access.

///|
/// Errors raised by `PathFilter` constructors and lookups where Effect throws a
/// defect: an absolute pattern or one with a `..` segment or an escaped `/`, a
/// scope with an empty, `.` or `..` segment, a looked-up path with a `..`
/// segment, an inclusion with a `Barrier` subtree, and `concat` of incompatible
/// filters.
#derive(Eq, @debug.Debug)
pub(all) suberror PathFilterError {
  InvalidPattern(String)
  InvalidScope(String)
  InvalidPath(String)
  InvalidRule(String)
  IncompatibleFilters(String)
}

///|
/// The human-readable description of this error.
pub fn PathFilterError::message(self : PathFilterError) -> String {
  match self {
    InvalidPattern(pattern) =>
      "PathFilter patterns must be relative, without \"..\" segments or escaped \"/\": \{pattern}"
    InvalidScope(scope) =>
      "PathFilter scope must not contain empty, \".\" or \"..\" segments: \{scope}"
    InvalidPath(path) =>
      "PathFilter paths must not contain \"..\" segments: \{path}"
    InvalidRule(message) => message
    IncompatibleFilters(message) => message
  }
}

///|
pub impl Show for PathFilterError with fn output(self, logger) {
  logger.write_string("PathFilterError: ")
  logger.write_string(self.message())
}

///|
pub extend PathFilterError with Show::{output, to_string}

///|
/// What matching a directory means for the paths inside it (Effect `Rule.subtree`).
///
/// - `Barrier`: if the rule decides the directory, every path inside is excluded
///   by it, as with Git exclusions. Only exclusions can be barriers.
/// - `Inherit`: if the match changed the directory's result at that point in
///   rule order, it also counts for every path inside, and later rules can still
///   override it, as with Docker rules.
/// - `SelfOnly`: the paths inside are left to their own rules, as with Git `!`
///   inclusions (Effect `"self"`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum PathFilterSubtree {
  Barrier
  Inherit
  SelfOnly
}

///|
/// The Effect spelling of this subtree mode: `"barrier"`, `"inherit"` or `"self"`.
pub fn PathFilterSubtree::name(self : PathFilterSubtree) -> String {
  match self {
    Barrier => "barrier"
    Inherit => "inherit"
    SelfOnly => "self"
  }
}

///|
pub impl Show for PathFilterSubtree with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend PathFilterSubtree with Show::{output, to_string}

///|
// A matcher's incremental state: the scope-relative path so far for a
// function matcher, or the live automaton nodes for a glob.
priv enum PathMatcherState {
  MatcherPath(String)
  MatcherNodes(Array[Bool])
}

///|
/// Decides whether a rule matches a path relative to the rule's scope (Effect
/// `PathFilter.PathMatcher`).
///
/// A matcher receives a `/`-separated path without empty or `.` segments and
/// whether the path is a directory. The optional `matches_below` hint, given a
/// directory (`""` for the scope itself), may return `false` only when no strict
/// descendant of it can match; walks use it to skip directories. Both functions
/// must be deterministic.
pub struct PathMatcher {
  priv match_fn : (String, Bool) -> Bool
  priv below_fn : ((String) -> Bool)?
  // set for glob-backed matchers, which are stepped one segment at a time
  priv glob : Glob?
  // whether `match_fn` depends on the directory flag
  priv directory_sensitive : Bool
}

///|
/// Build a matcher from a function over scope-relative paths and an optional
/// `matches_below` pruning hint (Effect `PathMatcher` object).
pub fn PathMatcher::make(
  matches : (String, Bool) -> Bool,
  matches_below? : (String) -> Bool,
) -> PathMatcher {
  {
    match_fn: matches,
    below_fn: matches_below,
    glob: None,
    directory_sensitive: true,
  }
}

///|
// `step` for one glob automaton; with `explicit`, states reached by a `**`
// consuming the name are left out (they never follow links).
fn path_filter_glob_step(
  glob : Glob,
  states : Array[Bool],
  name : String,
  explicit : Bool,
) -> Array[Bool] {
  if !explicit {
    return glob_step(glob, states, name)
  }
  let next = Array::make(glob.nodes.length(), false)
  for state in 0..<glob.nodes.length() {
    if !states[state] {
      continue
    }
    match glob.nodes[state] {
      GlobNodeLiteral(value) => if value == name { next[state + 1] = true }
      GlobNodeWildcard(tokens, leading_dot) =>
        if glob_match_wildcard(tokens, leading_dot, name, glob.dot) {
          next[state + 1] = true
        }
      GlobNodeGlobstar | GlobNodeEnd(_) => ()
    }
  }
  glob_closure(glob.nodes, next)
  next
}

///|
fn path_filter_glob_accepts(
  glob : Glob,
  states : Array[Bool],
  directory : Bool,
) -> Bool {
  for state in 0..<glob.nodes.length() {
    if states[state] &&
      glob.nodes[state] is GlobNodeEnd(directory_only) &&
      (directory || !directory_only) {
      return true
    }
  }
  false
}

///|
fn path_filter_glob_below(glob : Glob, states : Array[Bool]) -> Bool {
  for state in 0..<glob.nodes.length() {
    if states[state] && !(glob.nodes[state] is GlobNodeEnd(_)) {
      return true
    }
  }
  false
}

///|
// The names the live states can step through, when every live state that is
// not an end is a literal segment.
fn path_filter_glob_literals(
  glob : Glob,
  states : Array[Bool],
) -> Array[String]? {
  let names : Array[String] = []
  for state in 0..<glob.nodes.length() {
    if !states[state] {
      continue
    }
    match glob.nodes[state] {
      GlobNodeLiteral(value) => names.push(value)
      GlobNodeEnd(_) => ()
      _ => return None
    }
  }
  Some(names)
}

///|
fn path_filter_glob_run(glob : Glob, path : String) -> (Array[Bool], Bool) {
  let mut states = glob.initial
  let mut empty = true
  for part in path.split("/") {
    if part != "" && part != "." {
      states = glob_step(glob, states, part.to_owned())
      empty = false
    }
  }
  (states, empty)
}

///|
// A matcher backed by a compiled automaton (Effect `internal/glob.pathMatcher`).
fn PathMatcher::from_compiled(glob : Glob) -> PathMatcher {
  let mut directory_sensitive = false
  for node in glob.nodes {
    if node is GlobNodeEnd(true) {
      directory_sensitive = true
    }
  }
  {
    match_fn: (path, directory) => {
      let (states, empty) = path_filter_glob_run(glob, path)
      !empty && path_filter_glob_accepts(glob, states, directory)
    },
    below_fn: Some(directory => {
      let (states, _) = path_filter_glob_run(glob, directory)
      path_filter_glob_below(glob, states)
    }),
    glob: Some(glob),
    directory_sensitive,
  }
}

///|
/// A matcher for `glob` that matches scope-relative paths segment by segment, so
/// filters can evaluate it incrementally and prune directories it cannot match
/// below. `glob.dot()` decides whether wildcards match names that start with `.`.
pub fn PathMatcher::from_glob(glob : Glob) -> PathMatcher {
  PathMatcher::from_compiled(glob)
}

///|
/// Whether this matcher accepts the scope-relative `path` (Effect
/// `PathMatcher.match`); `directory` says whether the path is a directory.
pub fn PathMatcher::matches(
  self : PathMatcher,
  path : StringView,
  directory~ : Bool = false,
) -> Bool {
  (self.match_fn)(path.to_owned(), directory)
}

///|
/// The pruning hint (Effect `PathMatcher.matchesBelow`): `false` only when no
/// strict descendant of `directory` can match. Matchers without a hint return
/// `true`.
pub fn PathMatcher::matches_below(
  self : PathMatcher,
  directory : StringView,
) -> Bool {
  match self.below_fn {
    Some(f) => f(directory.to_owned())
    None => true
  }
}

///|
fn PathMatcher::initial(self : PathMatcher) -> PathMatcherState {
  match self.glob {
    Some(glob) => MatcherNodes(glob.initial)
    None => MatcherPath("")
  }
}

///|
// `None` when the matcher cannot step explicitly (function matchers never
// follow links).
fn PathMatcher::step_state(
  self : PathMatcher,
  state : PathMatcherState,
  name : String,
  explicit : Bool,
) -> PathMatcherState? {
  match (self.glob, state) {
    (Some(glob), MatcherNodes(states)) =>
      Some(MatcherNodes(path_filter_glob_step(glob, states, name, explicit)))
    (_, MatcherPath(path)) =>
      if explicit {
        None
      } else if path == "" {
        Some(MatcherPath(name))
      } else {
        Some(MatcherPath(path + "/" + name))
      }
    (None, MatcherNodes(_)) => None
  }
}

///|
fn PathMatcher::accepts_state(
  self : PathMatcher,
  state : PathMatcherState,
  directory : Bool,
) -> Bool {
  match (self.glob, state) {
    (Some(glob), MatcherNodes(states)) =>
      path_filter_glob_accepts(glob, states, directory)
    (_, MatcherPath(path)) => (self.match_fn)(path, directory)
    (None, MatcherNodes(_)) => false
  }
}

///|
fn PathMatcher::below_state(
  self : PathMatcher,
  state : PathMatcherState,
) -> Bool {
  match (self.glob, state) {
    (Some(glob), MatcherNodes(states)) => path_filter_glob_below(glob, states)
    (_, MatcherPath(path)) =>
      match self.below_fn {
        Some(f) => f(path)
        None => true
      }
    (None, MatcherNodes(_)) => false
  }
}

///|
fn PathMatcher::literals_state(
  self : PathMatcher,
  state : PathMatcherState,
) -> Array[String]? {
  match (self.glob, state) {
    (Some(glob), MatcherNodes(states)) =>
      path_filter_glob_literals(glob, states)
    _ => None
  }
}

///|
/// One exclusion or inclusion rule of a `PathFilter` (Effect `PathFilter.Rule`).
///
/// `directory_only` restricts the rule to directories, `scope` holds the
/// segments of the directory the rule applies below, and `subtree` says what
/// matching a directory means for the paths inside it.
pub struct PathFilterRule {
  priv including : Bool
  priv matcher : PathMatcher
  priv directory_only : Bool
  priv scope : Array[String]
  priv subtree : PathFilterSubtree
}

///|
// Effect `internal/pathFilter.splitScope`.
fn path_filter_split_scope(
  scope : StringView,
) -> Array[String] raise PathFilterError {
  if scope.is_empty() {
    return []
  }
  let segments : Array[String] = []
  for part in scope.split("/") {
    let segment = part.to_owned()
    if segment == "" || segment == "." || segment == ".." {
      raise InvalidScope(scope.to_owned())
    }
    segments.push(segment)
  }
  segments
}

///|
// Removes backslash escapes, keeping the escaped characters.
fn path_filter_decode_segment(segment : String) -> String {
  let chars = segment.to_array()
  let sb = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '\\' && i + 1 < chars.length() {
      i += 1
    }
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
// Whether every brace expansion of `pattern` is relative, without a `..`
// segment or an escaped `/` (Effect `internal/glob.isRelativePattern`).
fn path_filter_is_relative_pattern(pattern : String) -> Bool {
  for expanded in glob_expand_braces(pattern) {
    let absolute = expanded.has_prefix("/") ||
      (
        expanded.length() >= 3 &&
        glob_is_drive_prefix(expanded) &&
        expanded.unsafe_get(2) == '/'
      )
    if absolute {
      return false
    }
    for segment in glob_split_segments(expanded.to_array()) {
      let decoded = path_filter_decode_segment(segment)
      if decoded == ".." || decoded.contains("/") {
        return false
      }
    }
  }
  true
}

///|
fn path_filter_pattern_matcher(
  pattern : StringView,
  dot : Bool,
) -> PathMatcher raise PathFilterError {
  let pattern = pattern.to_owned()
  if !path_filter_is_relative_pattern(pattern) {
    raise InvalidPattern(pattern)
  }
  PathMatcher::from_compiled(Glob::make(pattern, dot~))
}

///|
/// A rule that excludes the paths matching the glob `pattern` (Effect
/// `PathFilter.exclude` with a string pattern).
///
/// The pattern uses `Glob` syntax and is anchored at the scope, so `*.log`
/// matches only directly inside it and `**/*.log` at any depth. Wildcards match
/// names that start with `.` unless `dot` is `false`. `scope` is a
/// `/`-separated directory relative to the root (default: the root).
/// `subtree` defaults to `Barrier`, so nothing inside an excluded directory can
/// be included again; use `Inherit` to allow later inclusions there, or
/// `SelfOnly` to leave the paths inside undecided. A pattern naming only the
/// root, such as `.`, never matches.
///
/// Raises `InvalidPattern` for an absolute pattern or one with a `..` segment
/// or an escaped `/`, and `InvalidScope` for a scope with an empty, `.` or
/// `..` segment.
pub fn PathFilterRule::exclude(
  pattern : StringView,
  directory_only~ : Bool = false,
  scope~ : StringView = "",
  subtree~ : PathFilterSubtree = Barrier,
  dot~ : Bool = true,
) -> PathFilterRule raise PathFilterError {
  let matcher = path_filter_pattern_matcher(pattern, dot)
  PathFilterRule::exclude_matcher(matcher, directory_only~, scope~, subtree~)
}

///|
/// A rule that includes the paths matching the glob `pattern`, overriding
/// earlier rules (Effect `PathFilter.including` with a string pattern).
///
/// Patterns, `scope` and `dot` work as in `PathFilterRule::exclude`.
/// `subtree` defaults to `SelfOnly`, so including a directory does not include
/// the paths inside it. With `Inherit` they are included too if the inclusion
/// changed the directory's result, unless a later rule overrides it. An
/// inclusion cannot override a `Barrier` exclusion of an ancestor directory.
///
/// Raises like `PathFilterRule::exclude`, and `InvalidRule` for a `Barrier`
/// subtree, which only exclusions can have.
pub fn PathFilterRule::include_(
  pattern : StringView,
  directory_only~ : Bool = false,
  scope~ : StringView = "",
  subtree~ : PathFilterSubtree = SelfOnly,
  dot~ : Bool = true,
) -> PathFilterRule raise PathFilterError {
  let matcher = path_filter_pattern_matcher(pattern, dot)
  PathFilterRule::include_matcher(matcher, directory_only~, scope~, subtree~)
}

///|
/// A rule that excludes the paths `matcher` accepts (Effect `PathFilter.exclude`
/// with a `PathMatcher`). Raises `InvalidScope` for a malformed scope.
pub fn PathFilterRule::exclude_matcher(
  matcher : PathMatcher,
  directory_only~ : Bool = false,
  scope~ : StringView = "",
  subtree~ : PathFilterSubtree = Barrier,
) -> PathFilterRule raise PathFilterError {
  {
    including: false,
    matcher,
    directory_only,
    scope: path_filter_split_scope(scope),
    subtree,
  }
}

///|
/// A rule that includes the paths `matcher` accepts (Effect `PathFilter.including`
/// with a `PathMatcher`). Raises `InvalidScope` for a malformed scope and
/// `InvalidRule` for a `Barrier` subtree.
pub fn PathFilterRule::include_matcher(
  matcher : PathMatcher,
  directory_only~ : Bool = false,
  scope~ : StringView = "",
  subtree~ : PathFilterSubtree = SelfOnly,
) -> PathFilterRule raise PathFilterError {
  if subtree is Barrier {
    raise InvalidRule("PathFilter inclusions cannot be barriers")
  }
  {
    including: true,
    matcher,
    directory_only,
    scope: path_filter_split_scope(scope),
    subtree,
  }
}

///|
/// Whether this rule includes the paths it matches (Effect `_tag === "Include"`).
pub fn PathFilterRule::is_include(self : PathFilterRule) -> Bool {
  self.including
}

///|
/// Whether this rule excludes the paths it matches (Effect `_tag === "Exclude"`).
pub fn PathFilterRule::is_exclude(self : PathFilterRule) -> Bool {
  !self.including
}

///|
/// The matcher deciding which scope-relative paths this rule applies to.
pub fn PathFilterRule::matcher(self : PathFilterRule) -> PathMatcher {
  self.matcher
}

///|
/// Whether this rule only matches directories.
pub fn PathFilterRule::directory_only(self : PathFilterRule) -> Bool {
  self.directory_only
}

///|
/// The segments of the directory this rule applies below (empty for the root).
pub fn PathFilterRule::scope(self : PathFilterRule) -> Array[String] {
  self.scope.copy()
}

///|
/// What matching a directory means for the paths inside it.
pub fn PathFilterRule::subtree(self : PathFilterRule) -> PathFilterSubtree {
  self.subtree
}

///|
pub impl ToJson for PathFilterRule with fn to_json(self) {
  let scope : Array[Json] = self.scope.map(s => Json::string(s))
  {
    "_tag": Json::string(if self.including { "Include" } else { "Exclude" }),
    "directoryOnly": Json::boolean(self.directory_only),
    "scope": Json::array(scope),
    "subtree": Json::string(self.subtree.name()),
  }
}

///|
pub extend PathFilterRule with ToJson::{to_json}

///|
pub impl Show for PathFilterRule with fn output(self, logger) {
  logger.write_string("PathFilterRule(")
  logger.write_string(self.to_json().stringify())
  logger.write_string(")")
}

///|
pub extend PathFilterRule with Show::{output, to_string}

///|
/// One element of a `PathFilter::from_input` or `PathFilter::select` list
/// (Effect `string | Rule`). A `Pattern` includes the paths it matches, or
/// excludes them after a leading `!` (write `\!` for a literal `!`).
pub(all) enum PathFilterItem {
  Pattern(String)
  Rule(PathFilterRule)
}

///|
/// The result of evaluating a path (Effect `PathFilter.Match`): `NoMatch` when
/// no rule decides it, otherwise the deciding rule as it was passed in.
pub(all) enum PathFilterMatch {
  NoMatch
  Excluded(PathFilterRule)
  Included(PathFilterRule)
}

///|
pub impl Show for PathFilterMatch with fn output(self, logger) {
  match self {
    NoMatch => logger.write_string("NoMatch")
    Excluded(rule) => {
      logger.write_string("Excluded(")
      logger.write_string(rule.to_json().stringify())
      logger.write_string(")")
    }
    Included(rule) => {
      logger.write_string("Included(")
      logger.write_string(rule.to_json().stringify())
      logger.write_string(")")
    }
  }
}

///|
pub extend PathFilterMatch with Show::{output, to_string}

///|
// A rule's position: `RulePending(depth)` counts the scope segments entered
// (`-1` once the path left the scope or a link the rule may not follow), and
// `RuleActive` is the matcher state below the scope directory.
priv enum PathRuleState {
  RulePending(Int32)
  RuleActive(PathMatcherState)
}

///|
priv struct PathEngineState {
  rules : Array[PathRuleState]
  // the highest-indexed `inherit` hit passed down to the children, -1 for the
  // filter's default, or -2 for an exclusion baseline below a link
  inherited : Int32
  // the barrier exclusion that decided this directory or an ancestor, or -1
  barrier : Int32
}

///|
priv struct PathBelow {
  prune : Bool
  reached : Bool
  candidates : Array[String]?
}

///|
priv struct PathVisit {
  state : PathEngineState
  decision : Int32
  excluded : Bool
  below : PathBelow
}

///|
priv struct PathEngine {
  rules : Array[PathFilterRule]
  default_excluded : Bool
  initial : PathEngineState
  root : PathBelow
  needs_directory : Bool
}

///|
let path_filter_link_baseline : Int32 = -2

///|
/// An ordered list of rules deciding which root-relative paths to exclude
/// (Effect `PathFilter.PathFilter`).
///
/// Every rule applies to the paths strictly below its scope directory. When
/// several rules match a path the last one wins, except that nothing inside a
/// directory decided by a `Barrier` exclusion can be included again. A path no
/// rule decides gets the filter's default: filters built from rules or ignore
/// files keep such paths, selections drop them. `restrictions` are further
/// filters a path must also pass (see `PathFilter::restrict`).
pub struct PathFilter {
  priv rules : Array[PathFilterRule]
  priv default_excluded : Bool
  priv restrictions : Array[PathFilter]
  priv mut engine : PathEngine?
}

///|
fn path_filter_new(
  rules : Array[PathFilterRule],
  default_excluded : Bool,
  restrictions : Array[PathFilter],
) -> PathFilter {
  { rules, default_excluded, restrictions, engine: None, }
}

///|
fn PathEngine::excluded(self : PathEngine, decision : Int32) -> Bool {
  if decision >= 0 {
    !self.rules[decision].including
  } else {
    decision == path_filter_link_baseline || self.default_excluded
  }
}

///|
fn path_rule_advance(
  rule : PathFilterRule,
  state : PathRuleState,
  name : String,
  explicit : Bool,
) -> PathRuleState {
  let from = match state {
    RulePending(depth) => {
      if depth < 0 {
        return RulePending(-1)
      }
      if depth < rule.scope.length() {
        return if rule.scope[depth] == name {
          RulePending(depth + 1)
        } else {
          RulePending(-1)
        }
      }
      rule.matcher.initial()
    }
    RuleActive(s) => s
  }
  match rule.matcher.step_state(from, name, explicit) {
    Some(next) => RuleActive(next)
    None => RulePending(-1)
  }
}

///|
fn path_rule_accepted(
  rule : PathFilterRule,
  state : PathRuleState,
  directory : Bool,
) -> Bool {
  match state {
    RuleActive(s) =>
      (directory || !rule.directory_only) &&
      rule.matcher.accepts_state(s, directory)
    RulePending(_) => false
  }
}

///|
fn path_rule_reachable(rule : PathFilterRule, state : PathRuleState) -> Bool {
  match state {
    RuleActive(s) => rule.matcher.below_state(s)
    RulePending(depth) =>
      depth >= 0 &&
      (
        depth < rule.scope.length() ||
        rule.matcher.below_state(rule.matcher.initial())
      )
  }
}

///|
fn path_rule_literals(
  rule : PathFilterRule,
  state : PathRuleState,
) -> Array[String]? {
  match state {
    RulePending(depth) =>
      if depth >= 0 && depth < rule.scope.length() {
        Some([rule.scope[depth]])
      } else {
        rule.matcher.literals_state(rule.matcher.initial())
      }
    RuleActive(s) => rule.matcher.literals_state(s)
  }
}

///|
fn PathEngine::below(
  self : PathEngine,
  states : Array[PathRuleState],
  inherited : Int32,
) -> PathBelow {
  if !self.excluded(inherited) {
    return { prune: false, reached: inherited >= 0, candidates: None, }
  }
  let mut reached = false
  let mut candidates : Array[String]? = Some([])
  let start = if inherited + 1 > 0 { inherited + 1 } else { 0 }
  for i in start..<self.rules.length() {
    let rule = self.rules[i]
    if !rule.including || !path_rule_reachable(rule, states[i]) {
      continue
    }
    reached = true
    candidates = match candidates {
      None => None
      Some(names) =>
        match path_rule_literals(rule, states[i]) {
          None => None
          Some(more) => {
            for name in more {
              if name != "." && name != ".." {
                names.push(name)
              }
            }
            Some(names)
          }
        }
    }
  }
  {
    prune: !reached,
    reached,
    candidates: if reached {
      candidates
    } else {
      Some([])
    },
  }
}

///|
fn PathEngine::step(
  self : PathEngine,
  state : PathEngineState,
  name : String,
  directory : Bool,
  link : Bool,
) -> PathVisit {
  if state.barrier != -1 {
    return {
      state,
      decision: state.barrier,
      excluded: true,
      below: { prune: true, reached: false, candidates: Some([]), },
    }
  }
  let rules = self.rules
  let next : Array[PathRuleState] = Array(capacity=rules.length())
  let mut decision = state.inherited
  let mut inherited = state.inherited
  for i, rule in rules {
    let value = path_rule_advance(rule, state.rules[i], name, false)
    next.push(value)
    if path_rule_accepted(rule, value, directory) {
      // A fresh `inherit` hit passes down only if it changes the running
      // decision, as BuildKit's `MatchesUsingParentResults` does.
      if rule.subtree is Inherit &&
        i > inherited &&
        rule.including == self.excluded(decision) {
        inherited = i
      }
      if i > decision {
        decision = i
      }
    }
  }
  let is_excluded = self.excluded(decision)
  if is_excluded && decision >= 0 && rules[decision].subtree is Barrier {
    return {
      state: { rules: next, inherited, barrier: decision, },
      decision,
      excluded: true,
      below: { prune: true, reached: false, candidates: Some([]), },
    }
  }
  let mut children = next
  if link {
    // Inclusions follow the link only through explicit segments; exclusions
    // keep applying to every path.
    children = Array::makei(rules.length(), i => {
      if rules[i].including {
        path_rule_advance(rules[i], state.rules[i], name, true)
      } else {
        next[i]
      }
    })
    // An inherited inclusion passes into the link only from an explicit hit
    // on the link itself.
    if inherited >= 0 &&
      rules[inherited].including &&
      !(inherited != state.inherited &&
      path_rule_accepted(rules[inherited], children[inherited], directory)) {
      inherited = path_filter_link_baseline
    }
  }
  {
    state: { rules: children, inherited, barrier: -1, },
    decision,
    excluded: is_excluded,
    below: self.below(children, inherited),
  }
}

///|
fn PathEngine::make(
  rules : Array[PathFilterRule],
  default_excluded : Bool,
) -> PathEngine {
  let initial_rules : Array[PathRuleState] = rules.map(_ => RulePending(0))
  let initial : PathEngineState = {
    rules: initial_rules,
    inherited: -1,
    barrier: -1,
  }
  let mut needs_directory = false
  for rule in rules {
    if rule.directory_only || rule.matcher.directory_sensitive {
      needs_directory = true
    }
  }
  let engine : PathEngine = {
    rules,
    default_excluded,
    initial,
    root: { prune: false, reached: false, candidates: None, },
    needs_directory,
  }
  { ..engine, root: engine.below(initial_rules, -1), }
}

///|
fn PathFilter::engine(self : PathFilter) -> PathEngine {
  match self.engine {
    Some(engine) => engine
    None => {
      let engine = PathEngine::make(self.rules, self.default_excluded)
      self.engine = Some(engine)
      engine
    }
  }
}

///|
fn PathEngine::evaluate(
  self : PathEngine,
  segments : Array[String],
  directory : Bool,
) -> Int32 {
  let mut state = self.initial
  let mut decision = -1
  for i, segment in segments {
    let visit = self.step(
      state,
      segment,
      i < segments.length() - 1 || directory,
      false,
    )
    decision = visit.decision
    if visit.state.barrier != -1 {
      return decision
    }
    state = visit.state
  }
  decision
}

///|
fn path_filter_segments(
  path : StringView,
) -> Array[String] raise PathFilterError {
  let segments : Array[String] = []
  for part in path.split("/") {
    let segment = part.to_owned()
    if segment == ".." {
      raise InvalidPath(path.to_owned())
    }
    if segment != "" && segment != "." {
      segments.push(segment)
    }
  }
  segments
}

///|
/// A filter from `rules`, later rules taking precedence; paths no rule decides
/// are kept (Effect `PathFilter.make`).
pub fn PathFilter::make(rules : ArrayView[PathFilterRule]) -> PathFilter {
  path_filter_new(rules.to_owned(), false, [])
}

///|
/// A filter without rules, which keeps every path (Effect `PathFilter.empty`).
pub fn PathFilter::empty() -> PathFilter {
  path_filter_new([], false, [])
}

///|
fn path_filter_to_rules(
  items : ArrayView[PathFilterItem],
  dot : Bool,
) -> Array[PathFilterRule] raise PathFilterError {
  let rules : Array[PathFilterRule] = []
  for item in items {
    match item {
      Rule(rule) => rules.push(rule)
      Pattern(pattern) =>
        if pattern.has_prefix("!") {
          rules.push(PathFilterRule::exclude(pattern[1:]))
        } else {
          rules.push(PathFilterRule::include_(pattern, dot~))
        }
    }
  }
  rules
}

///|
/// Convert a list of patterns and rules into a filter (Effect
/// `PathFilter.fromInput` with an iterable).
///
/// `Pattern` items become `PathFilterRule::include_` rules whose wildcards skip
/// names that start with `.`, or `PathFilterRule::exclude` rules after a
/// leading `!`, which match those names. An input with at least one including
/// pattern is a selection that drops the paths no rule decides, as with
/// `PathFilter::select`; any other input keeps them, as with `PathFilter::make`.
/// Raises `PathFilterError` for an invalid pattern.
pub fn PathFilter::from_input(
  items : ArrayView[PathFilterItem],
) -> PathFilter raise PathFilterError {
  let mut selects = false
  for item in items {
    if item is Pattern(pattern) && !pattern.has_prefix("!") {
      selects = true
    }
  }
  path_filter_new(path_filter_to_rules(items, false), selects, [])
}

///|
/// Convert patterns into a filter (Effect `PathFilter.fromInput` with strings):
/// the same as `PathFilter::from_input` with every string as a `Pattern`.
pub fn PathFilter::from_patterns(
  patterns : ArrayView[String],
) -> PathFilter raise PathFilterError {
  let items : Array[PathFilterItem] = patterns.map(p => Pattern(p))
  PathFilter::from_input(items[:])
}

///|
/// Convert one pattern into a filter (Effect `PathFilter.fromInput` with a
/// string): an including pattern is a selection, a `!` pattern keeps the paths
/// it does not exclude.
pub fn PathFilter::from_pattern(
  pattern : StringView,
) -> PathFilter raise PathFilterError {
  let items : Array[PathFilterItem] = [Pattern(pattern.to_owned())]
  PathFilter::from_input(items[:])
}

///|
/// A selection that keeps only the paths its rules include (Effect
/// `PathFilter.select`). A path no rule decides is excluded.
///
/// `Pattern` items include the paths they match, or exclude them after a
/// leading `!`. `dot` says whether the wildcards of including patterns match
/// names that start with `.` (default `false`); `!` patterns and rules match
/// those names unless built with `dot=false`.
pub fn PathFilter::select(
  items : ArrayView[PathFilterItem],
  dot~ : Bool = false,
) -> PathFilter raise PathFilterError {
  path_filter_new(path_filter_to_rules(items, dot), true, [])
}

///|
/// `PathFilter::select` over plain patterns.
pub fn PathFilter::select_patterns(
  patterns : ArrayView[String],
  dot~ : Bool = false,
) -> PathFilter raise PathFilterError {
  let items : Array[PathFilterItem] = patterns.map(p => Pattern(p))
  PathFilter::select(items[:], dot~)
}

///|
/// Combine the rules of two filters, the rules of `that` taking precedence
/// (Effect `PathFilter.concat`). Both must have the same default, which the
/// result keeps.
///
/// Raises `IncompatibleFilters` for different defaults or a restricted filter;
/// use `PathFilter::restrict` to remove ignored paths from a selection.
pub fn PathFilter::concat(
  self : PathFilter,
  that : PathFilter,
) -> PathFilter raise PathFilterError {
  if !self.restrictions.is_empty() || !that.restrictions.is_empty() {
    raise IncompatibleFilters(
      "PathFilter.concat cannot combine restricted filters; restrict the combined rules instead",
    )
  }
  if self.default_excluded != that.default_excluded {
    let name = (excluded : Bool) => if excluded { "exclude" } else { "include" }
    raise IncompatibleFilters(
      "PathFilter.concat requires filters with the same default, not \{name(self.default_excluded)} and \{name(that.default_excluded)}",
    )
  }
  let rules = self.rules.copy()
  for rule in that.rules {
    rules.push(rule)
  }
  path_filter_new(rules, self.default_excluded, [])
}

///|
/// Keep the paths `self` keeps and `by` does not exclude (Effect
/// `PathFilter.restrict`). The two are evaluated separately, so an inclusion in
/// `by`, such as a `!keep.log` line of an ignore file, cannot add a path `self`
/// drops. Restrictions nest: every one of them must keep a path.
pub fn PathFilter::restrict(self : PathFilter, by : PathFilter) -> PathFilter {
  let head = if by.restrictions.is_empty() {
    by
  } else {
    path_filter_new(by.rules, by.default_excluded, [])
  }
  let restrictions = self.restrictions.copy()
  restrictions.push(head)
  for r in by.restrictions {
    restrictions.push(r)
  }
  path_filter_new(self.rules, self.default_excluded, restrictions)
}

///|
fn PathFilter::to_match(self : PathFilter, decision : Int32) -> PathFilterMatch {
  if decision < 0 {
    return NoMatch
  }
  let rule = self.rules[decision]
  if rule.including {
    Included(rule)
  } else {
    Excluded(rule)
  }
}

///|
/// Evaluate a `/`-separated path relative to the root and return the rule that
/// decides it (Effect `PathFilter.match`; `match` is a MoonBit keyword).
///
/// `NoMatch` means no rule decided the path, which then gets the filter's
/// default. For a restricted filter, the last restriction that excludes the path
/// decides it, even through its default, and otherwise the filter itself does.
/// Empty and `.` segments are dropped, so a trailing `/` does not mark a
/// directory; pass `directory=true` instead. Every ancestor of the path is
/// treated as a directory. Raises `InvalidPath` for a path with a `..` segment.
pub fn PathFilter::match_rule(
  self : PathFilter,
  path : StringView,
  directory~ : Bool = false,
) -> PathFilterMatch raise PathFilterError {
  let segments = path_filter_segments(path)
  for i = self.restrictions.length() - 1; i >= 0; i = i - 1 {
    let restriction = self.restrictions[i]
    let engine = restriction.engine()
    let decision = engine.evaluate(segments, directory)
    if engine.excluded(decision) {
      return restriction.to_match(decision)
    }
  }
  self.to_match(self.engine().evaluate(segments, directory))
}

///|
/// Whether the filter excludes a `/`-separated path relative to the root
/// (Effect `PathFilter.excludes`): the filter or one of its restrictions excludes
/// it, applying each one's default to paths no rule decides. Paths are read as
/// in `PathFilter::match_rule`. Raises `InvalidPath` for a `..` segment.
pub fn PathFilter::excludes(
  self : PathFilter,
  path : StringView,
  directory~ : Bool = false,
) -> Bool raise PathFilterError {
  let segments = path_filter_segments(path)
  let engine = self.engine()
  if engine.excluded(engine.evaluate(segments, directory)) {
    return true
  }
  for restriction in self.restrictions {
    let engine = restriction.engine()
    if engine.excluded(engine.evaluate(segments, directory)) {
      return true
    }
  }
  false
}

///|
/// The rules of this filter, in precedence order (Effect `PathFilter.rules`).
pub fn PathFilter::rules(self : PathFilter) -> Array[PathFilterRule] {
  self.rules.copy()
}

///|
/// Whether a path no rule decides is excluded (Effect `default === "exclude"`),
/// as for selections.
pub fn PathFilter::default_excludes(self : PathFilter) -> Bool {
  self.default_excluded
}

///|
/// The further filters a path must also pass, added by `PathFilter::restrict`
/// (Effect `PathFilter.restrictions`).
pub fn PathFilter::restrictions(self : PathFilter) -> Array[PathFilter] {
  self.restrictions.copy()
}

///|
pub impl ToJson for PathFilter with fn to_json(self) {
  let rules : Array[Json] = self.rules.map(r => r.to_json())
  let restrictions : Array[Json] = self.restrictions.map(r => r.to_json())
  {
    "_id": "PathFilter",
    "rules": Json::array(rules),
    "default": Json::string(
      if self.default_excluded {
        "exclude"
      } else {
        "include"
      },
    ),
    "restrictions": Json::array(restrictions),
  }
}

///|
pub extend PathFilter with ToJson::{to_json}

///|
pub impl Show for PathFilter with fn output(self, logger) {
  logger.write_string("PathFilter(")
  logger.write_string(self.to_json().stringify())
  logger.write_string(")")
}

///|
pub extend PathFilter with Show::{output, to_string}

///|
/// An incremental position in a walk over a directory tree with a `PathFilter`
/// (the evaluator behind Effect `FileSystem.glob`). Start at the root with
/// `PathFilter::cursor`, then `step` into each entry; the cursor tells whether
/// the entry is kept and whether anything below it can be.
pub struct PathFilterCursor {
  priv engines : Array[PathEngine]
  priv states : Array[PathEngineState]
  priv belows : Array[PathBelow]
  priv kept : Bool
  priv descend : Bool
}

///|
/// The cursor at the walk's root, evaluating the filter and each of its
/// restrictions. The root itself is not a result, so it counts as kept.
pub fn PathFilter::cursor(self : PathFilter) -> PathFilterCursor {
  let engines = [self.engine()]
  for r in self.restrictions {
    engines.push(r.engine())
  }
  let belows = engines.map(e => e.root)
  {
    engines,
    states: engines.map(e => e.initial),
    belows,
    kept: true,
    descend: belows.iter().all(b => !b.prune),
  }
}

///|
/// Step into the entry `name` of the cursor's directory.
///
/// `directory` is the entry's own kind. `link` marks a symbolic link to a
/// directory: the rules see it as a non-directory, but the walk may descend
/// through it, and only inclusions that reached it through explicit segments
/// (not `**`) keep paths below it.
pub fn PathFilterCursor::step(
  self : PathFilterCursor,
  name : StringView,
  directory~ : Bool,
  link~ : Bool = false,
) -> PathFilterCursor {
  let name = name.to_owned()
  let own = directory && !link
  let visits = self.engines.mapi((i, engine) => {
    engine.step(self.states[i], name, own, link)
  })
  let kept = visits.iter().all(v => !v.excluded)
  let descend = (directory || link) &&
    visits.iter().all(v => !v.below.prune) &&
    (!link || visits.iter().any(v => v.below.reached))
  {
    engines: self.engines,
    states: visits.map(v => v.state),
    belows: visits.map(v => v.below),
    kept,
    descend,
  }
}

///|
/// Whether the entry this cursor stepped into is kept by the filter and all of
/// its restrictions (`true` at the root).
pub fn PathFilterCursor::kept(self : PathFilterCursor) -> Bool {
  self.kept
}

///|
/// Whether a walk should list this directory: it is a directory (or a followed
/// link) and some path below it may be kept.
pub fn PathFilterCursor::can_descend(self : PathFilterCursor) -> Bool {
  self.descend
}

///|
/// The only child names that can be kept below this directory, when the rules
/// name them literally, so a walk can probe them instead of listing the
/// directory; `None` means the directory must be listed.
pub fn PathFilterCursor::candidates(self : PathFilterCursor) -> Array[String]? {
  for below in self.belows {
    if below.candidates is Some(names) {
      return Some(names.copy())
    }
  }
  None
}

///|
/// Whether any rule depends on whether an entry is a directory, so a walk must
/// resolve the kind of entries it cannot classify from the listing.
pub fn PathFilterCursor::needs_directory(self : PathFilterCursor) -> Bool {
  self.engines.iter().any(e => e.needs_directory)
}
