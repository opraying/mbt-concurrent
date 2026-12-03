// Harness of the Rpc interop tests against Effect running in Node
// (rpc_interop_live_test.mbt, native only): launching node with Effect,
// reading its JSON lines, and skipping cleanly when node or Effect is
// missing. The skip path is tested here on every target with a mock spawner.

///|
/// Locates the Effect checkout (`EFFECT_DIR` = its `node_modules/effect`, or a
/// sibling `mbt-effect`), then runs `INTEROP_SCRIPT` with node there; prints
/// a `{"skip": ...}` line instead when node or Effect is missing.
let interop_launcher_sh : String =
  #|for d in "${EFFECT_DIR:+$EFFECT_DIR/../..}" "$PWD/../../mbt-effect" "$PWD/../mbt-effect"; do
  #|  if [ -n "$d" ] && [ -f "$d/node_modules/effect/dist/rpc/index.js" ] && [ -f "$d/node_modules/@effect/platform-node/dist/NodeHttpServer.js" ]; then
  #|    if ! command -v node >/dev/null 2>&1; then echo '{"skip":"node not found"}'; exit 0; fi
  #|    cd "$d" && exec node --input-type=module -e "$INTEROP_SCRIPT"
  #|  fi
  #|done
  #|echo '{"skip":"effect (EFFECT_DIR or ../mbt-effect) not found"}'

///|
/// Run `script` under node in a background task of `g`; its stdout JSON
/// object lines arrive in the returned queue, `None` once the process ended.
fn interop_spawn_node(
  g : @async.TaskGroup,
  script : String,
  env~ : Array[(String, String)] = [],
  spawner~ : @Platform.ChildProcessSpawner = @Platform.ChildProcessSpawner::live(),
) -> @async.Queue[Json?] {
  let lines : @async.Queue[Json?] = @async.Queue(kind=Unbounded)
  let vars : Map[String, String] = { "INTEROP_SCRIPT": script }
  for kv in env {
    vars[kv.0] = kv.1
  }
  let cmd = @Platform.ChildProcess::make(
    "/bin/sh",
    args=["-c", interop_launcher_sh],
    env=vars,
    extend_env=true,
    stderr=Ignore,
  )
  g.spawn_bg(no_wait=true, allow_failure=true, () => {
    ignore(
      spawner
      .stream_lines(cmd)
      .run_for_each(line => {
        let j = @json.parse(line) catch { _ => Json::null() }
        if j is Object(_) {
          ignore(lines.try_put(Some(j)) catch { _ => false })
        }
        Success(())
      }),
    )
    ignore(lines.try_put(None) catch { _ => false })
  })
  lines
}

///|
/// The next JSON line, or `None` when node ended or stayed silent for 30 s.
async fn interop_next_json(lines : @async.Queue[Json?]) -> Json? {
  @async.with_timeout_opt(30000, () => lines.get()).bind(x => x)
}

///|
fn interop_skip_reason(j : Json) -> String? {
  match j {
    Object(m) =>
      match m.get("skip") {
        Some(String(s)) => Some(s)
        _ => None
      }
    _ => None
  }
}

///|
async test "interop harness: a launcher skip line is detected and other lines kept" {
  let spawner = @Platform.ChildProcessSpawner::mock(_ => {
    Success(
      @Platform.MockProcessOutput::text(
        stdout="{\"skip\":\"node not found\"}\nnot json\n[1]\n{\"port\":1}\n",
      ),
    )
  })
  @async.with_task_group(g => {
    let lines = interop_spawn_node(g, "", spawner~)
    guard interop_next_json(lines) is Some(first) else { fail("no line") }
    assert_eq(interop_skip_reason(first), Some("node not found"))
    // non-object lines are ignored
    guard interop_next_json(lines) is Some(second) else {
      fail("no second line")
    }
    assert_eq(interop_skip_reason(second), None)
    assert_eq(second, Json::object({ "port": Json::number(1.0) }))
    assert_eq(interop_next_json(lines), None)
  })
}
