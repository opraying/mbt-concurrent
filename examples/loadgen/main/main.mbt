/// - **Overlay**: cli-entry — `loadgen` command line: serve the benchmark targets or drive HTTP / RPC load and print a report.

///|
let usage : String =
  #|usage:
  #|  loadgen serve-plain [--host H] [--port P]     trivial HttpServer app (GET /, POST /echo)
  #|  loadgen serve-rpc   [--host H] [--port P]     Rpc socket server (unary Increment, ndjson)
  #|  loadgen http --url URL [--method GET|POST] [--body TEXT] [--content-type CT]
  #|               [-c N] [--duration SEC | --requests N] [--mode pooled|keepalive|fresh]
  #|               [--name NAME] [--json]
  #|  loadgen rpc --addr HOST:PORT [-c N] [--duration SEC | --requests N] [--name NAME] [--json]
  #|
  #|Defaults: -c 16, --duration 10, --mode pooled. "pooled" shares one HttpClient::live
  #|with a keep-alive HttpClientPool (at most N connections); "fresh" uses HttpClient::live
  #|without a pool (one TCP connection per request); "keepalive" gives each worker its own
  #|hand-written persistent connection (examples/loadgen/transport.mbt).

///|
/// Parsed `--flag value` pairs and bare `--switch`es.
struct Args {
  command : String
  flags : Map[String, String]
}

///|
fn parse_args(argv : ArrayView[String]) -> Args raise Failure {
  guard argv.length() > 0 else { fail(usage) }
  let flags : Map[String, String] = Map([])
  let mut i = 1
  while i < argv.length() {
    let a = argv[i]
    guard a.has_prefix("-") else { fail("unexpected argument \{a}\n\{usage}") }
    let key = (if a.has_prefix("--") { a[2:] } else { a[1:] }).to_owned()
    if key == "json" {
      flags[key] = "true"
      i = i + 1
    } else {
      guard i + 1 < argv.length() else { fail("missing value for \{a}") }
      flags[key] = argv[i + 1]
      i = i + 2
    }
  }
  { command: argv[0], flags, }
}

///|
fn int_flag(args : Args, key : String, default : Int32) -> Int32 raise Failure {
  match args.flags.get(key) {
    None => default
    Some(raw) => {
      let mut n = 0
      guard raw.length() > 0 else { fail("--\{key}: not a number") }
      for c in raw {
        guard c >= '0' && c <= '9' else {
          fail("--\{key}: not a number: \{raw}")
        }
        n = n * 10 + (c.to_int() - '0'.to_int())
      }
      n
    }
  }
}

///|
fn limit_of(args : Args) -> @loadgen.LoadLimit raise Failure {
  if args.flags.contains("requests") {
    Requests(int_flag(args, "requests", 0))
  } else {
    DurationMs(int_flag(args, "duration", 10) * 1000)
  }
}

///|
fn print_report(args : Args, report : @loadgen.LoadReport) -> Unit {
  if args.flags.contains("json") {
    println(report.to_json().stringify())
  } else {
    println(report.to_text())
    println(@loadgen.LoadReport::markdown_header())
    println(report.to_markdown_row())
  }
}

///|
async fn run_http(args : Args) -> Unit {
  guard args.flags.get("url") is Some(url) else { fail("--url is required") }
  guard @loadgen.split_origin(url) is Some((origin, _)) else {
    fail("--url must be absolute")
  }
  let verb = args.flags.get("method").unwrap_or("GET").to_upper()
  let request = match verb {
    "GET" => @Http.HttpClientRequest::get(url)
    "POST" =>
      @Http.HttpClientRequest::post(
        url,
        body=@Http.HttpBody::text(
          args.flags.get("body").unwrap_or(""),
          content_type=args.flags
            .get("content-type")
            .unwrap_or("application/json"),
        ),
      )
    _ => fail("--method must be GET or POST")
  }
  let concurrency = int_flag(args, "c", 16)
  let mode = args.flags.get("mode").unwrap_or("pooled")
  let pool = @Http.HttpClientPool::new(
    options=@Http.HttpClientPoolOptions::new(
      max_connections_per_host=Some(concurrency),
    ),
  )
  defer pool.close()
  let clients : Array[@Http.HttpClient] = match mode {
    "pooled" => Array::make(concurrency, @Http.HttpClient::live(pool~))
    "keepalive" =>
      Array::makei(concurrency, _ => @loadgen.keep_alive_client(origin))
    "fresh" => Array::make(concurrency, @Http.HttpClient::live())
    _ => fail("--mode must be pooled, keepalive or fresh")
  }
  let name = args.flags.get("name").unwrap_or("\{verb} \{url} (\{mode})")
  let report = @loadgen.run_load(name, concurrency, limit_of(args), w => {
    match clients[w].execute(request) {
      Success(resp) => resp.bytes() is Success(_) && resp.status < 400
      _ => false
    }
  })
  print_report(args, report)
}

