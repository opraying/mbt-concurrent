/// - **Overlay**: builder-values — CLI argument lexer, Levenshtein auto-suggest, and recursive command-tree parser.

///|
priv enum LexToken {
  LongOption(name~ : String, value~ : String?)
  ShortOption(flag~ : String, value~ : String?)
  Value(String)
}

///|
priv struct LexResult {
  tokens : Array[LexToken]
  trailing_operands : Array[String]
}

///|
fn cli_is_negative_number(s : String) -> Bool {
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let n = chars.length()
  if n < 2 || chars[0] != '-' {
    return false
  }
  let mut i = 1
  let mut has_digit = false
  while i < n && cli_is_digit(chars[i]) {
    has_digit = true
    i += 1
  }
  if i < n && chars[i] == '.' {
    i += 1
    while i < n && cli_is_digit(chars[i]) {
      has_digit = true
      i += 1
    }
  }
  if !has_digit {
    return false
  }
  if i < n && (chars[i] == 'e' || chars[i] == 'E') {
    i += 1
    if i < n && (chars[i] == '+' || chars[i] == '-') {
      i += 1
    }
    let mut exp_digits = false
    while i < n && cli_is_digit(chars[i]) {
      exp_digits = true
      i += 1
    }
    if !exp_digits {
      return false
    }
  }
  i == n
}

///|
fn cli_find_char(s : String, target : Char) -> Int32 {
  let mut idx = 0
  for c in s {
    if c == target {
      return idx
    }
    idx += 1
  }
  -1
}

///|
fn cli_slice_chars(s : String, start : Int32, end : Int32) -> String {
  let sb = StringBuilder()
  let mut idx = 0
  for c in s {
    if idx >= start && idx < end {
      sb.write_char(c)
    }
    idx += 1
  }
  sb.to_string()
}

///|
fn cli_strip_equals(s : String) -> String {
  let eq = cli_find_char(s, '=')
  if eq >= 0 {
    cli_slice_chars(s, 0, eq)
  } else {
    s
  }
}

///|
fn cli_lex_tokens(args : ArrayView[String]) -> Array[LexToken] {
  let tokens : Array[LexToken] = []
  for arg in args {
    if !arg.has_prefix("-") || arg == "-" || cli_is_negative_number(arg) {
      tokens.push(Value(arg))
    } else if arg.has_prefix("--") {
      let body = arg[2:].to_owned()
      let eq = cli_find_char(body, '=')
      if eq >= 0 {
        let name = cli_slice_chars(body, 0, eq)
        if name.is_empty() {
          tokens.push(Value(arg))
        } else {
          let val = cli_slice_chars(body, eq + 1, body.length())
          tokens.push(LongOption(name~, value=Some(val)))
        }
      } else {
        tokens.push(LongOption(name=body, value=None))
      }
    } else {
      let flags = arg[1:].to_owned()
      let eq = cli_find_char(flags, '=')
      if eq >= 0 {
        let prefix_chars : Array[Char] = []
        let mut idx = 0
        for c in flags {
          if idx < eq {
            prefix_chars.push(c)
          }
          idx += 1
        }
        if prefix_chars.is_empty() {
          tokens.push(Value(arg))
        } else {
          let last_i = prefix_chars.length() - 1
          for i in 0..<last_i {
            let f = prefix_chars[i].to_string()
            tokens.push(ShortOption(flag=f, value=None))
          }
          let last_f = prefix_chars[last_i].to_string()
          let val = cli_slice_chars(flags, eq + 1, flags.length())
          tokens.push(ShortOption(flag=last_f, value=Some(val)))
        }
      } else {
        for c in flags {
          let f = c.to_string()
          tokens.push(ShortOption(flag=f, value=None))
        }
      }
    }
  }
  tokens
}

///|
fn cli_lex(argv : ArrayView[String]) -> LexResult {
  let mut end_idx = -1
  for i in 0..<argv.length() {
    if argv[i] == "--" {
      end_idx = i
      break
    }
  }
  if end_idx < 0 {
    { tokens: cli_lex_tokens(argv), trailing_operands: [], }
  } else {
    let head : Array[String] = []
    for i in 0..<end_idx {
      head.push(argv[i])
    }
    let tail : Array[String] = []
    for i in (end_idx + 1)..<argv.length() {
      tail.push(argv[i])
    }
    { tokens: cli_lex_tokens(head[:]), trailing_operands: tail, }
  }
}

