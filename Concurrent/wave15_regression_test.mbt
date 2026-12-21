///|
/// Wave 15 regression test for Concurrent::Pool double-release of destroyed resources.

///|
priv struct Wave15Res {
  id : Int32
}

///|
test "Wave15 Bug6: Pool::release double-release of destroyed resource does not undercount in_use or double-destroy" {
  let next_id : Ref[Int32] = { val: 0, }
  let destroyed : Array[Int32] = []
  let pool : @Concurrent.Pool[Wave15Res] = @Concurrent.Pool::new(
    2,
    () => {
      next_id.val = next_id.val + 1
      Ok({ id: next_id.val, })
    },
    r => destroyed.push(r.id),
  )
  let a = pool.acquire()
  let b = pool.acquire()
  assert_eq(pool.stats(), (2, 0, 2))

  // First release with healthy=false destroys `a` and decrements in_use to 1.
  pool.release(a, healthy=false)
  assert_eq(pool.stats(), (1, 0, 2))
  assert_eq(destroyed, [a.id])

  // Second release of already-destroyed `a` must be a complete no-op.
  pool.release(a, healthy=false)
  assert_eq(pool.stats(), (1, 0, 2))
  assert_eq(destroyed, [a.id])

  // Even releasing destroyed `a` with healthy=true must not re-queue it or undercount in_use.
  pool.release(a, healthy=true)
  assert_eq(pool.stats(), (1, 0, 2))
  assert_eq(destroyed, [a.id])

  // Releasing `b` normally works and brings in_use to 0.
  pool.release(b, healthy=true)
  assert_eq(pool.stats(), (0, 1, 2))
}
