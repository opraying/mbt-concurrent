/// - **Overlay**: raii-async — O(1) `@deque.Deque`-backed Effect-v4 `Queue[A, E]`, capability views `Enqueue`/`Dequeue`, and `BackpressurePubSub[A]`.

///|
/// Backpressure strategy governing bounded queue and pubsub overflow behavior.
#derive(Eq, @debug.Debug)
pub(all) enum QueueStrategy {
  Bounded
  Unbounded
  Dropping
  Sliding
}

///|
pub impl Show for QueueStrategy with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend QueueStrategy with Show::{output}

///|
/// Result of taking from an Effect-v4 `Queue[A, E]`, distinguishing live values,
/// graceful completion (`Done`), typed failure causes (`Failed`), and interruption (`Interrupted`).
#derive(Eq, @debug.Debug)
pub(all) enum QueueItem[A, E] {
  Value(A)
  Done
  Failed(@Concurrent.Cause[E])
  Interrupted(@Concurrent.CancelReason)
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for QueueItem[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend QueueItem with Show::{output}

///|
/// Return `true` when this queue item holds a `Value(_)`.
pub fn[A, E] QueueItem::is_value(self : QueueItem[A, E]) -> Bool {
  self is Value(_)
}

///|
/// Return `true` when this queue item is `Done`.
pub fn[A, E] QueueItem::is_done(self : QueueItem[A, E]) -> Bool {
  self is Done
}

///|
/// Return `true` when this queue item is `Failed(_)`.
pub fn[A, E] QueueItem::is_failed(self : QueueItem[A, E]) -> Bool {
  self is Failed(_)
}

///|
/// Return `true` when this queue item is `Interrupted(_)`.
pub fn[A, E] QueueItem::is_interrupted(self : QueueItem[A, E]) -> Bool {
  self is Interrupted(_)
}

///|
/// Extract `Some(value)` if `Value(value)`, or `None` otherwise.
pub fn[A, E] QueueItem::value_option(self : QueueItem[A, E]) -> A? {
  match self {
    Value(v) => Some(v)
    _ => None
  }
}

///|
fn[A, B, E] map_queue_item(
  item : QueueItem[A, E],
  f : (A) -> B,
) -> QueueItem[B, E] {
  match item {
    Value(v) => Value(f(v))
    Done => Done
    Failed(cause) => Failed(cause)
    Interrupted(reason) => Interrupted(reason)
  }
}

///|
priv enum QueueTerminal[E] {
  TerminalDone
  TerminalFailed(@Concurrent.Cause[E])
  TerminalShutdown
}

///|
priv enum QueueState[E] {
  Open
  Closing(QueueTerminal[E])
  Closed(QueueTerminal[E])
}

///|
priv struct QueueTakerWaiter {
  id : UInt64
  min_items : Int32
  cond : @cond_var.Cond
  mut cancelled : Bool
}

///|
priv struct QueueOfferWaiter {
  id : UInt64
  cond : @cond_var.Cond
  mut cancelled : Bool
}

///|
let next_queue_waiter_id : Ref[UInt64] = Ref::new(1UL)

///|
fn next_waiter_id() -> UInt64 {
  next_queue_waiter_id.modify(id => (id, id + 1UL))
}

///|
fn[A, E] terminal_to_item(term : QueueTerminal[E]) -> QueueItem[A, E] {
  match term {
    TerminalDone => QueueItem::Done
    TerminalFailed(cause) => QueueItem::Failed(cause)
    TerminalShutdown => QueueItem::Interrupted(Shutdown("queue shutdown"))
  }
}

///|
fn remove_taker_waiter(
  waiters : @deque.Deque[QueueTakerWaiter],
  id : UInt64,
) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  if waiters[0].id == id {
    ignore(waiters.pop_front())
    return
  }
  if waiters[len - 1].id == id {
    ignore(waiters.pop_back())
    return
  }
  for i in 1..<(len - 1) {
    if waiters[i].id == id {
      ignore(waiters.remove(i))
      return
    }
  }
}

///|
fn remove_offer_waiter(
  waiters : @deque.Deque[QueueOfferWaiter],
  id : UInt64,
) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  if waiters[0].id == id {
    ignore(waiters.pop_front())
    return
  }
  if waiters[len - 1].id == id {
    ignore(waiters.pop_back())
    return
  }
  for i in 1..<(len - 1) {
    if waiters[i].id == id {
      ignore(waiters.remove(i))
      return
    }
  }
}

///|
/// Effect-v4 async `Queue[A, E]` backed by `@deque.Deque[A]` for strictly O(1)
/// enqueue/dequeue operations, supporting bounded backpressure, dropping, sliding,
/// unbounded modes, lossless completion/failure draining, and zero-leak cancellation.
pub struct Queue[A, E] {
  priv strategy : QueueStrategy
  priv capacity : Int32
  priv messages : @deque.Deque[A]
  priv takers : @deque.Deque[QueueTakerWaiter]
  priv offerers : @deque.Deque[QueueOfferWaiter]
  priv completion_waiters : @deque.Deque[QueueOfferWaiter]
  priv mut state : QueueState[E]
  priv shutdown_cond : @cond_var.Cond
}

///|
/// Write-only capability view onto a `Queue[A, E]`.
pub struct Enqueue[A, E] {
  priv offer_fn : async (A) -> Bool noraise
  priv offer_all_fn : async (ArrayView[A]) -> Array[A] noraise
  priv try_offer_fn : (A) -> Bool
  priv end_fn : () -> Bool
  priv fail_fn : (E) -> Bool
  priv fail_cause_fn : (@Concurrent.Cause[E]) -> Bool
  priv shutdown_fn : () -> Bool
  priv await_shutdown_fn : async () -> Bool noraise
  priv is_shutdown_fn : () -> Bool
  priv size_fn : () -> Int32
  priv capacity_fn : () -> Int32?
  priv is_empty_fn : () -> Bool
  priv is_full_fn : () -> Bool
  priv is_open_fn : () -> Bool
}

///|
/// Read-only capability view onto a `Queue[A, E]`.
pub struct Dequeue[A, E] {
  priv poll_fn : () -> A?
  priv peek_fn : () -> A?
  priv take_fn : async () -> QueueItem[A, E] noraise
  priv take_all_fn : () -> Array[A]
  priv clear_fn : () -> Array[A]
  priv take_up_to_fn : (Int32) -> Array[A]
  priv take_between_fn : async (Int32, Int32) -> QueueItem[Array[A], E] noraise
  priv take_n_fn : async (Int32) -> QueueItem[Array[A], E] noraise
  priv shutdown_fn : () -> Bool
  priv await_shutdown_fn : async () -> Bool noraise
  priv await_completion_fn : async () -> Bool noraise
  priv is_shutdown_fn : () -> Bool
  priv is_done_fn : () -> Bool
  priv size_fn : () -> Int32
  priv capacity_fn : () -> Int32?
  priv is_empty_fn : () -> Bool
  priv is_full_fn : () -> Bool
}

///|
fn[A, E] Queue::make_internal(
  strategy : QueueStrategy,
  capacity : Int32,
) -> Queue[A, E] {
  let cap = match strategy {
    Unbounded => -1
    _ => if capacity < 0 { 0 } else { capacity }
  }
  {
    strategy,
    capacity: cap,
    messages: @deque.Deque([]),
    takers: @deque.Deque([]),
    offerers: @deque.Deque([]),
    completion_waiters: @deque.Deque([]),
    state: Open,
    shutdown_cond: @cond_var.Cond(),
  }
}

///|
/// Create a bounded `Queue[A, E]` with true async suspending backpressure when full.
/// A `capacity` of `0` acts as a synchronous rendezvous queue requiring a waiting taker.
pub fn[A, E] Queue::bounded(capacity : Int32) -> Queue[A, E] {
  Queue::make_internal(Bounded, capacity)
}

