/// - **Overlay**: raii-async — Exception-safe optimistic STM (`TxRef`, `TxJournal`, `RetryWatch`, `TxQueue`, `TxSemaphore`).

///|
let next_tx_ref_id : Ref[UInt64] = { val: 1UL, }

///|
let next_tx_journal_id : Ref[UInt64] = { val: 1UL, }

///|
let next_tx_waiter_id : Ref[UInt64] = { val: 1UL, }

///|
/// Transactional mutable reference supporting optimistic read-version validation,
/// per-transaction staged read-your-writes, nested savepoints, and one-shot commit
/// wakeup observers for async suspending `tx_retry`.
pub struct TxRef[T] {
  id : UInt64
  priv mut value : T
  priv mut version : UInt64
  priv staged : Map[UInt64, T]
  priv waiters : Map[UInt64, () -> Unit]
}

///|
/// Create a new `TxRef[T]` initialized with `initial`.
#alias(make)
pub fn[T] TxRef::new(initial : T) -> TxRef[T] {
  let id = next_tx_ref_id.val
  next_tx_ref_id.val = id + 1UL
  { id, value: initial, version: 0UL, staged: Map([]), waiters: Map([]), }
}

///|
/// Read this `TxRef[T]` within `tx`, returning the staged value if written or
/// recording an optimistic read version.
pub fn[T] TxRef::get(self : TxRef[T], tx : TxJournal) -> T {
  tx.get(self)
}

///|
/// Stage a write of `value` to this `TxRef[T]` within `tx`.
pub fn[T] TxRef::set(self : TxRef[T], tx : TxJournal, value : T) -> Unit {
  tx.set(self, value)
}

///|
/// Transform the value of this `TxRef[T]` within `tx` using `f`.
pub fn[T] TxRef::update(self : TxRef[T], tx : TxJournal, f : (T) -> T) -> Unit {
  let next = f(tx.get(self))
  tx.set(self, next)
}

///|
/// Transform the value of this `TxRef[T]` within `tx` using `f` and return the new value.
pub fn[T] TxRef::update_and_get(
  self : TxRef[T],
  tx : TxJournal,
  f : (T) -> T,
) -> T {
  let next = f(tx.get(self))
  tx.set(self, next)
  next
}

///|
/// Replace the value of this `TxRef[T]` with `value` within `tx` and return the previous value.
pub fn[T] TxRef::get_and_set(self : TxRef[T], tx : TxJournal, value : T) -> T {
  let prev = tx.get(self)
  tx.set(self, value)
  prev
}

///|
/// Transform the value of this `TxRef[T]` within `tx` using `f` and return the previous value.
pub fn[T] TxRef::get_and_update(
  self : TxRef[T],
  tx : TxJournal,
  f : (T) -> T,
) -> T {
  let prev = tx.get(self)
  tx.set(self, f(prev))
  prev
}

///|
/// Atomically compute `(result, next_value)` from the current value in `tx`,
/// stage `next_value`, and return `result`.
pub fn[T, B] TxRef::modify(
  self : TxRef[T],
  tx : TxJournal,
  f : (T) -> (B, T),
) -> B {
  let (out, next) = f(tx.get(self))
  tx.set(self, next)
  out
}

///|
/// Read the current committed value directly outside any transaction.
pub fn[T] TxRef::unsafe_get(self : TxRef[T]) -> T {
  self.value
}

///|
/// Read the monotonic commit version counter of this `TxRef[T]`.
pub fn[T] TxRef::version(self : TxRef[T]) -> UInt64 {
  self.version
}

///|
/// Return the number of active change-waiter subscriptions currently attached.
pub fn[T] TxRef::waiter_count(self : TxRef[T]) -> Int32 {
  self.waiters.length()
}

///|
fn[T] TxRef::notify_waiters(self : TxRef[T]) -> Unit {
  if self.waiters.is_empty() {
    return
  }
  let cbs : Array[() -> Unit] = []
  self.waiters.each((_k, cb) => cbs.push(cb))
  self.waiters.clear()
  for cb in cbs {
    cb()
  }
}

///|
priv struct TxReadCheck {
  ref_id : UInt64
  validate : () -> Bool
  register_waiter : (() -> Unit) -> () -> Unit
}

///|
priv struct TxWriteOp {
  apply : () -> Unit
  notify : () -> Unit
  merge_into : (TxJournal) -> Unit
}

///|
priv struct TxCleanupOp {
  cleanup : () -> Unit
}

///|
/// Active ambient STM journal stack so nested `run_tx` calls compose cleanly as
/// savepoints inside their enclosing transaction.
let active_tx_stack : Array[TxJournal] = []

///|
/// Return the current depth of active ambient transactions (always `0` outside a tx).
pub fn active_tx_depth() -> Int32 {
  active_tx_stack.length()
}

///|
/// Optimistic STM transaction journal validating read versions, returning staged
/// writes on subsequent reads (including across nested savepoints), and rolling back
/// cleanly on abort, retry, conflict, or raised error.
pub struct TxJournal {
  tx_id : UInt64
  priv parent : TxJournal?
  priv reads : Array[TxReadCheck]
  priv writes : Array[TxWriteOp]
  priv cleanups : Array[TxCleanupOp]
  /// Hash index over `reads`, built only once a transaction reads more than
  /// `TX_SMALL_SET` refs (small transactions use a linear scan instead).
  priv mut read_index : Map[UInt64, Bool]?
  /// Hash index over `staged_ids`, built lazily like `read_index`.
  priv mut write_index : Map[UInt64, Bool]?
  priv staged_ids : Array[UInt64]
  mut aborted : Bool
  mut retry_requested : Bool
  priv mut conflict_detected : Bool
}

///|
/// Create a standalone `TxJournal` with no parent transaction.
pub fn TxJournal::new() -> TxJournal {
  TxJournal::new_with_parent(None)
}

///|
fn TxJournal::new_with_parent(parent : TxJournal?) -> TxJournal {
  let tid = next_tx_journal_id.val
  next_tx_journal_id.val = tid + 1UL
  {
    tx_id: tid,
    parent,
    reads: [],
    writes: [],
    cleanups: [],
    read_index: None,
    write_index: None,
    staged_ids: [],
    aborted: false,
    retry_requested: false,
    conflict_detected: false,
  }
}

///|
/// Read/write sets up to this size are searched linearly: most transactions touch
/// a handful of refs, and a scan beats allocating and hashing into two `Map`s per
/// transaction attempt.
const TX_SMALL_SET : Int32 = 8