///|
fn cli_levenshtein(a : String, b : String) -> Int32 {
  let ca : Array[Char] = []
  for c in a {
    ca.push(c)
  }
  let cb : Array[Char] = []
  for c in b {
    cb.push(c)
  }
  let m = ca.length()
  let n = cb.length()
  let dp : Array[Array[Int32]] = Array(capacity=m + 1)
  for i in 0..<=m {
    let row : Array[Int32] = Array::make(n + 1, 0)
    row[0] = i
    dp.push(row)
  }
  for j in 0..<=n {
    dp[0][j] = j
  }
  for i in 1..<=m {
    for j in 1..<=n {
      let cost = if ca[i - 1] == cb[j - 1] { 0 } else { 1 }
      let del = dp[i - 1][j] + 1
      let ins = dp[i][j - 1] + 1
      let sub = dp[i - 1][j - 1] + cost
      let mut best = if del < ins { del } else { ins }
      if sub < best {
        best = sub
      }
      dp[i][j] = best
    }
  }
  dp[m][n]
}

///|
fn cli_suggest(input : String, candidates : ArrayView[String]) -> Array[String] {
  let clean_input = cli_strip_equals(input)
  let mut min_dist = 3
  let scored : Array[(Int32, String)] = []
  for cand in candidates {
    let d = cli_levenshtein(clean_input, cand)
    if d <= 2 {
      if d < min_dist {
        min_dist = d
      }
      scored.push((d, cand))
    }
  }
  if min_dist > 2 {
    return []
  }
  let out : Array[String] = []
  for pair in scored {
    if pair.0 == min_dist {
      let mut seen = false
      for existing in out {
        if existing == pair.1 {
          seen = true
          break
        }
      }
      if !seen {
        out.push(pair.1)
      }
    }
  }
  out
}

///|
priv struct FlagLookup {
  by_name : Map[String, SingleParamMeta]
  negations : Map[String, SingleParamMeta]
}

///|
fn cli_build_flag_lookup(metas : ArrayView[SingleParamMeta]) -> FlagLookup {
  let by_name : Map[String, SingleParamMeta] = Map([])
  let negations : Map[String, SingleParamMeta] = Map([])
  // Register canonical names first so aliases never shadow canonical flags.
  for m in metas {
    if m.kind != Flag {
      continue
    }
    if !by_name.contains(m.name) {
      by_name.set(m.name, m)
    }
  }
  for m in metas {
    if m.kind != Flag {
      continue
    }
    for al in m.aliases {
      if !by_name.contains(al) {
        by_name.set(al, m)
      }
    }
    match m.effective_negation() {
      Some(neg) => if !negations.contains(neg) { negations.set(neg, m) }
      None => ()
    }
  }
  { by_name, negations, }
}

///|
fn cli_resolve_flag(
  token : LexToken,
  lookup : FlagLookup,
) -> (SingleParamMeta, Bool)? {
  match token {
    LongOption(name~, ..) => {
      match lookup.by_name.get(name) {
        Some(meta) if meta.name == name => return Some((meta, false))
        _ => ()
      }
      match lookup.negations.get(name) {
        Some(meta) => return Some((meta, true))
        None => ()
      }
      match lookup.by_name.get(name) {
        Some(meta) => Some((meta, false))
        None => None
      }
    }
    ShortOption(flag~, ..) =>
      match lookup.by_name.get(flag) {
        Some(meta) => Some((meta, false))
        None => None
      }
    Value(_) => None
  }
}

///|
fn cli_resolve_from_lookups(
  token : LexToken,
  lookups : ArrayView[FlagLookup],
) -> (SingleParamMeta, Bool)? {
  for lookup in lookups {
    match cli_resolve_flag(token, lookup) {
      Some(found) => return Some(found)
      None => ()
    }
  }
  None
}

