///|
async fn main {
  // 1. Concurrent: Duration + deterministic TestClock + Schedule algebra
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let base_dur = @Concurrent.Duration::millis(10L)
  let sched = @Concurrent.Schedule::exponential(
    base_dur.to_millis().unwrap_or(10L),
    2.0,
    50L,
  ).intersect(@Concurrent.Schedule::recurs(3))
  let d0 = sched.delay_for(0).unwrap_or(-1L)
  let d2 = sched.delay_for(2).unwrap_or(-1L)
  let _ = tc.schedule_after(d0, () => ())
  let fired = tc.adjust(20L)
  println("schedule: d0=\{d0} d2=\{d2} fired=\{fired}")

  // 2. Async: AsyncScope with child fork (LIFO) + bounded for_each_concurrent
  let log : Array[String] = []
  let (scope_out, _) : (
    @Concurrent.Outcome[Unit, String],
    @Concurrent.Cause[String],
  ) = @Async.with_async_scope(Sequential, 200, scope => {
    ignore(
      scope.add_finalizer("outer", _e => {
        log.push("outer")
        Ok(())
      }),
    )
    if scope.fork() is Ok(child) {
      ignore(
        child.add_finalizer("child", _e => {
          log.push("child")
          Ok(())
        }),
      )
    }
    @Concurrent.Outcome::Success(())
  })
  let joined = log.iter().join(",")
  println("scope: ok=\{scope_out.is_success()} order=[\{joined}]")

  // 3. Stm + Async: Suspending TxQueue + TxHashMap + PubSub + FiberMap
  let q : @Stm.TxQueue[Int32] = @Stm.TxQueue::new(2)
  let ledger : @Stm.TxHashMap[String, Int32] = @Stm.TxHashMap::new()
  let bus : @Async.PubSub[Int32] = @Async.PubSub::new()
  let sub = bus.subscribe()
  let fmap : @Async.FiberMap[String, Unit, String] = @Async.FiberMap::new()
  let sum : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    let _ = fmap.run(group, "consumer", () => {
      for _ in 0..<3 {
        if @Async.atomically(tx => {
            let v = q.take(tx).unwrap_or(0)
            let prev = ledger.get(tx, "sum").unwrap_or(0)
            ledger.set(tx, "sum", prev + v)
            v
          })
          is Success(v) {
          sum.val = sum.val + v
          ignore(bus.publish(v))
        }
      }
      @Concurrent.Outcome::Success(())
    })
    group.spawn_bg(() => {
      for x in [10, 20, 12] {
        @async.sleep(5)
        ignore(@Async.atomically(tx => q.offer(tx, x)))
      }
    })
    let mut echoed = 0
    for _ in 0..<3 {
      if sub.recv() is Some(v) {
        echoed = echoed + v
      }
    }
    assert_eq(echoed, 42)
    ignore(fmap.await_empty())
  })
  sub.unsubscribe()
  bus.close()

  // 4. Layer + Observe + State + Resilience + Schedule + Stream
  let reg_tag : @Layer.ServiceTag[@Observe.MetricRegistry] = @Layer.ServiceTag::new(
    "WorkbenchMetrics",
  )
  let reg_layer : @Layer.Layer[String] = @Layer.Layer::sync(reg_tag, () => {
    @Observe.MetricRegistry::new()
  })
  let (pipe_out, _) = @Layer.with_layer(reg_layer, ctx => {
    let reg = ctx.get(reg_tag).unwrap()
    let items_counter = reg.counter("workbench_items_total")
    let tracer = @Observe.Tracer::new(clock=tc.as_clock())
    tracer.with_span_async("workbench.pipeline", _span => {
      let cache : @State.Cache[Int32, Int32, String] = @State.Cache::new(
        capacity=16,
        lookup=k => @Concurrent.Outcome::Success(k * 10),
      )
      let breaker = @Resilience.CircuitBreaker::new(
        max_failures=3,
        reset_timeout_ms=100L,
        clock=tc.as_clock(),
      )
      let attempts : Ref[Int32] = { val: 0, }
      let _ = @Schedule.retry(
        @Schedule.StepSchedule::recurs(2),
        () => {
          attempts.val = attempts.val + 1
          if attempts.val < 2 {
            @Concurrent.Outcome::Failure("warmup")
          } else {
            @Concurrent.Outcome::Success(())
          }
        },
        now_ms=() => tc.now_ms(),
        sleep_ms=ms => {
          ignore(tc.adjust(ms))
          true
        },
      )
      let batches_out : @Concurrent.Outcome[Array[Array[Int32]], String] = @Stream.Stream::range(
          1, 5,
        )
        .map_async(
          x => {
            match breaker.protect_async(() => cache.get(x)) {
              @Concurrent.Outcome::Success(v) => {
                items_counter.inc()
                @Concurrent.Outcome::Success(v)
              }
              _ => @Concurrent.Outcome::Failure("breaker")
            }
          },
          max_concurrency=2,
        )
        .grouped(2)
        .run_collect()
      match batches_out {
        @Concurrent.Outcome::Success(bs) => {
          let prom = reg.to_prometheus_text()
          assert_true(prom.contains("workbench_items_total 4"))
          @Concurrent.Outcome::Success(bs.length())
        }
        other => @Concurrent.Outcome::Failure("stream failed: \{other}")
      }
    })
  })
  let batch_count = match pipe_out {
    @Concurrent.Outcome::Success(n) => n
    _ => -1
  }

  // 5. v0.3.0 Showcase: Data::HashRing + Config::Redacted + Persistence::KeyValueStore + Task |> Schedule
  let ring : @Data.HashRing[String] = @Data.HashRing::make(replicas=16)
  ring.add("shard-1", label="shard-1")
  ring.add("shard-2", label="shard-2")
  assert_true(ring.get("user:42") is Some(_))

  let provider = @Config.ConfigProvider::from_entries(
    [("API_KEY", "sk-secret"), ("MAX_BYTES", "2MiB")][:],
  )
  let cfg = @Config.Config::redacted("API_KEY").zip(
    @Config.Config::byte_size("MAX_BYTES"),
  )
  match cfg.load(provider) {
    Ok((secret, sz)) => {
      assert_eq(secret.to_string(), "<redacted>")
      assert_eq(sz.to_bytes(), 2L * 1024L * 1024L)
    }
    Err(e) => abort("config failed: \{e}")
  }

  let kv = @Persistence.KeyValueStore::memory()
  assert_eq(kv.set("wb:status", "ready"), @Concurrent.Outcome::Success(()))
  let task_out = @Async.Task::make(() => {
      @Concurrent.Exit::from_outcome(kv.get("wb:status"))
    })
    |> @Schedule.retry_task(@Schedule.StepSchedule::recurs(1))
  assert_eq(task_out.run(), @Concurrent.Exit::ExitSuccess(Some("ready")))

  // 6. Testing + Bulkhead showcase
  assert_true(
    @Testing.check(@Testing.Gen::int_between(0, 100), x => x == x, runs=20).is_passed(),
  )
  let bh = @Resilience.Bulkhead::make(max_concurrent=2, max_queue=2)
  let bh_out : @Concurrent.Outcome[Int32, @Resilience.BulkheadError[String]] = bh.with_bulkhead(() => {
      @Concurrent.Outcome::Success(1)
    },
  )
  assert_eq(bh_out, @Concurrent.Outcome::Success(1))

  // 7. v0.5.0 22-Package Showcase: Match + Brand + Schema + Encoding + Platform + Net + Http + Cli + Otlp + HttpApi + Rpc
  let ver = @Concurrent.get_current_version()
  let matched = @Data.Match::value(42)
    .when(n => n > 10, n => "big:\{n}")
    .or_else(_ => "small")
  assert_eq(matched, "big:42")

  let pos_brand = @Schema.Brand::make(n => n > 0, message="must be positive")
  assert_true(pos_brand.is_valid(7))

  // Wave 5 additions: Newtype + Config.schema + Scheduler + CurrentTimeZone + OtlpProxy
  let nt : @Data.Newtype[Unit, Int32] = @Data.Newtype::make(21)
  assert_eq(nt.value(), 21)
  let port_cfg = @Schema.schema(@Schema.Schema::int_from_string(), path="PORT")
  assert_eq(
    port_cfg.load(@Config.ConfigProvider::from_entries([("PORT", "8080")][:])),
    Ok(8080),
  )
  let sched_def = @Async.get_default_scheduler()
  let ran_sched : Ref[Int32] = { val: 0, }
  sched_def.schedule_task(() => ran_sched.val = ran_sched.val + 1)
  assert_eq(sched_def.flush(), 1)
  assert_eq(ran_sched.val, 1)
  let tz_env = @Layer.CurrentTimeZone::with_current_zone_offset(
    @Async.Env::live(),
    3600000L,
  )
  let zoned_dt = @Layer.CurrentTimeZone::set_zone_current(
    @Data.DateTime::from_epoch_millis(0L),
    tz_env,
  )
  assert_eq(zoned_dt.zoned_offset(), 3600000L)

  let b64 = @Encoding.Base64::encode_string("v0.5.0")
  assert_eq(b64, "djAuNS4w")

  let fs = @Platform.FileSystem::memory()
  assert_true(fs.make_directory("/wb", recursive=true).is_success())
  assert_true(fs.write_file_string("/wb/ok.txt", ver).is_success())
  assert_eq(
    fs.read_file_string("/wb/ok.txt"),
    @Concurrent.Outcome::Success(ver),
  )

  let (sa, sb) = @Net.Socket::pair()
  assert_true(sa.write_string("hi").is_success())
  assert_true(sa.end().is_success())
  assert_eq(sb.read_string(), @Concurrent.Outcome::Success(Some("hi")))
  sa.close()
  sb.close()

  let http_client = @Http.HttpRouter::empty()
    .get("/ping", _req => {
      @Concurrent.Outcome::Success(@Http.HttpServerResponse::text("pong"))
    })
    .to_client()
  match http_client.get("http://localhost/ping") {
    @Concurrent.Outcome::Success(resp) =>
      assert_eq(resp.text(), @Concurrent.Outcome::Success("pong"))
    _ => abort("workbench http failed")
  }

  let cli_ran : Ref[String] = { val: "", }
  let cli_cmd = @Cli.Command::make("wb", @Cli.Flag::string("env").as_param(), handler=(
    e,
    _ctx,
  ) => {
    cli_ran.val = e
    @Concurrent.Outcome::Success(())
  })
  assert_true(
    cli_cmd.run_with_args(["--env", "prod"][:], version=ver).is_success(),
  )
  assert_eq(cli_ran.val, "prod")

  let otlp_proto = @Otlp.OtlpSerialization::protobuf()
  assert_eq(otlp_proto.content_type(), "application/x-protobuf")
  let otlp_proxy_client = @Otlp.OtlpProxy::make(
    http_client,
    url="http://localhost",
  ).to_client()
  match
    otlp_proxy_client.execute(
      @Http.HttpClientRequest::post("http://localhost/v1/traces")
      .set_header("content-type", "text/plain")
      .body_text("bad"),
    ) {
    @Concurrent.Outcome::Success(resp) => assert_eq(resp.status, 415)
    _ => abort("workbench otlp proxy failed")
  }

  let api = @HttpApi.HttpApi::make("workbench")
  assert_true(
    @HttpApi.OpenApi::from_api_json(api).stringify().contains("3.1.0"),
  )

  let rpc_group = @Rpc.RpcGroup::empty().add(
    @Rpc.Rpc::make(
      "echo",
      payload=@Schema.Schema::string(),
      success=@Schema.Schema::string(),
      error=@Schema.Schema::string(),
    ),
  )
  assert_true(rpc_group.has("echo"))

  println(
    "workbench: v=\{ver} stm_sum=\{sum.val} batches=\{batch_count} 22-pkgs ok",
  )
}