///|
fn TxJournal::has_read(self : TxJournal, id : UInt64) -> Bool {
  match self.read_index {
    Some(index) => index.contains(id)
    None => {
      for r in self.reads {
        if r.ref_id == id {
          return true
        }
      }
      false
    }
  }
}

///|
fn TxJournal::push_read(self : TxJournal, read : TxReadCheck) -> Unit {
  self.reads.push(read)
  match self.read_index {
    Some(index) => index[read.ref_id] = true
    None =>
      if self.reads.length() > TX_SMALL_SET {
        let index : Map[UInt64, Bool] = Map([])
        for r in self.reads {
          index[r.ref_id] = true
        }
        self.read_index = Some(index)
      }
  }
}

///|
fn TxJournal::has_written(self : TxJournal, id : UInt64) -> Bool {
  match self.write_index {
    Some(index) => index.contains(id)
    None => self.staged_ids.contains(id)
  }
}

///|
fn TxJournal::mark_written(self : TxJournal, id : UInt64) -> Unit {
  self.staged_ids.push(id)
  match self.write_index {
    Some(index) => index[id] = true
    None =>
      if self.staged_ids.length() > TX_SMALL_SET {
        let index : Map[UInt64, Bool] = Map([])
        for w in self.staged_ids {
          index[w] = true
        }
        self.write_index = Some(index)
      }
  }
}

///|
fn[T] TxJournal::lookup_staged(self : TxJournal, tref : TxRef[T]) -> T? {
  match tref.staged.get(self.tx_id) {
    Some(v) => Some(v)
    None =>
      match self.parent {
        Some(p) => p.lookup_staged(tref)
        None => None
      }
  }
}

///|
fn[T] TxJournal::record_read(self : TxJournal, tref : TxRef[T]) -> Unit {
  if !self.has_read(tref.id) {
    let snap_ver = tref.version
    self.push_read({
      ref_id: tref.id,
      validate: () => tref.version == snap_ver,
      register_waiter: on_change => {
        if tref.version != snap_ver {
          on_change()
          return () => ()
        }
        let wid = next_tx_waiter_id.val
        next_tx_waiter_id.val = wid + 1UL
        tref.waiters[wid] = on_change
        () => ignore(tref.waiters.remove(wid))
      },
    })
  }
}

///|
/// Read a `TxRef[T]` within the transaction: returns the transaction's (or enclosing
/// parent transaction's) latest staged value if previously written, otherwise reads
/// the committed value and records its observed version for optimistic validation.
pub fn[T] TxJournal::get(self : TxJournal, tref : TxRef[T]) -> T {
  match self.lookup_staged(tref) {
    Some(staged_val) => staged_val
    None => {
      self.record_read(tref)
      tref.value
    }
  }
}

///|
/// Stage a write to `TxRef[T]` (immediately visible to subsequent `get(tref)` calls
/// in this transaction and nested child transactions, and committed ONLY when the
/// outermost transaction succeeds).
pub fn[T] TxJournal::set(
  self : TxJournal,
  tref : TxRef[T],
  new_value : T,
) -> Unit {
  let my_tx_id = self.tx_id
  self.record_read(tref)
  tref.staged[my_tx_id] = new_value
  if !self.has_written(tref.id) {
    self.mark_written(tref.id)
    self.writes.push({
      apply: () => {
        match tref.staged.get(my_tx_id) {
          Some(final_val) => {
            tref.value = final_val
            tref.version = tref.version + 1UL
          }
          None => ()
        }
      },
      notify: () => tref.notify_waiters(),
      merge_into: parent_tx => {
        match tref.staged.get(my_tx_id) {
          Some(final_val) => parent_tx.set(tref, final_val)
          None => ()
        }
      },
    })
    self.cleanups.push({ cleanup: () => ignore(tref.staged.remove(my_tx_id)), })
  }
}

///|
/// Read-modify-write helper inside an STM transaction.
pub fn[T] TxJournal::update(
  self : TxJournal,
  tref : TxRef[T],
  f : (T) -> T,
) -> T {
  let next = f(self.get(tref))
  self.set(tref, next)
  next
}

///|
/// Request rollback of the transaction (zero staged writes are applied;
/// `run_tx(max_attempts=...)` does NOT retry an explicit abort).
pub fn TxJournal::abort_tx(self : TxJournal) -> Unit {
  self.aborted = true
}

///|
/// Request STM retry (`tx_retry`): rolls back all staged writes cleanly and
/// signals `Retry` so retry runners (including suspending `Async::atomically`)
/// can re-execute once any read `TxRef` changes.
pub fn TxJournal::retry_tx(self : TxJournal) -> Unit {
  self.retry_requested = true
}

///|
/// Outcome status of a single optimistic STM transaction attempt.
#derive(Eq, @debug.Debug)
pub(all) enum TxStatus[A] {
  Committed(A)
  Conflict
  Aborted
  Retry
}

///|
pub impl[A : @debug.Debug] Show for TxStatus[A] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend TxStatus with Show::{output}