///|
fn cli_as_boolean_literal(token : LexToken) -> String? {
  match token {
    Value(v) =>
      if Primitive::is_true_literal(v[:]) || Primitive::is_false_literal(v[:]) {
        Some(v)
      } else {
        None
      }
    _ => None
  }
}

///|
fn cli_missing_flag_value(meta : SingleParamMeta) -> CliError {
  let expected = match meta.primitive_kind {
    Choice(keys) if !keys.is_empty() => cli_join_words(keys[:], " | ")
    _ => meta.type_name
  }
  CliError::invalid_value(option=meta.name, value="", expected~, kind=Flag)
}

///|
fn cli_invalid_negated_flag_value(
  token : LexToken,
  meta : SingleParamMeta,
  value : String,
) -> CliError {
  let flag_form = match token {
    LongOption(name~, ..) => "--\{name}"
    ShortOption(flag~, ..) => "-\{flag}"
    Value(v) => v
  }
  CliError::invalid_value(
    option=meta.name,
    value~,
    expected="omit the value and use \{flag_form} by itself to set --\{meta.name} to false",
    kind=Flag,
  )
}

///|
fn cli_consume_flag_value(
  tokens : ArrayView[LexToken],
  pos : Ref[Int32],
  token : LexToken,
  meta : SingleParamMeta,
  negated : Bool,
) -> (Result[String, CliError], Array[LexToken]) {
  let inline_val = match token {
    LongOption(value~, ..) | ShortOption(value~, ..) => value
    Value(_) => None
  }
  if negated {
    match inline_val {
      Some(v) =>
        return (Err(cli_invalid_negated_flag_value(token, meta, v)), [])
      None => ()
    }
    if meta.optional_value is None && pos.val < tokens.length() {
      match cli_as_boolean_literal(tokens[pos.val]) {
        Some(lit) => {
          let lit_tok = tokens[pos.val]
          pos.val += 1
          return (
            Err(cli_invalid_negated_flag_value(token, meta, lit)),
            [lit_tok],
          )
        }
        None => ()
      }
    }
    return (Ok("false"), [])
  }
  match inline_val {
    Some(v) => return (Ok(v), [])
    None => ()
  }
  match meta.optional_value {
    Some(def_raw) => return (Ok(def_raw), [])
    None => ()
  }
  if meta.primitive_kind == Boolean {
    if pos.val < tokens.length() {
      match cli_as_boolean_literal(tokens[pos.val]) {
        Some(lit) => {
          let lit_tok = tokens[pos.val]
          pos.val += 1
          return (Ok(lit), [lit_tok])
        }
        None => ()
      }
    }
    return (Ok("true"), [])
  }
  if pos.val < tokens.length() {
    match tokens[pos.val] {
      Value(v) => {
        let vt = tokens[pos.val]
        pos.val += 1
        return (Ok(v), [vt])
      }
      _ => ()
    }
  }
  (Err(cli_missing_flag_value(meta)), [])
}

///|
fn cli_record_flag(
  flags : Map[String, Array[String]],
  name : String,
  value : String,
) -> Unit {
  match flags.get(name) {
    Some(arr) => arr.push(value)
    None => flags.set(name, [value])
  }
}

///|
fn cli_create_unrecognized_flag_error(
  token : LexToken,
  suggestion_metas : ArrayView[SingleParamMeta],
  command_path : ArrayView[String],
) -> CliError {
  let (printable, bare_name) = match token {
    LongOption(name~, ..) => ("--\{name}", name)
    ShortOption(flag~, ..) => ("-\{flag}", flag)
    Value(v) => (v, v)
  }
  let valid_names : Array[String] = []
  for m in suggestion_metas {
    if m.kind != Flag || m.hidden {
      continue
    }
    valid_names.push(m.name)
    match m.effective_negation() {
      Some(neg) => valid_names.push(neg)
      None => ()
    }
    for al in m.aliases {
      valid_names.push(al)
    }
  }
  let raw_sugs = cli_suggest(bare_name, valid_names[:])
  let formatted : Array[String] = []
  for s in raw_sugs {
    if s.length() == 1 {
      formatted.push("-\{s}")
    } else {
      formatted.push("--\{s}")
    }
  }
  CliError::unrecognized_option(
    printable,
    command=command_path,
    suggestions=formatted[:],
  )
}

