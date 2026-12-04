// Replays the Effect Platform oracle (scripts/oracle/suites/platform.mjs):
// Path, PlatformError messages, CommandLine, ChildProcess construction,
// UserDirectories, TestTerminal scripts, FileSystem.make_noop and the files
// the file-system KeyValueStore writes.

///|
fn oplat_str(j : Json?) -> String raise {
  guard j is Some(String(s)) else { fail("platform oracle: expected string") }
  s
}

///|
fn oplat_strs(j : Json?) -> Array[String] raise {
  guard j is Some(Array(xs)) else { fail("platform oracle: expected array") }
  xs.map(x => if x is String(s) { s } else { "" })
}

///|
fn oplat_platform_error(e : @Platform.PlatformError) -> Json {
  let tag = match e {
    BadArgument(..) => "BadArgument"
    SystemError(kind~, ..) => kind.to_string()
  }
  { "err": Json::string(e.message()), "tag": Json::string(tag) }
}

///|
fn oplat_parsed(p : @Platform.ParsedPath) -> Json {
  {
    "root": Json::string(p.root),
    "dir": Json::string(p.dir),
    "base": Json::string(p.base),
    "ext": Json::string(p.ext),
    "name": Json::string(p.name),
  }
}

///|
fn oplat_path(input : Map[String, Json]) -> Json raise {
  let path = @Platform.Path::posix(cwd=() => "/work/dir")
  let args = match input.get("args") {
    Some(Array(xs)) => xs
    _ => []
  }
  let s = (i : Int32) => if args[i] is String(v) { v } else { "" }
  let strs = () => args.map(x => if x is String(v) { v } else { "" })
  match oplat_str(input.get("fn")) {
    "basename" =>
      Json::string(
        if args.length() > 1 {
          path.basename(s(0), suffix=s(1))
        } else {
          path.basename(s(0))
        },
      )
    "dirname" => Json::string(path.dirname(s(0)))
    "extname" => Json::string(path.extname(s(0)))
    "isAbsolute" => Json::boolean(path.is_absolute(s(0)))
    "normalize" => Json::string(path.normalize(s(0)))
    "parse" => oplat_parsed(path.parse(s(0)))
    "toNamespacedPath" => Json::string(path.to_namespaced_path(s(0)))
    "join" => Json::string(path.join(strs()))
    "resolve" => Json::string(path.resolve(strs()))
    "relative" => Json::string(path.relative(s(0), s(1)))
    "format" => {
      guard args[0] is Object(o) else { fail("platform oracle: format") }
      let field = (k : String) => {
        if o.get(k) is Some(String(v)) {
          v
        } else {
          ""
        }
      }
      Json::string(
        path.format({
          root: field("root"),
          dir: field("dir"),
          base: field("base"),
          ext: field("ext"),
          name: field("name"),
        }),
      )
    }
    "fromFileUrl" =>
      { "ok": Json::string(path.from_file_url(s(0))) } catch {
        e => { "err": Json::string(e.message()) }
      }
    "toFileUrl" => { "ok": Json::string(path.to_file_url(s(0))) }
    "resolveWithin" =>
      match path.resolve_within(s(0), s(1)) {
        Some(p) => Json::string(p)
        None => Json::null()
      }
    "sep" => Json::string(path.sep())
    other => fail("platform oracle: path fn \{other}")
  }
}

///|
fn oplat_kind(tag : String) -> @Platform.SystemErrorKind raise {
  match tag {
    "AlreadyExists" => AlreadyExists
    "BadResource" => BadResource
    "Busy" => Busy
    "DirectoryNotEmpty" => DirectoryNotEmpty
    "InvalidData" => InvalidData
    "NotFound" => NotFound
    "PermissionDenied" => PermissionDenied
    "TimedOut" => TimedOut
    "UnexpectedEof" => UnexpectedEof
    "Unknown" => Unknown
    "WouldBlock" => WouldBlock
    "WriteZero" => WriteZero
    other => fail("platform oracle: kind \{other}")
  }
}

///|
fn oplat_platform_error_case(m : Map[String, Json]) -> Json raise {
  let opt = (k : String) => {
    if m.get(k) is Some(String(v)) {
      Some(v)
    } else {
      None
    }
  }
  let e = if oplat_str(m.get("kind")) == "bad" {
    @Platform.PlatformError::bad_argument(
      module_name=oplat_str(m.get("module")),
      method_name=oplat_str(m.get("method")),
      description?=opt("description"),
    )
  } else {
    @Platform.PlatformError::system_error(
      oplat_kind(oplat_str(m.get("tag"))),
      module_name=oplat_str(m.get("module")),
      method_name=oplat_str(m.get("method")),
      description?=opt("description"),
      path_or_descriptor?=opt("pathOrDescriptor"),
    )
  }
  let r = oplat_platform_error(e)
  guard r is Object(o) else { fail("unreachable") }
  { "message": o["err"], "tag": o["tag"] }
}

