/// - **Overlay**: builder-values — Effect-v4 `SecureRandom` service: ChaCha20 fast-key-erasure DRBG, unbiased integers, shuffle, UUIDv4/v7 and ULID.

///|
let drbg_buffer_size : Int32 = 1024

///|
/// Refills between reseeds of the system generator (64 KiB of output).
let system_reseed_interval : Int32 = 64

///|
/// ChaCha20 fast-key-erasure generator (the construction behind OpenBSD
/// `arc4random`): every refill runs ChaCha20 under the current key, immediately
/// replaces the key with the first 32 keystream bytes and serves the rest. Served
/// bytes are zeroed, so a later state compromise reveals nothing about earlier
/// output. With a `reseed` source, fresh entropy is XORed into the key every
/// `system_reseed_interval` refills.
priv struct ChaChaDrbg {
  key : FixedArray[Byte]
  buf : FixedArray[Byte]
  mut pos : Int32
  reseed : (() -> Bytes?)?
  mut refills : Int32
}

///|
fn ChaChaDrbg::new(
  key : FixedArray[Byte],
  reseed? : () -> Bytes?,
) -> ChaChaDrbg {
  let k = FixedArray::make(32, b'\x00')
  key.blit_to(k, len=32)
  {
    key: k,
    buf: FixedArray::make(drbg_buffer_size, b'\x00'),
    pos: drbg_buffer_size,
    reseed,
    refills: 0,
  }
}

///|
fn ChaChaDrbg::refill(self : ChaChaDrbg) -> Unit {
  if self.reseed is Some(source) {
    self.refills += 1
    if self.refills >= system_reseed_interval {
      self.refills = 0
      // A failed reseed keeps the current key, which is still secret.
      if source() is Some(fresh) && fresh.length() == 32 {
        for i in 0..<32 {
          self.key[i] = self.key[i] ^ fresh[i]
        }
      }
    }
  }
  let zero_nonce = FixedArray::make(12, b'\x00')
  self.buf.fill(b'\x00')
  let stream = @crypto.ChaCha::chacha20(self.key, zero_nonce) catch {
    _ => abort("ChaCha20 rejected a 32-byte key")
  }
  stream.transform(self.buf, self.buf)
  self.buf.blit_to(self.key, len=32)
  for i in 0..<32 {
    self.buf[i] = b'\x00'
  }
  self.pos = 32
}

///|
fn ChaChaDrbg::fill(self : ChaChaDrbg, out : FixedArray[Byte]) -> Unit {
  let mut off = 0
  while off < out.length() {
    if self.pos >= drbg_buffer_size {
      self.refill()
    }
    let take = @cmp.minimum(out.length() - off, drbg_buffer_size - self.pos)
    self.buf.blit_to(out, len=take, src_offset=self.pos, dst_offset=off)
    for i in self.pos..<(self.pos + take) {
      self.buf[i] = b'\x00'
    }
    self.pos += take
    off += take
  }
}

///|
priv struct UuidV7State {
  mut last_timestamp : Int64
  mut counter : Int64
}

///|
priv struct UlidState {
  mut last_timestamp : Int64
  random : FixedArray[Byte]
}

///|
/// Cryptographically secure random source (Effect `SecureRandom`).
///
/// Construct one with `SecureRandom::system` (the operating system's entropy; use
/// this for real keys), `SecureRandom::from_seed` (a ChaCha20 DRBG keyed by at least
/// 32 bytes of real entropy), `SecureRandom::make` (any custom fill function), or
/// `SecureRandom::deterministic` (reproducible output for tests; never for secrets).
/// `uuid_v7` and `ulid` read the wall-clock time from the `clock` supplied at
/// construction.
pub struct SecureRandom {
  priv fill : (FixedArray[Byte]) -> Unit
  priv clock : @Concurrent.Clock
  priv v7 : UuidV7State
  priv ulid_state : UlidState
}

///|
/// Build a `SecureRandom` from a fill function (Effect `SecureRandom.make`). `fill`
/// must overwrite every byte of the array it receives with cryptographically secure
/// random bytes. `clock` supplies Unix-epoch milliseconds for `uuid_v7` and `ulid`.
pub fn SecureRandom::make(
  fill : (FixedArray[Byte]) -> Unit,
  clock~ : @Concurrent.Clock,
) -> SecureRandom {
  {
    fill,
    clock,
    v7: { last_timestamp: -1L, counter: 0L, },
    ulid_state: { last_timestamp: -1L, random: FixedArray::make(10, b'\x00'), },
  }
}