///|
fn cli_find_subcommand(cmd : AnyCommand, token : String) -> AnyCommand? {
  for grp in cmd.subcommands {
    for sub in grp.commands {
      if sub.name == token {
        return Some(sub)
      }
      match sub.alias_name {
        Some(al) if al == token => return Some(sub)
        _ => ()
      }
    }
  }
  None
}

///|
fn cli_visible_subcommand_names(cmd : AnyCommand) -> Array[String] {
  let out : Array[String] = []
  for grp in cmd.subcommands {
    for sub in grp.commands {
      if !sub.unlisted {
        out.push(sub.name)
        match sub.alias_name {
          Some(al) if !al.is_empty() && al != sub.name => out.push(al)
          _ => ()
        }
      }
    }
  }
  out
}

///|
fn cli_has_subcommands(cmd : AnyCommand) -> Bool {
  for grp in cmd.subcommands {
    if !grp.commands.is_empty() {
      return true
    }
  }
  false
}

///|
fn cli_flag_trigger_names(meta : SingleParamMeta) -> Array[String] {
  let out : Array[String] = [meta.name]
  for al in meta.aliases {
    if !out.contains(al) {
      out.push(al)
    }
  }
  out
}

///|
fn cli_check_duplicate_shared_flags(
  cmd : AnyCommand,
  ancestor_shared : ArrayView[(String, String)],
  errors : Array[CliError],
) -> Unit {
  let reported : Map[String, Bool] = Map([])
  let check_meta = (cf : SingleParamMeta) => {
    for trigger in cli_flag_trigger_names(cf) {
      for pair in ancestor_shared {
        if pair.1 == trigger {
          let dedup_key = "\{pair.0}:\{cmd.name}:\{trigger}"
          if !reported.contains(dedup_key) {
            reported.set(dedup_key, true)
            errors.push(
              CliError::duplicate_option(
                trigger,
                parent_command=pair.0,
                child_command=cmd.name,
              ),
            )
          }
        }
      }
    }
  }
  for cf in cmd.local_flags {
    check_meta(cf)
  }
  for cf in cmd.shared_flags {
    check_meta(cf)
  }
  let next_shared = ancestor_shared.to_owned()
  for sf in cmd.shared_flags {
    for trigger in cli_flag_trigger_names(sf) {
      next_shared.push((cmd.name, trigger))
    }
  }
  for grp in cmd.subcommands {
    for sub in grp.commands {
      cli_check_duplicate_shared_flags(sub, next_shared[:], errors)
    }
  }
}

///|
fn cli_extract_global_metas(
  globals : ArrayView[GlobalFlag],
) -> Array[SingleParamMeta] {
  let out : Array[SingleParamMeta] = []
  for gf in globals {
    for m in gf.extract_single_params() {
      out.push(m)
    }
  }
  out
}

///|
fn cli_local_flag_would_precede_subcommand(
  token : LexToken,
  remaining : ArrayView[LexToken],
  meta : SingleParamMeta,
  negated : Bool,
  cmd : AnyCommand,
  lookups : ArrayView[FlagLookup],
) -> Bool {
  let pos : Ref[Int32] = { val: 0, }
  ignore(cli_consume_flag_value(remaining, pos, token, meta, negated))
  while pos.val < remaining.length() {
    let tok = remaining[pos.val]
    pos.val += 1
    match tok {
      LongOption(..) | ShortOption(..) =>
        match cli_resolve_from_lookups(tok, lookups) {
          Some((km, kn)) =>
            ignore(cli_consume_flag_value(remaining, pos, tok, km, kn))
          None => ()
        }
      Value(word) => return cli_find_subcommand(cmd, word) is Some(_)
    }
  }
  false
}

