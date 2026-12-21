/// - **Overlay**: raii-async — Interactive terminal prompts (`Prompt[A]`, `PromptTheme`, `PromptChoice`) running deterministically over `@Platform.Terminal`.

///|
/// Visual theme controlling prompt symbols and optional ANSI styling (Effect `Prompt.Theme`).
#derive(Eq, @debug.Debug)
pub(all) struct PromptTheme {
  prefix : String
  pointer : String
  pointer_small : String
  ellipsis : String
  tick : String
  arrow_up : String
  arrow_down : String
  checkbox_on : String
  checkbox_off : String
  description_separator : String
  password_mask : String
  toggle_separator : String
  colors : Bool
}

///|
let prompt_theme_tag : @Layer.ServiceTag[PromptTheme] = @Layer.ServiceTag::new(
  "Cli.PromptTheme",
)

///|
/// The `@Layer.ServiceTag` under which `PromptTheme` is stored in a `@Layer.Context`.
pub fn PromptTheme::tag() -> @Layer.ServiceTag[PromptTheme] {
  prompt_theme_tag
}

///|
/// Single selectable item in `Prompt::select` or `Prompt::multi_select`.
pub(all) struct PromptChoice[A] {
  title : String
  value : A
  description : String?
  disabled : Bool
}

///|
/// Construct a `PromptChoice` item for selection prompts.
pub fn[A] PromptChoice::make(
  title : String,
  value : A,
  description? : String,
  disabled~ : Bool = false,
) -> PromptChoice[A] {
  { title, value, description, disabled, }
}

///|
/// Environment services supplied when executing a `Prompt`.
pub(all) struct PromptEnv {
  terminal : @Platform.Terminal
  theme : PromptTheme
  file_system : @Platform.FileSystem?
  path : @Platform.Path?
}

///|
/// Interactive terminal prompt producing a typed value `A` or failing with `@Platform.QuitError` (Effect `Prompt`).
pub struct Prompt[A] {
  priv run_fn : async (PromptEnv) -> @Concurrent.Outcome[A, @Platform.QuitError]
}

///|
/// Create a `PromptTheme` with optional symbol and color overrides (Effect `Prompt.makeTheme`).
pub fn Prompt::make_theme(
  prefix~ : String = "?",
  pointer~ : String = ">",
  pointer_small~ : String = "›",
  ellipsis~ : String = "…",
  tick~ : String = "✔",
  arrow_up~ : String = "↑",
  arrow_down~ : String = "↓",
  checkbox_on~ : String = "[x]",
  checkbox_off~ : String = "[ ]",
  description_separator~ : String = " - ",
  password_mask~ : String = "*",
  toggle_separator~ : String = "/",
  colors~ : Bool = false,
) -> PromptTheme {
  {
    prefix,
    pointer,
    pointer_small,
    ellipsis,
    tick,
    arrow_up,
    arrow_down,
    checkbox_on,
    checkbox_off,
    description_separator,
    password_mask,
    toggle_separator,
    colors,
  }
}

///|
/// Construct a custom `Prompt` directly from an async terminal interaction callback.
pub fn[A] Prompt::custom(
  run : async (PromptEnv) -> @Concurrent.Outcome[A, @Platform.QuitError],
) -> Prompt[A] {
  { run_fn: run, }
}

///|
/// Create a `Prompt` that immediately succeeds with `value` without reading from the terminal (Effect `Prompt.succeed`).
pub fn[A] Prompt::succeed(value : A) -> Prompt[A] {
  { run_fn: _ => Success(value), }
}

