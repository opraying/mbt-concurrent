/// - **Overlay**: raii — Effect-v4 `Chat.makePersisted` / `layerPersisted`
///   backed by `@Persistence.KeyValueStore`. History is stored as
///   `JSON.stringify([prompt, expiresAtMillis | null])` under a
///   percent-encoded `storeId:` prefix, matching this repo's other
///   persistence envelopes. Missing or expired ids raise `ChatNotFoundError`.

///|
/// Options-map key used to store a persisted message identifier on new
/// history messages (Effect `Chat.Persistence.key`).
pub let persisted_chat_options_key : String = "effect/ai/Chat/Persisted"

///|
/// Raised when a persistence store operation fails (Effect `PersistenceError`
/// as used by `Chat.makePersisted`).
#derive(Eq, @debug.Debug)
pub(all) suberror ChatPersistenceError {
  PersistenceFailed(message~ : String)
  NotFound(chat_id~ : String)
}

///|
/// Builds a `ChatPersistenceError` from a message.
pub fn ChatPersistenceError::make(message : String) -> ChatPersistenceError {
  PersistenceFailed(message~)
}

///|
/// The error message.
pub fn ChatPersistenceError::message(self : ChatPersistenceError) -> String {
  match self {
    PersistenceFailed(message~) => message
    NotFound(chat_id~) => "chat not found: \{chat_id}"
  }
}

///|
fn persist_error_from_store(
  err : @Persistence.StoreError,
) -> ChatPersistenceError {
  ChatPersistenceError::make(err.to_string())
}

///|
fn ai_error_from_persist(
  operation : String,
  err : ChatPersistenceError,
) -> AiError {
  AiError::make(
    source="Chat",
    operation~,
    reason=UnknownError(
      description=Some(err.message()),
      metadata=Map([]),
      http=None,
    ),
  )
}

///|
async fn[A] persist_error_from_outcome(
  outcome : @Concurrent.Outcome[A, @Persistence.StoreError],
  context~ : String,
) -> A raise ChatPersistenceError {
  match outcome {
    Success(value) => value
    Failure(err) | FailureWithCleanup(err, _) =>
      raise persist_error_from_store(err)
    Interrupted(_) | InterruptedWithCleanup(_, _) => {
      @async.pause()
      raise ChatPersistenceError::make("\{context} was interrupted")
    }
    Defect(d) => raise ChatPersistenceError::make("\{context} failed: \{d}")
  }
}

///|
/// Effect's `storeNamespace`: the store id with `%` and `:` percent-encoded,
/// followed by `:`.
fn chat_store_namespace(store_id : String) -> String {
  let sb = StringBuilder()
  for c in store_id {
    match c {
      '%' => sb.write_string("%25")
      ':' => sb.write_string("%3A")
      _ => sb.write_char(c)
    }
  }
  sb.write_char(':')
  sb.to_string()
}

///|
fn encode_chat_envelope(history : Json, expires_at_ms : Int64?) -> String {
  let expires = match expires_at_ms {
    None => Json::null()
    Some(ms) => Json::number(ms.to_double())
  }
  Json::array([history, expires]).stringify()
}

///|
fn decode_chat_envelope(raw : String) -> (Json, Int64?)? {
  let parsed = @json.parse(raw) catch { _ => return None }
  match parsed {
    Array(items) => {
      if items.length() < 2 {
        return None
      }
      let history = items[0]
      let expires = match items[1] {
        Null => None
        Number(n, ..) => Some(n.to_int64())
        _ => None
      }
      Some((history, expires))
    }
    _ => None
  }
}

///|
fn ttl_expires_at(
  clock : @Concurrent.Clock?,
  ttl : @Concurrent.Duration?,
) -> Int64? {
  match ttl {
    None => None
    Some(d) =>
      match d.to_millis() {
        None => None
        Some(ms) => {
          if ms <= 0L {
            return None
          }
          let now = match clock {
            Some(c) => c.now_ms()
            None => @async.now()
          }
          Some(now + ms)
        }
      }
  }
}

