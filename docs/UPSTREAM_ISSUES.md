# Upstream issues found while building opraying/concurrent

This document lists bugs and limitations we found in upstream projects while
building this library: the MoonBit toolchain (moonc, moon, moonrun),
moonbitlang/core (mostly `core/async`), and moonbitlang/x. Each entry is
written so that it can be pasted into an upstream issue. No issue has been
filed; that decision is the maintainers'.

Every reproduced entry has a standalone reproduction under
[`docs/upstream-repros/`](upstream-repros/). These projects do not depend on
this library. Each one is its own moon module and is ignored by the root
module's build.


> **Note (wave 3):** our WebSocket client now runs on our own RFC 6455 engine (`Net/websocket_client.mbt`, `Net/websocket_engine.mbt`), so U2, U3, U5 and U6 no longer affect this library. The file references in those entries point to commit `f9cd7b3`, from before the switch. The repro projects still show each bug in core/async.

## Environment

| Item | Version |
| --- | --- |
| moon | `moon 0.1.20261119 (738607b 2026-11-19)` |
| moonc | `moonc v0.10.22+124d61d05 (2026-11-19)` |
| moonrun | `moonrun 0.1.20261119 (738607b 2026-11-19)` |
| moonbitlang/core | the copy bundled with the toolchain above (`$MOON_HOME/lib/core`) |
| moonbitlang/x | 0.5.9 |
| Host | macOS (Darwin 27.2.0), arm64; Node v26.12.0 for `--target js` |

All results below come from this host. **Linux and Windows were not tested.**

## Summary

Entries are ordered by severity: hangs and process aborts that ordinary input
or ordinary use can trigger come first.

