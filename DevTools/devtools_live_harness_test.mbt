// Harness of the live interop tests (devtools_live_test.mbt, native only):
// launching node with Effect, reading its JSON lines, and skipping cleanly
// when node or Effect is missing. The skip path is tested here on every
// target with a mock process spawner.

///|
/// Locates the Effect checkout, then runs `DEVTOOLS_SCRIPT` with node there;
/// prints a `{"skip": ...}` line instead when node or Effect is missing.

///|
let effect_launcher_sh : String =
  #|for d in "${EFFECT_DIR:+$EFFECT_DIR/../..}" "$PWD/../../mbt-effect" "$PWD/../mbt-effect"; do
  #|  if [ -n "$d" ] && [ -f "$d/node_modules/effect/dist/devtools/index.js" ] && [ -f "$d/node_modules/@effect/platform-node/dist/NodeSocketServer.js" ]; then
  #|    if ! command -v node >/dev/null 2>&1; then echo '{"skip":"node not found"}'; exit 0; fi
  #|    cd "$d" && exec node --input-type=module -e "$DEVTOOLS_SCRIPT"
  #|  fi
  #|done
  #|echo '{"skip":"effect (EFFECT_DIR or ../mbt-effect) not found"}'

///|
/// Run `script` under node in a background task; its stdout lines (JSON)
/// arrive in the returned queue, which ends with the process.
fn spawn_node(
  g : @async.TaskGroup,
  script : String,
  env~ : Array[(String, String)] = [],
  spawner~ : @Platform.ChildProcessSpawner = @Platform.ChildProcessSpawner::live(),
) -> @State.Queue[Json, Unit] {
  let lines : @State.Queue[Json, Unit] = @State.Queue::unbounded()
  let vars : Map[String, String] = { "DEVTOOLS_SCRIPT": script }
  for kv in env {
    vars[kv.0] = kv.1
  }
  let cmd = @Platform.ChildProcess::make(
    "/bin/sh",
    args=["-c", effect_launcher_sh],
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
          ignore(lines.try_offer(j))
        }
        Success(())
      }),
    )
    ignore(lines.end())
  })
  lines
}

///|
async fn next_json(lines : @State.Queue[Json, Unit]) -> Json? {
  @async.with_timeout(20000, () => {
    match lines.take() {
      Value(j) => Some(j)
      _ => None
    }
  })
}

///|
fn skip_reason(j : Json) -> String? {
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
async test "live harness: a launcher skip line is detected and other lines kept" {
  let spawner = @Platform.ChildProcessSpawner::mock(_ => {
    Success(
      @Platform.MockProcessOutput::text(
        stdout="{\"skip\":\"node not found\"}\nnot json\n[1]\n{\"port\":1}\n",
      ),
    )
  })
  @async.with_task_group(g => {
    let lines = spawn_node(g, "", spawner~)
    guard next_json(lines) is Some(first) else { fail("no line") }
    assert_eq(skip_reason(first), Some("node not found"))
    // non-object lines are ignored
    guard next_json(lines) is Some(second) else { fail("no second line") }
    assert_eq(skip_reason(second), None)
    assert_eq(second, Json::object({ "port": Json::number(1.0) }))
    assert_eq(next_json(lines), None)
  })
}