///|
fn oplat_format(j : Json?) -> @Platform.CommandLineFormat raise {
  match oplat_str(j) {
    "posix" => Posix
    "powershell" => PowerShell
    _ => Windows
  }
}

///|
fn oplat_word(j : Json) -> @Platform.CommandLineWord {
  match j {
    String(s) => Plain(s)
    Object(o) if o.get("secret") is Some(String(s)) =>
      Secret(@Config.Redacted::make(s))
    _ => Plain("")
  }
}

///|
fn oplat_word_json(w : @Platform.CommandLineWord) -> Json {
  match w {
    Plain(s) => Json::string(s)
    Secret(r) => { "secret": Json::string(r.value()) }
  }
}

///|
fn oplat_ok(s : String) -> Json {
  { "ok": Json::string(s) }
}

///|
fn oplat_cl(f : () -> Json raise) -> Json raise {
  f() catch {
    @Platform.CommandLineError(reason~, message~) =>
      {
        "err": Json::string(message),
        "reason": Json::string(
          match reason {
            NulCharacter => "NulCharacter"
            InvalidArgument => "InvalidArgument"
            InvalidEscape => "InvalidEscape"
            UnterminatedQuote => "UnterminatedQuote"
            UnsupportedSyntax => "UnsupportedSyntax"
          },
        ),
      }
    e => raise e
  }
}

///|
fn oplat_cmd_view(c : @Platform.ChildProcess) -> Json {
  match c {
    Standard(s) => {
      let env = s.env.to_array()
      env.sort_by((a, b) => a.0.compare(b.0))
      {
        "tag": Json::string("Standard"),
        "command": Json::string(s.program),
        "args": Json::array(s.arguments.map(Json::string)),
        "cwd": match s.cwd {
          Some(d) => Json::string(d)
          None => Json::null()
        },
        "env": Json::array(
          env.map(kv => Json::array([Json::string(kv.0), Json::string(kv.1)])),
        ),
        "extendEnv": Json::boolean(s.extend_env),
      }
    }
    Piped(left, right, options) =>
      {
        "tag": Json::string("Piped"),
        "left": oplat_cmd_view(left),
        "right": oplat_cmd_view(right),
        "from": Json::string(
          match options.from {
            Stdout => "stdout"
            Stderr => "stderr"
            All => "all"
          },
        ),
      }
  }
}

///|
fn oplat_env(j : Json) -> Array[(String, String)] {
  guard j is Object(o) else { return [] }
  let out : Array[(String, String)] = []
  for k, v in o {
    out.push((k, if v is String(s) { s } else { "" }))
  }
  out
}

///|
fn oplat_build(steps : Array[Json]) -> @Platform.ChildProcess raise {
  let mut c : @Platform.ChildProcess? = None
  for step in steps {
    guard step is Array(s) && s[0] is String(name) else {
      fail("platform oracle: step")
    }
    let arg_list = (i : Int32) => {
      if s.length() > i && s[i] is Array(xs) {
        xs.map(x => if x is String(v) { v } else { "" })
      } else {
        []
      }
    }
    c = Some(
      match name {
        "make" => {
          let opts = if s.length() > 3 && s[3] is Object(o) { o } else { {} }
          let env : Map[String, String] = Map::from_array(
            opts.get("env").map(oplat_env).unwrap_or([]),
          )
          @Platform.ChildProcess::make(
            oplat_str(Some(s[1])),
            args=arg_list(2),
            cwd?=match opts.get("cwd") {
              Some(String(d)) => Some(d)
              _ => None
            },
            env~,
            extend_env=!(opts.get("extendEnv") is Some(False)),
          )
        }
        "prefix" => c.unwrap().prefix(oplat_str(Some(s[1])), args=arg_list(2))
        "setCwd" => c.unwrap().cwd(oplat_str(Some(s[1])))
        "setEnv" => c.unwrap().with_env(oplat_env(s[1]))
        "pipeTo" => {
          guard s[1] is Array(inner) else { fail("platform oracle: pipe") }
          let from : @Platform.PipeFrom = match s.get(2) {
            Some(String("stderr")) => Stderr
            Some(String("all")) => All
            _ => Stdout
          }
          c.unwrap().pipe_to(oplat_build(inner), from~)
        }
        other => fail("platform oracle: cmd step \{other}")
      },
    )
  }
  c.unwrap()
}