| ID | Component | Kind | Severity | Summary | Status |
| --- | --- | --- | --- | --- | --- |
| [U1](#u1) | core/async (socket, event loop) | bug | high | Closing a `TcpServer` or `Tcp` does not wake a task blocked in `accept()` or `read()` on it | reproduced (native, wasm) |
| [U2](#u2) | core/async/websocket | bug | high | Two concurrent `send_text`/`send_binary` calls on one `Conn` abort the process | reproduced (native) |
| [U3](#u3) | core/async/websocket | bug | high | `Conn::close()` does not wake a task waiting in `Conn::ping()` | reproduced (native, wasm) |
| [U4](#u4) | moonc | bug | medium-high | Release builds fail with an internal assertion (`moonc.ml` line 422923) on every backend | reproduced (native, wasm, wasm-gc, js) |
| [U5](#u5) | core/async/websocket | bug | medium | `Conn::ping` with a payload over 125 bytes aborts the process | reproduced (native) |
| [U6](#u6) | core/async/websocket | bug | medium | `@websocket.connect` with a URL that has no scheme aborts the process | reproduced (native) |
| [U7](#u7) | moonbitlang/x json5 | bug + limitation | medium | `json5.parse` has no nesting limit and overflows the stack; there is no stringify | reproduced (native, wasm, js) |
| [U8](#u8) | core/async/websocket | suspected bug | medium | `Conn::ping` registers its PONG waiter only after the PING is written, so a fast PONG could be dropped | **not reproduced** (code inspection only) |
| [U9](#u9) | core/async | by-design + limitation | low | Spawning into a terminated `TaskGroup` aborts the process, and there is no way to ask whether a group is still alive | reproduced (native) |
| [U10](#u10) | core/env | limitation | low | `@env.rand` always returns `None` on wasm-gc | reproduced (wasm-gc) |
| [U11](#u11) | moon (CLI) | usage error / UX | low | `moon test -f <file>.mbt` runs 0 tests and exits 0: `-f` is a test-name glob, not a file selector | reproduced |

The last section lists candidates that we checked and found **not** to be
upstream issues.

---

<a id="u1"></a>
## U1. core/async: closing a `TcpServer` or `Tcp` does not wake a pending `accept()` or `read()`

- **Component**: `moonbitlang/core/async/socket`, root cause in `core/async/internal/event_loop`
- **Kind**: bug. **Severity**: high (servers hang on shutdown).
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**Symptom.** A task is blocked in `TcpServer::accept()`. Another task calls
`TcpServer::close()`. The blocked task is never woken: `accept()` neither
returns nor raises, so a server whose accept loop waits for the listener to
close never stops. `Tcp::close()` has the same problem for a task blocked in
`Tcp::read()`.

**Cause (from reading the source).** `IoHandle::close`
(`core/async/internal/event_loop/io.mbt:80`) calls
`detach_from_event_loop()`, which removes the fd from the poller, and then
closes the fd. The coroutine parked in `IoHandle::wait_read` /
`wait_write` (`io_unix.mbt:18-46`, state `Waiting(coro)`) is never woken,
and because the fd is no longer registered, no event can wake it later.

**Reproduction.** [`docs/upstream-repros/close-does-not-wake-pending-io`](upstream-repros/close-does-not-wake-pending-io/main/main.mbt)

```sh
cd docs/upstream-repros/close-does-not-wake-pending-io
moon run main --target native
moon run main --target wasm
```

Observed (the same on both targets):

```text
[accept] after TcpServer::close: still blocked
[accept] timed out after 2 s
[read] after Tcp::close: still blocked
[read] timed out after 2 s
```

**Expected.** Closing a handle wakes every task waiting on it, and the waiting
call raises an error (for example "closed") or returns end-of-stream. This is
what most runtimes do: Go, Tokio, and Node all make a pending accept or read
fail when the socket is closed.

**Our workaround.** We never rely on `close()` to stop a pending call. A
`closed_signal` deferred is completed on close, and the task blocked in
`accept()`/`read()` is cancelled explicitly:

- `Net/socket_live.mbt:150-158` and `Net/socket_live.mbt:254-255` (`SocketServer`)
- `Http/live_server.mbt:1035-1046`, `Http/live_server.mbt:1103-1104`, `Http/live_server.mbt:1170-1176` and `Http/live_server.mbt:1211` (`HttpServer`)
- `Rpc/rpc_server.mbt:1940-1946` (an evicted socket client's reader is cancelled)
- `Platform/child_process_live.mbt` (`live_read_stream`, `live_write_sink`): child-process pipe reads and writes run through `@Async.CloseGate`. Killing the child (once it is reaped) or closing its scope wakes them, even when a grandchild still holds the pipe. Regression tests: "kill wakes a stdout read held open by a grandchild" and "kill wakes a stdin write blocked on a full pipe" in `Platform/child_process_live_test.mbt`.
- Regression tests: `Net/net_proto2_live_test.mbt:152`, `Http/http_proto2_live_test.mbt:186`

**Status.** Reproduced on native and wasm with the commands above.

---

<a id="u2"></a>
## U2. core/async/websocket: two concurrent sends on one connection abort the process

- **Component**: `moonbitlang/core/async/websocket` (`Conn::send_text`, `Conn::send_binary`)
- **Kind**: bug. **Severity**: high (any program that sends from two tasks can crash).
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**Symptom.** Two tasks call `send_text` on the same `Conn` at the same time.
The process aborts with `cannot start a new message before the last message
end`.

**Cause.** `send_text` is `start_message(Text)` (synchronous), then
`text.write`, then `end_message()` (`conn.mbt:770-774`). The write lock is
taken only inside `end_message`/`flush`. While the first send is suspended
in a write, the second call reaches `start_message`, finds
`write_opcode is Some(_)` and calls `abort` (`conn.mbt:672-675`).
`start_message` documents that it "must NOT be called before the last message
ends", but `send_text` and `send_binary` are the convenience helpers that
users reach for, and nothing says they cannot be called concurrently.

**Reproduction.** [`docs/upstream-repros/websocket-client/concurrent_send`](upstream-repros/websocket-client/concurrent_send/main.mbt)

```sh
cd docs/upstream-repros/websocket-client
moon run concurrent_send --target native
```

Observed (exit code 134):

```text
cannot start a new message before the last message end
starting two concurrent send_text calls
PanicError
    at @moonbitlang/core/async/websocket.Conn::start_message (.../lib/core/async/websocket/conn.mbt:674)
    at @moonbitlang/core/async/websocket.Conn::send_text (.../lib/core/async/websocket/conn.mbt:771)
    ...
```

**Expected.** `send_text`/`send_binary` serialize whole messages (for example
by holding a message-level lock from `start_message` to `end_message`), or at
least raise an error instead of aborting the process.

**Related (by-design upstream).** Reading a `Message` after a later `recv()`
has started also aborts (`conn.mbt:565-568`, "there is probably a race
condition bug in user code"). Upstream's own test expects this
(`websocket_test.mbt:105`), so we treat it as by-design, but it has the same
hostile failure mode.

**Our workaround.** Every send and every receive on the upstream connection
goes through our own mutex: `Net/websocket_live.mbt:121-125` (locks),
`Net/websocket_live.mbt:134-169` (`locked_write`) and
`Net/websocket_live.mbt:221-223` (receive lock).

**Status.** Reproduced on native with the command above.

---

<a id="u3"></a>
## U3. core/async/websocket: `Conn::close()` does not wake a pending `Conn::ping()`

- **Component**: `moonbitlang/core/async/websocket` (`Conn::ping`, `Conn::close`)
- **Kind**: bug. **Severity**: high (keepalive tasks hang forever).
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**Symptom.** A task waits in `Conn::ping()` for a PONG that the peer never
sends. `Conn::close()` is called. The waiting `ping()` never returns or
raises.

**Cause.** `ping()` stores its coroutine in `self.pings` and calls
`@coroutine.suspend()` (`conn.mbt:831-833`). Only `handle_pong` wakes it
(`conn.mbt:428-430`). `Conn::close` (`conn.mbt:195-206`) closes the
transport but does not wake the coroutines in `pings`. (U1 also prevents the
reader task from noticing the close.)

**Reproduction.** [`docs/upstream-repros/websocket-client/close_ping`](upstream-repros/websocket-client/close_ping/main.mbt)

```sh
cd docs/upstream-repros/websocket-client
moon run close_ping --target native
moon run close_ping --target wasm
```

Observed (the same on both targets):

```text
closing the client connection
ping 2 s after Conn::close: still waiting
```

**Expected.** `close()` wakes every pending `ping()`, and `ping()` raises
`ConnectionClosed`.

**Our workaround.** `ping()` races the upstream call against our own
`closed_signal`: `Net/websocket_live.mbt:119-120`,
`Net/websocket_live.mbt:127-133` and `Net/websocket_live.mbt:188-205`.
Regression test: `Net/net_deep_live_test.mbt:326`.

**Status.** Reproduced on native and wasm with the commands above.

---

<a id="u4"></a>
## U4. moonc: release-mode assertion failure for a local closure with an early `return` used through an `async` lambda

- **Component**: moonc v0.10.22+124d61d05 (optimizer used by `--release`)
- **Kind**: bug (internal compiler error). **Severity**: medium-high (release builds fail on every backend; the debug build is fine).
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05.

**Symptom.** `moon build --release` (and `moon test --release`) fail with:

```text
Oops, the compiler has encountered an unexpected situation.
This is a bug in the compiler.
...
Error: File "moonc.ml", line 422923, characters 16-22: Assertion failed
```

The trigger is a local, non-async closure that contains an early `return`,
called from a lambda that is used as an `async` function value.

**Reproduction.** [`docs/upstream-repros/release-local-closure-assert`](upstream-repros/release-local-closure-assert/main/main.mbt).
The whole program:

```moonbit
fn make() -> async (Int) -> Int {
  let f = fn(x : Int) -> Int {
    if x > 0 {
      return 403
    }
    204
  }
  x => f(x)
}

fn main {
  ignore(make())
  println("built and ran")
}
```

```sh
cd docs/upstream-repros/release-local-closure-assert
moon run main --target native                 # debug: fine
moon build --target native --release          # also: wasm, wasm-gc, js
```

Observed:

```text
$ moon run main --target native
built and ran
$ moon build --target native --release        # the same for wasm, wasm-gc and js
Error: File "moonc.ml", line 422923, characters 16-22: Assertion failed
moonc version: v0.10.22+124d61d05
(exit 255)
```

Each of these changes alone makes the release build succeed:

- pass the closure directly (`f` instead of `x => f(x)`);
- remove the early `return` (`if x > 0 { 403 } else { 204 }`, or a `match`);
- make the function type non-async (`(Int) -> Int`).

**Expected.** The release build compiles the program, as the debug build does.

**Our workaround.** In `McpServer::http_router` the local handler closures
were turned into private top-level functions (commit `479fb3e`, "fix(Mcp):
hoist HTTP DELETE/405/origin handlers to top-level functions"):
`Mcp/mcp_server_http.mbt:265-345`. We found the trigger by bisecting the
pre-fix file (`git show 479fb3e^:Mcp/mcp_server_http.mbt`), which fails with
`moon test --release --target native -p Mcp --build-only`.

**Status.** Reproduced on native, wasm, wasm-gc and js with the commands above.

---

<a id="u5"></a>
## U5. core/async/websocket: `Conn::ping` with a payload over 125 bytes aborts the process

- **Component**: `moonbitlang/core/async/websocket` (`Conn::ping`)
- **Kind**: bug. **Severity**: medium (a caller-controlled length aborts the process).
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**Symptom.** `ping(msg=...)` with 126 or more bytes aborts the process.

**Cause.** `guard! len <= 125` (`conn.mbt:805`). RFC 6455 section 5.5 does
limit control frames to 125 bytes, but a public API should report a violated
precondition as an error.

**Reproduction.** [`docs/upstream-repros/websocket-client/ping_too_big`](upstream-repros/websocket-client/ping_too_big/main.mbt)

```sh
cd docs/upstream-repros/websocket-client
moon run ping_too_big --target native
```

Observed (exit code 134):

```text
calling ping with a 126-byte payload
PanicError
    at @moonbitlang/core/async/websocket.Conn::ping (.../lib/core/async/websocket/conn.mbt:805)
    ...
```

**Expected.** `ping` raises an error (for example `ProtocolError` or
`Failure`). The same check also applies to `send_close`, which already uses
`fail("Close reason too long")` (`conn.mbt:289`).

**Our workaround.** We check the length before calling upstream:
`Net/websocket.mbt:78` and `Net/websocket.mbt:414-420`.

**Status.** Reproduced on native with the command above.

---

<a id="u6"></a>
## U6. core/async/websocket: `@websocket.connect` with a malformed URL aborts the process

- **Component**: `moonbitlang/core/async/websocket` (`Conn::connect`)
- **Kind**: bug. **Severity**: medium (a URL from configuration or user input aborts the process).
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**Symptom.** `@websocket.connect("127.0.0.1:1/")` (no `ws://`) aborts with
`invalid URL: missing protocol`. An unsupported scheme aborts the same way.

**Cause.** `abort(...)` at `client.mbt:111` and `client.mbt:117`.

**Reproduction.** [`docs/upstream-repros/websocket-client/bad_url`](upstream-repros/websocket-client/bad_url/main.mbt)

```sh
cd docs/upstream-repros/websocket-client
moon run bad_url --target native
```

Observed (exit code 134):

```text
`@websocket.Conn::connect()`: invalid URL: missing protocol
connecting to "127.0.0.1:1/"
PanicError
    at @moonbitlang/core/async/websocket.Conn::connect.inner (.../lib/core/async/websocket/client.mbt:111)
    ...
```

**Expected.** `connect` raises an error, for example `InvalidHandshake` or a
dedicated "invalid URL" error.

**Our workaround.** We validate and normalize the URL ourselves before calling
upstream: `Net/websocket.mbt:90-110` (`ws_normalize_url`) and
`Net/websocket.mbt:236`.

**Status.** Reproduced on native with the command above.

---

<a id="u7"></a>
## U7. moonbitlang/x json5: no nesting limit (stack overflow), and parse only

- **Component**: `moonbitlang/x/json5` 0.5.9
- **Kind**: bug (unbounded recursion) and limitation (no stringify). **Severity**: medium (untrusted input crashes the process).
- **Versions**: moonbitlang/x 0.5.9, moonc v0.10.22+124d61d05.

**Symptom.** `@json5.parse` recurses once per nesting level
(`parse_value2` and `parse_array` in `json5/parse.mbt`) and has no depth
limit. Deep input overflows the stack instead of raising `ParseError`. On
native the process dies with SIGSEGV (exit 139); on wasm and js it is a
`RangeError`. The package API is only `parse(String) -> Json raise ParseError`:
there is no stringify and no option to set a depth limit.

For comparison, `moonbitlang/core/json`'s `@json.parse` raises `Depth limit
exceeded, please increase the max_nesting_depth parameter` on the same inputs.

**Reproduction.** [`docs/upstream-repros/x-json5-deep-nesting`](upstream-repros/x-json5-deep-nesting/main/main.mbt)
(`core_json/` is the comparison program). The input is `depth` times `[`
followed by `depth` times `]`.

```sh
cd docs/upstream-repros/x-json5-deep-nesting
moon run main --target native -- 10000;  echo "exit=$?"
moon run main --target native -- 100000; echo "exit=$?"
moon run main --target wasm -- 10000
moon run main --target js -- 10000
moon run core_json --target native
```

Observed:

```text
json5 depth 10000: ok
exit=0
exit=139                                   # native, depth 100000: SIGSEGV, no output
Error: RangeError: Maximum call stack size exceeded    # wasm, depth 10000
RangeError: Maximum call stack size exceeded           # js, depth 10000
core json depth 1000: ok
core json depth 10000: raised Depth limit exceeded, please increase the max_nesting_depth parameter
core json depth 100000: raised Depth limit exceeded, please increase the max_nesting_depth parameter
core json depth 1000000: raised Depth limit exceeded, please increase the max_nesting_depth parameter
```

**Expected.** `parse` stops at a configurable nesting depth and raises
`ParseError`, like `@json.parse`. A matching `stringify` would make the
package usable for round trips.

The other packages in moonbitlang/x 0.5.9 (`bcrypt`, `codec/base64`,
`crypto`, `decimal`, `encoding`, `fs`, `jwt`, `num`, `path`,
`rational`, `stack`, `sys`, `time`, `unicode`, `uuid`) have no
recursive-descent parser of nested documents (`jwt` parses JSON through
`core/json`, which has a depth limit), so we did not test them for this.

**Our workaround.** We do not use `x/json5`. `Encoding` has its own JSON5
parser with a `max_depth` parameter: `Encoding/ini_jsonc_json5.mbt:1093-1095`.

**Status.** Reproduced on native, wasm and js with the commands above.

---

<a id="u8"></a>
## U8. core/async/websocket: `Conn::ping` registers its PONG waiter after writing the PING (suspected race, not reproduced)

- **Component**: `moonbitlang/core/async/websocket` (`Conn::ping`)
- **Kind**: suspected bug. **Severity**: medium if it happens (`ping()` waits forever). **Status: not reproduced.**
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**What the code does.** `Conn::ping` (`conn.mbt:799-834`) writes the PING
frame under the write lock first, and only afterwards checks for a duplicate
and stores its coroutine in `self.pings`. `handle_pong` (`conn.mbt:415-431`)
drops a PONG that has no waiter in `self.pings`. A successful socket write
ends with `@coroutine.pause_nocancel()` (`io_unix.mbt:139-144`), so other
tasks can run between "the PING is on the wire" and "the waiter is
registered". If the reader task handles the PONG in that window, the PONG is
dropped and `ping()` never returns.

**Why we could not reproduce it.** The scheduler is FIFO and polls for I/O
only between rounds (`event_loop.mbt:371-390`, `scheduler.mbt:50-66`). The
paused `ping` task is queued before any reader that the next poll wakes, so
in our single-process tests it always registers first. We ran 2000
ping/PONG rounds on loopback (native and wasm) with no lost PONG. A variant
with heavy traffic in both directions did stall every later `ping()`, but
the stall did not depend on the PONG ordering, and we did not diagnose it, so
we do not claim it is this race. The window seems reachable with a peer in
another process and a reader that is already runnable with buffered data, but
we have not shown it. We kept no repro project for this entry.

**Suggested change.** Register the waiter (and do the duplicate check) before
writing the PING, and remove it if the write fails. Our own engine does this:
`Net/websocket_engine.mbt:530-536`.

**Our workaround.** Keepalive does not wait for a specific PONG: it sends a
ping each interval, and if no ping has completed by the next interval, the
connection is treated as dead and closed: `Net/websocket.mbt:257-303`.

---

<a id="u9"></a>
## U9. core/async: spawning into a terminated `TaskGroup` aborts, and liveness cannot be queried

- **Component**: `moonbitlang/core/async` (`TaskGroup::spawn`, `spawn_bg`, `spawn_loop`)
- **Kind**: by-design (documented) + limitation. **Severity**: low.
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**Symptom.** Calling `spawn_bg` on a `TaskGroup` after its
`with_task_group` has returned aborts with `trying to spawn from a terminated
task group` (`task_group.mbt:56-58`). The doc comment on `spawn_bg` says so,
so the abort is by design. The limitation is that `TaskGroup` has no public
way to ask whether it can still accept tasks, and no spawn variant that
returns an error. A long-lived object that was given a group (a pool or a
cache that creates items in the background) cannot tell whether the group is
still alive.

**Reproduction.** [`docs/upstream-repros/taskgroup-spawn-after-exit-aborts`](upstream-repros/taskgroup-spawn-after-exit-aborts/main/main.mbt)

```sh
cd docs/upstream-repros/taskgroup-spawn-after-exit-aborts
moon run main --target native
```

Observed (exit code 134):

```text
trying to spawn from a terminated task group
with_task_group returned; spawning into the saved group
PanicError
    at @moonbitlang/core/async.TaskGroup::spawn_coroutine (.../lib/core/async/task_group.mbt:57)
    ...
```

**Requested.** A query such as `TaskGroup::is_terminated()`, or a
`try_spawn` that returns an error, so that callers do not have to track
liveness themselves.

**Our workaround.** `AsyncPool` parks a `no_wait` sentinel task in the group
and clears an `alive` flag when the group cancels it on termination:
`State/pool_cache.mbt:219-234`.

**Status.** Reproduced on native with the command above.

---

<a id="u10"></a>
## U10. core/env: `@env.rand` always returns `None` on wasm-gc

- **Component**: `moonbitlang/core/env`
- **Kind**: limitation. **Severity**: low.
- **Versions**: moon 0.1.20261119, moonc v0.10.22+124d61d05, bundled core.

**Symptom.** `@env.rand(n)` returns `None` on wasm-gc, so there is no secure
random source on that target. It uses the OS on native, WASI `random_get` on
wasm, and `crypto.getRandomValues` on js. On wasm-gc `rand_internal` always
returns `false` (`core/env/env_wasm.mbt:202-205`).

Related: `core/async` is not implemented on wasm-gc either
(`core/async/internal/event_loop/unimplemented.mbt`: `sleep` and `Timer::new`
abort with "unimplemented on WASM backend"). We read this in the source but did
not run it.

**Reproduction.** [`docs/upstream-repros/env-rand-wasm-gc`](upstream-repros/env-rand-wasm-gc/main/main.mbt)

```sh
cd docs/upstream-repros/env-rand-wasm-gc
for t in native wasm wasm-gc js; do moon run main --target $t; done
```

Observed:

```text
rand(16) = Some(16 bytes)    # native
rand(16) = Some(16 bytes)    # wasm
rand(16) = None              # wasm-gc
rand(16) = Some(16 bytes)    # js
```

**Requested.** A host import for entropy on wasm-gc (for example through the
same JS host interface that `moonrun` and browsers provide), or a documented
statement that wasm-gc has no entropy source.

**Our workaround.** `SecureRandom::system` returns `Unsupported` when
`@env.rand` returns `None`: `Crypto/secure_random.mbt:160-179`. Our
supported targets are native, wasm and js, so wasm-gc is not affected in
practice.

**Status.** Reproduced with the command above.

---

<a id="u11"></a>
## U11. moon: `moon test -f <file>.mbt` runs 0 tests and exits 0

- **Component**: moon 0.1.20261119 (`moon test`)
- **Kind**: usage error on our side, with a UX issue upstream. **Severity**: low.

**Symptom.** `moon test -p Crypto -f crypto_rfc_vectors_test.mbt` printed
`Total tests: 0, passed: 0, failed: 0.` and exited 0. In this moon version,
`-f/--filter` is a glob over **test names**; files are selected by passing
the path (`moon test Crypto/crypto_rfc_vectors_test.mbt`). So the command was
a usage error. However:

- a filter that matches no test still exits 0, so a CI step can silently run
  nothing;
- the help text for `-i/--index` still says "Only valid when a single file is
  selected", but no option selects a file any more; only a path does. Older
  guides use `-f` for a file, which makes the mistake easy.

**Reproduction.** [`docs/upstream-repros/moon-test-filter`](upstream-repros/moon-test-filter/)

```sh
cd docs/upstream-repros/moon-test-filter
moon test -p lib -f a_test.mbt;        echo "exit=$?"
moon test lib/a_test.mbt;              echo "exit=$?"
moon test -p lib -f "add *";           echo "exit=$?"
moon test -p lib -f "nothing matches"; echo "exit=$?"
```

Observed:

```text
Total tests: 0, passed: 0, failed: 0.
exit=0
Total tests: 2, passed: 2, failed: 0.
exit=0
Total tests: 3, passed: 3, failed: 0.
exit=0
Total tests: 0, passed: 0, failed: 0.
exit=0
```

**Requested.** Warn, or exit non-zero, when `--filter` matches no test (or
when its value looks like a file name, for example ending in `.mbt`).

**Our workaround.** None needed: use the path form.

**Status.** Reproduced with the commands above.

---

## Checked and not upstream issues

- **`protect_from_cancel` / `is_being_cancelled` in `Rpc/rpc_server.mbt` and
  `Resilience/request_resolver.mbt`.** These are our own cancellation hygiene:
  teardown that must finish under cancellation, and checks after our own
  `Bool`-returning sleep wrappers (`clock.sleep_ms`). Upstream cancellation
  unwinds correctly: code after a cancelled `@async.sleep` does not run (we
  checked this with a scratch program and `with_timeout_opt`). One doc nit:
  `core/async/timer.mbt` says `sleep` "will return early with an error" when
  cancelled, but its signature is `noraise`. Cancellation unwinds the task
  without a catchable error.
- **Use after close.** `Tcp::read`/`Tcp::write` after `Tcp::close()` raise an
  error; they do not abort. (Only pending calls are affected, see U1.)
- **`max_concurrent_tests` / flaky-test upstream issues.** No occurrence in
  this repository, and no flaky behaviour that we could attribute to upstream.
- **Release builds of this repository.** On the current tree (after the U4
  workaround), `moon test --target native --release` passes (2368 tests), and
  `moon test --release --build-only` for wasm and js and `moon build --release`
  for native, wasm and js all succeed. U4 is the only release-mode compiler
  problem we found, in the commit history (`git log`) or in the development
  logs.