///|
test "run_tx max_attempts re-runs Retry and stops on Aborted" {
  let retries : Array[Int32] = []
  let runs = Ref(0)
  let st : @Stm.TxStatus[Int32] = @Stm.run_tx(
    tx => {
      runs.val = runs.val + 1
      tx.retry_tx()
      0
    },
    max_attempts=3,
    on_retry=a => retries.push(a),
  )
  assert_true(st is Retry)
  assert_eq(runs.val, 3)
  assert_eq(retries, [0, 1])
  let aborted_runs = Ref(0)
  let st2 : @Stm.TxStatus[Int32] = @Stm.run_tx(
    tx => {
      aborted_runs.val = aborted_runs.val + 1
      tx.abort_tx()
      0
    },
    max_attempts=5,
  )
  assert_true(st2 is Aborted)
  assert_eq(aborted_runs.val, 1)
  let r = @Stm.TxRef::new(1)
  assert_eq(@Stm.run_tx(tx => r.get(tx) + 1, max_attempts=4), Committed(2))
}