///|
/// Typed outcome of an optimistic STM transaction supporting domain errors `E`
/// that cleanly roll back all speculative writes without committing.
#derive(Eq, @debug.Debug)
pub(all) enum TxOutcome[A, E] {
  Committed(A)
  Failed(E)
  Conflict
  Aborted
  Retry
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for TxOutcome[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend TxOutcome with Show::{output}

///|
/// Change-subscription handle capturing every `TxRef` read during a retried or
/// conflicted transaction attempt. Used by `Async::atomically` to suspend fibers
/// without busy-polling until any read `TxRef` commits a new version.
pub struct RetryWatch {
  priv registrars : Array[(UInt64, (() -> Unit) -> () -> Unit)]
}

///|
/// Return `true` when zero `TxRef`s were read during the transaction attempt.
pub fn RetryWatch::is_empty(self : RetryWatch) -> Bool {
  self.registrars.is_empty()
}

///|
/// Combine two `RetryWatch` handles so subscribing wakes when ANY `TxRef`
/// observed by either branch commits a new version, deduplicating per-`TxRef`
/// registrations to avoid duplicate waiters.
pub fn RetryWatch::combine(self : RetryWatch, other : RetryWatch) -> RetryWatch {
  let merged : Array[(UInt64, (() -> Unit) -> () -> Unit)] = []
  let seen : Map[UInt64, Bool] = Map([])
  for entry in self.registrars {
    if seen.get(entry.0) is None {
      seen[entry.0] = true
      merged.push(entry)
    }
  }
  for entry in other.registrars {
    if seen.get(entry.0) is None {
      seen[entry.0] = true
      merged.push(entry)
    }
  }
  { registrars: merged, }
}

///|
/// Subscribe `on_change` to fire (at most once per change) when any read `TxRef`
/// commits a new version. If any read `TxRef` has already changed since the snapshot,
/// `on_change` fires immediately. Automatically unsubscribes all remaining waiters
/// upon first trigger and returns an idempotent unsubscribe closure.
pub fn RetryWatch::subscribe(
  self : RetryWatch,
  on_change : () -> Unit,
) -> () -> Unit {
  let fired : Ref[Bool] = { val: false, }
  let unsubs : Array[() -> Unit] = []
  let unsub_all = () => {
    fired.val = true
    for u in unsubs {
      u()
    }
    unsubs.clear()
  }
  let trigger = () => {
    if !fired.val {
      unsub_all()
      on_change()
    }
  }
  for entry in self.registrars {
    if fired.val {
      break
    }
    unsubs.push((entry.1)(trigger))
  }
  if fired.val {
    unsub_all()
    return () => ()
  }
  unsub_all
}

///|
fn TxJournal::merge_reads_from(
  self : TxJournal,
  reads : Array[TxReadCheck],
) -> Unit {
  for r in reads {
    if !self.has_read(r.ref_id) {
      self.push_read(r)
    }
  }
}

///|
/// A nested attempt that did not commit (`Retry`, `Conflict`, `Aborted`, or a
/// typed `Failed`) still steered its enclosing transaction, so its read set is
/// folded into the parent: the parent's commit then validates those reads and a
/// parent `Retry` produces a `RetryWatch` that wakes on them (Effect flattens
/// nested transactions the same way). A nested `Conflict` also marks the parent
/// conflicted, matching `or_else_watch`.
fn propagate_uncommitted_reads(journal : TxJournal, conflict : Bool) -> Unit {
  match journal.parent {
    Some(parent_tx) => {
      parent_tx.merge_reads_from(journal.reads)
      if conflict {
        parent_tx.conflict_detected = true
      }
    }
    None => ()
  }
}

///|
fn[A] exec_tx_journal_raising(
  journal : TxJournal,
  body : (TxJournal) -> A raise?,
) -> (TxStatus[A], RetryWatch) raise? {
  active_tx_stack.push(journal)
  let mut cleaned = false
  let cleanup_now = () => {
    if !cleaned {
      cleaned = true
      ignore(active_tx_stack.pop())
      for c in journal.cleanups {
        (c.cleanup)()
      }
    }
  }
  defer cleanup_now()
  let result = body(journal)
  let mut notify_top_level = false
  let status : TxStatus[A] = if journal.aborted {
    Aborted
  } else if journal.retry_requested {
    Retry
  } else {
    let mut conflict = journal.conflict_detected
    if !conflict {
      for r in journal.reads {
        if !(r.validate)() {
          conflict = true
          break
        }
      }
    }
    if conflict {
      Conflict
    } else {
      match journal.parent {
        Some(parent_tx) => {
          parent_tx.merge_reads_from(journal.reads)
          for w in journal.writes {
            (w.merge_into)(parent_tx)
          }
          Committed(result)
        }
        None => {
          for w in journal.writes {
            (w.apply)()
          }
          notify_top_level = true
          Committed(result)
        }
      }
    }
  }
  if notify_top_level {
    cleanup_now()
    for w in journal.writes {
      (w.notify)()
    }
  }
  if !(status is Committed(_)) {
    propagate_uncommitted_reads(journal, status is Conflict)
  }
  let registrars : Array[(UInt64, (() -> Unit) -> () -> Unit)] = []
  match status {
    Retry | Conflict =>
      for r in journal.reads {
        registrars.push((r.ref_id, r.register_waiter))
      }
    _ => ()
  }
  (status, { registrars, })
}

///|
/// Execute transactional choice (`or_else`) returning both `TxStatus[A]` and a
/// `RetryWatch`: runs `left` in a nested savepoint; if `left` returns `Retry`,
/// rolls back `left` cleanly and runs `right` (validating both branches' read
/// sets on commit). If both branches return `Retry`, merges both `RetryWatch`es
/// (and merges both read sets into any enclosing transaction) so callers wake
/// when ANY `TxRef` read by either branch commits. Propagates `Conflict` to any
/// enclosing `parent_tx`.
pub fn[A] or_else_watch(
  left : (TxJournal) -> A,
  right : (TxJournal) -> A,
) -> (TxStatus[A], RetryWatch) {
  let parent : TxJournal? = if active_tx_stack.is_empty() {
    None
  } else {
    Some(active_tx_stack[active_tx_stack.length() - 1])
  }
  let left_journal = TxJournal::new_with_parent(parent)
  let (left_status, left_watch) = exec_tx_journal_raising(left_journal, left)
  match left_status {
    Retry => {
      let right_journal = TxJournal::new_with_parent(parent)
      right_journal.merge_reads_from(left_journal.reads)
      let (right_status, right_watch) = exec_tx_journal_raising(
        right_journal, right,
      )
      match right_status {
        Committed(v) => (Committed(v), right_watch)
        Aborted => (Aborted, right_watch)
        Conflict => {
          if parent is Some(parent_tx) {
            parent_tx.conflict_detected = true
            parent_tx.merge_reads_from(left_journal.reads)
            parent_tx.merge_reads_from(right_journal.reads)
          }
          (Conflict, left_watch.combine(right_watch))
        }
        Retry => {
          if parent is Some(parent_tx) {
            parent_tx.merge_reads_from(left_journal.reads)
            parent_tx.merge_reads_from(right_journal.reads)
          }
          (Retry, left_watch.combine(right_watch))
        }
      }
    }
    Conflict => {
      if parent is Some(parent_tx) {
        parent_tx.conflict_detected = true
        parent_tx.merge_reads_from(left_journal.reads)
      }
      (Conflict, left_watch)
    }
    other => (other, left_watch)
  }
}

///|
/// Execute transactional choice: runs `left` in a nested savepoint; if `left`
/// requests `Retry`, rolls back `left` and runs `right`.
pub fn[A] or_else(
  left : (TxJournal) -> A,
  right : (TxJournal) -> A,
) -> TxStatus[A] {
  or_else_watch(left, right).0
}

///|
/// Execute an optimistic STM transaction atomically with composable nesting.
///
/// With `max_attempts > 1` the transaction is re-run on `Conflict` or `Retry` up
/// to `max_attempts` times in total (`on_retry(attempt)` is called before each
/// re-run); an explicit `Aborted` stops immediately. The last status is returned
/// when every attempt conflicted.
pub fn[A] run_tx(
  body : (TxJournal) -> A,
  max_attempts~ : Int32 = 1,
  on_retry~ : (Int32) -> Unit = _ => (),
) -> TxStatus[A] {
  let attempts = if max_attempts <= 0 { 1 } else { max_attempts }
  let mut last_status : TxStatus[A] = Conflict
  for attempt in 0..<attempts {
    match run_tx_watch(body).0 {
      Committed(v) => return Committed(v)
      Aborted => return Aborted
      Conflict => last_status = Conflict
      Retry => last_status = Retry
    }
    if attempt + 1 < attempts {
      on_retry(attempt)
    }
  }
  last_status
}

///|
/// Execute an optimistic STM transaction supporting `raise?` error polymorphism.
/// If `body` raises, staged writes are automatically rolled back and the ambient
/// transaction stack is popped via `defer`.
pub fn[A] run_tx_raising(body : (TxJournal) -> A raise?) -> TxStatus[A] raise? {
  let parent : TxJournal? = if active_tx_stack.is_empty() {
    None
  } else {
    Some(active_tx_stack[active_tx_stack.length() - 1])
  }
  let journal = TxJournal::new_with_parent(parent)
  exec_tx_journal_raising(journal, body).0
}

///|
/// Execute an optimistic STM transaction returning both `TxStatus[A]` and a `RetryWatch`
/// over all read `TxRef`s so async callers can suspend cleanly on `Retry`.
pub fn[A] run_tx_watch(body : (TxJournal) -> A) -> (TxStatus[A], RetryWatch) {
  let parent : TxJournal? = if active_tx_stack.is_empty() {
    None
  } else {
    Some(active_tx_stack[active_tx_stack.length() - 1])
  }
  let journal = TxJournal::new_with_parent(parent)
  exec_tx_journal_raising(journal, body)
}

///|
fn[A, E] exec_tx_journal_typed(
  journal : TxJournal,
  body : (TxJournal) -> Result[A, E],
) -> (TxOutcome[A, E], RetryWatch) {
  active_tx_stack.push(journal)
  let mut cleaned = false
  let cleanup_now = () => {
    if !cleaned {
      cleaned = true
      ignore(active_tx_stack.pop())
      for c in journal.cleanups {
        (c.cleanup)()
      }
    }
  }
  defer cleanup_now()
  let result = body(journal)
  let mut notify_top_level = false
  let outcome : TxOutcome[A, E] = if journal.aborted {
    Aborted
  } else if journal.retry_requested {
    Retry
  } else {
    match result {
      Err(err) => Failed(err)
      Ok(val) => {
        let mut conflict = journal.conflict_detected
        if !conflict {
          for r in journal.reads {
            if !(r.validate)() {
              conflict = true
              break
            }
          }
        }
        if conflict {
          Conflict
        } else {
          match journal.parent {
            Some(parent_tx) => {
              parent_tx.merge_reads_from(journal.reads)
              for w in journal.writes {
                (w.merge_into)(parent_tx)
              }
              Committed(val)
            }
            None => {
              for w in journal.writes {
                (w.apply)()
              }
              notify_top_level = true
              Committed(val)
            }
          }
        }
      }
    }
  }
  if notify_top_level {
    cleanup_now()
    for w in journal.writes {
      (w.notify)()
    }
  }
  if !(outcome is Committed(_)) {
    propagate_uncommitted_reads(journal, outcome is Conflict)
  }
  let registrars : Array[(UInt64, (() -> Unit) -> () -> Unit)] = []
  match outcome {
    Retry | Conflict =>
      for r in journal.reads {
        registrars.push((r.ref_id, r.register_waiter))
      }
    _ => ()
  }
  (outcome, { registrars, })
}

///|
/// Execute an optimistic STM transaction with a typed domain error `E`, returning
/// both `TxOutcome[A, E]` and a `RetryWatch`. Returning `Err(e)` rolls back all
/// speculative writes cleanly unless `tx.retry_tx()` was requested (in which case
/// `Retry` takes precedence).
pub fn[A, E] run_tx_typed_watch(
  body : (TxJournal) -> Result[A, E],
) -> (TxOutcome[A, E], RetryWatch) {
  let parent : TxJournal? = if active_tx_stack.is_empty() {
    None
  } else {
    Some(active_tx_stack[active_tx_stack.length() - 1])
  }
  let journal = TxJournal::new_with_parent(parent)
  exec_tx_journal_typed(journal, body)
}

///|
/// Execute an optimistic STM transaction with a typed domain error `E`.
/// Returning `Err(e)` rolls back all speculative writes cleanly unless `tx.retry_tx()`
/// was requested (in which case `Retry` takes precedence).
pub fn[A, E] run_tx_typed(
  body : (TxJournal) -> Result[A, E],
) -> TxOutcome[A, E] {
  run_tx_typed_watch(body).0
}

///|
/// Execute typed transactional choice returning both `TxOutcome[A, E]` and a
/// `RetryWatch`: runs `left` in a nested savepoint; if `left` requests `Retry`,
/// rolls back `left` cleanly and runs `right` (validating both branches' read sets).
/// Typed `Failed(e)` from `left` rolls back and short-circuits without running `right`.
/// Propagates `Conflict` to any enclosing `parent_tx` and merges both watches on `Retry`/`Conflict`.
pub fn[A, E] or_else_typed_watch(
  left : (TxJournal) -> Result[A, E],
  right : (TxJournal) -> Result[A, E],
) -> (TxOutcome[A, E], RetryWatch) {
  let parent : TxJournal? = if active_tx_stack.is_empty() {
    None
  } else {
    Some(active_tx_stack[active_tx_stack.length() - 1])
  }
  let left_journal = TxJournal::new_with_parent(parent)
  let (left_outcome, left_watch) = exec_tx_journal_typed(left_journal, left)
  match left_outcome {
    Retry => {
      let right_journal = TxJournal::new_with_parent(parent)
      right_journal.merge_reads_from(left_journal.reads)
      let (right_outcome, right_watch) = exec_tx_journal_typed(
        right_journal, right,
      )
      match right_outcome {
        Committed(v) => (Committed(v), right_watch)
        Failed(e) => (Failed(e), right_watch)
        Aborted => (Aborted, right_watch)
        Conflict => {
          if parent is Some(parent_tx) {
            parent_tx.conflict_detected = true
            parent_tx.merge_reads_from(left_journal.reads)
            parent_tx.merge_reads_from(right_journal.reads)
          }
          (Conflict, left_watch.combine(right_watch))
        }
        Retry => {
          if parent is Some(parent_tx) {
            parent_tx.merge_reads_from(left_journal.reads)
            parent_tx.merge_reads_from(right_journal.reads)
          }
          (Retry, left_watch.combine(right_watch))
        }
      }
    }
    Conflict => {
      if parent is Some(parent_tx) {
        parent_tx.conflict_detected = true
        parent_tx.merge_reads_from(left_journal.reads)
      }
      (Conflict, left_watch)
    }
    other => (other, left_watch)
  }
}

///|
/// Execute typed transactional choice: runs `left` in a nested savepoint; if `left`
/// requests `Retry`, rolls back `left` and runs `right`.
pub fn[A, E] or_else_typed(
  left : (TxJournal) -> Result[A, E],
  right : (TxJournal) -> Result[A, E],
) -> TxOutcome[A, E] {
  or_else_typed_watch(left, right).0
}

///|
/// Execute an independent top-level STM transaction outside any active ambient
/// transaction (useful for simulating concurrent writers and optimistic conflict tests).
pub fn[A] run_tx_isolated(body : (TxJournal) -> A) -> TxStatus[A] {
  let journal = TxJournal::new_with_parent(None)
  exec_tx_journal_raising(journal, body).0
}

///|
/// Execute an STM transaction retrying according to a deterministic `Schedule` and
/// injected `Clock` (advancing the clock by each retry delay between attempts).
pub fn[A] run_tx_retry_scheduled(
  schedule : @Concurrent.Schedule,
  clock : @Concurrent.Clock,
  body : (TxJournal) -> A,
  on_retry~ : (Int32, Int64) -> Unit = (_attempt, _delay) => (),
  rng_unit~ : Double = 0.5,
) -> TxStatus[A] {
  let mut attempt = 0
  for ;; {
    match run_tx(body) {
      Committed(v) => return Committed(v)
      Aborted => return Aborted
      status =>
        match schedule.delay_for(attempt, rng_unit~) {
          None => return status
          Some(delay_ms) => {
            if delay_ms > 0L {
              clock.advance_ms(delay_ms)
            }
            on_retry(attempt, delay_ms)
            attempt = attempt + 1
          }
        }
    }
  }
}

///|
priv enum PList[A] {
  Nil
  Cons(A, PList[A])
}

///|
fn[A] plist_rev(list : PList[A]) -> PList[A] {
  let mut cur = list
  let mut acc : PList[A] = Nil
  for ;; {
    match cur {
      Nil => return acc
      Cons(h, t) => {
        acc = Cons(h, acc)
        cur = t
      }
    }
  }
}

///|
/// Immutable persistent two-list FIFO buffer (Okasaki queue) giving O(1) push,
/// O(1) peek, O(1) length, and amortized O(1) pop with zero copy-on-write
/// overhead inside STM transactions.
/// Invariant: `front` is `Nil` iff `size == 0`.
priv struct QueueBuf[A] {
  front : PList[A]
  back : PList[A]
  size : Int32
}

///|
fn[A] QueueBuf::empty() -> QueueBuf[A] {
  { front: Nil, back: Nil, size: 0, }
}

///|
fn[A] QueueBuf::push_back(self : QueueBuf[A], item : A) -> QueueBuf[A] {
  match self.front {
    Nil => { front: Cons(item, Nil), back: Nil, size: 1, }
    _ =>
      {
        front: self.front,
        back: Cons(item, self.back),
        size: @ConcurrentKernel.queue_push_len(self.size),
      }
  }
}

///|
fn[A] QueueBuf::peek_front(self : QueueBuf[A]) -> A? {
  match self.front {
    Nil => None
    Cons(h, _) => Some(h)
  }
}

///|
fn[A] QueueBuf::pop_front(self : QueueBuf[A]) -> (A, QueueBuf[A])? {
  match self.front {
    Nil => None
    Cons(h, Nil) => {
      let next_front = plist_rev(self.back)
      Some(
        (
          h,
          {
            front: next_front,
            back: Nil,
            size: @ConcurrentKernel.queue_pop_len(self.size),
          },
        ),
      )
    }
    Cons(h, tail) =>
      Some(
        (
          h,
          {
            front: tail,
            back: self.back,
            size: @ConcurrentKernel.queue_pop_len(self.size),
          },
        ),
      )
  }
}

///|
fn[A] QueueBuf::to_array(self : QueueBuf[A]) -> Array[A] {
  let out : Array[A] = []
  let mut cur = self.front
  for ;; {
    match cur {
      Nil => break
      Cons(h, t) => {
        out.push(h)
        cur = t
      }
    }
  }
  let mut back_rev = plist_rev(self.back)
  for ;; {
    match back_rev {
      Nil => break
      Cons(h, t) => {
        out.push(h)
        back_rev = t
      }
    }
  }
  out
}

///|
priv enum TxQueueStrategy {
  Bounded
  Unbounded
  Dropping
  Sliding
}

///|
/// Lifecycle of a `TxQueue` (Effect `TxQueue.State`): `Open` accepts offers;
/// `Closing` refuses offers while buffered items drain; `Done` is final. The
/// cause is `None` for a graceful `end` (Effect's `Cause.Done`).
priv enum TxQueueState {
  Open
  Closing(@Concurrent.Cause[String]?)
  Done(@Concurrent.Cause[String]?)
}

///|
/// Transactional FIFO queue (Effect `TxQueue`) backed by a persistent O(1)
/// amortized two-list buffer inside `TxRef`, with bounded, unbounded, dropping and
/// sliding strategies and Effect's open / closing / done lifecycle. Operations
/// that wait in Effect (`take`, `peek`, `take_all`, `take_n`, `take_between`,
/// a full bounded `offer`, `await_completion`) call `tx.retry_tx()`; the
/// transaction then runs again once a `TxRef` it read is committed.
pub struct TxQueue[A] {
  /// Capacity as given at construction (`2147483647` for unbounded queues, Effect's
  /// `Infinity`). Like Effect, it is not validated: a bounded queue of capacity
  /// `0` blocks every offer.
  capacity : Int32
  priv strategy : TxQueueStrategy
  priv items : TxRef[QueueBuf[A]]
  priv state : TxRef[TxQueueState]
}

///|
fn[A] TxQueue::with_strategy(
  capacity : Int32,
  strategy : TxQueueStrategy,
) -> TxQueue[A] {
  {
    capacity,
    strategy,
    items: TxRef::new(QueueBuf::empty()),
    state: TxRef::new(Open),
  }
}

///|
/// Create a bounded `TxQueue[A]` (Effect `TxQueue.bounded`): `offer` retries the
/// transaction while the queue holds `capacity` items.
#alias(make)
#alias(bounded)
pub fn[A] TxQueue::new(capacity : Int32) -> TxQueue[A] {
  TxQueue::with_strategy(capacity, Bounded)
}

///|
/// Create an unbounded `TxQueue[A]` whose `offer` always succeeds while open.
pub fn[A] TxQueue::unbounded() -> TxQueue[A] {
  TxQueue::with_strategy(2147483647, Unbounded)
}

///|
/// Create a dropping `TxQueue[A]`: when full, `offer` drops the incoming item
/// and returns `false` without retrying.
pub fn[A] TxQueue::dropping(capacity : Int32) -> TxQueue[A] {
  TxQueue::with_strategy(capacity, Dropping)
}

///|
/// Create a sliding `TxQueue[A]`: when full, `offer` evicts the oldest queued item
/// and enqueues the new one.
pub fn[A] TxQueue::sliding(capacity : Int32) -> TxQueue[A] {
  TxQueue::with_strategy(capacity, Sliding)
}

///|
/// Return the current number of items queued in `self` within `tx`.
#alias(size)
pub fn[A] TxQueue::len(self : TxQueue[A], tx : TxJournal) -> Int32 {
  tx.get(self.items).size
}

///|
/// Return `true` when `self` has no items in `tx`.
pub fn[A] TxQueue::is_empty(self : TxQueue[A], tx : TxJournal) -> Bool {
  tx.get(self.items).size == 0
}

///|
/// Return `true` when `self` holds at least one item inside `tx`.
pub fn[A] TxQueue::is_non_empty(self : TxQueue[A], tx : TxJournal) -> Bool {
  tx.get(self.items).size > 0
}

///|
/// Return `true` when `self` holds `capacity` items or more (always `false` for
/// unbounded queues).
pub fn[A] TxQueue::is_full(self : TxQueue[A], tx : TxJournal) -> Bool {
  match self.strategy {
    Unbounded => false
    _ => tx.get(self.items).size >= self.capacity
  }
}

///|
/// Move a closing queue to done once it has no items left.
fn[A] TxQueue::settle_closing(
  self : TxQueue[A],
  tx : TxJournal,
  state : TxQueueState,
) -> Unit {
  if state is Closing(cause) && tx.get(self.items).size == 0 {
    tx.set(self.state, Done(cause))
  }
}

///|
/// Remove and return every queued item, moving a closing queue to done.
fn[A] TxQueue::drain(
  self : TxQueue[A],
  tx : TxJournal,
  state : TxQueueState,
) -> Array[A] {
  let cur = tx.get(self.items)
  tx.set(self.items, QueueBuf::empty())
  if state is Closing(cause) {
    tx.set(self.state, Done(cause))
  }
  cur.to_array()
}

///|
/// Remove and return the first `n` queued items (`n` at most the queue size).
fn[A] TxQueue::take_front(
  self : TxQueue[A],
  tx : TxJournal,
  n : Int32,
) -> Array[A] {
  let mut cur = tx.get(self.items)
  let out : Array[A] = []
  for _ in 0..<n {
    match cur.pop_front() {
      Some((v, rest)) => {
        out.push(v)
        cur = rest
      }
      None => break
    }
  }
  tx.set(self.items, cur)
  out
}

///|
/// Return `true` while `self` is open (accepting offers).
pub fn[A] TxQueue::is_open(self : TxQueue[A], tx : TxJournal) -> Bool {
  tx.get(self.state) is Open
}

///|
/// Return `true` when `self` was ended or failed with items still buffered.
pub fn[A] TxQueue::is_closing(self : TxQueue[A], tx : TxJournal) -> Bool {
  tx.get(self.state) is Closing(_)
}

///|
/// Return `true` when `self` is done: shut down, failed, or ended and drained.
pub fn[A] TxQueue::is_done(self : TxQueue[A], tx : TxJournal) -> Bool {
  tx.get(self.state) is Done(_)
}

///|
/// Same as `is_done` (Effect `TxQueue.isShutdown`).
pub fn[A] TxQueue::is_shutdown(self : TxQueue[A], tx : TxJournal) -> Bool {
  self.is_done(tx)
}

///|
/// Wait transactionally for `self` to be done: returns `true` once done,
/// otherwise calls `tx.retry_tx()` and returns `false`.
pub fn[A] TxQueue::await_completion(self : TxQueue[A], tx : TxJournal) -> Bool {
  if self.is_done(tx) {
    true
  } else {
    tx.retry_tx()
    false
  }
}

///|
/// Return the failure or interrupt cause `self` was completed with (`None` while
/// open or after a graceful `end`).
pub fn[A] TxQueue::failure_cause(
  self : TxQueue[A],
  tx : TxJournal,
) -> @Concurrent.Cause[String]? {
  match tx.get(self.state) {
    Open => None
    Closing(cause) | Done(cause) => cause
  }
}

///|
/// Complete `self` with `cause` (`None` for a graceful end): an empty queue is
/// done at once, otherwise it is closing until drained. `false` if not open.
fn[A] TxQueue::complete_with(
  self : TxQueue[A],
  tx : TxJournal,
  cause : @Concurrent.Cause[String]?,
) -> Bool {
  guard tx.get(self.state) is Open else { return false }
  if tx.get(self.items).size == 0 {
    tx.set(self.state, Done(cause))
  } else {
    tx.set(self.state, Closing(cause))
  }
  true
}

///|
/// End `self` gracefully (Effect `TxQueue.end`): offers are refused while buffered
/// items drain; takes on the drained queue then return `None`. Returns `false` if
/// `self` is not open.
pub fn[A] TxQueue::end(self : TxQueue[A], tx : TxJournal) -> Bool {
  self.complete_with(tx, None)
}

///|
/// Complete `self` with `cause` (Effect `TxQueue.failCause`): an empty queue is done
/// at once, otherwise it is closing so buffered items can drain first. Returns
/// `false` if `self` is not open.
pub fn[A] TxQueue::fail_cause(
  self : TxQueue[A],
  tx : TxJournal,
  cause : @Concurrent.Cause[String],
) -> Bool {
  self.complete_with(tx, Some(cause))
}

///|
/// Fail `self` with `error` (Effect `TxQueue.fail`): buffered items are discarded and
/// the queue is done at once. Returns `false` if `self` is not open.
pub fn[A] TxQueue::fail(
  self : TxQueue[A],
  tx : TxJournal,
  error : StringView,
) -> Bool {
  guard tx.get(self.state) is Open else { return false }
  tx.set(self.items, QueueBuf::empty())
  tx.set(self.state, Done(Some(@Concurrent.Cause::fail(error.to_owned()))))
  true
}

///|
/// Interrupt `self` (Effect `TxQueue.interrupt`): `fail_cause` with
/// `@Concurrent.Cause::interrupt(reason)`. Returns `false` if `self` is not open.
pub fn[A] TxQueue::interrupt(
  self : TxQueue[A],
  tx : TxJournal,
  reason~ : @Concurrent.CancelReason = UserRequested("TxQueue::interrupt"),
) -> Bool {
  self.fail_cause(tx, @Concurrent.Cause::interrupt(reason))
}

///|
/// Shut `self` down (Effect `TxQueue.shutdown`): discard buffered items, then
/// interrupt. Returns `true` if this call completed the queue, `false` if it was
/// already closing or done (a closing queue is still cleared, which makes it done).
pub fn[A] TxQueue::shutdown(self : TxQueue[A], tx : TxJournal) -> Bool {
  ignore(self.clear(tx))
  self.interrupt(tx, reason=UserRequested("TxQueue::shutdown"))
}

///|
/// Return the front item without removing it; calls `tx.retry_tx()` and returns
/// `None` while the queue is empty, and returns `None` once it is done.
pub fn[A] TxQueue::peek(self : TxQueue[A], tx : TxJournal) -> A? {
  if tx.get(self.state) is Done(_) {
    return None
  }
  match tx.get(self.items).peek_front() {
    Some(v) => Some(v)
    None => {
      tx.retry_tx()
      None
    }
  }
}

///|
/// Offer one item according to the queue strategy. Returns `false` when the queue
/// is not open or a dropping queue is full; a full bounded queue calls
/// `tx.retry_tx()` and returns `false`.
pub fn[A] TxQueue::offer(self : TxQueue[A], tx : TxJournal, item : A) -> Bool {
  guard tx.get(self.state) is Open else { return false }
  let cur = tx.get(self.items)
  match self.strategy {
    Unbounded => {
      tx.set(self.items, cur.push_back(item))
      true
    }
    _ if cur.size < self.capacity => {
      tx.set(self.items, cur.push_back(item))
      true
    }
    Dropping => false
    Sliding => {
      let base = match cur.pop_front() {
        Some((_, rest)) => rest
        None => cur
      }
      tx.set(self.items, base.push_back(item))
      true
    }
    Bounded => {
      tx.retry_tx()
      false
    }
  }
}

///|
/// Non-retrying offer: like `offer` but a full bounded queue returns `false`
/// without calling `tx.retry_tx()`.
pub fn[A] TxQueue::try_offer(
  self : TxQueue[A],
  tx : TxJournal,
  item : A,
) -> Bool {
  if self.strategy is Bounded && self.is_full(tx) {
    return false
  }
  self.offer(tx, item)
}

///|
/// Offer every item in order and return the items that were not accepted
/// (Effect `TxQueue.offerAll`): a bounded queue retries the transaction while
/// the items do not fit, a dropping queue rejects items once full, a sliding
/// queue evicts the oldest items (so nothing is rejected), and a queue that is
/// not open rejects every item.
pub fn[A] TxQueue::offer_all(
  self : TxQueue[A],
  tx : TxJournal,
  items : ArrayView[A],
) -> Array[A] {
  let rejected : Array[A] = []
  for item in items {
    if !self.offer(tx, item) {
      if tx.retry_requested {
        return items.to_owned()
      }
      rejected.push(item)
    }
  }
  rejected
}

///|
/// Take the front item (Effect `TxQueue.take`): calls `tx.retry_tx()` and returns
/// `None` while the queue is empty, and returns `None` once it is done (Effect fails
/// with the queue's cause there; see `take_exit`).
pub fn[A] TxQueue::take(self : TxQueue[A], tx : TxJournal) -> A? {
  match self.take_exit(tx) {
    Some(ExitSuccess(v)) => Some(v)
    _ => None
  }
}

///|
/// Take the front item as an `Exit` (Effect `TxQueue.take` with its error channel):
/// `Some(Exit::succeed(v))` for an item, `Some(Exit::fail_cause(cause))` once a
/// failed or interrupted queue is done, `None` once an ended queue is done; calls
/// `tx.retry_tx()` and returns `None` while the queue is empty.
pub fn[A] TxQueue::take_exit(
  self : TxQueue[A],
  tx : TxJournal,
) -> @Concurrent.Exit[A, String]? {
  let state = tx.get(self.state)
  if state is Done(cause) {
    return cause.map(@Concurrent.Exit::fail_cause)
  }
  match tx.get(self.items).pop_front() {
    Some((first, rest)) => {
      tx.set(self.items, rest)
      self.settle_closing(tx, state)
      Some(@Concurrent.Exit::succeed(first))
    }
    None => {
      tx.retry_tx()
      None
    }
  }
}

///|
/// Non-blocking take (Effect `TxQueue.poll`): the front item, or `None` when the
/// queue is empty or done.
pub fn[A] TxQueue::poll(self : TxQueue[A], tx : TxJournal) -> A? {
  let state = tx.get(self.state)
  if state is Done(_) {
    return None
  }
  match tx.get(self.items).pop_front() {
    Some((first, rest)) => {
      tx.set(self.items, rest)
      self.settle_closing(tx, state)
      Some(first)
    }
    None => None
  }
}

///|
/// Non-blocking take as an `Exit`: `Some(Exit::succeed(v))` for an item,
/// `Some(Exit::fail_cause(cause))` once a failed or interrupted queue is done, and
/// `None` when the queue is empty or ended.
pub fn[A] TxQueue::poll_exit(
  self : TxQueue[A],
  tx : TxJournal,
) -> @Concurrent.Exit[A, String]? {
  match self.poll(tx) {
    Some(v) => Some(@Concurrent.Exit::succeed(v))
    None => self.failure_cause(tx).map(@Concurrent.Exit::fail_cause)
  }
}

///|
/// Take every queued item (Effect `TxQueue.takeAll`): calls `tx.retry_tx()` and
/// returns `[]` while the queue is empty, and returns `[]` once it is done.
pub fn[A] TxQueue::take_all(self : TxQueue[A], tx : TxJournal) -> Array[A] {
  let state = tx.get(self.state)
  if state is Done(_) {
    return []
  }
  if tx.get(self.items).size == 0 {
    tx.retry_tx()
    return []
  }
  self.drain(tx, state)
}

///|
/// Remove and return every queued item without waiting (Effect `TxQueue.clear`);
/// a closing queue becomes done, and a done queue gives `[]`.
pub fn[A] TxQueue::clear(self : TxQueue[A], tx : TxJournal) -> Array[A] {
  let state = tx.get(self.state)
  if state is Done(_) {
    return []
  }
  self.drain(tx, state)
}

///|
/// Take up to `max` items without waiting (`[]` when empty or done).
pub fn[A] TxQueue::take_up_to(
  self : TxQueue[A],
  tx : TxJournal,
  max : Int32,
) -> Array[A] {
  let state = tx.get(self.state)
  if max <= 0 || state is Done(_) {
    return []
  }
  let out = self.take_front(tx, max)
  self.settle_closing(tx, state)
  out
}

///|
/// Take between `min` and `max` items (Effect `TxQueue.takeBetween`). Returns `[]`
/// when `min <= 0`, `max <= 0` or `min > max`, or the queue is done. With fewer than
/// `min` items an open queue calls `tx.retry_tx()` (returning `[]`), and a closing
/// queue gives what is left and becomes done.
pub fn[A] TxQueue::take_between(
  self : TxQueue[A],
  tx : TxJournal,
  min : Int32,
  max : Int32,
) -> Array[A] {
  let state = tx.get(self.state)
  if state is Done(_) || min <= 0 || max <= 0 || min > max {
    return []
  }
  let size = tx.get(self.items).size
  if size < min {
    if state is Closing(_) {
      return self.drain(tx, state)
    }
    tx.retry_tx()
    return []
  }
  let out = self.take_front(tx, if size < max { size } else { max })
  self.settle_closing(tx, state)
  out
}

///|
/// Take exactly `n` items (Effect `TxQueue.takeN`); when `n` exceeds the capacity,
/// `capacity` items. `n <= 0` gives `[]`. With too few items an open queue calls
/// `tx.retry_tx()` (returning `[]`), a closing queue gives what is left and becomes
/// done, and a done queue gives `[]`.
pub fn[A] TxQueue::take_n(
  self : TxQueue[A],
  tx : TxJournal,
  n : Int32,
) -> Array[A] {
  let state = tx.get(self.state)
  if state is Done(_) {
    return []
  }
  let requested = if n > 0 { n } else { 0 }
  let required = if requested <= self.capacity {
    requested
  } else {
    self.capacity
  }
  let size = tx.get(self.items).size
  if size < required {
    if state is Closing(_) {
      return self.drain(tx, state)
    }
    tx.retry_tx()
    return []
  }
  let out = self.take_front(tx, required)
  self.settle_closing(tx, state)
  out
}

///|
/// Transactional multi-permit semaphore backed by `TxRef[Int]`.
/// Calling `acquire(tx, n)` when fewer than `n` permits are available triggers `tx.retry_tx()`.
pub struct TxSemaphore {
  max_permits : Int32
  priv available_ref : TxRef[Int32]
}

///|
/// Create a new `TxSemaphore` with `permits` initial permits, which is also its
/// capacity. A negative `permits` is a programmer error: like Effect's
/// `TxSemaphore.make` (which dies with this message) it aborts with
/// "Permits must be non-negative".
#alias(make)
pub fn TxSemaphore::new(permits : Int32) -> TxSemaphore {
  if permits < 0 {
    abort("Permits must be non-negative")
  }
  { max_permits: permits, available_ref: TxRef::new(permits), }
}

///|
/// Effect's `acquireN` / `tryAcquireN` / `releaseN` die on a non-positive count;
/// an uncatchable abort is the MoonBit counterpart of that defect.
fn check_permits(n : Int32) -> Unit {
  if n <= 0 {
    abort("Number of permits must be positive")
  }
}

///|
/// Return the maximum permit capacity of this `TxSemaphore`.
pub fn TxSemaphore::capacity(self : TxSemaphore) -> Int32 {
  self.max_permits
}

///|
/// Return the number of available permits inside `tx`.
pub fn TxSemaphore::available(self : TxSemaphore, tx : TxJournal) -> Int32 {
  tx.get(self.available_ref)
}

///|
/// Acquire `n` permits transactionally (Effect `acquireN`); calls `tx.retry_tx()`
/// and returns `false` if fewer than `n` permits are available. `n <= 0` aborts
/// with "Number of permits must be positive" (Effect dies).
#alias(acquire_n)
pub fn TxSemaphore::acquire(
  self : TxSemaphore,
  tx : TxJournal,
  n : Int32,
) -> Bool {
  check_permits(n)
  let avail = tx.get(self.available_ref)
  if avail < n {
    tx.retry_tx()
    return false
  }
  tx.set(self.available_ref, avail - n)
  true
}

///|
/// Non-retrying permit acquisition (Effect `tryAcquireN`): acquires `n` permits
/// and returns `true` if available, or returns `false` without calling
/// `tx.retry_tx()`. `n <= 0` aborts with "Number of permits must be positive".
#alias(try_acquire_n)
pub fn TxSemaphore::try_acquire(
  self : TxSemaphore,
  tx : TxJournal,
  n : Int32,
) -> Bool {
  check_permits(n)
  let avail = tx.get(self.available_ref)
  if avail < n {
    return false
  }
  tx.set(self.available_ref, avail - n)
  true
}

///|
/// Release `n` permits transactionally (Effect `releaseN`), clamped to the
/// capacity. `n <= 0` aborts with "Number of permits must be positive".
#alias(release_n)
pub fn TxSemaphore::release(
  self : TxSemaphore,
  tx : TxJournal,
  n : Int32,
) -> Unit {
  check_permits(n)
  let avail = tx.get(self.available_ref)
  // Saturating release via the verified kernel: `avail + n` must not wrap
  // negative for huge `n` (the naive clamp missed the overflow entirely).
  let clamped = @ConcurrentKernel.sem_release(avail, self.max_permits, n)
  tx.set(self.available_ref, clamped)
}
