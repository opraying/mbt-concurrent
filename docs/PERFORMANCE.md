# Performance

Load measurements of the HTTP server, the reference service
(`examples/todo`) and the Rpc socket transport, with the bottleneck found
and what was done about it. The benchmark is manual (not part of CI):

```
./scripts/bench-http.sh                 # 10 s per scenario
DURATION=3 AB=1 ./scripts/bench-http.sh # shorter, plus an ab -k cross-check
```

## Setup

| | |
|---|---|
| machine | Apple M1 Max, 10 cores (8P + 2E), 32 GiB, macOS 27.2 (arm64) |
| toolchain | moon 0.1.20261119, MoonBit v0.10.22, `--release` native builds |
| load | shared machine: load average 30 to 53 from other jobs during the runs, so treat numbers as lower bounds with roughly ±15 % run-to-run noise |
| network | loopback (`127.0.0.1`); client and server on the same machine |

The load generator is `examples/loadgen`, written with the SDK. It is a
closed loop: N workers (= connections) each send a request, wait for the
whole response, record the latency with a microsecond monotonic clock
(`@bench.monotonic_clock_start`) and send the next one, for a duration or a
request budget. The default mode (`--mode pooled`) shares one
`HttpClient::live` with a keep-alive `HttpClientPool` capped at N connections
per origin. `--mode keepalive` gives each worker a hand-written persistent
connection (`examples/loadgen/transport.mbt`, an `HttpClient::make` over one
core `@http.ClientConnection`), kept as a baseline; `--mode fresh` uses
`HttpClient::live` without a pool (one connection per request). Latencies
include the client's own work. Server and client are each one event loop
(one core).

Scenarios:

- (a) `loadgen serve-plain`: `HttpServer::live` with a router answering
  `GET /` with `ok` (no middleware);
- (b) the todo service binary as in production: JSON access log per request
  (to a file), metrics + tracing middleware, file-system `KeyValueStore`;
  `GET /todos/1` reads one file, `POST /todos` allocates an id and writes a
  file;
- (c) `loadgen serve-rpc`: `RpcServer` over `SocketServer`, ndjson framing,
  one unary call (`Increment`); one `RpcClient` per connection.

## Results

`DURATION=10 ./scripts/bench-http.sh` (2026-12-03, after the connection pool;
the machine was shared with other jobs, see the noise note above):

| scenario | conns | requests | errors | req/s | mean ms | p50 ms | p90 ms | p99 ms | max ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| (a) plain GET / pooled HttpClient::live | 1 | 51622 | 0 | 5162 | 0.19 | 0.18 | 0.23 | 0.31 | 11.95 |
| (a) plain GET / pooled HttpClient::live | 16 | 310429 | 0 | 31042 | 0.52 | 0.43 | 0.64 | 2.17 | 37.05 |
| (a) plain GET / pooled HttpClient::live | 64 | 347041 | 0 | 34700 | 1.84 | 1.72 | 2.03 | 4.39 | 57.81 |
| (a) plain GET / hand-written keep-alive | 16 | 420543 | 0 | 42053 | 0.38 | 0.37 | 0.46 | 0.60 | 21.60 |
| (a) plain GET / new conn per request | 16 | 5000 | 0 | 23080 | 0.69 | 0.66 | 0.87 | 0.97 | 1.06 |
| (b) todo GET /todos/1 | 1 | 33811 | 0 | 3381 | 0.30 | 0.28 | 0.35 | 0.46 | 7.39 |
| (b) todo GET /todos/1 | 16 | 153969 | 0 | 15395 | 1.04 | 1.02 | 1.20 | 1.39 | 10.75 |
| (b) todo GET /todos/1 | 64 | 155821 | 0 | 15578 | 4.11 | 3.86 | 4.53 | 7.62 | 201.92 |
| (b) todo POST /todos (file KV) | 1 | 6557 | 0 | 656 | 1.53 | 1.44 | 1.86 | 2.56 | 18.84 |
| (b) todo POST /todos (file KV) | 16 | 11826 | 0 | 1181 | 13.54 | 12.29 | 16.19 | 37.25 | 111.10 |
| (c) rpc Increment (socket, ndjson) | 1 | 91720 | 0 | 9172 | 0.11 | 0.10 | 0.14 | 0.19 | 7.26 |
| (c) rpc Increment (socket, ndjson) | 16 | 581383 | 0 | 58137 | 0.28 | 0.27 | 0.36 | 0.49 | 4.47 |
| (c) rpc Increment (socket, ndjson) | 64 | 565396 | 0 | 56537 | 1.13 | 1.13 | 1.39 | 1.63 | 11.56 |

The first run (same day, before the pool, hand-written keep-alive client
for every keep-alive row):