///|
/// Create an unbounded `Queue[A, E]` whose offers never suspend.
pub fn[A, E] Queue::unbounded() -> Queue[A, E] {
  Queue::make_internal(Unbounded, -1)
}

///|
/// Create a dropping `Queue[A, E]` that rejects newly offered items when at `capacity`.
pub fn[A, E] Queue::dropping(capacity : Int32) -> Queue[A, E] {
  Queue::make_internal(Dropping, capacity)
}

///|
/// Create a sliding `Queue[A, E]` that evicts the oldest buffered item when at `capacity`.
pub fn[A, E] Queue::sliding(capacity : Int32) -> Queue[A, E] {
  Queue::make_internal(Sliding, capacity)
}

///|
/// Narrow this `Queue[A, E]` to its write-only `Enqueue[A, E]` capability view.
pub fn[A, E] Queue::as_enqueue(self : Queue[A, E]) -> Enqueue[A, E] {
  {
    offer_fn: item => self.offer(item),
    offer_all_fn: items => self.offer_all(items),
    try_offer_fn: item => self.try_offer(item),
    end_fn: () => self.end(),
    fail_fn: err => self.fail(err),
    fail_cause_fn: cause => self.fail_cause(cause),
    shutdown_fn: () => self.shutdown(),
    await_shutdown_fn: () => self.await_shutdown(),
    is_shutdown_fn: () => self.is_shutdown(),
    size_fn: () => self.size(),
    capacity_fn: () => self.capacity(),
    is_empty_fn: () => self.is_empty(),
    is_full_fn: () => self.is_full(),
    is_open_fn: () => self.is_open(),
  }
}

///|
/// Narrow this `Queue[A, E]` to its read-only `Dequeue[A, E]` capability view.
pub fn[A, E] Queue::as_dequeue(self : Queue[A, E]) -> Dequeue[A, E] {
  {
    poll_fn: () => self.poll(),
    peek_fn: () => self.peek(),
    take_fn: () => self.take(),
    take_all_fn: () => self.take_all(),
    clear_fn: () => self.clear(),
    take_up_to_fn: max => self.take_up_to(max),
    take_between_fn: (min, max) => self.take_between(min, max),
    take_n_fn: n => self.take_n(n),
    shutdown_fn: () => self.shutdown(),
    await_shutdown_fn: () => self.await_shutdown(),
    await_completion_fn: () => self.await_completion(),
    is_shutdown_fn: () => self.is_shutdown(),
    is_done_fn: () => self.is_done(),
    size_fn: () => self.size(),
    capacity_fn: () => self.capacity(),
    is_empty_fn: () => self.is_empty(),
    is_full_fn: () => self.is_full(),
  }
}

///|
fn[A, E] Queue::effective_capacity(self : Queue[A, E]) -> Int32 {
  if self.capacity == 0 {
    self.takers.length()
  } else {
    self.capacity
  }
}

///|
fn[A, E] Queue::wake_takers(self : Queue[A, E]) -> Unit {
  match self.state {
    Closed(_) | Closing(_) =>
      for i in 0..<self.takers.length() {
        let t = self.takers[i]
        if !t.cancelled {
          t.cond.signal()
        }
      }
    Open => {
      let mut budget = self.messages.length()
      if budget <= 0 {
        return
      }
      for i in 0..<self.takers.length() {
        let t = self.takers[i]
        if t.cancelled {
          continue
        }
        let need = if t.min_items <= 0 { 1 } else { t.min_items }
        if need <= budget {
          t.cond.signal()
          budget = budget - need
          if budget <= 0 {
            break
          }
        }
      }
    }
  }
}

///|
fn[A, E] Queue::wake_offerers(self : Queue[A, E]) -> Unit {
  match self.state {
    Closed(_) =>
      for i in 0..<self.offerers.length() {
        let o = self.offerers[i]
        if !o.cancelled {
          o.cond.signal()
        }
      }
    Open | Closing(_) =>
      match self.strategy {
        Unbounded =>
          for i in 0..<self.offerers.length() {
            let o = self.offerers[i]
            if !o.cancelled {
              o.cond.signal()
            }
          }
        _ => {
          let mut free = self.effective_capacity() - self.messages.length()
          if free <= 0 {
            return
          }
          for i in 0..<self.offerers.length() {
            let o = self.offerers[i]
            if o.cancelled {
              continue
            }
            o.cond.signal()
            free = free - 1
            if free <= 0 {
              break
            }
          }
        }
      }
  }
}

///|
fn[A, E] Queue::wake_completion_waiters(self : Queue[A, E]) -> Unit {
  for i in 0..<self.completion_waiters.length() {
    let w = self.completion_waiters[i]
    if !w.cancelled {
      w.cond.signal()
    }
  }
}

///|
fn[A, E] Queue::check_closing_to_done(self : Queue[A, E]) -> Unit {
  if self.state is Closing(term) && self.offerers.is_empty() {
    if self.messages.is_empty() {
      self.state = Closed(term)
      self.wake_takers()
      self.wake_completion_waiters()
      self.shutdown_cond.broadcast()
    } else {
      // Last parked offerer exited while Closing with buffered items remaining:
      // wake parked take_between waiters so they can drain the partial batch.
      self.wake_takers()
    }
  }
}

///|
/// Return the number of items currently buffered in this queue.
pub fn[A, E] Queue::size(self : Queue[A, E]) -> Int32 {
  self.messages.length()
}

///|
/// Return `Some(capacity)` for bounded/dropping/sliding queues, or `None` for unbounded queues.
pub fn[A, E] Queue::capacity(self : Queue[A, E]) -> Int32? {
  match self.strategy {
    Unbounded => None
    _ => Some(self.capacity)
  }
}

///|
/// Return `true` when the queue buffer is empty.
pub fn[A, E] Queue::is_empty(self : Queue[A, E]) -> Bool {
  self.messages.is_empty()
}

///|
/// Return `true` when a finite-capacity queue has reached its capacity.
/// Always returns `false` for unbounded queues.
pub fn[A, E] Queue::is_full(self : Queue[A, E]) -> Bool {
  match self.strategy {
    Unbounded => false
    _ => self.messages.length() >= self.capacity
  }
}

///|
/// Return `true` when this queue has reached a terminal closed/shutdown state.
pub fn[A, E] Queue::is_shutdown(self : Queue[A, E]) -> Bool {
  self.state is Closed(_)
}

///|
/// Return `true` when this queue is done (ended and drained, failed and drained, or shut down).
pub fn[A, E] Queue::is_done(self : Queue[A, E]) -> Bool {
  self.state is Closed(_)
}

///|
/// Return `true` while this queue still accepts offers, i.e. it has not been ended,
/// failed, interrupted or shut down. Lets a producer tell a `Dropping` rejection
/// (`offer` returns `false` while the queue is still open) from a closed queue.
pub fn[A, E] Queue::is_open(self : Queue[A, E]) -> Bool {
  self.state is Open
}

///|
/// Return the number of taker fibers currently parked on this queue.
pub fn[A, E] Queue::pending_takers(self : Queue[A, E]) -> Int32 {
  self.takers.length()
}

///|
/// Return the number of offerer fibers currently parked on this queue.
pub fn[A, E] Queue::pending_offerers(self : Queue[A, E]) -> Int32 {
  self.offerers.length()
}