///|
/// Transform the output of this `Prompt` using `f` (Effect `Prompt.map`).
pub fn[A, B] Prompt::map(self : Prompt[A], f : (A) -> B) -> Prompt[B] {
  {
    run_fn: env => {
      match (self.run_fn)(env) {
        Success(v) => Success(f(v))
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Sequence another `Prompt` computed from this prompt's result (Effect `Prompt.flatMap`).
pub fn[A, B] Prompt::flat_map(
  self : Prompt[A],
  f : (A) -> Prompt[B],
) -> Prompt[B] {
  {
    run_fn: env => {
      match (self.run_fn)(env) {
        Success(v) => (f(v).run_fn)(env)
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Combine two prompts sequentially into a tuple `(A, B)`.
pub fn[A, B] Prompt::zip(self : Prompt[A], other : Prompt[B]) -> Prompt[(A, B)] {
  self.flat_map(a => other.map(b => (a, b)))
}

///|
/// Run all `prompts` in sequence and collect their outputs (Effect `Prompt.all`).
pub fn[A] Prompt::all(prompts : ArrayView[Prompt[A]]) -> Prompt[Array[A]] {
  let saved = prompts.to_owned()
  {
    run_fn: env => {
      let out : Array[A] = Array(capacity=saved.length())
      for p in saved {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.all cancelled"))
        }
        match (p.run_fn)(env) {
          Success(v) => out.push(v)
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Success(out)
    },
  }
}

///|
/// Execute this `Prompt` against `terminal` (Effect `Prompt.run`).
pub async fn[A] Prompt::run(
  self : Prompt[A],
  terminal : @Platform.Terminal,
  theme~ : PromptTheme = Prompt::make_theme(),
  file_system? : @Platform.FileSystem,
  path? : @Platform.Path,
) -> @Concurrent.Outcome[A, @Platform.QuitError] noraise {
  if @async.is_being_cancelled() {
    return Interrupted(UserRequested("Prompt.run cancelled before start"))
  }
  let env : PromptEnv = { terminal, theme, file_system, path, }
  match
    (@async.handle_cancellation(() => (self.run_fn)(env)) catch {
      err =>
        Some(
          Defect({ message: @debug.to_string(err), location: "Prompt.run", }),
        )
    }) {
    Some(outcome) => outcome
    None => Interrupted(UserRequested("Prompt.run cancelled"))
  }
}

///|
fn cli_trim(s : String) -> String {
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let mut start = 0
  let mut end = chars.length()
  while start < end &&
        (
          chars[start] == ' ' ||
          chars[start] == '\t' ||
          chars[start] == '\r' ||
          chars[start] == '\n'
        ) {
    start += 1
  }
  while end > start &&
        (
          chars[end - 1] == ' ' ||
          chars[end - 1] == '\t' ||
          chars[end - 1] == '\r' ||
          chars[end - 1] == '\n'
        ) {
    end -= 1
  }
  let sb = StringBuilder()
  for i in start..<end {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn cli_split_char(s : String, sep : Char) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  for c in s {
    if c == sep {
      out.push(sb.to_string())
      sb.reset()
    } else {
      sb.write_char(c)
    }
  }
  out.push(sb.to_string())
  out
}

///|
fn cli_split_string(s : String, delim : String) -> Array[String] {
  if delim.is_empty() {
    // JS `split("")`: one item per character
    return s.iter().map(c => c.to_string()).to_array()
  }
  if delim.length() == 1 {
    for c in delim {
      return cli_split_char(s, c)
    }
  }
  let out : Array[String] = []
  let s_chars : Array[Char] = []
  for c in s {
    s_chars.push(c)
  }
  let d_chars : Array[Char] = []
  for c in delim {
    d_chars.push(c)
  }
  let n = s_chars.length()
  let m = d_chars.length()
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    let mut matched = i + m <= n
    if matched {
      for j in 0..<m {
        if s_chars[i + j] != d_chars[j] {
          matched = false
          break
        }
      }
    }
    if matched {
      out.push(sb.to_string())
      sb.reset()
      i += m
    } else {
      sb.write_char(s_chars[i])
      i += 1
    }
  }
  out.push(sb.to_string())
  out
}

///|
fn cli_prompt_header(
  theme : PromptTheme,
  message : String,
  hint : String,
) -> String {
  let prefix = if theme.prefix.is_empty() { "" } else { "\{theme.prefix} " }
  let tail = if theme.pointer_small.is_empty() {
    " "
  } else {
    " \{theme.pointer_small} "
  }
  let h = if hint.is_empty() { "" } else { " (\{hint})" }
  "\{prefix}\{message}\{h}\{tail}"
}

///|
async fn cli_prompt_display(env : PromptEnv, text : String) -> Unit {
  ignore(env.terminal.display(text[:]))
}

///|
async fn cli_prompt_read_line(
  env : PromptEnv,
) -> @Concurrent.Outcome[String, @Platform.QuitError] {
  env.terminal.read_line()
}

///|
fn cli_parse_int32_strict(raw : String) -> Result[Int32, String] {
  let trimmed = cli_trim(raw)
  if trimmed.is_empty() {
    return Err("Expected an integer")
  }
  match
    @Schema.Schema::int_from_string().decode_result(@json.Json::string(trimmed)) {
    Ok(v) => Ok(v)
    Err(_) => Err("Invalid integer: \"\{trimmed}\"")
  }
}

///|
fn cli_parse_double_strict(raw : String) -> Result[Double, String] {
  let trimmed = cli_trim(raw)
  if trimmed.is_empty() {
    return Err("Expected a finite number")
  }
  match
    @Schema.Schema::number_from_string().decode_result(
      @json.Json::string(trimmed),
    ) {
    Ok(v) =>
      if v.is_nan() || v.is_inf() {
        Err("Expected a finite number")
      } else {
        Ok(v)
      }
    Err(_) => Err("Invalid number: \"\{trimmed}\"")
  }
}

///|
/// Interactive single-line text prompt with optional default and validator (Effect `Prompt.String`).
#alias(string)
pub fn Prompt::text(
  message : String,
  default? : String,
  validate? : (String) -> Result[String, String],
) -> Prompt[String] {
  {
    run_fn: env => {
      let hint = match default {
        Some(d) => d
        None => ""
      }
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.text cancelled"))
        }
        cli_prompt_display(env, cli_prompt_header(env.theme, message, hint))
        match cli_prompt_read_line(env) {
          Success(line) => {
            let candidate = if line.is_empty() {
              match default {
                Some(d) => d
                None => line
              }
            } else {
              line
            }
            match validate {
              Some(v) =>
                match v(candidate) {
                  Ok(ok) => {
                    cli_prompt_display(
                      env,
                      "\{env.theme.tick} \{message}: \{ok}\n",
                    )
                    return Success(ok)
                  }
                  Err(err_msg) => cli_prompt_display(env, "Error: \{err_msg}\n")
                }
              None => {
                cli_prompt_display(
                  env,
                  "\{env.theme.tick} \{message}: \{candidate}\n",
                )
                return Success(candidate)
              }
            }
          }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
/// Interactive yes/no confirmation prompt (Effect `Prompt.Confirm`).
pub fn Prompt::confirm(
  message : String,
  initial~ : Bool = false,
  true_label~ : String = "yes",
  false_label~ : String = "no",
) -> Prompt[Bool] {
  {
    run_fn: env => {
      let hint = if initial { "Y/n" } else { "y/N" }
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.confirm cancelled"))
        }
        cli_prompt_display(env, cli_prompt_header(env.theme, message, hint))
        match cli_prompt_read_line(env) {
          Success(line) => {
            let trimmed = cli_trim(line)
            if trimmed.is_empty() {
              let lbl = if initial { true_label } else { false_label }
              cli_prompt_display(env, "\{env.theme.tick} \{message}: \{lbl}\n")
              return Success(initial)
            }
            let literal = cli_to_lower_ascii(trimmed)
            if Primitive::is_true_literal(literal[:]) {
              cli_prompt_display(
                env,
                "\{env.theme.tick} \{message}: \{true_label}\n",
              )
              return Success(true)
            }
            if Primitive::is_false_literal(literal[:]) {
              cli_prompt_display(
                env,
                "\{env.theme.tick} \{message}: \{false_label}\n",
              )
              return Success(false)
            }
            cli_prompt_display(env, "Error: please enter yes or no\n")
          }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
/// Interactive two-state toggle prompt (Effect `Prompt.Toggle`).
pub fn Prompt::toggle(
  message : String,
  active~ : String = "yes",
  inactive~ : String = "no",
  initial~ : Bool = false,
) -> Prompt[Bool] {
  Prompt::confirm(message, initial~, true_label=active, false_label=inactive)
}

///|
/// Interactive integer prompt with optional bounds and default (Effect `Prompt.Int`).
#alias(int)
pub fn Prompt::integer(
  message : String,
  min? : Int32,
  max? : Int32,
  default? : Int32,
) -> Prompt[Int32] {
  {
    run_fn: env => {
      let hint = match default {
        Some(d) => d.to_string()
        None => ""
      }
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.integer cancelled"))
        }
        cli_prompt_display(env, cli_prompt_header(env.theme, message, hint))
        match cli_prompt_read_line(env) {
          Success(line) => {
            let trimmed = cli_trim(line)
            let parsed : Result[Int32, String] = if trimmed.is_empty() {
              match default {
                Some(d) => Ok(d)
                None => Err("Expected an integer")
              }
            } else {
              cli_parse_int32_strict(trimmed)
            }
            match parsed {
              Ok(n) => {
                let mut valid = true
                match min {
                  Some(lo) if n < lo => {
                    cli_prompt_display(
                      env,
                      "Error: value must be at least \{lo}\n",
                    )
                    valid = false
                  }
                  _ => ()
                }
                if valid {
                  match max {
                    Some(hi) if n > hi => {
                      cli_prompt_display(
                        env,
                        "Error: value must be at most \{hi}\n",
                      )
                      valid = false
                    }
                    _ => ()
                  }
                }
                if valid {
                  cli_prompt_display(
                    env,
                    "\{env.theme.tick} \{message}: \{n}\n",
                  )
                  return Success(n)
                }
              }
              Err(msg) => cli_prompt_display(env, "Error: \{msg}\n")
            }
          }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
/// Interactive floating-point number prompt with optional bounds and default (Effect `Prompt.Number`).
#alias(number)
pub fn Prompt::float(
  message : String,
  min? : Double,
  max? : Double,
  default? : Double,
) -> Prompt[Double] {
  {
    run_fn: env => {
      let hint = match default {
        Some(d) => d.to_string()
        None => ""
      }
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.float cancelled"))
        }
        cli_prompt_display(env, cli_prompt_header(env.theme, message, hint))
        match cli_prompt_read_line(env) {
          Success(line) => {
            let trimmed = cli_trim(line)
            let parsed : Result[Double, String] = if trimmed.is_empty() {
              match default {
                Some(d) => Ok(d)
                None => Err("Expected a finite number")
              }
            } else {
              cli_parse_double_strict(trimmed)
            }
            match parsed {
              Ok(n) => {
                let mut valid = true
                match min {
                  Some(lo) if n < lo => {
                    cli_prompt_display(
                      env,
                      "Error: value must be at least \{lo}\n",
                    )
                    valid = false
                  }
                  _ => ()
                }
                if valid {
                  match max {
                    Some(hi) if n > hi => {
                      cli_prompt_display(
                        env,
                        "Error: value must be at most \{hi}\n",
                      )
                      valid = false
                    }
                    _ => ()
                  }
                }
                if valid {
                  cli_prompt_display(
                    env,
                    "\{env.theme.tick} \{message}: \{n}\n",
                  )
                  return Success(n)
                }
              }
              Err(msg) => cli_prompt_display(env, "Error: \{msg}\n")
            }
          }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
fn[A] cli_match_choice(
  choices : ArrayView[PromptChoice[A]],
  raw : String,
) -> Result[Int32, String] {
  let trimmed = cli_trim(raw)
  if trimmed.is_empty() {
    return Err("Selection is required")
  }
  match cli_parse_int32_strict(trimmed) {
    Ok(idx1) => {
      let idx = idx1.to_int() - 1
      if idx >= 0 && idx < choices.length() {
        if choices[idx].disabled {
          return Err("Choice \"\{choices[idx].title}\" is disabled")
        }
        return Ok(idx)
      }
      return Err("Choice index out of range: \{idx1}")
    }
    Err(_) => ()
  }
  let lower = cli_to_lower_ascii(trimmed)
  for i in 0..<choices.length() {
    if choices[i].title == trimmed ||
      cli_to_lower_ascii(choices[i].title) == lower {
      if choices[i].disabled {
        return Err("Choice \"\{choices[i].title}\" is disabled")
      }
      return Ok(i)
    }
  }
  Err("Unknown choice: \"\{trimmed}\"")
}

///|
/// Interactive single-choice selection prompt accepting 1-based index or choice title (Effect `Prompt.Select`).
pub fn[A] Prompt::select(
  message : String,
  choices : ArrayView[PromptChoice[A]],
  default_index? : Int32,
) -> Prompt[A] {
  let saved = choices.to_owned()
  {
    run_fn: env => {
      if saved.is_empty() {
        return Failure(
          @Platform.QuitError("Prompt.select requires at least one choice"),
        )
      }
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.select cancelled"))
        }
        let sb = StringBuilder()
        sb.write_string(cli_prompt_header(env.theme, message, ""))
        sb.write_char('\n')
        for i in 0..<saved.length() {
          let c = saved[i]
          let marker = match default_index {
            Some(di) if di.to_int() == i => "\{env.theme.pointer} "
            _ => "  "
          }
          sb.write_string("\{marker}\{i + 1}) \{c.title}")
          match c.description {
            Some(d) if !d.is_empty() =>
              sb.write_string("\{env.theme.description_separator}\{d}")
            _ => ()
          }
          if c.disabled {
            sb.write_string(" (disabled)")
          }
          sb.write_char('\n')
        }
        cli_prompt_display(env, sb.to_string())
        match cli_prompt_read_line(env) {
          Success(line) => {
            let trimmed = cli_trim(line)
            if trimmed.is_empty() {
              match default_index {
                Some(di) => {
                  let idx = di.to_int()
                  if idx >= 0 && idx < saved.length() && !saved[idx].disabled {
                    cli_prompt_display(
                      env,
                      "\{env.theme.tick} \{message}: \{saved[idx].title}\n",
                    )
                    return Success(saved[idx].value)
                  }
                }
                None => ()
              }
            }
            match cli_match_choice(saved[:], trimmed) {
              Ok(idx) => {
                cli_prompt_display(
                  env,
                  "\{env.theme.tick} \{message}: \{saved[idx].title}\n",
                )
                return Success(saved[idx].value)
              }
              Err(msg) => cli_prompt_display(env, "Error: \{msg}\n")
            }
          }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
/// Interactive multi-choice prompt accepting comma-separated 1-based indices or titles (Effect `Prompt.MultiSelect`).
pub fn[A] Prompt::multi_select(
  message : String,
  choices : ArrayView[PromptChoice[A]],
  min~ : Int32 = 0,
  max? : Int32,
) -> Prompt[Array[A]] {
  let saved = choices.to_owned()
  {
    run_fn: env => {
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.multi_select cancelled"))
        }
        let sb = StringBuilder()
        sb.write_string(
          cli_prompt_header(env.theme, message, "comma-separated"),
        )
        sb.write_char('\n')
        for i in 0..<saved.length() {
          let c = saved[i]
          sb.write_string("  \{env.theme.checkbox_off} \{i + 1}) \{c.title}")
          match c.description {
            Some(d) if !d.is_empty() =>
              sb.write_string("\{env.theme.description_separator}\{d}")
            _ => ()
          }
          if c.disabled {
            sb.write_string(" (disabled)")
          }
          sb.write_char('\n')
        }
        cli_prompt_display(env, sb.to_string())
        match cli_prompt_read_line(env) {
          Success(line) => {
            let trimmed = cli_trim(line)
            let picked_indices : Array[Int32] = []
            let mut parse_err : String? = None
            if !trimmed.is_empty() {
              for part in cli_split_char(trimmed, ',') {
                let p = cli_trim(part)
                if p.is_empty() {
                  continue
                }
                match cli_match_choice(saved[:], p) {
                  Ok(idx) => {
                    let mut dup = false
                    for existing in picked_indices {
                      if existing == idx {
                        dup = true
                        break
                      }
                    }
                    if !dup {
                      picked_indices.push(idx)
                    }
                  }
                  Err(err_msg) => {
                    parse_err = Some(err_msg)
                    break
                  }
                }
              }
            }
            match parse_err {
              Some(err_msg) => cli_prompt_display(env, "Error: \{err_msg}\n")
              None => {
                let count = picked_indices.length()
                if count < min.to_int() {
                  cli_prompt_display(
                    env,
                    "Error: select at least \{min} item(s)\n",
                  )
                } else {
                  let too_many = match max {
                    Some(hi) => count > hi.to_int()
                    None => false
                  }
                  if too_many {
                    let hi = max.unwrap_or(0)
                    cli_prompt_display(
                      env,
                      "Error: select at most \{hi} item(s)\n",
                    )
                  } else {
                    let values : Array[A] = Array(capacity=count)
                    let titles : Array[String] = Array(capacity=count)
                    // Effect returns the selection in choice order, not in the
                    // order the indices were typed
                    picked_indices.sort()
                    for idx in picked_indices {
                      values.push(saved[idx].value)
                      titles.push(saved[idx].title)
                    }
                    cli_prompt_display(
                      env,
                      "\{env.theme.tick} \{message}: \{cli_join_words(titles[:], ", ")}\n",
                    )
                    return Success(values)
                  }
                }
              }
            }
          }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
/// Interactive masked password prompt returning a `@Config.Redacted[String]` (Effect `Prompt.Password`).
pub fn Prompt::password(
  message : String,
  validate? : (String) -> Result[String, String],
) -> Prompt[@Config.Redacted[String]] {
  {
    run_fn: env => {
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.password cancelled"))
        }
        cli_prompt_display(env, cli_prompt_header(env.theme, message, ""))
        match cli_prompt_read_line(env) {
          Success(line) =>
            match validate {
              Some(v) =>
                match v(line) {
                  Ok(ok) => {
                    let mask = StringBuilder()
                    for _ in ok {
                      mask.write_string(env.theme.password_mask)
                    }
                    cli_prompt_display(
                      env,
                      "\{env.theme.tick} \{message}: \{mask.to_string()}\n",
                    )
                    return Success(@Config.Redacted::make(ok))
                  }
                  Err(err_msg) => cli_prompt_display(env, "Error: \{err_msg}\n")
                }
              None => {
                let mask = StringBuilder()
                for _ in line {
                  mask.write_string(env.theme.password_mask)
                }
                cli_prompt_display(
                  env,
                  "\{env.theme.tick} \{message}: \{mask.to_string()}\n",
                )
                return Success(@Config.Redacted::make(line))
              }
            }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
/// Interactive hidden input prompt that never echoes characters, returning `@Config.Redacted[String]` (Effect `Prompt.Hidden`).
pub fn Prompt::hidden(
  message : String,
  validate? : (String) -> Result[String, String],
) -> Prompt[@Config.Redacted[String]] {
  {
    run_fn: env => {
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.hidden cancelled"))
        }
        cli_prompt_display(env, cli_prompt_header(env.theme, message, ""))
        match cli_prompt_read_line(env) {
          Success(line) =>
            match validate {
              Some(v) =>
                match v(line) {
                  Ok(ok) => {
                    cli_prompt_display(env, "\{env.theme.tick} \{message}\n")
                    return Success(@Config.Redacted::make(ok))
                  }
                  Err(err_msg) => cli_prompt_display(env, "Error: \{err_msg}\n")
                }
              None => {
                cli_prompt_display(env, "\{env.theme.tick} \{message}\n")
                return Success(@Config.Redacted::make(line))
              }
            }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}

///|
/// Interactive list prompt splitting input by `delimiter` (Effect `Prompt.List`).
pub fn Prompt::list(
  message : String,
  delimiter~ : String = ",",
) -> Prompt[Array[String]] {
  Prompt::text(message).map(s => {
    let trimmed = cli_trim(s)
    if trimmed.is_empty() {
      []
    } else {
      let out : Array[String] = []
      for item in cli_split_string(trimmed, delimiter) {
        let cleaned = cli_trim(item)
        if !cleaned.is_empty() {
          out.push(cleaned)
        }
      }
      out
    }
  })
}

///|
/// Interactive ISO date string prompt (`YYYY-MM-DD`) (Effect `Prompt.Date`).
pub fn Prompt::date(message : String, default? : String) -> Prompt[String] {
  Prompt::text(message, default?, validate=raw => {
    let trimmed = cli_trim(raw)
    if cli_is_valid_iso_date(trimmed) {
      Ok(trimmed)
    } else {
      Err("Expected ISO date YYYY-MM-DD")
    }
  })
}

///|
/// Interactive file path prompt validating existence when `@Platform.FileSystem` is available (Effect `Prompt.File`).
pub fn Prompt::file(
  message : String,
  must_exist~ : Bool = false,
) -> Prompt[String] {
  {
    run_fn: env => {
      while true {
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("Prompt.file cancelled"))
        }
        cli_prompt_display(env, cli_prompt_header(env.theme, message, "path"))
        match cli_prompt_read_line(env) {
          Success(line) => {
            let trimmed = cli_trim(line)
            if trimmed.is_empty() {
              cli_prompt_display(env, "Error: path cannot be empty\n")
              continue
            }
            if must_exist {
              match env.file_system {
                Some(fs) =>
                  match fs.exists(trimmed) {
                    Success(true) => {
                      cli_prompt_display(
                        env,
                        "\{env.theme.tick} \{message}: \{trimmed}\n",
                      )
                      return Success(trimmed)
                    }
                    Success(false) => {
                      cli_prompt_display(
                        env,
                        "Error: path does not exist: \{trimmed}\n",
                      )
                      continue
                    }
                    Interrupted(r) => return Interrupted(r)
                    InterruptedWithCleanup(r, cs) =>
                      return InterruptedWithCleanup(r, cs)
                    Defect(d) => return Defect(d)
                    Failure(_) | FailureWithCleanup(_, _) => {
                      cli_prompt_display(
                        env,
                        "Error: failed to inspect path: \{trimmed}\n",
                      )
                      continue
                    }
                  }
                None => ()
              }
            }
            cli_prompt_display(
              env,
              "\{env.theme.tick} \{message}: \{trimmed}\n",
            )
            return Success(trimmed)
          }
          Failure(q) => return Failure(q)
          FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Failure(@Platform.QuitError("prompt ended"))
    },
  }
}