///|
fn cli_preserve_flag(
  remainder : Array[LexToken],
  tokens : ArrayView[LexToken],
  pos : Ref[Int32],
  token : LexToken,
  meta : SingleParamMeta,
  negated : Bool,
) -> Unit {
  remainder.push(token)
  let (_, consumed_tokens) = cli_consume_flag_value(
    tokens, pos, token, meta, negated,
  )
  for ct in consumed_tokens {
    remainder.push(ct)
  }
}

///|
fn cli_consume_global_flags_level(
  tokens : ArrayView[LexToken],
  cmd : AnyCommand,
  ignored_lookups : ArrayView[FlagLookup],
  global_lookup : FlagLookup,
  global_values : Map[String, Array[String]],
  global_errors : Array[CliError],
) -> Array[LexToken] {
  let local_lookup = cli_build_flag_lookup(cmd.local_flags[:])
  let inherited_lookup = cli_build_flag_lookup(cmd.shared_flags[:])
  let check_lookups : Array[FlagLookup] = [
    local_lookup, inherited_lookup, global_lookup,
  ]
  let remainder : Array[LexToken] = []
  let pos : Ref[Int32] = { val: 0, }
  let mut awaiting_first_value = true
  while pos.val < tokens.length() {
    let tok = tokens[pos.val]
    pos.val += 1
    match tok {
      LongOption(..) | ShortOption(..) => {
        match cli_resolve_from_lookups(tok, ignored_lookups) {
          Some((m, neg)) => {
            cli_preserve_flag(remainder, tokens, pos, tok, m, neg)
            continue
          }
          None => ()
        }
        match cli_resolve_flag(tok, inherited_lookup) {
          Some((m, neg)) => {
            cli_preserve_flag(remainder, tokens, pos, tok, m, neg)
            continue
          }
          None => ()
        }
        let local_res = cli_resolve_flag(tok, local_lookup)
        let global_res = cli_resolve_flag(tok, global_lookup)
        match local_res {
          Some((lm, lneg)) => {
            let rest_slice = tokens[pos.val:]
            let keep_local = global_res is None ||
              !awaiting_first_value ||
              !cli_local_flag_would_precede_subcommand(
                tok,
                rest_slice,
                lm,
                lneg,
                cmd,
                check_lookups[:],
              )
            if keep_local {
              cli_preserve_flag(remainder, tokens, pos, tok, lm, lneg)
              continue
            }
          }
          None => ()
        }
        match global_res {
          Some((gm, gneg)) => {
            let (res, _) = cli_consume_flag_value(tokens, pos, tok, gm, gneg)
            match res {
              Ok(v) => cli_record_flag(global_values, gm.name, v)
              Err(err) => global_errors.push(err)
            }
            continue
          }
          None => ()
        }
        remainder.push(tok)
      }
      Value(word) =>
        if awaiting_first_value {
          match cli_find_subcommand(cmd, word) {
            Some(sub) => {
              remainder.push(tok)
              let next_ignored = ignored_lookups.to_owned()
              next_ignored.push(inherited_lookup)
              let rest_rem = cli_consume_global_flags_level(
                tokens[pos.val:],
                sub,
                next_ignored[:],
                global_lookup,
                global_values,
                global_errors,
              )
              for rt in rest_rem {
                remainder.push(rt)
              }
              return remainder
            }
            None => {
              awaiting_first_value = false
              remainder.push(tok)
            }
          }
        } else {
          remainder.push(tok)
        }
    }
  }
  remainder
}

///|
fn cli_consume_known_flags(
  tokens : ArrayView[LexToken],
  lookup : FlagLookup,
  flags : Map[String, Array[String]],
  errors : Array[CliError],
) -> Array[LexToken] {
  let remainder : Array[LexToken] = []
  let pos : Ref[Int32] = { val: 0, }
  while pos.val < tokens.length() {
    let tok = tokens[pos.val]
    pos.val += 1
    match tok {
      LongOption(..) | ShortOption(..) =>
        match cli_resolve_flag(tok, lookup) {
          Some((meta, negated)) => {
            let (res, _) = cli_consume_flag_value(
              tokens, pos, tok, meta, negated,
            )
            match res {
              Ok(v) => cli_record_flag(flags, meta.name, v)
              Err(err) => errors.push(err)
            }
          }
          None => remainder.push(tok)
        }
      Value(_) => remainder.push(tok)
    }
  }
  remainder
}

