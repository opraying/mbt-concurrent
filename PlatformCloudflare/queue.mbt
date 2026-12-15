///|
/// Item passed to `CfQueue::send_batch`.
#derive(Eq, @debug.Debug)
pub(all) struct CfQueueSendItem {
  body : @json.Json
  content_type : String
  delay_seconds : Int32?
}

///|
/// Creates a `CfQueueSendItem` (default `content_type = "json"`).
pub fn CfQueueSendItem::make(
  body : @json.Json,
  content_type~ : String = "json",
  delay_seconds? : Int32,
) -> CfQueueSendItem {
  { body, content_type, delay_seconds, }
}

///|
/// Cloudflare Queues producer binding (`env.MY_QUEUE`).
#warnings("-struct_never_constructed")
pub struct CfQueue {
  priv raw : RawQueue
  name : String
}

///|
/// Individual message received inside a consumer `CfMessageBatch`.
#warnings("-struct_never_constructed")
pub struct CfQueueMessage {
  id : String
  timestamp_ms : Int64
  body_json : @json.Json
  body_bytes : Bytes?
  attempts : Int32
  priv ack_fn : () -> Unit
  priv retry_fn : (Int32?) -> Unit
}

///|
/// Acknowledges this single message so it is removed from the queue.
pub fn CfQueueMessage::ack(self : CfQueueMessage) -> Unit {
  (self.ack_fn)()
}

///|
/// Marks this single message for retry, optionally delaying delivery.
pub fn CfQueueMessage::retry(
  self : CfQueueMessage,
  delay_seconds? : Int32,
) -> Unit {
  (self.retry_fn)(delay_seconds)
}

///|
/// Batch of queue messages delivered to `CfWorker::serve_queue(batch, env, ctx)`.
#warnings("-struct_never_constructed")
pub struct CfMessageBatch {
  queue : String
  messages : Array[CfQueueMessage]
  priv ack_all_fn : () -> Unit
  priv retry_all_fn : (Int32?) -> Unit
}

///|
/// Acknowledges all messages in this batch.
pub fn CfMessageBatch::ack_all(self : CfMessageBatch) -> Unit {
  (self.ack_all_fn)()
}

///|
/// Retries all messages in this batch, optionally delaying delivery.
pub fn CfMessageBatch::retry_all(
  self : CfMessageBatch,
  delay_seconds? : Int32,
) -> Unit {
  (self.retry_all_fn)(delay_seconds)
}

///|
/// Enqueues a single JSON message into this Cloudflare Queue.
pub async fn CfQueue::send(
  self : CfQueue,
  body : @json.Json,
  content_type~ : String = "json",
  delay_seconds? : Int32,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_queue_send(self.raw, body, content_type, delay_seconds)
}

///|
/// Enqueues raw binary `Bytes` (`contentType = "bytes"`) into this Cloudflare Queue.
pub async fn CfQueue::send_bytes(
  self : CfQueue,
  data : Bytes,
  delay_seconds? : Int32,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_queue_send_bytes(self.raw, data, delay_seconds)
}

///|
/// Enqueues multiple messages in a single `queue.sendBatch(...)` call.
pub async fn CfQueue::send_batch(
  self : CfQueue,
  items : ArrayView[CfQueueSendItem],
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_queue_send_batch(self.raw, items)
}
