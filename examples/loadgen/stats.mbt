/// - **Overlay**: benchmark-driver — closed-loop load driver: N workers, a request budget or a deadline, microsecond latency percentiles.

///|
/// When a load run stops.
#derive(Eq)
pub(all) enum LoadLimit {
  /// Stop after this many operations in total (across all workers).
  Requests(Int32)
  /// Stop issuing new operations after this many milliseconds.
  DurationMs(Int32)
}

///|
/// Summary of one load run. Latencies are in microseconds and cover the
/// successful and the failed operations alike.
pub struct LoadReport {
  name : String
  concurrency : Int32
  requests : Int32
  errors : Int32
  elapsed_s : Double
  throughput : Double
  mean_us : Double
  p50_us : Double
  p90_us : Double
  p99_us : Double
  max_us : Double
}

///|
/// Nearest-rank percentile `p` (0 < p <= 100) of `sorted` (ascending);
/// `0` for no samples.
pub fn percentile(sorted : ArrayView[Double], p : Double) -> Double {
  let n = sorted.length()
  if n == 0 {
    return 0.0
  }
  let rank = (p / 100.0 * n.to_double()).ceil().to_int()
  let idx = if rank < 1 { 0 } else if rank > n { n - 1 } else { rank - 1 }
  sorted[idx]
}

///|
/// Summarise raw samples (microseconds) of a run that took `elapsed_s`.
pub fn LoadReport::from_samples(
  name : String,
  concurrency : Int32,
  samples : ArrayView[Double],
  errors : Int32,
  elapsed_s : Double,
) -> LoadReport {
  let sorted = samples.to_owned()
  sorted.sort()
  let n = sorted.length()
  let mut sum = 0.0
  for s in sorted {
    sum = sum + s
  }
  {
    name,
    concurrency,
    requests: n,
    errors,
    elapsed_s,
    throughput: if elapsed_s > 0.0 {
      n.to_double() / elapsed_s
    } else {
      0.0
    },
    mean_us: if n > 0 {
      sum / n.to_double()
    } else {
      0.0
    },
    p50_us: percentile(sorted[:], 50.0),
    p90_us: percentile(sorted[:], 90.0),
    p99_us: percentile(sorted[:], 99.0),
    max_us: if n > 0 {
      sorted[n - 1]
    } else {
      0.0
    },
  }
}

///|
fn fmt_fixed(x : Double, digits : Int32) -> String {
  let mut scale = 1.0
  for _ in 0..<digits {
    scale = scale * 10.0
  }
  let r = (x * scale).round() / scale
  let s = r.to_string()
  match s.find(".") {
    None => if digits > 0 { s + "." + "0".repeat(digits) } else { s }
    Some(i) => {
      let frac = s.length() - i - 1
      if frac >= digits {
        s
      } else {
        s + "0".repeat(digits - frac)
      }
    }
  }
}

///|
fn fmt_ms(us : Double) -> String {
  fmt_fixed(us / 1000.0, 2)
}

///|
/// Markdown table header matching `LoadReport::to_markdown_row`.
pub fn LoadReport::markdown_header() -> String {
  "| scenario | conns | requests | errors | req/s | mean ms | p50 ms | p90 ms | p99 ms | max ms |\n" +
  "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
}

///|
/// One Markdown table row (latencies in milliseconds).
pub fn LoadReport::to_markdown_row(self : LoadReport) -> String {
  "| \{self.name} | \{self.concurrency} | \{self.requests} | \{self.errors} | \{fmt_fixed(self.throughput, 0)} | \{fmt_ms(self.mean_us)} | \{fmt_ms(self.p50_us)} | \{fmt_ms(self.p90_us)} | \{fmt_ms(self.p99_us)} | \{fmt_ms(self.max_us)} |"
}

///|
/// Human-readable multi-line summary.
pub fn LoadReport::to_text(self : LoadReport) -> String {
  let lines = [
    "scenario:    \{self.name}",
    "connections: \{self.concurrency}",
    "requests:    \{self.requests} (\{self.errors} errors) in \{fmt_fixed(self.elapsed_s, 2)} s",
    "throughput:  \{fmt_fixed(self.throughput, 0)} req/s",
    "latency ms:  mean \{fmt_ms(self.mean_us)}  p50 \{fmt_ms(self.p50_us)}  p90 \{fmt_ms(self.p90_us)}  p99 \{fmt_ms(self.p99_us)}  max \{fmt_ms(self.max_us)}",
  ]
  lines.join("\n")
}

///|
/// Machine-readable summary.
pub fn LoadReport::to_json(self : LoadReport) -> Json {
  {
    "scenario": Json::string(self.name),
    "connections": Json::number(self.concurrency.to_double()),
    "requests": Json::number(self.requests.to_double()),
    "errors": Json::number(self.errors.to_double()),
    "elapsed_s": Json::number(self.elapsed_s),
    "throughput": Json::number(self.throughput),
    "mean_us": Json::number(self.mean_us),
    "p50_us": Json::number(self.p50_us),
    "p90_us": Json::number(self.p90_us),
    "p99_us": Json::number(self.p99_us),
    "max_us": Json::number(self.max_us),
  }
}

///|
/// Closed-loop load: `concurrency` workers each run `op(worker)` back to
/// back until `limit` is reached. `op` returns whether the operation
/// succeeded; a raised error counts as a failure. Each worker owns its state
/// (e.g. one keep-alive connection), so `op` is never run concurrently with
/// the same worker index. `setup(worker)` runs once per worker before the
/// clock starts (e.g. to connect).
pub async fn run_load(
  name : String,
  concurrency : Int32,
  limit : LoadLimit,
  op : async (Int32) -> Bool,
  setup? : async (Int32) -> Unit,
) -> LoadReport {
  let workers = if concurrency < 1 { 1 } else { concurrency }
  if setup is Some(f) {
    for w in 0..<workers {
      f(w)
    }
  }
  let samples : Array[Double] = []
  let mut errors = 0
  let mut issued = 0
  let start = @bench.monotonic_clock_start()
  let deadline_us = match limit {
    DurationMs(ms) => Some(ms.to_double() * 1000.0)
    Requests(_) => None
  }
  let may_start = () => {
    match limit {
      Requests(total) =>
        if issued < total {
          issued = issued + 1
          true
        } else {
          false
        }
      DurationMs(_) => @bench.monotonic_clock_end(start) < deadline_us.unwrap()
    }
  }
  @async.with_task_group(group => {
    for w in 0..<workers {
      group.spawn_bg(() => {
        while may_start() {
          let t0 = @bench.monotonic_clock_start()
          let ok = op(w) catch { _ => false }
          samples.push(@bench.monotonic_clock_end(t0))
          if !ok {
            errors = errors + 1
          }
        }
      })
    }
  })
  let elapsed_s = @bench.monotonic_clock_end(start) / 1_000_000.0
  LoadReport::from_samples(name, workers, samples[:], errors, elapsed_s)
}