///|
fn oplat_user_dir(
  platform : String,
  env : Map[String, String],
  kind : String,
  app : String,
) -> String raise @Platform.PlatformError {
  let dirs = @Platform.UserDirectories::from_platform(platform, env~)
  match kind {
    "home" => dirs.home()
    "config" => dirs.config(app)
    "data" => dirs.data(app)
    "cache" => dirs.cache(app)
    _ => dirs.state(app)
  }
}

///|
fn oplat_user_dirs(m : Map[String, Json]) -> Json raise {
  let env : Map[String, String] = Map::from_array(
    m.get("env").map(oplat_env).unwrap_or([]),
  )
  let platform = oplat_str(m.get("platform"))
  let kind = oplat_str(m.get("kind"))
  let app = oplat_str(m.get("app"))
  { "ok": Json::string(oplat_user_dir(platform, env, kind, app)) } catch {
    e => oplat_platform_error(e)
  }
}

///|
fn oplat_run(op : String, input : Json) -> Json raise {
  guard input is Object(m) else { fail("platform oracle: bad input") }
  match op {
    "path" => oplat_path(m)
    "platformError" => oplat_platform_error_case(m)
    "quote" =>
      oplat_cl(() => {
        oplat_ok(
          @Platform.CommandLine::quote(
            oplat_str(m.get("w")),
            format=oplat_format(m.get("fmt")),
          ),
        )
      })
    "join" =>
      oplat_cl(() => {
        oplat_ok(
          @Platform.CommandLine::join(
            oplat_strs(m.get("ws")),
            format=oplat_format(m.get("fmt")),
          ),
        )
      })
    "display" => {
      guard m.get("ws") is Some(Array(ws)) else { fail("platform oracle: ws") }
      let format = oplat_format(m.get("fmt"))
      Json::string(@Platform.CommandLine::display(ws.map(oplat_word), format~))
    }
    "template" => {
      let strings = oplat_strs(m.get("strings"))
      guard m.get("values") is Some(Array(vs)) else {
        fail("platform oracle: values")
      }
      oplat_cl(() => {
        let words = @Platform.CommandLine::template(strings, vs.map(oplat_word))
        { "ok": Json::array(words.map(oplat_word_json)) }
      })
    }
    "cmd" => {
      guard m.get("steps") is Some(Array(steps)) else {
        fail("platform oracle: steps")
      }
      oplat_cmd_view(oplat_build(steps))
    }
    "fdParse" =>
      match @Platform.ChildProcess::parse_fd_name(oplat_str(m.get("s"))) {
        Some(n) => Json::number(n.to_double())
        None => Json::null()
      }
    "fdName" => {
      guard m.get("n") is Some(Number(n, ..)) else {
        fail("platform oracle: n")
      }
      Json::string(@Platform.ChildProcess::fd_name(n.to_int()))
    }
    "userDirs" => oplat_user_dirs(m)
    _ => fail("platform oracle: unknown op \{op}")
  }
}

///|
fn oplat_input_json(u : @Platform.UserInput) -> Json {
  {
    "input": match u.input {
      Some(s) => Json::string(s)
      None => Json::null()
    },
    "name": Json::string(u.key.name),
    "ctrl": Json::boolean(u.key.ctrl),
    "meta": Json::boolean(u.key.meta),
    "shift": Json::boolean(u.key.shift),
  }
}