///|
/// A ChaCha20 fast-key-erasure DRBG keyed by `seed`, which must hold at least 32
/// bytes of real entropy (a 32-byte seed is the key; a longer one is hashed with
/// SHA-256). Fails with `InvalidArgument` for shorter seeds.
pub fn SecureRandom::from_seed(
  seed : BytesView,
  clock~ : @Concurrent.Clock,
) -> @Concurrent.Outcome[SecureRandom, CryptoError] {
  if seed.length() < 32 {
    return invalid_argument(
      "SecureRandom",
      "fromSeed",
      "a seed needs at least 32 bytes of entropy, not \{seed.length()}",
    )
  }
  let key = if seed.length() == 32 {
    seed.to_fixedarray()
  } else {
    @crypto.sha256(seed)
  }
  let drbg = ChaChaDrbg::new(key)
  key.fill(b'\x00')
  Success(SecureRandom::make(out => drbg.fill(out), clock~))
}

///|
/// The wall clock of the host (`@env.now`, Unix milliseconds).
fn system_clock() -> @Concurrent.Clock {
  { now_ms: () => @env.now().reinterpret_as_int64(), advance_ms: _ => (), }
}

///|
/// The operating system's cryptographically secure random source (Effect
/// `SecureRandom.layerWebCrypto`): a ChaCha20 fast-key-erasure DRBG keyed with 32
/// bytes from `moonbitlang/core/env`'s `rand` (the runtime's OS entropy on native,
/// `crypto.getRandomValues` on js, WASI `random_get` on wasm) and reseeded from it
/// every 64 KiB, so draws stay synchronous and cheap. `uuid_v7` and `ulid` read
/// `clock` (default: the host wall clock). Fails with `Unsupported` only where the
/// target has no entropy source (`rand` returns `None`, as on wasm-gc).
pub fn SecureRandom::system(
  clock? : @Concurrent.Clock,
) -> @Concurrent.Outcome[SecureRandom, CryptoError] {
  guard @env.rand(32) is Some(seed) && seed.length() == 32 else {
    return crypto_fail(
      "SecureRandom",
      "system",
      Unsupported(
        description="no operating-system entropy source is available on this target",
      ),
    )
  }
  let key = seed.to_fixedarray()
  let drbg = ChaChaDrbg::new(key, reseed=() => @env.rand(32))
  key.fill(b'\x00')
  let clock = match clock {
    Some(c) => c
    None => system_clock()
  }
  Success(SecureRandom::make(out => drbg.fill(out), clock~))
}

///|
/// A reproducible ChaCha20 DRBG derived from `seed`, for tests and simulations only:
/// anyone who knows the seed can predict every output. `clock` defaults to a fake
/// clock at the epoch.
pub fn SecureRandom::deterministic(
  seed~ : UInt64 = 0UL,
  clock? : @Concurrent.Clock,
) -> SecureRandom {
  let label = b"opraying/concurrent/Crypto/SecureRandom.deterministic"
  let input = FixedArray::make(label.length() + 8, b'\x00')
  input.blit_from_bytes(0, label, 0, label.length())
  store_be64(input, label.length(), seed)
  let drbg = ChaChaDrbg::new(@crypto.sha256(input))
  let clock = match clock {
    Some(c) => c
    None => @Concurrent.Clock::fake()
  }
  SecureRandom::make(out => drbg.fill(out), clock~)
}

///|
fn SecureRandom::next_fixed(
  self : SecureRandom,
  size : Int32,
) -> FixedArray[Byte] {
  let out = FixedArray::make(size, b'\x00')
  if size > 0 {
    (self.fill)(out)
  }
  out
}

///|
fn SecureRandom::next_bytes(self : SecureRandom, size : Int32) -> Bytes {
  fixed_to_bytes(self.next_fixed(size))
}

///|
fn SecureRandom::next_uint64(self : SecureRandom) -> UInt64 {
  load_be64(self.next_fixed(8), 0)
}

///|
/// `size` random bytes (Effect `SecureRandom.randomBytes`). Fails with
/// `InvalidArgument` when `size` is negative.
pub fn SecureRandom::random_bytes(
  self : SecureRandom,
  size : Int32,
) -> @Concurrent.Outcome[Bytes, CryptoError] {
  if size < 0 {
    return invalid_argument(
      "SecureRandom", "randomBytes", "size must be a non-negative integer",
    )
  }
  Success(self.next_bytes(size))
}