///|
priv struct ResolvedInvocation {
  chain : Array[AnyCommand]
  chain_flags : Array[Map[String, Array[String]]]
  command_path : Array[String]
  global_flags : Array[GlobalFlag]
  global_flag_values : Map[String, Array[String]]
  arguments : Array[String]
  duplicate_errors : Array[CliError]
  global_errors : Array[CliError]
  errors : Array[CliError]
}

///|
fn cli_collect_tree_global_flags_rec(
  cmd : AnyCommand,
  seen_ids : Map[String, Bool],
  out : Array[GlobalFlag],
) -> Unit {
  for gf in cmd.global_flags {
    if !seen_ids.contains(gf.id()) {
      seen_ids.set(gf.id(), true)
      out.push(gf)
    }
  }
  for grp in cmd.subcommands {
    for sub in grp.commands {
      cli_collect_tree_global_flags_rec(sub, seen_ids, out)
    }
  }
}

///|
fn cli_collect_tree_global_flags(
  root : AnyCommand,
  built_ins : ArrayView[GlobalFlag],
) -> Array[GlobalFlag] {
  let out : Array[GlobalFlag] = []
  let seen_ids : Map[String, Bool] = Map([])
  for gf in built_ins {
    if !seen_ids.contains(gf.id()) {
      seen_ids.set(gf.id(), true)
      out.push(gf)
    }
  }
  cli_collect_tree_global_flags_rec(root, seen_ids, out)
  out
}

///|
fn cli_collect_all_global_flags(
  chain : ArrayView[AnyCommand],
  built_ins : ArrayView[GlobalFlag],
) -> Array[GlobalFlag] {
  let out : Array[GlobalFlag] = []
  for gf in built_ins {
    out.push(gf)
  }
  for cmd in chain {
    for gf in cmd.global_flags {
      out.push(gf)
    }
  }
  out
}

///|
fn cli_scan_command_level(
  tokens : ArrayView[LexToken],
  cmd : AnyCommand,
  ancestor_shared_metas : ArrayView[SingleParamMeta],
  active_globals : ArrayView[GlobalFlag],
  chain : Array[AnyCommand],
  chain_flags : Array[Map[String, Array[String]]],
  command_path : Array[String],
  arguments : Array[String],
  errors : Array[CliError],
) -> Unit {
  let level_globals = active_globals.to_owned()
  for gf in cmd.global_flags {
    level_globals.push(gf)
  }
  let level_metas : Array[SingleParamMeta] = []
  for m in cmd.local_flags {
    level_metas.push(m)
  }
  for m in cmd.shared_flags {
    level_metas.push(m)
  }
  let level_lookup = cli_build_flag_lookup(level_metas[:])
  let inherited_lookup = cli_build_flag_lookup(cmd.shared_flags[:])
  let shared_names : Map[String, Bool] = Map([])
  for m in cmd.shared_flags {
    shared_names.set(m.name, true)
  }
  let local_only_names : Array[String] = []
  for m in cmd.local_flags {
    if !shared_names.contains(m.name) {
      local_only_names.push(m.name)
    }
  }
  // Effect suggests only the flags declared on this command level.
  let suggestion_metas : Array[SingleParamMeta] = level_metas.copy()
  let level_flags : Map[String, Array[String]] = Map([])
  let pos : Ref[Int32] = { val: 0, }
  let mut awaiting_first_value = true
  while pos.val < tokens.length() {
    let tok = tokens[pos.val]
    pos.val += 1
    match tok {
      LongOption(..) | ShortOption(..) =>
        match cli_resolve_flag(tok, level_lookup) {
          Some((meta, negated)) => {
            let (res, _) = cli_consume_flag_value(
              tokens, pos, tok, meta, negated,
            )
            match res {
              Ok(v) => cli_record_flag(level_flags, meta.name, v)
              Err(err) => errors.push(err)
            }
          }
          None =>
            errors.push(
              cli_create_unrecognized_flag_error(
                tok,
                suggestion_metas[:],
                command_path[:],
              ),
            )
        }
      Value(word) =>
        if awaiting_first_value {
          match cli_find_subcommand(cmd, word) {
            Some(sub) => {
              let selected_path = command_path.copy()
              selected_path.push(sub.name)
              // Reject parent local flags passed before a subcommand (values already consumed above).
              for lname in local_only_names {
                match level_flags.get(lname) {
                  Some(vs) if !vs.is_empty() =>
                    errors.push(
                      CliError::unrecognized_option(
                        "--\{lname}",
                        command=selected_path[:],
                      ),
                    )
                  _ => ()
                }
              }
              // npm-style: collect this command's shared flags from tokens after the subcommand name.
              let child_tokens = cli_consume_known_flags(
                tokens[pos.val:],
                inherited_lookup,
                level_flags,
                errors,
              )
              chain.push(cmd)
              chain_flags.push(level_flags)
              command_path.push(sub.name)
              let next_anc_shared = ancestor_shared_metas.to_owned()
              for m in cmd.shared_flags {
                next_anc_shared.push(m)
              }
              cli_scan_command_level(
                child_tokens[:],
                sub,
                next_anc_shared[:],
                level_globals[:],
                chain,
                chain_flags,
                command_path,
                arguments,
                errors,
              )
              return
            }
            None => {
              if cli_has_subcommands(cmd) && cmd.arguments.is_empty() {
                let sugs = cli_suggest(
                  word,
                  cli_visible_subcommand_names(cmd)[:],
                )
                errors.push(
                  CliError::unknown_subcommand(
                    word,
                    parent=command_path[:],
                    suggestions=sugs[:],
                  ),
                )
              }
              awaiting_first_value = false
              arguments.push(word)
            }
          }
        } else {
          arguments.push(word)
        }
    }
  }
  chain.push(cmd)
  chain_flags.push(level_flags)
}