///|
async fn oplat_terminal(input : Json) -> Json {
  guard input is Object(m) &&
    m.get("opts") is Some(Object(opts)) &&
    m.get("steps") is Some(Array(steps)) else {
    fail("platform oracle: terminal")
  }
  let int_opt = (k : String) => {
    if opts.get(k) is Some(Number(n, ..)) {
      Some(n.to_int())
    } else {
      None
    }
  }
  let tt = @Platform.TestTerminal::make(
    columns?=int_opt("columns"),
    rows?=int_opt("rows"),
    open=opts.get("open") is Some(True),
  )
  let terminal = tt.terminal()
  let results : Array[Json] = []
  for step in steps {
    guard step is Array(s) && s[0] is String(name) else {
      fail("platform oracle: step")
    }
    match name {
      "text" => tt.input_text(oplat_str(Some(s[1])))
      "key" => {
        let mods = if s.length() > 2 && s[2] is Object(o) { o } else { {} }
        tt.input_key(
          oplat_str(Some(s[1])),
          ctrl=mods.get("ctrl") is Some(True),
          meta=mods.get("meta") is Some(True),
          shift=mods.get("shift") is Some(True),
        )
      }
      "end" => tt.end_input()
      "display" => ignore(terminal.display(oplat_str(Some(s[1]))))
      "columns" =>
        results.push(
          match terminal.columns() {
            Success(n) => Json::number(n.to_double())
            _ => Json::null()
          },
        )
      "rows" =>
        results.push(
          match terminal.rows() {
            Success(n) => Json::number(n.to_double())
            _ => Json::null()
          },
        )
      "readLine" =>
        results.push(
          match terminal.read_line() {
            Success(line) => { "line": Json::string(line) }
            _ => { "quit": true }
          },
        )
      "readAll" => {
        let scope = @Async.AsyncScope::new()
        let got : Array[Json] = []
        if terminal.read_input(scope) is Success(q) {
          while q.take() is Value(u) {
            got.push(oplat_input_json(u))
          }
        }
        ignore(scope.close_sequential(Succeeded, 1000))
        results.push(Json::array(got))
      }
      other => fail("platform oracle: terminal step \{other}")
    }
  }
  {
    "results": Json::array(results),
    "output": Json::array(tt.output().map(Json::string)),
  }
}

///|
fn[A] oplat_outcome(
  o : @Concurrent.Outcome[A, @Platform.PlatformError],
  ok : (A) -> Json,
) -> Json {
  match o {
    Success(v) => { "ok": ok(v) }
    Failure(e) => oplat_platform_error(e)
    Defect(d) => { "die": Json::string(d.message) }
    _ => { "interrupted": true }
  }
}

///|
async fn oplat_fs_noop(input : Json) -> Json {
  guard input is Object(m) else { fail("platform oracle: fsNoop") }
  let fs = @Platform.FileSystem::make_noop()
  let p = oplat_str(m.get("path"))
  let unit = (_ : Unit) => Json::null()
  match oplat_str(m.get("method")) {
    "access" => oplat_outcome(fs.access(p), unit)
    "chmod" => oplat_outcome(fs.chmod(p, 0o644), unit)
    "chown" => oplat_outcome(fs.chown(p, 1, 1), unit)
    "copy" => oplat_outcome(fs.copy(p, "/dst"), unit)
    "copyFile" => oplat_outcome(fs.copy_file(p, "/dst"), unit)
    "exists" => oplat_outcome(fs.exists(p), Json::boolean)
    "link" => oplat_outcome(fs.link(p, "/dst"), unit)
    "lstat" => oplat_outcome(fs.lstat(p), _ => Json::null())
    "makeDirectory" => oplat_outcome(fs.make_directory(p), unit)
    "makeTempDirectory" => oplat_outcome(fs.make_temp_directory(), Json::string)
    "makeTempFile" => oplat_outcome(fs.make_temp_file(), Json::string)
    "readDirectory" =>
      oplat_outcome(fs.read_directory(p), xs => {
        Json::array(xs.map(Json::string))
      })
    "readFile" => oplat_outcome(fs.read_file(p), _ => Json::null())
    "readFileString" => oplat_outcome(fs.read_file_string(p), Json::string)
    "readLink" => oplat_outcome(fs.read_link(p), Json::string)
    "realPath" => oplat_outcome(fs.real_path(p), Json::string)
    "remove" => oplat_outcome(fs.remove(p), unit)
    "rename" => oplat_outcome(fs.rename(p, "/dst"), unit)
    "stat" => oplat_outcome(fs.stat(p), _ => Json::null())
    "symlink" => oplat_outcome(fs.symlink(p, "/dst"), unit)
    "truncate" => oplat_outcome(fs.truncate(p), unit)
    "utimes" => oplat_outcome(fs.utimes(p, 0L, 0L), unit)
    "writeFile" => oplat_outcome(fs.write_file(p, b"\x01"), unit)
    "writeFileString" => oplat_outcome(fs.write_file_string(p, "x"), unit)
    other => fail("platform oracle: fsNoop method \{other}")
  }
}

///|
fn oplat_store_error(e : @Persistence.StoreError) -> Json {
  let msg = match e {
    NotFound(s) | CodecError(s) | BackendError(s) | Conflict(s) => s
    Closed => "closed"
  }
  { "kvError": Json::string(msg) }
}

///|
/// JavaScript's default string order (UTF-16 code units), which the Effect side sorts by.
fn oplat_code_unit_compare(a : String, b : String) -> Int32 {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  for i = 0; i < n; i = i + 1 {
    let c = a.code_unit_at(i).to_int() - b.code_unit_at(i).to_int()
    if c != 0 {
      return c
    }
  }
  a.length() - b.length()
}