///|
/// A uniformly distributed integer in `[min, max]`, or `[min, max)` with
/// `half_open=true` (Effect `SecureRandom.intBetween`). Rejection sampling keeps
/// every value equally likely. Fails with `InvalidArgument` on an empty range.
pub fn SecureRandom::int_between(
  self : SecureRandom,
  min : Int64,
  max : Int64,
  half_open~ : Bool = false,
) -> @Concurrent.Outcome[Int64, CryptoError] {
  if max < min || (half_open && max == min) {
    return invalid_argument(
      "SecureRandom", "intBetween", "range must contain at least one integer",
    )
  }
  let span = max.reinterpret_as_uint64() - min.reinterpret_as_uint64()
  if !half_open && span == 0xFFFFFFFFFFFFFFFFUL {
    return Success(self.next_uint64().reinterpret_as_int64())
  }
  let count = if half_open { span } else { span + 1UL }
  Success(
    (min.reinterpret_as_uint64() + self.uniform_below(count)).reinterpret_as_int64(),
  )
}

///|
/// Uniform value in `[0, count)` for `count >= 1` (rejection below `2^64 mod count`).
fn SecureRandom::uniform_below(self : SecureRandom, count : UInt64) -> UInt64 {
  if count == 1UL {
    return 0UL
  }
  let threshold = (0UL - count) % count
  while true {
    let v = self.next_uint64()
    if v >= threshold {
      return v % count
    }
  }
  0UL
}

///|
/// A uniformly random permutation of `elements` (Fisher-Yates; Effect
/// `SecureRandom.shuffle`).
pub fn[A] SecureRandom::shuffle(
  self : SecureRandom,
  elements : ArrayView[A],
) -> Array[A] {
  let buffer = elements.to_owned()
  let mut i = buffer.length() - 1
  while i >= 1 {
    let j = self.uniform_below(i.to_uint64() + 1UL).to_int()
    let v = buffer[i]
    buffer[i] = buffer[j]
    buffer[j] = v
    i -= 1
  }
  buffer
}

///|
let hex_digits : String = "0123456789abcdef"

///|
fn uuid_to_string(bytes : FixedArray[Byte]) -> String {
  let sb = StringBuilder(capacity=36)
  for i in 0..<16 {
    if i == 4 || i == 6 || i == 8 || i == 10 {
      sb.write_char('-')
    }
    let b = bytes[i].to_int()
    sb.write_char(hex_digits.get_char(b >> 4).unwrap())
    sb.write_char(hex_digits.get_char(b & 15).unwrap())
  }
  sb.to_string()
}

///|
fn SecureRandom::uuid_v4_fixed(self : SecureRandom) -> FixedArray[Byte] {
  let bytes = self.next_fixed(16)
  bytes[6] = (bytes[6] & b'\x0f') | b'\x40'
  bytes[8] = (bytes[8] & b'\x3f') | b'\x80'
  bytes
}

///|
/// A random (version 4) UUID in canonical lowercase form (Effect
/// `SecureRandom.uuidV4`).
pub fn SecureRandom::uuid_v4(self : SecureRandom) -> String {
  uuid_to_string(self.uuid_v4_fixed())
}

///|
/// The 16 bytes of a random (version 4) UUID (Effect `uuidV4({ format: "bytes" })`).
pub fn SecureRandom::uuid_v4_bytes(self : SecureRandom) -> Bytes {
  fixed_to_bytes(self.uuid_v4_fixed())
}

///|
let max_v7_timestamp : Int64 = 0xFFFFFFFFFFFFL

///|
let max_v7_counter : Int64 = 0x3FFFFFFFFFFL

///|
fn clamp_timestamp(ms : Int64) -> Int64 {
  if ms < 0L {
    0L
  } else if ms > max_v7_timestamp {
    max_v7_timestamp
  } else {
    ms
  }
}

///|
fn seed_v7_counter(bytes : FixedArray[Byte]) -> Int64 {
  let high = ((bytes[6].to_int64() & 0x07L) << 8) | bytes[7].to_int64()
  let low = ((bytes[8].to_int64() & 0x3fL) << 24) |
    (bytes[9].to_int64() << 16) |
    (bytes[10].to_int64() << 8) |
    bytes[11].to_int64()
  (high << 30) | low
}