///|
fn cli_resolve_invocation(
  root : AnyCommand,
  argv : ArrayView[String],
  built_ins : ArrayView[GlobalFlag],
) -> ResolvedInvocation {
  let duplicate_errors : Array[CliError] = []
  cli_check_duplicate_shared_flags(root, [], duplicate_errors)
  let lexed = cli_lex(argv)
  let tree_globals = cli_collect_tree_global_flags(root, built_ins)
  let tree_global_lookup = cli_build_flag_lookup(
    cli_extract_global_metas(tree_globals[:])[:],
  )
  let global_flag_values : Map[String, Array[String]] = Map([])
  let global_errors : Array[CliError] = []
  let remainder = cli_consume_global_flags_level(
    lexed.tokens[:],
    root,
    [],
    tree_global_lookup,
    global_flag_values,
    global_errors,
  )
  let chain : Array[AnyCommand] = []
  let chain_flags : Array[Map[String, Array[String]]] = []
  let command_path : Array[String] = [root.name]
  let arguments : Array[String] = []
  let errors : Array[CliError] = []
  cli_scan_command_level(
    remainder[:],
    root,
    [],
    built_ins,
    chain,
    chain_flags,
    command_path,
    arguments,
    errors,
  )
  for operand in lexed.trailing_operands {
    arguments.push(operand)
  }
  let all_globals = cli_collect_all_global_flags(chain[:], built_ins)
  let active_ids : Map[String, Bool] = Map([])
  for gf in all_globals {
    active_ids.set(gf.id(), true)
  }
  let seen_oos : Map[String, Bool] = Map([])
  for gf in tree_globals {
    if active_ids.contains(gf.id()) {
      continue
    }
    for meta in gf.extract_single_params() {
      match global_flag_values.get(meta.name) {
        Some(vs) if !vs.is_empty() => {
          let opt = "--\{meta.name}"
          if !seen_oos.contains(opt) {
            seen_oos.set(opt, true)
            global_errors.push(
              CliError::unrecognized_option(opt, command=command_path[:]),
            )
          }
        }
        _ => ()
      }
    }
  }
  {
    chain,
    chain_flags,
    command_path,
    global_flags: all_globals,
    global_flag_values,
    arguments,
    duplicate_errors,
    global_errors,
    errors,
  }
}