///|
fn oplat_bytes(b : Bytes) -> Json {
  Json::array(b.to_array().map(x => Json::number(x.to_int().to_double())))
}

///|
async fn oplat_kvfs(input : Json) -> Json {
  guard input is Object(m) && m.get("ops") is Some(Array(ops)) else {
    fail("platform oracle: kvfs")
  }
  let fs = @Platform.FileSystem::memory()
  guard @Platform.key_value_store_file_system(fs, "/kv") is Success(kv) else {
    fail("platform oracle: kv store")
  }
  let results : Array[Json] = []
  for op in ops {
    guard op is Object(o) && o.get("o") is Some(String(name)) else {
      fail("platform oracle: op")
    }
    let args = match o.get("args") {
      Some(Array(a)) => a
      _ => []
    }
    let key = () => {
      if args.length() > 0 && args[0] is String(k) {
        k
      } else {
        ""
      }
    }
    let unit = (r : @Concurrent.Outcome[Unit, @Persistence.StoreError]) => {
      match r {
        Success(_) => Json::null()
        Failure(e) => oplat_store_error(e)
        _ => { "interrupted": true }
      }
    }
    results.push(
      match name {
        "get" =>
          match kv.get(key()) {
            Success(Some(v)) => Json::string(v)
            Success(None) => Json::null()
            Failure(e) => oplat_store_error(e)
            _ => { "interrupted": true }
          }
        "getBytes" =>
          match kv.get_bytes(key()) {
            Success(Some(v)) => oplat_bytes(v)
            Success(None) => Json::null()
            Failure(e) => oplat_store_error(e)
            _ => { "interrupted": true }
          }
        "set" => unit(kv.set(key(), oplat_str(Some(args[1]))))
        "setBytes" => {
          guard args[1] is Array(xs) else { fail("platform oracle: bytes") }
          let bs = Bytes::from_array(
            xs.map(x => {
              if x is Number(n, ..) {
                n.to_int().to_byte()
              } else {
                b'\x00'
              }
            }),
          )
          unit(kv.set_bytes(key(), bs))
        }
        "remove" =>
          match kv.remove(key()) {
            Success(_) => Json::null()
            Failure(e) => oplat_store_error(e)
            _ => { "interrupted": true }
          }
        "has" =>
          match kv.has(key()) {
            Success(b) => Json::boolean(b)
            Failure(e) => oplat_store_error(e)
            _ => { "interrupted": true }
          }
        "size" =>
          match kv.size() {
            Success(n) => Json::number(n.to_double())
            Failure(e) => oplat_store_error(e)
            _ => { "interrupted": true }
          }
        "keys" =>
          match kv.keys() {
            Success(ks) => {
              let sorted = ks.copy()
              sorted.sort_by(oplat_code_unit_compare)
              Json::array(sorted.map(Json::string))
            }
            Failure(e) => oplat_store_error(e)
            _ => { "interrupted": true }
          }
        "clear" => unit(kv.clear())
        other => fail("platform oracle: kv op \{other}")
      },
    )
  }
  let names = match fs.read_directory("/kv") {
    Success(ns) => ns
    _ => []
  }
  names.sort_by(oplat_code_unit_compare)
  let files : Array[Json] = []
  for n in names {
    let p = "/kv/\{n}"
    let content = match fs.read_file(p) {
      Success(b) => oplat_bytes(b)
      _ => Json::null()
    }
    files.push(Json::array([Json::string(p), content]))
  }
  { "results": Json::array(results), "files": Json::array(files) }
}

///|
async test "oracle: Platform helpers match Effect" {
  let fixture = @json.parse(oracle_platform_fixture)
  guard fixture is Object(f) && f.get("cases") is Some(Array(cases)) else {
    fail("platform oracle: bad fixture")
  }
  // The harness runner is synchronous, so the async cases run first.
  let outs : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(cc) &&
      cc.get("op") is Some(String(op)) &&
      cc.get("in") is Some(input) else {
      continue
    }
    match op {
      "terminal" => outs[input.stringify()] = oplat_terminal(input)
      "fsNoop" => outs[input.stringify()] = oplat_fs_noop(input)
      "kvfs" => outs[input.stringify()] = oplat_kvfs(input)
      _ => ()
    }
  }
  oracle_check("platform", oracle_platform_fixture, oracle_platform_allowlist, (
    op,
    input,
  ) => {
    match op {
      "terminal" | "fsNoop" | "kvfs" =>
        outs.get(input.stringify()).unwrap_or(Json::null())
      _ => oplat_run(op, input)
    }
  })
}
