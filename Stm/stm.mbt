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
  priv mut on_waiters_empty : (() -> Unit)?
}

///|
/// Create a new `TxRef[T]` initialized with `initial`.
#alias(make)
pub fn[T] TxRef::new(initial : T) -> TxRef[T] {
  let id = next_tx_ref_id.val
  next_tx_ref_id.val = id + 1UL
  {
    id,
    value: initial,
    version: 0UL,
    staged: Map([]),
    waiters: Map([]),
    on_waiters_empty: None,
  }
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
fn[T] TxRef::set_on_waiters_empty(self : TxRef[T], cb : () -> Unit) -> Unit {
  self.on_waiters_empty = Some(cb)
}

///|
fn[T] TxRef::bump_and_notify(self : TxRef[T]) -> Unit {
  self.version = self.version + 1UL
  self.notify_waiters()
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
        () => {
          if tref.waiters.get(wid) is Some(_) {
            ignore(tref.waiters.remove(wid))
            if tref.waiters.is_empty() {
              match tref.on_waiters_empty {
                Some(cb) => cb()
                None => ()
              }
            }
          }
        }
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
      { front: self.front, back: Cons(item, self.back), size: self.size + 1, }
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
      Some((h, { front: next_front, back: Nil, size: self.size - 1, }))
    }
    Cons(h, tail) =>
      Some((h, { front: tail, back: self.back, size: self.size - 1, }))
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
/// Transactional FIFO queue backed by a persistent O(1) amortized two-list buffer
/// inside `TxRef`, supporting bounded, unbounded, dropping, and sliding strategies
/// plus transactional shutdown.
pub struct TxQueue[A] {
  capacity : Int32
  priv strategy : TxQueueStrategy
  priv items : TxRef[QueueBuf[A]]
  priv shutdown_ref : TxRef[Bool]
  priv ended_ref : TxRef[Bool]
  priv cause_ref : TxRef[@Concurrent.Cause[String]?]
}

///|
/// Create a new bounded `TxQueue[A]` with `capacity >= 1`.
#alias(make)
#alias(bounded)
pub fn[A] TxQueue::new(capacity : Int32) -> TxQueue[A] {
  let cap = if capacity <= 0 { 1 } else { capacity }
  {
    capacity: cap,
    strategy: Bounded,
    items: TxRef::new(QueueBuf::empty()),
    shutdown_ref: TxRef::new(false),
    ended_ref: TxRef::new(false),
    cause_ref: TxRef::new(None),
  }
}

///|
/// Create a new unbounded `TxQueue[A]` that never retries on `offer`.
pub fn[A] TxQueue::unbounded() -> TxQueue[A] {
  {
    capacity: 2147483647,
    strategy: Unbounded,
    items: TxRef::new(QueueBuf::empty()),
    shutdown_ref: TxRef::new(false),
    ended_ref: TxRef::new(false),
    cause_ref: TxRef::new(None),
  }
}

///|
/// Create a new dropping `TxQueue[A]` with `capacity >= 1`: when full, `offer`
/// drops the incoming item and returns `false` without retrying.
pub fn[A] TxQueue::dropping(capacity : Int32) -> TxQueue[A] {
  let cap = if capacity <= 0 { 1 } else { capacity }
  {
    capacity: cap,
    strategy: Dropping,
    items: TxRef::new(QueueBuf::empty()),
    shutdown_ref: TxRef::new(false),
    ended_ref: TxRef::new(false),
    cause_ref: TxRef::new(None),
  }
}

///|
/// Create a new sliding `TxQueue[A]` with `capacity >= 1`: when full, `offer`
/// evicts the oldest queued item in amortized O(1) time and enqueues the new item.
pub fn[A] TxQueue::sliding(capacity : Int32) -> TxQueue[A] {
  let cap = if capacity <= 0 { 1 } else { capacity }
  {
    capacity: cap,
    strategy: Sliding,
    items: TxRef::new(QueueBuf::empty()),
    shutdown_ref: TxRef::new(false),
    ended_ref: TxRef::new(false),
    cause_ref: TxRef::new(None),
  }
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
/// Return `true` when `self` has reached capacity in `tx` (always `false` for unbounded queues).
pub fn[A] TxQueue::is_full(self : TxQueue[A], tx : TxJournal) -> Bool {
  match self.strategy {
    Unbounded => false
    _ => tx.get(self.items).size >= self.capacity
  }
}

///|
/// Return `true` when `self` has been shut down in `tx`.
pub fn[A] TxQueue::is_shutdown(self : TxQueue[A], tx : TxJournal) -> Bool {
  tx.get(self.shutdown_ref)
}

///|
/// Gracefully end `self` transactionally: stops accepting new offers while allowing
/// already-buffered items to drain before takes return `None` without retrying.
/// Returns `true` if this call transitioned the queue to ended, or `false` if already ended/shut down.
pub fn[A] TxQueue::end(self : TxQueue[A], tx : TxJournal) -> Bool {
  if tx.get(self.ended_ref) || tx.get(self.shutdown_ref) {
    return false
  }
  tx.set(self.ended_ref, true)
  true
}

///|
/// Return `true` when `self` has been shut down or has been gracefully ended and
/// completely drained in `tx`.
pub fn[A] TxQueue::is_done(self : TxQueue[A], tx : TxJournal) -> Bool {
  if tx.get(self.shutdown_ref) {
    return true
  }
  tx.get(self.ended_ref) && tx.get(self.items).size == 0
}

///|
/// Transactionally shut down `self`, clearing queued items so further offers
/// return `false` and takes return `None` without retrying.
pub fn[A] TxQueue::shutdown(self : TxQueue[A], tx : TxJournal) -> Unit {
  tx.set(self.shutdown_ref, true)
  tx.set(self.ended_ref, true)
  tx.set(self.items, QueueBuf::empty())
}

///|
/// Peek the front item without removing it, returning `None` if empty.
pub fn[A] TxQueue::peek(self : TxQueue[A], tx : TxJournal) -> A? {
  tx.get(self.items).peek_front()
}

///|
/// Offer one item into the queue according to its strategy.
/// Returns `false` if the queue is ended, shut down, or drops the item; on a full
/// bounded queue, calls `tx.retry_tx()` and returns `false`.
pub fn[A] TxQueue::offer(self : TxQueue[A], tx : TxJournal, item : A) -> Bool {
  if tx.get(self.shutdown_ref) || tx.get(self.ended_ref) {
    return false
  }
  let cur = tx.get(self.items)
  match self.strategy {
    Unbounded => {
      tx.set(self.items, cur.push_back(item))
      true
    }
    Bounded =>
      if cur.size >= self.capacity {
        tx.retry_tx()
        false
      } else {
        tx.set(self.items, cur.push_back(item))
        true
      }
    Dropping =>
      if cur.size >= self.capacity {
        false
      } else {
        tx.set(self.items, cur.push_back(item))
        true
      }
    Sliding => {
      let base = if cur.size >= self.capacity {
        match cur.pop_front() {
          Some((_, rest)) => rest
          None => cur
        }
      } else {
        cur
      }
      tx.set(self.items, base.push_back(item))
      true
    }
  }
}

///|
/// Non-retrying offer: enqueues `item` if accepted by the queue strategy and
/// returns `true`, or returns `false` without calling `tx.retry_tx()` when full,
/// ended, or shut down.
pub fn[A] TxQueue::try_offer(
  self : TxQueue[A],
  tx : TxJournal,
  item : A,
) -> Bool {
  if tx.get(self.shutdown_ref) || tx.get(self.ended_ref) {
    return false
  }
  let cur = tx.get(self.items)
  match self.strategy {
    Unbounded => {
      tx.set(self.items, cur.push_back(item))
      true
    }
    Bounded | Dropping =>
      if cur.size >= self.capacity {
        false
      } else {
        tx.set(self.items, cur.push_back(item))
        true
      }
    Sliding => {
      let base = if cur.size >= self.capacity {
        match cur.pop_front() {
          Some((_, rest)) => rest
          None => cur
        }
      } else {
        cur
      }
      tx.set(self.items, base.push_back(item))
      true
    }
  }
}

///|
/// Offer every item in order and return the items that were not accepted
/// (Effect `TxQueue.offerAll`): a bounded queue retries the transaction while
/// the items do not fit, a dropping queue rejects items once full, a sliding
/// queue evicts the oldest items (so nothing is rejected), and an ended or
/// shut-down queue rejects every item.
pub fn[A] TxQueue::offer_all(
  self : TxQueue[A],
  tx : TxJournal,
  items : ArrayView[A],
) -> Array[A] {
  if tx.get(self.shutdown_ref) || tx.get(self.ended_ref) {
    return items.to_owned()
  }
  let rejected : Array[A] = []
  if items.is_empty() {
    return rejected
  }
  let mut cur = tx.get(self.items)
  match self.strategy {
    Unbounded => {
      for item in items {
        cur = cur.push_back(item)
      }
      tx.set(self.items, cur)
    }
    Bounded => {
      if cur.size + items.length() > self.capacity {
        tx.retry_tx()
        return items.to_owned()
      }
      for item in items {
        cur = cur.push_back(item)
      }
      tx.set(self.items, cur)
    }
    Dropping => {
      for item in items {
        if cur.size < self.capacity {
          cur = cur.push_back(item)
        } else {
          rejected.push(item)
        }
      }
      tx.set(self.items, cur)
    }
    Sliding => {
      for item in items {
        if cur.size >= self.capacity {
          match cur.pop_front() {
            Some((_, rest)) => cur = rest
            None => ()
          }
        }
        cur = cur.push_back(item)
      }
      tx.set(self.items, cur)
    }
  }
  rejected
}

///|
/// Take the front item from the queue in amortized O(1) time.
/// Calls `tx.retry_tx()` and returns `None` if empty and open; returns `None`
/// without retrying if the queue is ended, failed (`cause_ref`), or shut down.
pub fn[A] TxQueue::take(self : TxQueue[A], tx : TxJournal) -> A? {
  let cur = tx.get(self.items)
  match cur.pop_front() {
    Some((first, rest)) => {
      tx.set(self.items, rest)
      if rest.size == 0 &&
        tx.get(self.ended_ref) &&
        tx.get(self.cause_ref) is Some(_) {
        tx.set(self.shutdown_ref, true)
      }
      Some(first)
    }
    None => {
      let has_cause = tx.get(self.cause_ref) is Some(_)
      if !has_cause && !tx.get(self.shutdown_ref) && !tx.get(self.ended_ref) {
        tx.retry_tx()
      }
      None
    }
  }
}

///|
/// Non-blocking take: removes and returns the front item if available, or returns
/// `None` without calling `tx.retry_tx()` when empty (honoring `cause_ref` completion).
pub fn[A] TxQueue::poll(self : TxQueue[A], tx : TxJournal) -> A? {
  let cur = tx.get(self.items)
  match cur.pop_front() {
    Some((first, rest)) => {
      tx.set(self.items, rest)
      if rest.size == 0 &&
        tx.get(self.ended_ref) &&
        tx.get(self.cause_ref) is Some(_) {
        tx.set(self.shutdown_ref, true)
      }
      Some(first)
    }
    None => {
      ignore(tx.get(self.cause_ref))
      None
    }
  }
}

///|
/// Take the front item from `self` as a lossless `@Concurrent.Exit[A, String]?`,
/// honoring `cause_ref`: returns `Some(Exit::succeed(v))` for buffered items,
/// `Some(Exit::fail_cause(cause))` once drained on a failed/interrupted queue,
/// `None` on graceful end/shutdown, or calls `tx.retry_tx()` when open and empty.
pub fn[A] TxQueue::take_exit(
  self : TxQueue[A],
  tx : TxJournal,
) -> @Concurrent.Exit[A, String]? {
  let cur = tx.get(self.items)
  match cur.pop_front() {
    Some((first, rest)) => {
      tx.set(self.items, rest)
      if rest.size == 0 &&
        tx.get(self.ended_ref) &&
        tx.get(self.cause_ref) is Some(_) {
        tx.set(self.shutdown_ref, true)
      }
      Some(@Concurrent.Exit::succeed(first))
    }
    None =>
      match tx.get(self.cause_ref) {
        Some(cause) => Some(@Concurrent.Exit::fail_cause(cause))
        None => {
          if !tx.get(self.shutdown_ref) && !tx.get(self.ended_ref) {
            tx.retry_tx()
          }
          None
        }
      }
  }
}

///|
/// Non-blocking take returning a lossless `@Concurrent.Exit[A, String]?` honoring
/// `cause_ref`: returns `Some(Exit::succeed(v))` when an item is buffered,
/// `Some(Exit::fail_cause(cause))` when drained after `fail`/`fail_cause`/`interrupt`,
/// or `None` when empty and open/gracefully closed (without calling `tx.retry_tx()`).
pub fn[A] TxQueue::poll_exit(
  self : TxQueue[A],
  tx : TxJournal,
) -> @Concurrent.Exit[A, String]? {
  let cur = tx.get(self.items)
  match cur.pop_front() {
    Some((first, rest)) => {
      tx.set(self.items, rest)
      if rest.size == 0 &&
        tx.get(self.ended_ref) &&
        tx.get(self.cause_ref) is Some(_) {
        tx.set(self.shutdown_ref, true)
      }
      Some(@Concurrent.Exit::succeed(first))
    }
    None =>
      match tx.get(self.cause_ref) {
        Some(cause) => Some(@Concurrent.Exit::fail_cause(cause))
        None => None
      }
  }
}

///|
/// Drain all currently queued items without retrying when empty.
pub fn[A] TxQueue::take_all(self : TxQueue[A], tx : TxJournal) -> Array[A] {
  let cur = tx.get(self.items)
  if cur.size == 0 {
    return []
  }
  tx.set(self.items, QueueBuf::empty())
  cur.to_array()
}

///|
/// Clear all currently queued items from `self` and return them in FIFO order without retrying.
pub fn[A] TxQueue::clear(self : TxQueue[A], tx : TxJournal) -> Array[A] {
  self.take_all(tx)
}

///|
/// Take up to `max` items without retrying when fewer items are available.
pub fn[A] TxQueue::take_up_to(
  self : TxQueue[A],
  tx : TxJournal,
  max : Int32,
) -> Array[A] {
  if max <= 0 {
    return []
  }
  let mut cur = tx.get(self.items)
  if cur.size == 0 {
    return []
  }
  let limit = if max < cur.size { max } else { cur.size }
  let out : Array[A] = []
  for _ in 0..<limit {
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
/// Take between `min` and `max` items atomically.
/// Calls `tx.retry_tx()` and returns `[]` if fewer than `min` items are queued
/// and the queue is still open; if ended or shut down, returns any remaining items (up to `max`).
pub fn[A] TxQueue::take_between(
  self : TxQueue[A],
  tx : TxJournal,
  min : Int32,
  max : Int32,
) -> Array[A] {
  if max <= 0 || min > max {
    return []
  }
  if min <= 0 {
    return self.take_up_to(tx, max)
  }
  let cur = tx.get(self.items)
  if cur.size < min {
    if tx.get(self.shutdown_ref) || tx.get(self.ended_ref) {
      return self.take_up_to(tx, max)
    }
    tx.retry_tx()
    return []
  }
  self.take_up_to(tx, max)
}

///|
/// Take exactly `n` items atomically. Calls `tx.retry_tx()` and returns `[]`
/// if fewer than `n` items are available while open; if ended or shut down,
/// drains up to `n` remaining items without retrying.
pub fn[A] TxQueue::take_n(
  self : TxQueue[A],
  tx : TxJournal,
  n : Int32,
) -> Array[A] {
  if n <= 0 {
    return []
  }
  self.take_between(tx, n, n)
}

///|
/// Transactional multi-permit semaphore backed by `TxRef[Int]`.
/// Calling `acquire(tx, n)` when fewer than `n` permits are available triggers `tx.retry_tx()`.
pub struct TxSemaphore {
  max_permits : Int32
  priv available_ref : TxRef[Int32]
}

///|
/// Create a new `TxSemaphore` with `permits >= 0` initial permits.
#alias(make)
pub fn TxSemaphore::new(permits : Int32) -> TxSemaphore {
  let p = if permits < 0 { 0 } else { permits }
  { max_permits: p, available_ref: TxRef::new(p), }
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
/// Acquire `n` permits transactionally; calls `tx.retry_tx()` and returns `false`
/// if fewer than `n` permits are available.
#alias(acquire_n)
pub fn TxSemaphore::acquire(
  self : TxSemaphore,
  tx : TxJournal,
  n : Int32,
) -> Bool {
  if n <= 0 {
    return true
  }
  let avail = tx.get(self.available_ref)
  if avail < n {
    tx.retry_tx()
    return false
  }
  tx.set(self.available_ref, avail - n)
  true
}

///|
/// Non-retrying permit acquisition: acquires `n` permits and returns `true` if
/// available, or returns `false` without calling `tx.retry_tx()`.
#alias(try_acquire_n)
pub fn TxSemaphore::try_acquire(
  self : TxSemaphore,
  tx : TxJournal,
  n : Int32,
) -> Bool {
  if n <= 0 {
    return true
  }
  let avail = tx.get(self.available_ref)
  if avail < n {
    return false
  }
  tx.set(self.available_ref, avail - n)
  true
}

///|
/// Release `n` permits transactionally (clamped to `max_permits`).
#alias(release_n)
pub fn TxSemaphore::release(
  self : TxSemaphore,
  tx : TxJournal,
  n : Int32,
) -> Unit {
  if n <= 0 {
    return
  }
  let avail = tx.get(self.available_ref)
  let next = avail + n
  let clamped = if next > self.max_permits { self.max_permits } else { next }
  tx.set(self.available_ref, clamped)
}