///|
async fn run_rpc(args : Args) -> Unit {
  guard args.flags.get("addr") is Some(addr) else { fail("--addr is required") }
  guard addr.rev_find(":") is Some(i) else { fail("--addr must be HOST:PORT") }
  let host = addr[:i].to_owned()
  let port = int_flag(
    { command: "", flags: Map([("p", addr[i + 1:].to_owned())]), },
    "p",
    0,
  )
  let concurrency = int_flag(args, "c", 16)
  let limit = limit_of(args)
  let name = args.flags.get("name").unwrap_or("rpc Increment \{addr}")
  let rpc = @loadgen.increment_rpc()
  let result : Ref[@loadgen.LoadReport?] = { val: None, }
  let failure : Ref[String] = { val: "interrupted", }
  @async.with_task_group(tg => {
    let (out, cleanup) = @Async.with_async_scope(Sequential, 5000, scope => {
      let clients : Array[@Rpc.RpcClient] = []
      let report = @loadgen.run_load(
        name,
        concurrency,
        limit,
        w => clients[w].call(rpc, w) is Success(n) && n == w + 1,
        setup=_ => {
          match @loadgen.connect_rpc(host, port, tg, scope) {
            Some(c) => clients.push(c)
            None => fail("cannot connect to \{addr}")
          }
        },
      )
      for c in clients {
        c.close()
      }
      result.val = Some(report)
      (Success(()) : @Concurrent.Outcome[Unit, String])
    })
    if result.val is None {
      failure.val = match out {
        Defect(d) => d.message
        Failure(e) => e
        _ => cleanup.pretty_with(e => e)
      }
    }
    tg.return_immediately()
  })
  match result.val {
    Some(report) => print_report(args, report)
    None => fail("rpc load run failed: \{failure.val}")
  }
}

///|
/// Print a line unbuffered (`println` is block-buffered when stdout is a
/// pipe, and the bench script reads the listening address from it).
async fn announce(line : String) -> Unit {
  if !(@Platform.Stdio::live().write_stdout(line + "\n") is Success(_)) {
    println(line)
  }
}

///|
async fn run(argv : ArrayView[String]) -> Unit {
  let args = parse_args(argv)
  let host = args.flags.get("host").unwrap_or("127.0.0.1")
  match args.command {
    "serve-plain" => {
      let out = @loadgen.serve_plain(host~, port=int_flag(args, "port", 0), on_listening=url => {
        announce("listening \{url}")
      })
      if out is (Failure(_) | Defect(_)) {
        fail("serve-plain failed")
      }
    }
    "serve-rpc" => {
      let out = @loadgen.serve_rpc(host~, port=int_flag(args, "port", 0), on_listening=addr => {
        announce("listening \{addr}")
      })
      if out is (Failure(_) | Defect(_)) {
        fail("serve-rpc failed")
      }
    }
    "http" => run_http(args)
    "rpc" => run_rpc(args)
    _ => fail(usage)
  }
}

///|
async fn main {
  @Platform.Runtime::run_main(
    (_env, _scope) => {
      let argv = @env.args()
      let out : @Concurrent.Outcome[Unit, String] = try {
        run(argv[1:])
        Success(())
      } catch {
        Failure(msg) => Failure(msg)
        err => Failure(err.to_string())
      }
      @Concurrent.Exit::from_outcome(out)
    },
    render_error=e => e,
  )
}