///|
fn SecureRandom::uuid_v7_fixed(self : SecureRandom) -> FixedArray[Byte] {
  let bytes = self.next_fixed(16)
  let state = self.v7
  let timestamp = clamp_timestamp(self.clock.now_ms())
  if timestamp > state.last_timestamp {
    state.last_timestamp = timestamp
    state.counter = seed_v7_counter(bytes)
  } else if state.counter < max_v7_counter {
    // The clock stalled or moved back, so keep the last timestamp.
    state.counter += 1L
  } else {
    state.last_timestamp = if state.last_timestamp + 1L > max_v7_timestamp {
      max_v7_timestamp
    } else {
      state.last_timestamp + 1L
    }
    state.counter = seed_v7_counter(bytes)
  }
  let ts = state.last_timestamp
  for i in 0..<6 {
    bytes[i] = ((ts >> (40 - 8 * i)) & 0xffL).to_byte()
  }
  let high = state.counter >> 30
  let low = state.counter & 0x3FFFFFFFL
  bytes[6] = (0x70L | (high >> 8)).to_byte()
  bytes[7] = (high & 0xffL).to_byte()
  bytes[8] = (0x80L | (low >> 24)).to_byte()
  bytes[9] = ((low >> 16) & 0xffL).to_byte()
  bytes[10] = ((low >> 8) & 0xffL).to_byte()
  bytes[11] = (low & 0xffL).to_byte()
  bytes
}

///|
/// A time-ordered (version 7) UUID (Effect `SecureRandom.uuidV7`): 48-bit Unix
/// milliseconds from the clock, then a 42-bit monotonic counter seeded randomly
/// each millisecond (RFC 9562 method 1), then random bits. UUIDs from one
/// `SecureRandom` sort strictly increasing even if the clock stalls or moves back.
pub fn SecureRandom::uuid_v7(self : SecureRandom) -> String {
  uuid_to_string(self.uuid_v7_fixed())
}

///|
/// The 16 bytes of a version 7 UUID (Effect `uuidV7({ format: "bytes" })`).
pub fn SecureRandom::uuid_v7_bytes(self : SecureRandom) -> Bytes {
  fixed_to_bytes(self.uuid_v7_fixed())
}

///|
let crockford_base32 : String = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

///|
fn ulid_increment(bytes : FixedArray[Byte]) -> Bool {
  let mut i = bytes.length() - 1
  while i >= 0 {
    if bytes[i] != b'\xff' {
      bytes[i] = bytes[i] + b'\x01'
      return true
    }
    bytes[i] = b'\x00'
    i -= 1
  }
  false
}

///|
fn ulid_string(timestamp : Int64, random : FixedArray[Byte]) -> String {
  let sb = StringBuilder(capacity=26)
  let mut shift = 45
  while shift >= 0 {
    sb.write_char(
      crockford_base32
      .get_char(((timestamp >> shift) & 0x1fL).to_int())
      .unwrap(),
    )
    shift -= 5
  }
  let mut acc = 0
  let mut bits = 0
  for i in 0..<10 {
    acc = (acc << 8) | random[i].to_int()
    bits += 8
    while bits >= 5 {
      bits -= 5
      sb.write_char(crockford_base32.get_char((acc >> bits) & 0x1f).unwrap())
    }
    acc = acc & ((1 << bits) - 1)
  }
  sb.to_string()
}

///|
/// A monotonic ULID (Effect `SecureRandom.ulid`): 48-bit Unix milliseconds in
/// Crockford base32, then 80 random bits that are incremented instead of redrawn
/// within the same millisecond, so ULIDs from one `SecureRandom` sort strictly
/// increasing.
pub fn SecureRandom::ulid(self : SecureRandom) -> String {
  let state = self.ulid_state
  let timestamp = clamp_timestamp(self.clock.now_ms())
  if timestamp > state.last_timestamp {
    state.last_timestamp = timestamp
    self.next_fixed(10).blit_to(state.random, len=10)
  } else if !ulid_increment(state.random) {
    state.last_timestamp = if state.last_timestamp + 1L > max_v7_timestamp {
      max_v7_timestamp
    } else {
      state.last_timestamp + 1L
    }
    self.next_fixed(10).blit_to(state.random, len=10)
  }
  ulid_string(state.last_timestamp, state.random)
}