| scenario | conns | requests | errors | req/s | mean ms | p50 ms | p90 ms | p99 ms | max ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| (a) plain GET / keep-alive | 1 | 62744 | 0 | 6274 | 0.16 | 0.12 | 0.19 | 0.73 | 16.65 |
| (a) plain GET / keep-alive | 16 | 482975 | 0 | 48296 | 0.33 | 0.32 | 0.40 | 0.48 | 10.91 |
| (a) plain GET / keep-alive | 64 | 459643 | 0 | 45959 | 1.39 | 1.40 | 1.59 | 2.44 | 20.12 |
| (a) plain GET / new conn per request | 16 | 5000 | 0 | 22232 | 0.72 | 0.68 | 0.88 | 1.04 | 1.24 |
| (b) todo GET /todos/1 | 1 | 41124 | 0 | 4112 | 0.24 | 0.20 | 0.28 | 0.76 | 71.23 |
| (b) todo GET /todos/1 | 16 | 161050 | 0 | 16104 | 0.99 | 0.92 | 1.23 | 2.05 | 17.55 |
| (b) todo GET /todos/1 | 64 | 166788 | 0 | 16675 | 3.84 | 3.68 | 4.24 | 7.83 | 42.93 |
| (b) todo POST /todos (file KV) | 1 | 7047 | 0 | 705 | 1.42 | 1.31 | 1.78 | 2.65 | 25.25 |
| (b) todo POST /todos (file KV) | 16 | 13440 | 0 | 1342 | 11.91 | 11.49 | 14.24 | 20.10 | 50.22 |
| (c) rpc Increment (socket, ndjson) | 1 | 99693 | 0 | 9969 | 0.10 | 0.09 | 0.12 | 0.18 | 11.11 |
| (c) rpc Increment (socket, ndjson) | 16 | 582200 | 0 | 58219 | 0.27 | 0.26 | 0.36 | 0.48 | 12.13 |
| (c) rpc Increment (socket, ndjson) | 64 | 529953 | 0 | 52991 | 1.21 | 1.19 | 1.45 | 2.77 | 9.28 |

Reading the tables:

- One event loop saturates at about 42 to 48k req/s for a trivial HTTP
  handler with the minimal hand-written client and about 53 to 58k calls/s
  for unary RPC. Past 16 connections, more connections add latency, not
  throughput (closed loop: Little's law).
- The single-connection rows are latency-bound (one request in flight):
  0.12 to 0.18 ms p50 for HTTP, 0.09 to 0.10 ms for RPC, round trip
  included.
- The todo GET costs about 3x the plain handler: a file read through the
  async file-system thread pool (`open`, `fstat`, `pread`, `close`), one JSON
  access-log line, metrics, a tracing span and schema encoding per request.
  With the server as the bottleneck, the pooled client and the hand-written
  one give the same throughput (15.4k vs 16.1k req/s at 16 connections,
  within run-to-run noise).
- "new conn per request" is `HttpClient::live()` without a pool. It runs at
  half the keep-alive throughput, and sustained it exhausts ephemeral ports:
  a 3 s run at 16 connections (≈18k connections) failed 2419 requests once
  macOS's 16k-port range filled with `TIME_WAIT` sockets. The table row
  therefore uses a 5000-request budget. The pooled rows run 10 s (310k and
  347k requests) on at most 16 / 64 connections with no errors.

## Cross-check with ab

ApacheBench (2.3, HTTP/1.0 keep-alive) against scenario (a), 16 connections:

| tool | req/s | mean ms | p50 | p99 |
|---|---:|---:|---:|---:|
| `ab -k -c 16 -t 10` | 35511 | 0.45 | 0 ms | 2 ms |
| `ab -k -c 16 -n 200000` | 39216 | 0.41 | 0 ms | 1 ms |
| loadgen, keep-alive, 16 conns (above) | 48296 | 0.33 | 0.32 ms | 0.48 ms |

Same order of magnitude; ab is itself single-threaded and slower per request
than the MoonBit client, so it saturates first. (ab reports whole
milliseconds.)

The cross-check found a server bug first: **ab hung** against the live server.
An HTTP/1.0 request without `Connection: keep-alive` got a response without
`Connection: close` and the connection stayed open, so HTTP/1.0 clients that
read to EOF waited for the idle timeout; with `-k`, ab never saw the
keep-alive confirmed. Fixed in `Http/live_server.mbt` (commit
`fix(Http): honour HTTP/1.0 connection semantics`): HTTP/1.0 connections now
close after the response unless keep-alive was requested, and keep-alive is
confirmed with `Connection: keep-alive`. Regression test:
`examples/loadgen/loadgen_live_test.mbt`.

## Bottleneck: concurrent writers of one key in the file-system store

The worst row in the first run was `POST /todos` at 16 connections:

| build | req/s | p50 ms | p90 ms | p99 ms | max ms |
|---|---:|---:|---:|---:|---:|
| before, run 1 | 733 | 3.02 | 69.93 | 201.14 | 729.51 |
| before, run 2 | 648 | 2.89 | 72.24 | 251.23 | 824.49 |
| after, run 1 | 1458 | 10.63 | 12.65 | 16.70 | 36.15 |
| after, run 2 | 1298 | 11.67 | 15.36 | 21.89 | 26.95 |

(A/B with both binaries built from the same tree, alternating runs of 5 s,
fresh data directory each.)

Evidence. Throughput at 16 connections was the same as at 1 connection
(≈700 req/s), with a bimodal latency (p50 3 ms, p99 200 ms, max 0.7 s): work
was serialised and some requests waited much longer than others. `sample` of
the server during the run (4 s at 1 kHz) showed the
main thread idle in `kevent`/`moonbit_rt_event_bus_wait` for 471 of 704
samples (67 %), with the remaining time in file syscalls (`openat`, `pwrite`,
`rename`, `unlink`): the server was waiting, not computing.

Cause. Every create allocates its id with `modify_atomic` on one key,
`meta.next_id`. The file-system `KeyValueStore` guards a key with a lock file
created with `O_CREAT|O_EXCL`; a writer that finds the lock taken sleeps with
exponential backoff (1, 2, 4, 8, then 16 to 31 ms) and polls again
(`kv_lock_acquire` in `Platform/kv_file_system.mbt`). With 16 writers of one
key there is no queue: a writer whose backoff has grown keeps losing to
newcomers polling at 1 ms, so a few requests wait hundreds of milliseconds,
and the polling itself adds file-system round trips.

Fix, first in the example (a FIFO `@async.Mutex` around `TodoStore::next_id`),
now in the store itself (`Platform/kv_file_system.mbt`), so every user gets
it and the example no longer needs its own mutex:

- writers of one key in one process queue on an in-process per-key FIFO
  mutex before the lock file, so only other processes ever poll it;
- `modify_atomic` runs as one locked read-modify-write
  (`KeyValueStore::custom(modify_atomic=...)`) instead of a compare-and-set
  retry loop, whose lost races also backed off and starved.

The lock-file protocol between processes is unchanged.

`MBT_KV_BENCH=1 moon test Platform/kv_hot_key_bench_live_test.mbt --target
native --release` (800 `modify_atomic` of one key, N fibers, one process):

| fibers | before ops/s | before p99 ms | before max ms | after ops/s | after p99 ms | after max ms |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 1275 | 2 | 13 | 1975 | 1 | 1 |
| 4 | 1212 | 74 | 141 | 2105 | 4 | 6 |
| 16 | 1010 | 186 | 517 | 2162 | 10 | 11 |
| 64 | 709 | 726 | 997 | 2115 | 33 | 34 |

`DURATION=3 ./scripts/bench-http.sh`, `POST /todos` with the example's mutex
removed (a loaded machine, so compare rows only with each other):

| build | conns | req/s | p50 ms | p99 ms | max ms |
|---|---:|---:|---:|---:|---:|
| store before | 16 | 280 | 27.66 | 538.88 | 774.08 |
| store after | 16 | 1500 | 10.35 | 19.73 | 38.52 |

## Connection pool for HttpClient::live

Before: `HttpClient::live` opened and closed one TCP connection per request
(23k req/s at 16 connections, and ephemeral-port exhaustion after about 16k
requests on macOS). After: `HttpClient::live(pool=...)` (and
`HttpClient::layer_live()`, which pools by default) reuses keep-alive
connections per origin.

| client, plain GET /, 16 connections | req/s | p50 ms | p99 ms | sustained |
|---|---:|---:|---:|---|
| `HttpClient::live()`, no pool (before) | 23080 | 0.66 | 0.97 | fails after ≈16k requests (ports) |
| `HttpClient::live(pool=...)` (after) | 31042 | 0.43 | 2.17 | 310k requests in 10 s, 16 connections |
| hand-written keep-alive baseline | 42053 | 0.37 | 0.60 | one connection per worker |

At 64 connections the pooled client does 34.7k req/s. The remaining gap to
the hand-written baseline is the price of a general client in a closed loop
on loopback, where the client's own CPU is the limit (one event loop drives
all 16 workers). An A/B with 4 s runs, alternating:

| build | pooled req/s | baseline req/s |
|---|---:|---:|
| idle-connection probe disabled | 38841, 38025 | 44193, 44759 |
| idle-connection probe enabled (shipped) | 31957, 36722 | 42330, 46531 |

About 10 % is the idle probe: before a pooled connection is reused, a
non-blocking read (`peek` under a 0 ms timeout, which costs a task group and
a timer) checks that the server has not closed it or written to it. It is
what lets a non-idempotent request (POST) avoid a connection the server
closed while it was idle, so it stays on. The rest (≈13 %) is the general
client path: URL parsing, header conversion, the pool bookkeeping and the
byte tunnel under the HTTP connection that the probe reads. On a real
network the round trip dominates both.

## Other observations

- RPC at 64 connections is about 10 % below 16 connections with a fatter
  tail; an earlier 2 s run on a busier machine showed 18k calls/s at 64, so
  this row is the most sensitive to machine load.
- `ab` without `-k` (a new connection per request, HTTP/1.0) reaches about
  26k req/s against scenario (a).