///|
fn encode_str(s : String) -> @json.Json {
  @json.Json::string(s)
}

///|
fn decode_str(j : @json.Json) -> Result[String, String] {
  match j {
    @json.Json::String(s) => Ok(s)
    _ => Err("expected string")
  }
}

///|
fn encode_i32(n : Int32) -> @json.Json {
  @json.Json::number(n.to_double())
}

///|
fn decode_i32(j : @json.Json) -> Result[Int32, String] {
  match j {
    @json.Json::Number(d, ..) => Ok(d.to_int())
    _ => Err("expected int")
  }
}

///|
async test "WorkflowEngine durable crash-suspend-resume replays step 1 without re-execution" {
  let kv = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let clk = @Async.AsyncClock::from_test_clock(tc)

  let charge_calls : Ref[Int32] = { val: 0, }
  let ship_calls : Ref[Int32] = { val: 0, }
  let last_replayed : Ref[Int32] = { val: 0, }
  let last_executed : Ref[Int32] = { val: 0, }

  let approval_sig : @Workflow.DurableDeferred[String, String] = @Workflow.DurableDeferred::make(
    name="manager-approval",
    encode=encode_str,
    decode=decode_str,
    encode_err=encode_str,
    decode_err=decode_str,
  )
  let inbox : @Workflow.DurableQueue[String] = @Workflow.DurableQueue::make(
    name="notes",
    encode=encode_str,
    decode=decode_str,
  )

  let order_wf : @Workflow.Workflow[Int32, String, String] = @Workflow.Workflow::make(
    name="order-fulfillment",
    encode_in=encode_i32,
    decode_in=decode_i32,
    encode_out=encode_str,
    decode_out=decode_str,
    encode_err=encode_str,
    decode_err=decode_str,
    execute=(ctx, amount) => {
      // Step 1: charge card (with retry on first transient error)
      let charge_act : @Workflow.Activity[Int32, String] = @Workflow.Activity::make(
        name="charge-card",
        encode=encode_i32,
        decode=decode_i32,
        encode_err=encode_str,
        decode_err=decode_str,
        run=attempt => {
          charge_calls.val = charge_calls.val + 1
          if attempt == 1 {
            @Concurrent.Outcome::Failure("transient")
          } else {
            @Concurrent.Outcome::Success(amount * 2)
          }
        },
      ).with_retry(@Schedule.StepSchedule::recurs(2))
      let receipt = match ctx.run_activity("charge", charge_act) {
        Success(v) => v
        Failure(e) => return @Concurrent.Outcome::Failure(e)
        other => return other.map(_ => "")
      }

      // Step 2: poll durable inbox idempotently
      let note = match ctx.poll_queue("read-note", inbox) {
        Success(opt) => opt.unwrap_or("none")
        Failure(e) => return @Concurrent.Outcome::Failure(e)
        other => return other.map(_ => "")
      }

      // Step 3: wait for external approval (suspend durably if not yet signaled)
      let approver = match
        ctx.await_deferred(approval_sig, suspend_if_pending=true) {
        Success(v) => v
        Failure(e) => return @Concurrent.Outcome::Failure(e)
        other => return other.map(_ => "")
      }

      // Step 4: ship order
      let ship_act : @Workflow.Activity[String, String] = @Workflow.Activity::make(
        name="ship",
        encode=encode_str,
        decode=decode_str,
        encode_err=encode_str,
        decode_err=decode_str,
        run=_attempt => {
          ship_calls.val = ship_calls.val + 1
          @Concurrent.Outcome::Success(
            "receipt=\{receipt},note=\{note},by=\{approver}",
          )
        },
      )
      let shipped = match ctx.run_activity("ship", ship_act) {
        Success(v) => v
        Failure(e) => return @Concurrent.Outcome::Failure(e)
        other => return other.map(_ => "")
      }
      last_replayed.val = ctx.replayed_steps()
      last_executed.val = ctx.executed_steps()
      @Concurrent.Outcome::Success(shipped)
    },
  )

  // Engine instance #1: enqueue a note, start workflow -> charges card, reads note, suspends at approval
  let engine1 = @Workflow.WorkflowEngine::make(kv, clock=clk)
  assert_true(engine1.send_queue(run_id="run-1", inbox, "vip").is_success())
  let st1 = engine1.start(order_wf, run_id="run-1", input=25)
  assert_eq(
    st1,
    @Concurrent.Outcome::Success(
      @Workflow.WorkflowStatus::Suspended(
        "waiting for deferred: manager-approval",
      ),
    ),
  )
  // Transient retry ran attempt 1 (failed) + attempt 2 (succeeded) = 2 calls
  assert_eq(charge_calls.val, 2)
  assert_eq(ship_calls.val, 0)

  // Simulate process restart: brand new WorkflowEngine over the SAME kv store!
  let engine2 = @Workflow.WorkflowEngine::make(kv, clock=clk)
  assert_eq(engine2.list_run_ids(), @Concurrent.Outcome::Success(["run-1"]))
  assert_eq(
    engine2.complete_deferred(run_id="run-1", approval_sig, Ok("alice")),
    @Concurrent.Outcome::Success(true),
  )
  // Duplicate completion is idempotent and returns false
  assert_eq(
    engine2.complete_deferred(run_id="run-1", approval_sig, Ok("bob")),
    @Concurrent.Outcome::Success(false),
  )

  let st2 = engine2.resume_run(order_wf, run_id="run-1")
  assert_eq(
    st2,
    @Concurrent.Outcome::Success(
      @Workflow.WorkflowStatus::Completed("receipt=50,note=vip,by=alice"),
    ),
  )
  // CRITICAL DURABILITY INVARIANT: charge_card was NOT re-executed on resume!
  assert_eq(charge_calls.val, 2)
  assert_eq(ship_calls.val, 1)
  // Both "charge" and "read-note" replayed from journal; only "ship" freshly executed
  assert_eq(last_replayed.val, 2)
  assert_eq(last_executed.val, 1)
  assert_eq(
    engine2.status(order_wf, run_id="run-1"),
    @Concurrent.Outcome::Success(
      Some(@Workflow.WorkflowStatus::Completed("receipt=50,note=vip,by=alice")),
    ),
  )
}