///|
/// Attempt to offer `item` immediately without suspending.
/// Returns `true` if accepted (or evicted-and-inserted in `Sliding` mode), `false` otherwise.
pub fn[A, E] Queue::try_offer(self : Queue[A, E], item : A) -> Bool {
  if !(self.state is Open) {
    return false
  }
  match self.strategy {
    Unbounded => {
      self.messages.push_back(item)
      self.wake_takers()
      true
    }
    Dropping =>
      if self.capacity <= 0 || self.messages.length() >= self.capacity {
        false
      } else {
        self.messages.push_back(item)
        self.wake_takers()
        true
      }
    Sliding => {
      if self.capacity <= 0 {
        if self.takers.is_empty() {
          return true
        }
        self.messages.push_back(item)
        while self.messages.length() > self.takers.length() {
          ignore(self.messages.pop_front())
        }
        self.wake_takers()
        return true
      }
      if self.messages.length() >= self.capacity {
        ignore(self.messages.pop_front())
      }
      self.messages.push_back(item)
      self.wake_takers()
      true
    }
    Bounded => {
      let eff_cap = self.effective_capacity()
      if self.offerers.is_empty() && self.messages.length() < eff_cap {
        self.messages.push_back(item)
        self.wake_takers()
        true
      } else {
        false
      }
    }
  }
}