///|
fn now_ms(clock : @Concurrent.Clock?) -> Int64 {
  match clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
fn message_id_from_options(options : ProviderOptions) -> String? {
  match options.get(persisted_chat_options_key) {
    Some(Object(m)) =>
      match m.get("messageId") {
        Some(String(id)) => Some(id)
        _ => None
      }
    _ => None
  }
}

///|
fn options_with_message_id(
  options : ProviderOptions,
  message_id : String,
) -> ProviderOptions {
  options.set(
    persisted_chat_options_key,
    Json::object({ "messageId": Json::string(message_id) }),
  )
}

///|
/// A chat whose history is saved to a backing store (Effect `Chat.Persisted`).
#alias(Persisted)
pub(all) struct PersistedChat {
  chat : Chat
  id : String
  store : @Persistence.KeyValueStore
  ttl : @Concurrent.Duration?
  clock : @Concurrent.Clock?
  id_generator : IdGenerator
}

///|
/// The identifier for the chat in the backing store (Effect `Persisted.id`).
pub fn PersistedChat::id(self : PersistedChat) -> String {
  self.id
}

///|
/// The in-memory chat session this wrapper persists.
pub fn PersistedChat::chat(self : PersistedChat) -> Chat {
  self.chat
}

///|
/// Current history (Effect `Chat.history` via `Ref.get`).
pub fn PersistedChat::history(self : PersistedChat) -> Prompt {
  self.chat.history()
}

///|
fn stamp_new_messages(
  chat : Chat,
  prev_history : Prompt,
  id_generator : IdGenerator,
) -> Unit {
  let history = chat.history()
  let last = if prev_history.content.is_empty() {
    None
  } else {
    Some(prev_history.content[prev_history.content.length() - 1])
  }
  let mut message_id : String? = None
  match last {
    Some(Assistant(options~, ..)) =>
      message_id = message_id_from_options(options)
    _ => ()
  }
  if message_id is None {
    message_id = Some(id_generator.generate_id())
  }
  let mid = message_id.unwrap()
  let start = prev_history.content.length()
  if start >= history.content.length() {
    return
  }
  let content = history.content
  let mut i = start
  while i < content.length() {
    content[i] = content[i].with_options(
      options_with_message_id(content[i].options(), mid),
    )
    i = i + 1
  }
  chat.set_history(Prompt::from_messages(content[:]))
}

///|
/// Saves the current chat history into the backing store (Effect
/// `Persisted.save`). New messages since `prev_history` share one
/// `messageId` in their provider options.
pub async fn PersistedChat::save_from(
  self : PersistedChat,
  prev_history : Prompt,
) -> Unit raise ChatPersistenceError {
  stamp_new_messages(self.chat, prev_history, self.id_generator)
  let exported = self.chat.export_history()
  let expires = ttl_expires_at(self.clock, self.ttl)
  let raw = encode_chat_envelope(exported, expires)
  persist_error_from_outcome(self.store.set(self.id, raw), context="Chat.save")
}

///|
/// Saves the current chat history into the backing store, treating every
/// message as already stamped (re-saves the current snapshot).
pub async fn PersistedChat::save(
  self : PersistedChat,
) -> Unit raise ChatPersistenceError {
  self.save_from(self.chat.history())
}

///|
/// Generate text and then save history (Effect `Persisted.generateText`).
/// The store is updated even when generation fails, matching Effect's
/// `ensuring` around `saveChat`.
pub async fn PersistedChat::generate_text(
  self : PersistedChat,
  model : LanguageModel,
  options : GenerateOptions,
) -> GenerateTextResponse raise AiError {
  let prev = self.chat.history()
  let mut failed : AiError? = None
  let mut response : GenerateTextResponse? = None
  try {
    response = Some(self.chat.generate_text(model, options))
  } catch {
    e => failed = Some(e)
  }
  self.save_from(prev) catch {
    e => if failed is None { failed = Some(ai_error_from_persist("save", e)) }
  }
  match failed {
    Some(e) => raise e
    None => response.unwrap()
  }
}

///|
/// Generate text from a user-text prompt and then save history.
pub async fn PersistedChat::generate_text_from(
  self : PersistedChat,
  model : LanguageModel,
  text : String,
  toolkit? : Toolkit,
) -> GenerateTextResponse raise AiError {
  self.generate_text(
    model,
    GenerateOptions::make(prompt=Prompt::make(text), toolkit?),
  )
}

///|
/// Generate a structured object and then save history (Effect
/// `Persisted.generateObject`).
pub async fn PersistedChat::generate_object(
  self : PersistedChat,
  model : LanguageModel,
  options : GenerateOptions,
) -> GenerateObjectResponse raise AiError {
  let prev = self.chat.history()
  let mut failed : AiError? = None
  let mut response : GenerateObjectResponse? = None
  try {
    response = Some(self.chat.generate_object(model, options))
  } catch {
    e => failed = Some(e)
  }
  self.save_from(prev) catch {
    e => if failed is None { failed = Some(ai_error_from_persist("save", e)) }
  }
  match failed {
    Some(e) => raise e
    None => response.unwrap()
  }
}

///|
/// Stream text and save history when the stream ends, fails, or is
/// interrupted (Effect `Persisted.streamText`).
pub fn PersistedChat::stream_text(
  self : PersistedChat,
  model : LanguageModel,
  options : GenerateOptions,
) -> @Stream.Stream[ResponsePart, AiError] {
  let prev = self.chat.history()
  self.chat
  .stream_text(model, options)
  .on_exit(
    async fn(_) {
      try {
        self.save_from(prev)
        Ok(())
      } catch {
        e => Err(e.message())
      }
    },
    resource="PersistedChat.save",
  )
}

///|
/// Persistence-backed chat constructor (Effect `Chat.Persistence` / the
/// service returned by `makePersisted`).
#alias(Persistence)
pub(all) struct ChatPersistence {
  store_id : String
  store : @Persistence.KeyValueStore
  clock : @Concurrent.Clock?
  id_generator : IdGenerator
}

///|
/// The store identifier this service loads chats from.
pub fn ChatPersistence::store_id(self : ChatPersistence) -> String {
  self.store_id
}

///|
/// Canonical service tag (Effect `Chat.Persistence` / `"effect/ai/Chat/Persisted"`).
pub fn ChatPersistence::tag() -> @Layer.ServiceTag[ChatPersistence] {
  chat_persistence_service_tag
}

///|
let chat_persistence_service_tag : @Layer.ServiceTag[ChatPersistence] = @Layer.ServiceTag::new(
  "effect/ai/Chat/Persisted",
)

///|
fn ChatPersistence::scoped_store(
  self : ChatPersistence,
) -> @Persistence.KeyValueStore {
  self.store.prefix_view(chat_store_namespace(self.store_id))
}

///|
fn ChatPersistence::to_persisted(
  self : ChatPersistence,
  chat_id : String,
  chat : Chat,
  ttl : @Concurrent.Duration?,
) -> PersistedChat {
  {
    chat,
    id: chat_id,
    store: self.scoped_store(),
    ttl,
    clock: self.clock,
    id_generator: self.id_generator,
  }
}

///|
async fn ChatPersistence::create(
  self : ChatPersistence,
  chat_id : String,
  ttl : @Concurrent.Duration?,
) -> PersistedChat raise ChatPersistenceError {
  let chat = Chat::empty()
  let persisted = self.to_persisted(chat_id, chat, ttl)
  persisted.save_from(Prompt::empty())
  persisted
}

///|
/// Retrieve a persisted chat by id (Effect `Persistence.get`). A missing or
/// expired entry raises `ChatNotFoundError`.
pub async fn ChatPersistence::get(
  self : ChatPersistence,
  chat_id : String,
  time_to_live? : @Concurrent.Duration,
) -> PersistedChat raise ChatPersistenceError {
  let scoped = self.scoped_store()
  let stored = persist_error_from_outcome(
    scoped.get(chat_id),
    context="PersistedChat.get",
  )
  match stored {
    None => raise ChatPersistenceError::NotFound(chat_id~)
    Some(raw) =>
      match decode_chat_envelope(raw) {
        None =>
          raise ChatPersistenceError::make(
            "Failed to decode persisted history for chat \"\{chat_id}\"",
          )
        Some((history_json, expires)) => {
          if expires is Some(exp) && exp <= now_ms(self.clock) {
            ignore(
              persist_error_from_outcome(
                scoped.remove(chat_id),
                context="PersistedChat.get (expire)",
              ),
            )
            raise ChatPersistenceError::NotFound(chat_id~)
          }
          let chat = Chat::from_export(history_json) catch {
            e =>
              raise ChatPersistenceError::make(
                "Failed to decode persisted history for chat \"\{chat_id}\": \{e}",
              )
          }
          self.to_persisted(chat_id, chat, time_to_live)
        }
      }
  }
}

///|
/// Retrieve a persisted chat, or create an empty one if it is missing
/// (Effect `Persistence.getOrCreate`).
pub async fn ChatPersistence::get_or_create(
  self : ChatPersistence,
  chat_id : String,
  time_to_live? : @Concurrent.Duration,
) -> PersistedChat raise ChatPersistenceError {
  try {
    return self.get(chat_id, time_to_live?)
  } catch {
    NotFound(_) => ()
    e => raise e
  }
  self.create(chat_id, time_to_live)
}

///|
/// Create a chat persistence service (Effect `Chat.makePersisted`).
/// `store` defaults to an in-memory `KeyValueStore`. `clock` is used only
/// for TTL expiry; when omitted, `@async.now()` is the wall clock.
#alias(makePersisted)
pub fn Chat::make_persisted(
  store_id : String,
  store~ : @Persistence.KeyValueStore = @Persistence.KeyValueStore::memory(),
  clock? : @Concurrent.Clock,
  id_generator~ : IdGenerator = default_id_generator(),
) -> ChatPersistence {
  { store_id, store, clock, id_generator, }
}

///|
/// Layer providing `ChatPersistence` (Effect `Chat.layerPersisted`).
#alias(layerPersisted)
pub fn[E] Chat::layer_persisted(
  store_id : String,
  store~ : @Persistence.KeyValueStore = @Persistence.KeyValueStore::memory(),
  clock? : @Concurrent.Clock,
  id_generator~ : IdGenerator = default_id_generator(),
  tag? : @Layer.ServiceTag[ChatPersistence],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(chat_persistence_service_tag)
  let service = Chat::make_persisted(store_id, store~, clock?, id_generator~)
  @Layer.Layer::succeed(resolved, service)
}