///|
async test "WorkflowContext::sleep persists wake_at_ms and replays instantaneously after deadline" {
  let kv = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=5000L)
  let clk = @Async.AsyncClock::from_test_clock(tc)
  let engine = @Workflow.WorkflowEngine::make(kv, clock=clk)

  let replayed : Ref[Int32] = { val: 0, }
  let sleep_wf : @Workflow.Workflow[Unit, String, String] = @Workflow.Workflow::make(
    name="timer-wf",
    encode_in=_ => @json.Json::null(),
    decode_in=_ => Ok(()),
    encode_out=encode_str,
    decode_out=decode_str,
    encode_err=encode_str,
    decode_err=decode_str,
    execute=(ctx, _in) => {
      match ctx.sleep("wait-50", @Concurrent.Duration::millis(50L)) {
        Success(_) => ()
        Failure(e) => return @Concurrent.Outcome::Failure(e)
        other => return other.map(_ => "")
      }
      replayed.val = ctx.replayed_steps()
      @Concurrent.Outcome::Success("awake")
    },
  )

  let done_res : Ref[
    @Concurrent.Outcome[
      @Workflow.WorkflowStatus[String, String],
      @Workflow.WorkflowError[String],
    ]?,
  ] = { val: None, }
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      done_res.val = Some(engine.start(sleep_wf, run_id="timer-1", input=()))
    })
    while tc.pending_count() == 0 && done_res.val is None {
      @async.pause()
    }
    ignore(tc.adjust(50L))
  })
  assert_eq(
    done_res.val,
    Some(
      @Concurrent.Outcome::Success(@Workflow.WorkflowStatus::Completed("awake")),
    ),
  )
  assert_eq(tc.now_ms(), 5050L)

  // Cancel test on another run
  assert_eq(
    engine.cancel(run_id="timer-1", reason="manual"),
    @Concurrent.Outcome::Success(true),
  )
  assert_eq(
    engine.status(sleep_wf, run_id="timer-1"),
    @Concurrent.Outcome::Success(
      Some(@Workflow.WorkflowStatus::Cancelled("manual")),
    ),
  )
}