///|
/// Offer `item` to this queue. In `Bounded` mode, suspends cancellably until space is
/// available or the queue shuts down. Returns `true` if accepted, `false` if dropped,
/// closed, or cancelled while waiting.
pub async fn[A, E] Queue::offer(self : Queue[A, E], item : A) -> Bool noraise {
  if self.try_offer(item) {
    return true
  }
  if !(self.state is Open) || !(self.strategy is Bounded) {
    return false
  }
  let wid = next_waiter_id()
  let waiter : QueueOfferWaiter = {
    id: wid,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.offerers.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_offer_waiter(self.offerers, wid)
    self.wake_offerers()
    self.check_closing_to_done()
  }
  for ;; {
    if @async.is_being_cancelled() || self.state is Closed(_) {
      return false
    }
    let eff_cap = self.effective_capacity()
    if self.messages.length() < eff_cap {
      self.messages.push_back(item)
      self.wake_takers()
      return true
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Offer all elements of `items` to this queue, waking all satisfiable takers in batch.
/// Returns the array of items that could not be accepted (`[]` when all were offered).
pub async fn[A, E] Queue::offer_all(
  self : Queue[A, E],
  items : ArrayView[A],
) -> Array[A] noraise {
  if items.is_empty() {
    return []
  }
  if !(self.state is Open) {
    return items.to_owned()
  }
  match self.strategy {
    Unbounded => {
      for item in items {
        self.messages.push_back(item)
      }
      self.wake_takers()
      []
    }
    Sliding => {
      for item in items {
        self.messages.push_back(item)
      }
      let limit = if self.capacity <= 0 {
        self.takers.length()
      } else {
        self.capacity
      }
      while self.messages.length() > limit {
        ignore(self.messages.pop_front())
      }
      self.wake_takers()
      []
    }
    Dropping => {
      let remaining : Array[A] = []
      let mut pushed = false
      for item in items {
        if self.capacity > 0 && self.messages.length() < self.capacity {
          self.messages.push_back(item)
          pushed = true
        } else {
          remaining.push(item)
        }
      }
      if pushed {
        self.wake_takers()
      }
      remaining
    }
    Bounded => {
      let mut idx = 0
      if self.offerers.is_empty() {
        let mut pushed = false
        while idx < items.length() &&
              self.messages.length() < self.effective_capacity() {
          self.messages.push_back(items[idx])
          idx = idx + 1
          pushed = true
        }
        if pushed {
          self.wake_takers()
        }
        if idx >= items.length() {
          return []
        }
      }
      let wid = next_waiter_id()
      let waiter : QueueOfferWaiter = {
        id: wid,
        cond: @cond_var.Cond(),
        cancelled: false,
      }
      self.offerers.push_back(waiter)
      defer {
        waiter.cancelled = true
        remove_offer_waiter(self.offerers, wid)
        self.wake_offerers()
        self.check_closing_to_done()
      }
      for ;; {
        if @async.is_being_cancelled() || self.state is Closed(_) {
          return items[idx:].to_owned()
        }
        let mut pushed = false
        while idx < items.length() &&
              self.messages.length() < self.effective_capacity() {
          self.messages.push_back(items[idx])
          idx = idx + 1
          pushed = true
        }
        if pushed {
          self.wake_takers()
        }
        if idx >= items.length() {
          return []
        }
        let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
          _ => None
        }
        if w is None {
          return items[idx:].to_owned()
        }
      }
    }
  }
}

///|
/// Non-blocking pop of the oldest item in O(1), waking a freed offerer if applicable.
pub fn[A, E] Queue::poll(self : Queue[A, E]) -> A? {
  match self.messages.pop_front() {
    Some(item) => {
      self.wake_offerers()
      self.check_closing_to_done()
      Some(item)
    }
    None => None
  }
}

///|
/// Non-blocking peek at the oldest buffered item without removing it.
pub fn[A, E] Queue::peek(self : Queue[A, E]) -> A? {
  self.messages.front()
}

///|
/// Non-blocking drain of all currently buffered items in FIFO order, waking all freed offerers.
pub fn[A, E] Queue::take_all(self : Queue[A, E]) -> Array[A] {
  let out : Array[A] = []
  while self.messages.pop_front() is Some(item) {
    out.push(item)
  }
  if !out.is_empty() {
    self.wake_offerers()
    self.check_closing_to_done()
  }
  out
}

///|
/// Non-blocking clear draining all currently buffered items in FIFO order and waking freed offerers.
pub fn[A, E] Queue::clear(self : Queue[A, E]) -> Array[A] {
  self.take_all()
}

///|
/// Non-blocking drain of up to `max` currently buffered items in FIFO order, waking freed offerers.
pub fn[A, E] Queue::take_up_to(self : Queue[A, E], max : Int32) -> Array[A] {
  if max <= 0 {
    return []
  }
  let out : Array[A] = []
  let mut count = 0
  while count < max && self.messages.pop_front() is Some(item) {
    out.push(item)
    count = count + 1
  }
  if !out.is_empty() {
    self.wake_offerers()
    self.check_closing_to_done()
  }
  out
}

///|
/// Suspend cancellably until an item is available or the queue reaches a terminal state.
/// Physically removes cancelled takers in `defer` for zero memory retention.
pub async fn[A, E] Queue::take(self : Queue[A, E]) -> QueueItem[A, E] noraise {
  if self.takers.is_empty() {
    match self.poll() {
      Some(item) => return QueueItem::Value(item)
      None => ()
    }
  }
  if self.state is Closed(term) {
    return terminal_to_item(term)
  }
  let wid = next_waiter_id()
  let waiter : QueueTakerWaiter = {
    id: wid,
    min_items: 1,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.takers.push_back(waiter)
  if self.capacity == 0 {
    self.wake_offerers()
  }
  defer {
    waiter.cancelled = true
    remove_taker_waiter(self.takers, wid)
    self.wake_takers()
  }
  for ;; {
    match self.poll() {
      Some(item) => return QueueItem::Value(item)
      None => ()
    }
    if self.state is Closed(term) {
      return terminal_to_item(term)
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return QueueItem::Interrupted(UserRequested("queue take cancelled"))
    }
  }
}

///|
/// Suspend cancellably until at least `min` items are available (or the queue closes with
/// remaining items), then return up to `max` items in FIFO order.
pub async fn[A, E] Queue::take_between(
  self : Queue[A, E],
  min : Int32,
  max : Int32,
) -> QueueItem[Array[A], E] noraise {
  if max <= 0 || min > max {
    if self.state is Closed(term) {
      return terminal_to_item(term)
    }
    return QueueItem::Value([])
  }
  if min <= 0 {
    if !self.messages.is_empty() {
      return QueueItem::Value(self.take_up_to(max))
    }
    if self.state is Closed(term) {
      return terminal_to_item(term)
    }
    return QueueItem::Value([])
  }
  // When min exceeds finite buffer capacity, accumulate incrementally across offers
  // so bounded queues never deadlock waiting for more items than can fit at once.
  let incremental = self.capacity >= 0 && min > self.capacity
  if incremental {
    if self.state is Closed(term) {
      return terminal_to_item(term)
    }
    let acc : Array[A] = []
    let wid = next_waiter_id()
    let waiter : QueueTakerWaiter = {
      id: wid,
      min_items: 1,
      cond: @cond_var.Cond(),
      cancelled: false,
    }
    self.takers.push_back(waiter)
    if self.capacity == 0 {
      self.wake_offerers()
    }
    defer {
      waiter.cancelled = true
      remove_taker_waiter(self.takers, wid)
      self.wake_takers()
    }
    for ;; {
      let want = max - acc.length()
      if want > 0 && !self.messages.is_empty() {
        let chunk = self.take_up_to(want)
        for x in chunk {
          acc.push(x)
        }
      }
      if acc.length() >= min {
        return QueueItem::Value(acc)
      }
      if self.state is Closing(_) &&
        self.messages.is_empty() &&
        self.offerers.is_empty() {
        self.check_closing_to_done()
      }
      if self.state is Closed(term) {
        if !(term is TerminalShutdown) && !acc.is_empty() {
          return QueueItem::Value(acc)
        }
        return terminal_to_item(term)
      }
      let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
        _ => None
      }
      if w is None {
        let mut idx = acc.length() - 1
        while idx >= 0 {
          self.messages.push_front(acc[idx])
          idx = idx - 1
        }
        return QueueItem::Interrupted(
          UserRequested("queue take_between cancelled"),
        )
      }
    }
  }
  if self.takers.is_empty() && self.messages.length() >= min {
    return QueueItem::Value(self.take_up_to(max))
  }
  if self.state is Closing(_) &&
    !self.messages.is_empty() &&
    self.offerers.is_empty() {
    return QueueItem::Value(self.take_up_to(max))
  }
  if self.state is Closing(_) &&
    self.messages.is_empty() &&
    self.offerers.is_empty() {
    self.check_closing_to_done()
  }
  if self.state is Closed(term) {
    return terminal_to_item(term)
  }
  let wid = next_waiter_id()
  let waiter : QueueTakerWaiter = {
    id: wid,
    min_items: min,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.takers.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_taker_waiter(self.takers, wid)
    self.wake_takers()
  }
  for ;; {
    if self.messages.length() >= min {
      return QueueItem::Value(self.take_up_to(max))
    }
    if self.state is Closing(_) &&
      !self.messages.is_empty() &&
      self.offerers.is_empty() {
      return QueueItem::Value(self.take_up_to(max))
    }
    if self.state is Closing(_) &&
      self.messages.is_empty() &&
      self.offerers.is_empty() {
      self.check_closing_to_done()
    }
    if self.state is Closed(term) {
      return terminal_to_item(term)
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return QueueItem::Interrupted(
        UserRequested("queue take_between cancelled"),
      )
    }
  }
}

///|
/// Suspend cancellably until exactly `n` items are collected, or until the queue
/// ends/fails/shuts down (returning any partial items collected or the terminal `QueueItem`).
pub async fn[A, E] Queue::take_n(
  self : Queue[A, E],
  n : Int32,
) -> QueueItem[Array[A], E] noraise {
  if n <= 0 {
    return QueueItem::Value([])
  }
  self.take_between(n, n)
}

///|
fn[A, E] Queue::begin_close(
  self : Queue[A, E],
  term : QueueTerminal[E],
) -> Bool {
  if !(self.state is Open) {
    return false
  }
  if self.messages.is_empty() && self.offerers.is_empty() {
    self.state = Closed(term)
    self.wake_takers()
    self.wake_completion_waiters()
    self.shutdown_cond.broadcast()
  } else {
    self.state = Closing(term)
    self.wake_takers()
  }
  true
}

///|
/// Gracefully complete this queue: stops accepting new offers while allowing buffered
/// items to drain, after which subsequent takes observe `QueueItem::Done`.
pub fn[A, E] Queue::end(self : Queue[A, E]) -> Bool {
  self.begin_close(TerminalDone)
}

///|
/// Gracefully fail this queue with typed error `err`: stops accepting new offers while
/// allowing buffered items to drain, after which takes observe `QueueItem::Failed`.
pub fn[A, E] Queue::fail(self : Queue[A, E], err : E) -> Bool {
  self.begin_close(TerminalFailed(@Concurrent.Cause::fail(err)))
}

///|
/// Gracefully fail this queue with a lossless `@Concurrent.Cause[E]`.
pub fn[A, E] Queue::fail_cause(
  self : Queue[A, E],
  cause : @Concurrent.Cause[E],
) -> Bool {
  self.begin_close(TerminalFailed(cause))
}

///|
/// Immediately shut down this queue, clearing buffered items and waking/interrupting
/// all parked offerers and takers. Returns `true` if this call shut down the queue.
pub fn[A, E] Queue::shutdown(self : Queue[A, E]) -> Bool {
  if self.state is Closed(_) {
    return false
  }
  self.messages.clear()
  self.state = Closed(TerminalShutdown)
  self.wake_offerers()
  self.wake_takers()
  self.wake_completion_waiters()
  self.shutdown_cond.broadcast()
  true
}

///|
/// Suspend cancellably until this queue reaches its terminal closed/shutdown state.
/// Returns `true` once shut down, or `false` if cancelled while waiting.
pub async fn[A, E] Queue::await_shutdown(self : Queue[A, E]) -> Bool noraise {
  for ;; {
    if self.is_shutdown() {
      return true
    }
    let w = @async.handle_cancellation(() => self.shutdown_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Suspend cancellably until this queue is done (ended and drained, failed and drained,
/// or shut down), physically removing cancelled waiters via `defer` for zero leak retention.
/// Returns `true` once completed, or `false` if cancelled while waiting.
pub async fn[A, E] Queue::await_completion(self : Queue[A, E]) -> Bool noraise {
  if self.is_done() {
    return true
  }
  let wid = next_waiter_id()
  let waiter : QueueOfferWaiter = {
    id: wid,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.completion_waiters.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_offer_waiter(self.completion_waiters, wid)
  }
  for ;; {
    if self.is_done() {
      return true
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Immediately wake parked queue takers without waiting for a deferred scheduling
/// tick (Effect `Queue.flushUnsafe` parity).
pub fn[A, E] Queue::flush_unsafe(self : Queue[A, E]) -> Unit {
  self.wake_takers()
}

///|
/// Wake parked queue takers so buffered items or terminal completion are observed
/// immediately (Effect `Queue.flush` parity).
pub fn[A, E] Queue::flush(self : Queue[A, E]) -> Unit {
  self.flush_unsafe()
}

///|
/// Suspend cancellably until this queue reaches its done state (ended/failed and drained,
/// or shut down; Effect `Queue.await` parity).
pub async fn[A, E] Queue::wait(self : Queue[A, E]) -> Bool noraise {
  self.await_completion()
}

///|
/// Suspend cancellably until this queue reaches its done state (ended/failed and drained,
/// or shut down), surfacing the terminal failure cause when failed (Effect Queue.await parity).
pub async fn[A, E] Queue::await_exit(
  self : Queue[A, E],
) -> @Concurrent.Exit[Unit, E] noraise {
  let ok = self.await_completion()
  if !ok {
    return @Concurrent.Exit::interrupt(
      UserRequested("Queue::await_exit cancelled"),
    )
  }
  match self.state {
    Closed(TerminalFailed(cause)) => @Concurrent.Exit::ExitFailure(cause)
    _ => @Concurrent.Exit::succeed(())
  }
}

// --- Enqueue[A, E] capability methods ---

///|
/// Contravariantly adapt this write-only `Enqueue[A, E]` view to accept values of type `B`
/// by applying `f` before enqueueing into the underlying queue.
pub fn[A, B, E] Enqueue::contramap(
  self : Enqueue[A, E],
  f : (B) -> A,
) -> Enqueue[B, E] {
  {
    offer_fn: item => (self.offer_fn)(f(item)),
    offer_all_fn: items => {
      if items.is_empty() {
        return []
      }
      let mapped : Array[A] = Array(capacity=items.length())
      for item in items {
        mapped.push(f(item))
      }
      let remaining_a = (self.offer_all_fn)(mapped[:])
      let rem = remaining_a.length()
      if rem == 0 {
        return []
      }
      let accepted = items.length() - rem
      if accepted <= 0 {
        return items.to_owned()
      }
      items[accepted:].to_owned()
    },
    try_offer_fn: item => (self.try_offer_fn)(f(item)),
    end_fn: self.end_fn,
    fail_fn: self.fail_fn,
    fail_cause_fn: self.fail_cause_fn,
    shutdown_fn: self.shutdown_fn,
    await_shutdown_fn: self.await_shutdown_fn,
    is_shutdown_fn: self.is_shutdown_fn,
    size_fn: self.size_fn,
    capacity_fn: self.capacity_fn,
    is_empty_fn: self.is_empty_fn,
    is_full_fn: self.is_full_fn,
    is_open_fn: self.is_open_fn,
  }
}

///|
/// Offer `item` through this write-only `Enqueue[A, E]` view.
pub async fn[A, E] Enqueue::offer(
  self : Enqueue[A, E],
  item : A,
) -> Bool noraise {
  (self.offer_fn)(item)
}

///|
/// Offer all elements of `items` through this write-only `Enqueue[A, E]` view.
pub async fn[A, E] Enqueue::offer_all(
  self : Enqueue[A, E],
  items : ArrayView[A],
) -> Array[A] noraise {
  (self.offer_all_fn)(items)
}

///|
/// Non-blocking offer through this write-only `Enqueue[A, E]` view.
pub fn[A, E] Enqueue::try_offer(self : Enqueue[A, E], item : A) -> Bool {
  (self.try_offer_fn)(item)
}

///|
/// Gracefully end the underlying queue.
pub fn[A, E] Enqueue::end(self : Enqueue[A, E]) -> Bool {
  (self.end_fn)()
}

///|
/// Gracefully fail the underlying queue with `err`.
pub fn[A, E] Enqueue::fail(self : Enqueue[A, E], err : E) -> Bool {
  (self.fail_fn)(err)
}

///|
/// Gracefully fail the underlying queue with `cause`.
pub fn[A, E] Enqueue::fail_cause(
  self : Enqueue[A, E],
  cause : @Concurrent.Cause[E],
) -> Bool {
  (self.fail_cause_fn)(cause)
}

///|
/// Shut down the underlying queue immediately.
pub fn[A, E] Enqueue::shutdown(self : Enqueue[A, E]) -> Bool {
  (self.shutdown_fn)()
}

///|
/// Await shutdown of the underlying queue.
pub async fn[A, E] Enqueue::await_shutdown(
  self : Enqueue[A, E],
) -> Bool noraise {
  (self.await_shutdown_fn)()
}

///|
/// Return `true` if the underlying queue is shut down.
pub fn[A, E] Enqueue::is_shutdown(self : Enqueue[A, E]) -> Bool {
  (self.is_shutdown_fn)()
}

///|
/// Return current buffered size of the underlying queue.
pub fn[A, E] Enqueue::size(self : Enqueue[A, E]) -> Int32 {
  (self.size_fn)()
}

///|
/// Return capacity of the underlying queue (`None` when unbounded).
pub fn[A, E] Enqueue::capacity(self : Enqueue[A, E]) -> Int32? {
  (self.capacity_fn)()
}

///|
/// Return `true` when the underlying queue is empty.
pub fn[A, E] Enqueue::is_empty(self : Enqueue[A, E]) -> Bool {
  (self.is_empty_fn)()
}

///|
/// Return `true` when the underlying queue is full.
pub fn[A, E] Enqueue::is_full(self : Enqueue[A, E]) -> Bool {
  (self.is_full_fn)()
}

///|
/// Return `true` while the underlying queue still accepts offers (see `Queue::is_open`).
pub fn[A, E] Enqueue::is_open(self : Enqueue[A, E]) -> Bool {
  (self.is_open_fn)()
}

// --- Dequeue[A, E] capability methods ---

///|
/// Covariantly adapt this read-only `Dequeue[A, E]` view so every dequeued element
/// is transformed by `f`.
pub fn[A, B, E] Dequeue::map(
  self : Dequeue[A, E],
  f : (A) -> B,
) -> Dequeue[B, E] {
  {
    poll_fn: () => (self.poll_fn)().map(f),
    peek_fn: () => (self.peek_fn)().map(f),
    take_fn: () => map_queue_item((self.take_fn)(), f),
    take_all_fn: () => (self.take_all_fn)().map(f),
    clear_fn: () => (self.clear_fn)().map(f),
    take_up_to_fn: max => (self.take_up_to_fn)(max).map(f),
    take_between_fn: (min, max) => {
      map_queue_item((self.take_between_fn)(min, max), xs => xs.map(f))
    },
    take_n_fn: n => map_queue_item((self.take_n_fn)(n), xs => xs.map(f)),
    shutdown_fn: self.shutdown_fn,
    await_shutdown_fn: self.await_shutdown_fn,
    await_completion_fn: self.await_completion_fn,
    is_shutdown_fn: self.is_shutdown_fn,
    is_done_fn: self.is_done_fn,
    size_fn: self.size_fn,
    capacity_fn: self.capacity_fn,
    is_empty_fn: self.is_empty_fn,
    is_full_fn: self.is_full_fn,
  }
}

///|
/// Non-blocking poll through this read-only `Dequeue[A, E]` view.
pub fn[A, E] Dequeue::poll(self : Dequeue[A, E]) -> A? {
  (self.poll_fn)()
}

///|
/// Non-blocking peek through this read-only `Dequeue[A, E]` view.
pub fn[A, E] Dequeue::peek(self : Dequeue[A, E]) -> A? {
  (self.peek_fn)()
}

///|
/// Suspend cancellably to take one item through this read-only `Dequeue[A, E]` view.
pub async fn[A, E] Dequeue::take(
  self : Dequeue[A, E],
) -> QueueItem[A, E] noraise {
  (self.take_fn)()
}

///|
/// Non-blocking drain of all buffered items through this read-only `Dequeue[A, E]` view.
pub fn[A, E] Dequeue::take_all(self : Dequeue[A, E]) -> Array[A] {
  (self.take_all_fn)()
}

///|
/// Non-blocking clear draining all buffered items through this `Dequeue[A, E]` view.
pub fn[A, E] Dequeue::clear(self : Dequeue[A, E]) -> Array[A] {
  (self.clear_fn)()
}

///|
/// Non-blocking drain of up to `max` buffered items through this read-only `Dequeue[A, E]` view.
pub fn[A, E] Dequeue::take_up_to(self : Dequeue[A, E], max : Int32) -> Array[A] {
  (self.take_up_to_fn)(max)
}

///|
/// Suspend cancellably to take between `min` and `max` items through this `Dequeue[A, E]` view.
pub async fn[A, E] Dequeue::take_between(
  self : Dequeue[A, E],
  min : Int32,
  max : Int32,
) -> QueueItem[Array[A], E] noraise {
  (self.take_between_fn)(min, max)
}

///|
/// Suspend cancellably to take `n` items (or partial/terminal on end/fail/shutdown)
/// through this `Dequeue[A, E]` view.
pub async fn[A, E] Dequeue::take_n(
  self : Dequeue[A, E],
  n : Int32,
) -> QueueItem[Array[A], E] noraise {
  (self.take_n_fn)(n)
}

///|
/// Shut down the underlying queue immediately.
pub fn[A, E] Dequeue::shutdown(self : Dequeue[A, E]) -> Bool {
  (self.shutdown_fn)()
}

///|
/// Await shutdown of the underlying queue.
pub async fn[A, E] Dequeue::await_shutdown(
  self : Dequeue[A, E],
) -> Bool noraise {
  (self.await_shutdown_fn)()
}

///|
/// Await completion (ended/failed and drained, or shut down) of the underlying queue.
pub async fn[A, E] Dequeue::await_completion(
  self : Dequeue[A, E],
) -> Bool noraise {
  (self.await_completion_fn)()
}

///|
/// Return `true` if the underlying queue is shut down.
pub fn[A, E] Dequeue::is_shutdown(self : Dequeue[A, E]) -> Bool {
  (self.is_shutdown_fn)()
}

///|
/// Return `true` if the underlying queue is done (ended/failed and drained, or shut down).
pub fn[A, E] Dequeue::is_done(self : Dequeue[A, E]) -> Bool {
  (self.is_done_fn)()
}

///|
/// Return current buffered size of the underlying queue.
pub fn[A, E] Dequeue::size(self : Dequeue[A, E]) -> Int32 {
  (self.size_fn)()
}

///|
/// Return capacity of the underlying queue (`None` when unbounded).
pub fn[A, E] Dequeue::capacity(self : Dequeue[A, E]) -> Int32? {
  (self.capacity_fn)()
}

///|
/// Return `true` when the underlying queue is empty.
pub fn[A, E] Dequeue::is_empty(self : Dequeue[A, E]) -> Bool {
  (self.is_empty_fn)()
}

///|
/// Return `true` when the underlying queue is full.
pub fn[A, E] Dequeue::is_full(self : Dequeue[A, E]) -> Bool {
  (self.is_full_fn)()
}

// ============================================================================
// Effect v4 BackpressurePubSub[A]
// ============================================================================

///|
priv struct PubSubWaiter {
  id : UInt64
  cond : @cond_var.Cond
  mut cancelled : Bool
}

///|
priv struct PubSubSubState[A] {
  id : UInt64
  replay : @deque.Deque[A]
  buffer : @deque.Deque[A]
  takers : @deque.Deque[PubSubWaiter]
  mut unsubscribed : Bool
}

///|
let next_pubsub_sub_id : Ref[UInt64] = Ref::new(1UL)

///|
fn remove_pubsub_waiter(
  waiters : @deque.Deque[PubSubWaiter],
  id : UInt64,
) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  if waiters[0].id == id {
    ignore(waiters.pop_front())
    return
  }
  if waiters[len - 1].id == id {
    ignore(waiters.pop_back())
    return
  }
  for i in 1..<(len - 1) {
    if waiters[i].id == id {
      ignore(waiters.remove(i))
      return
    }
  }
}

///|
fn[A] wake_sub_takers(sub : PubSubSubState[A], wake_all : Bool) -> Unit {
  if wake_all {
    for i in 0..<sub.takers.length() {
      let t = sub.takers[i]
      if !t.cancelled {
        t.cond.signal()
      }
    }
    return
  }
  let mut avail = sub.replay.length() + sub.buffer.length()
  if avail <= 0 {
    return
  }
  for i in 0..<sub.takers.length() {
    let t = sub.takers[i]
    if t.cancelled {
      continue
    }
    t.cond.signal()
    avail = avail - 1
    if avail <= 0 {
      break
    }
  }
}

///|
/// Broadcast fan-out hub with true per-subscriber backpressure (`Bounded`), `Dropping`,
/// `Sliding`, `Unbounded`, and configurable replay windows for late subscribers
/// (Effect v4 `PubSub[A]`).
pub struct BackpressurePubSub[A] {
  priv strategy : QueueStrategy
  priv capacity : Int32
  priv mut replay_size : Int32
  priv replay_buf : @deque.Deque[A]
  priv subscribers : Map[UInt64, PubSubSubState[A]]
  priv publishers : @deque.Deque[PubSubWaiter]
  priv mut ended_value : A?
  priv mut closed : Bool
  priv shutdown_cond : @cond_var.Cond
}

///|
/// Canonical Effect-v4 alias for `BackpressurePubSub[A]`.
pub type PubSub[A] = BackpressurePubSub[A]

///|
/// Active subscription handle returned by `BackpressurePubSub::subscribe` or `subscribe_scoped`.
pub struct PubSubSubscription[A] {
  priv pubsub : BackpressurePubSub[A]
  priv state : PubSubSubState[A]
}

///|
fn[A] BackpressurePubSub::make(
  strategy : QueueStrategy,
  capacity : Int32,
) -> BackpressurePubSub[A] {
  let cap = match strategy {
    Unbounded => -1
    _ => if capacity < 1 { 1 } else { capacity }
  }
  {
    strategy,
    capacity: cap,
    replay_size: 0,
    replay_buf: @deque.Deque([]),
    subscribers: Map([]),
    publishers: @deque.Deque([]),
    ended_value: None,
    closed: false,
    shutdown_cond: @cond_var.Cond(),
  }
}

///|
/// Create a bounded `BackpressurePubSub[A]` where `publish` suspends until every active
/// subscriber has space in its buffer of size `capacity` (clamped to `>= 1`).
pub fn[A] BackpressurePubSub::bounded(
  capacity : Int32,
) -> BackpressurePubSub[A] {
  BackpressurePubSub::make(Bounded, capacity)
}

///|
/// Create a dropping `BackpressurePubSub[A]` that drops published messages whenever
/// any active subscriber buffer has reached `capacity` (clamped to `>= 1`).
pub fn[A] BackpressurePubSub::dropping(
  capacity : Int32,
) -> BackpressurePubSub[A] {
  BackpressurePubSub::make(Dropping, capacity)
}

///|
/// Create a sliding `BackpressurePubSub[A]` that evicts the oldest message from any
/// full subscriber buffer of size `capacity` (clamped to `>= 1`).
pub fn[A] BackpressurePubSub::sliding(
  capacity : Int32,
) -> BackpressurePubSub[A] {
  BackpressurePubSub::make(Sliding, capacity)
}

///|
/// Create an unbounded `BackpressurePubSub[A]` whose publishes never suspend.
pub fn[A] BackpressurePubSub::unbounded() -> BackpressurePubSub[A] {
  BackpressurePubSub::make(Unbounded, -1)
}

///|
/// Create a bounded `BackpressurePubSub[A]` with optional `replay` buffer size
/// (Effect `PubSub.makeAtomicBounded` parity).
pub fn[A] BackpressurePubSub::make_atomic_bounded(
  capacity : Int32,
  replay~ : Int32 = 0,
) -> BackpressurePubSub[A] {
  let ps = BackpressurePubSub::bounded(capacity)
  if replay > 0 {
    ps.with_replay(replay)
  } else {
    ps
  }
}

///|
/// Create an unbounded `BackpressurePubSub[A]` with optional `replay` buffer size
/// (Effect `PubSub.makeAtomicUnbounded` parity).
pub fn[A] BackpressurePubSub::make_atomic_unbounded(
  replay~ : Int32 = 0,
) -> BackpressurePubSub[A] {
  let ps = BackpressurePubSub::unbounded()
  if replay > 0 {
    ps.with_replay(replay)
  } else {
    ps
  }
}

///|
/// Configure a replay buffer retaining the most recent `replay_size` published messages
/// for newly attached subscribers, returning `self` for fluent chaining.
pub fn[A] BackpressurePubSub::with_replay(
  self : BackpressurePubSub[A],
  replay_size : Int32,
) -> BackpressurePubSub[A] {
  let n = if replay_size < 0 { 0 } else { replay_size }
  self.replay_size = n
  while self.replay_buf.length() > n {
    ignore(self.replay_buf.pop_front())
  }
  self
}

///|
fn[A] BackpressurePubSub::all_subscribers_have_space(
  self : BackpressurePubSub[A],
) -> Bool {
  if self.subscribers.is_empty() {
    return true
  }
  let mut ok = true
  self.subscribers.each((_id, sub) => {
    if sub.buffer.length() >= self.capacity {
      ok = false
    }
  })
  ok
}

///|
fn[A] BackpressurePubSub::min_free_space(self : BackpressurePubSub[A]) -> Int32 {
  if self.subscribers.is_empty() {
    return self.publishers.length()
  }
  let mut min_free = self.capacity
  self.subscribers.each((_id, sub) => {
    let free = self.capacity - sub.buffer.length()
    if free < min_free {
      min_free = free
    }
  })
  min_free
}

///|
fn[A] BackpressurePubSub::wake_publishers(self : BackpressurePubSub[A]) -> Unit {
  if self.closed || self.ended_value is Some(_) {
    for i in 0..<self.publishers.length() {
      let p = self.publishers[i]
      if !p.cancelled {
        p.cond.signal()
      }
    }
    return
  }
  if !(self.strategy is Bounded) {
    return
  }
  let mut free = self.min_free_space()
  if free <= 0 {
    return
  }
  for i in 0..<self.publishers.length() {
    let p = self.publishers[i]
    if p.cancelled {
      continue
    }
    p.cond.signal()
    free = free - 1
    if free <= 0 {
      break
    }
  }
}

///|
fn[A] BackpressurePubSub::record_replay(
  self : BackpressurePubSub[A],
  item : A,
) -> Unit {
  if self.replay_size <= 0 {
    return
  }
  while self.replay_buf.length() >= self.replay_size {
    ignore(self.replay_buf.pop_front())
  }
  self.replay_buf.push_back(item)
}

///|
fn[A] BackpressurePubSub::deliver_to_all(
  self : BackpressurePubSub[A],
  item : A,
) -> Unit {
  self.record_replay(item)
  self.subscribers.each((_id, sub) => {
    if self.strategy is Sliding && sub.buffer.length() >= self.capacity {
      ignore(sub.buffer.pop_front())
    }
    sub.buffer.push_back(item)
    wake_sub_takers(sub, false)
  })
}

///|
/// Attempt to publish `item` immediately without suspending.
/// Returns `true` if delivered, `false` if closed or full under `Bounded`/`Dropping`.
pub fn[A] BackpressurePubSub::try_publish(
  self : BackpressurePubSub[A],
  item : A,
) -> Bool {
  if self.closed || self.ended_value is Some(_) {
    return false
  }
  match self.strategy {
    Unbounded | Sliding => {
      self.deliver_to_all(item)
      true
    }
    Dropping =>
      if self.all_subscribers_have_space() {
        self.deliver_to_all(item)
        true
      } else {
        false
      }
    Bounded =>
      if self.publishers.is_empty() && self.all_subscribers_have_space() {
        self.deliver_to_all(item)
        true
      } else {
        false
      }
  }
}

///|
/// Publish `item` to all active subscribers. In `Bounded` mode, suspends cancellably
/// until every active subscriber has space (or slow subscribers unsubscribe / pubsub shuts down).
pub async fn[A] BackpressurePubSub::publish(
  self : BackpressurePubSub[A],
  item : A,
) -> Bool noraise {
  if self.try_publish(item) {
    return true
  }
  if self.closed || self.ended_value is Some(_) || !(self.strategy is Bounded) {
    return false
  }
  let wid = next_waiter_id()
  let waiter : PubSubWaiter = {
    id: wid,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.publishers.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_pubsub_waiter(self.publishers, wid)
    self.wake_publishers()
  }
  for ;; {
    if self.closed || self.ended_value is Some(_) {
      return false
    }
    if self.all_subscribers_have_space() {
      self.deliver_to_all(item)
      return true
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Publish every element of `items` in order. Returns `true` if all items were published,
/// or `false` if any item was dropped, cancelled, or rejected due to shutdown.
pub async fn[A] BackpressurePubSub::publish_all(
  self : BackpressurePubSub[A],
  items : ArrayView[A],
) -> Bool noraise {
  let mut all_ok = true
  for item in items {
    if !self.publish(item) {
      all_ok = false
      if self.closed || !(self.strategy is Dropping) {
        return false
      }
    }
  }
  all_ok
}

///|
/// Subscribe to this `BackpressurePubSub[A]`. Any configured replay window is immediately
/// copied into the new subscription before subsequent live messages.
pub fn[A] BackpressurePubSub::subscribe(
  self : BackpressurePubSub[A],
) -> PubSubSubscription[A] {
  let id = next_pubsub_sub_id.modify(cur => (cur, cur + 1UL))
  let replay : @deque.Deque[A] = @deque.Deque([])
  if !self.closed {
    for i in 0..<self.replay_buf.length() {
      replay.push_back(self.replay_buf[i])
    }
  }
  let state : PubSubSubState[A] = {
    id,
    replay,
    buffer: @deque.Deque([]),
    takers: @deque.Deque([]),
    unsubscribed: self.closed,
  }
  if !self.closed {
    self.subscribers[id] = state
  }
  { pubsub: self, state, }
}

///|
/// Subscribe to this `BackpressurePubSub[A]` and register an automatic `unsubscribe()`
/// finalizer on `scope`. When `scope` closes, the subscription detaches and immediately
/// wakes any publisher blocked on this subscriber!
pub fn[A] BackpressurePubSub::subscribe_scoped(
  self : BackpressurePubSub[A],
  scope : @Async.AsyncScope,
) -> Result[PubSubSubscription[A], String] {
  if scope.is_closed() {
    return Err("cannot subscribe to pubsub: async scope already closed")
  }
  let sub = self.subscribe()
  match
    scope.add_finalizer("pubsub-subscription", _exit => {
      sub.unsubscribe()
      Ok(())
    }) {
    Ok(_) => Ok(sub)
    Err(msg) => {
      sub.unsubscribe()
      Err(msg)
    }
  }
}

///|
/// Return the number of currently active subscribers.
pub fn[A] BackpressurePubSub::subscriber_count(
  self : BackpressurePubSub[A],
) -> Int32 {
  self.subscribers.length()
}

///|
/// Return the number of publishers currently parked waiting for backpressure space.
pub fn[A] BackpressurePubSub::pending_publishers(
  self : BackpressurePubSub[A],
) -> Int32 {
  self.publishers.length()
}

///|
/// Return `true` when this `BackpressurePubSub[A]` has been shut down.
pub fn[A] BackpressurePubSub::is_shutdown(self : BackpressurePubSub[A]) -> Bool {
  self.closed
}

///|
/// Return `true` while this `BackpressurePubSub[A]` still accepts publishes, i.e. it
/// has been neither ended nor shut down. Lets a publisher tell a `Dropping` rejection
/// (`publish` returns `false` while the hub is still open) from a closed hub.
pub fn[A] BackpressurePubSub::is_open(self : BackpressurePubSub[A]) -> Bool {
  !self.closed && self.ended_value is None
}

///|
/// Shut down this `BackpressurePubSub[A]`, waking all parked publishers and all subscriber takers.
/// Returns `true` if this call performed the shutdown, or `false` if already shut down.
pub fn[A] BackpressurePubSub::shutdown(self : BackpressurePubSub[A]) -> Bool {
  if self.closed {
    return false
  }
  self.closed = true
  self.ended_value = None
  self.replay_buf.clear()
  self.subscribers.each((_id, sub) => {
    sub.unsubscribed = true
    sub.replay.clear()
    sub.buffer.clear()
    wake_sub_takers(sub, true)
  })
  self.subscribers.clear()
  self.wake_publishers()
  self.shutdown_cond.broadcast()
  true
}

///|
/// Gracefully end this `BackpressurePubSub[A]` synchronously with a sticky `final_value`:
/// existing buffered messages and replay windows are preserved for both active and late
/// subscribers, subsequent publishes (including suspended backpressured publishers) are
/// rejected with `false`, and once a subscriber drains its buffered/replayed items,
/// repeated `take` / `take_all` calls yield `final_value` until `shutdown()`
/// (Effect `PubSub.endUnsafe` parity).
pub fn[A] BackpressurePubSub::end_unsafe(
  self : BackpressurePubSub[A],
  final_value : A,
) -> Bool {
  if self.closed || self.ended_value is Some(_) {
    return false
  }
  self.ended_value = Some(final_value)
  self.subscribers.each((_id, sub) => wake_sub_takers(sub, true))
  self.wake_publishers()
  true
}

///|
/// Gracefully end this `BackpressurePubSub[A]` with a sticky `final_value` while
/// preserving buffered messages and replay windows (Effect `PubSub.end` parity).
pub fn[A] BackpressurePubSub::end(
  self : BackpressurePubSub[A],
  final_value : A,
) -> Bool {
  self.end_unsafe(final_value)
}

///|
/// Suspend cancellably until this `BackpressurePubSub[A]` shuts down.
pub async fn[A] BackpressurePubSub::await_shutdown(
  self : BackpressurePubSub[A],
) -> Bool noraise {
  for ;; {
    if self.closed {
      return true
    }
    let w = @async.handle_cancellation(() => self.shutdown_cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

// --- PubSubSubscription[A] methods ---

///|
/// Return the number of buffered (replay + live) messages currently awaiting consumption.
#alias(remaining)
pub fn[A] PubSubSubscription::size(self : PubSubSubscription[A]) -> Int32 {
  self.state.replay.length() + self.state.buffer.length()
}

///|
/// Return `true` when no messages are currently buffered for this subscription.
pub fn[A] PubSubSubscription::is_empty(self : PubSubSubscription[A]) -> Bool {
  self.state.replay.is_empty() && self.state.buffer.is_empty()
}

///|
/// Return `true` when this subscription is still active and attached to an open pubsub.
pub fn[A] PubSubSubscription::is_active(self : PubSubSubscription[A]) -> Bool {
  !self.state.unsubscribed && !self.pubsub.closed
}

///|
/// Return the number of taker fibers currently parked on this subscription.
pub fn[A] PubSubSubscription::pending_takers(
  self : PubSubSubscription[A],
) -> Int32 {
  self.state.takers.length()
}

///|
/// Non-blocking pop of the next message (draining replay window before live messages).
/// Wakes any blocked publishers when live buffer capacity frees up.
pub fn[A] PubSubSubscription::poll(self : PubSubSubscription[A]) -> A? {
  match self.state.replay.pop_front() {
    Some(v) => Some(v)
    None =>
      match self.state.buffer.pop_front() {
        Some(v) => {
          self.pubsub.wake_publishers()
          Some(v)
        }
        None => None
      }
  }
}

///|
fn[A] PubSubSubscription::drain_buffered(
  self : PubSubSubscription[A],
) -> Array[A] {
  let out : Array[A] = []
  while self.state.replay.pop_front() is Some(v) {
    out.push(v)
  }
  let mut freed_live = false
  while self.state.buffer.pop_front() is Some(v) {
    out.push(v)
    freed_live = true
  }
  if freed_live {
    self.pubsub.wake_publishers()
  }
  out
}

///|
/// Drain all currently buffered messages in FIFO order, suspending cancellably when empty
/// until at least one message arrives, the pubsub ends (yielding `[final_value]`), or the
/// subscription/pubsub shuts down (yielding `[]`) (Effect `PubSub.takeAll` parity).
pub async fn[A] PubSubSubscription::take_all(
  self : PubSubSubscription[A],
) -> Array[A] noraise {
  if self.state.takers.is_empty() && !self.is_empty() {
    return self.drain_buffered()
  }
  if self.state.unsubscribed || self.pubsub.closed {
    return []
  }
  if self.is_empty() {
    if self.pubsub.ended_value is Some(final_val) {
      return [final_val]
    }
  }
  let wid = next_waiter_id()
  let waiter : PubSubWaiter = {
    id: wid,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.state.takers.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_pubsub_waiter(self.state.takers, wid)
    wake_sub_takers(self.state, false)
  }
  for ;; {
    if !self.is_empty() {
      return self.drain_buffered()
    }
    if self.state.unsubscribed || self.pubsub.closed {
      return []
    }
    if self.pubsub.ended_value is Some(final_val) {
      return [final_val]
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return []
    }
  }
}

///|
/// Non-blocking drain of up to `max` buffered messages in FIFO order.
pub fn[A] PubSubSubscription::take_up_to(
  self : PubSubSubscription[A],
  max : Int32,
) -> Array[A] {
  if max <= 0 {
    return []
  }
  let out : Array[A] = []
  while out.length() < max && self.state.replay.pop_front() is Some(v) {
    out.push(v)
  }
  let mut freed_live = false
  while out.length() < max && self.state.buffer.pop_front() is Some(v) {
    out.push(v)
    freed_live = true
  }
  if freed_live {
    self.pubsub.wake_publishers()
  }
  out
}

///|
/// Suspend cancellably until the next message arrives, returning `Some(final_value)`
/// repeatedly once buffered items drain after `end()`, or `None` if unsubscribed,
/// shut down, or cancelled while waiting.
pub async fn[A] PubSubSubscription::take(
  self : PubSubSubscription[A],
) -> A? noraise {
  if self.state.takers.is_empty() {
    match self.poll() {
      Some(v) => return Some(v)
      None => ()
    }
  }
  if self.state.unsubscribed || self.pubsub.closed {
    return None
  }
  if self.is_empty() {
    if self.pubsub.ended_value is Some(final_val) {
      return Some(final_val)
    }
  }
  let wid = next_waiter_id()
  let waiter : PubSubWaiter = {
    id: wid,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.state.takers.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_pubsub_waiter(self.state.takers, wid)
    wake_sub_takers(self.state, false)
  }
  for ;; {
    match self.poll() {
      Some(v) => return Some(v)
      None => ()
    }
    if self.state.unsubscribed || self.pubsub.closed {
      return None
    }
    if self.pubsub.ended_value is Some(final_val) {
      return Some(final_val)
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return None
    }
  }
}

///|
/// Suspend cancellably to collect between `min` and `max` items from this subscription
/// in FIFO order, stopping early with items collected so far if unsubscribed, shut down,
/// or cancelled while waiting.
pub async fn[A] PubSubSubscription::take_between(
  self : PubSubSubscription[A],
  min : Int32,
  max : Int32,
) -> Array[A] noraise {
  if max <= 0 || min > max {
    return []
  }
  if min <= 0 {
    return self.take_up_to(max)
  }
  if self.state.takers.is_empty() && self.size() >= min {
    return self.take_up_to(max)
  }
  let acc : Array[A] = []
  while acc.length() < min {
    let want = max - acc.length()
    if self.state.takers.is_empty() && !self.is_empty() {
      let chunk = self.take_up_to(want)
      for x in chunk {
        acc.push(x)
      }
      if acc.length() >= min {
        break
      }
    }
    match self.take() {
      Some(v) => {
        acc.push(v)
        let rem = max - acc.length()
        if rem > 0 && self.state.takers.is_empty() && !self.is_empty() {
          let extra = self.take_up_to(rem)
          for x in extra {
            acc.push(x)
          }
        }
      }
      None => break
    }
  }
  acc
}

///|
/// Detach this subscription from its `BackpressurePubSub[A]`, waking any own parked takers
/// AND immediately waking any publishers that were blocked on this subscriber's full buffer.
pub fn[A] PubSubSubscription::unsubscribe(self : PubSubSubscription[A]) -> Unit {
  if self.state.unsubscribed {
    return
  }
  self.state.unsubscribed = true
  ignore(self.pubsub.subscribers.remove(self.state.id))
  self.state.replay.clear()
  self.state.buffer.clear()
  wake_sub_takers(self.state, true)
  self.pubsub.wake_publishers()
}
