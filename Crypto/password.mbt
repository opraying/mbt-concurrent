/// - **Overlay**: builder-values — Effect-v4 `Password` service: salted PBKDF2 / Argon2id PHC strings and bcrypt hashes with constant-time verification and rehash detection.

///|
/// Password hashing algorithm (Effect `Password.Algorithm`, plus bcrypt):
/// `Pbkdf2(hash~, iterations~)` and `Argon2id(memory~, passes~, parallelism~)` are
/// stored as PHC strings (`$pbkdf2-sha256$i=...$salt$hash`), `Bcrypt(cost~)` as
/// `$2b$cost$...` strings.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum PasswordAlgorithm {
  Pbkdf2(hash~ : DigestAlgorithm, iterations~ : Int32)
  Argon2id(memory~ : Int32, passes~ : Int32, parallelism~ : Int32)
  Bcrypt(cost~ : Int32)
}

///|
/// PBKDF2-HMAC-SHA256 with 600,000 iterations (OWASP 2023).
pub fn PasswordAlgorithm::pbkdf2_sha256() -> PasswordAlgorithm {
  Pbkdf2(hash=Sha256, iterations=600_000)
}

///|
/// The key-derivation algorithm behind a PHC algorithm (`None` for bcrypt).
pub fn PasswordAlgorithm::kdf_algorithm(
  self : PasswordAlgorithm,
) -> KdfAlgorithm? {
  match self {
    Pbkdf2(hash~, iterations~) => Some(KdfAlgorithm::Pbkdf2(hash~, iterations~))
    Argon2id(memory~, passes~, parallelism~) =>
      Some(KdfAlgorithm::Argon2id(memory~, passes~, parallelism~))
    Bcrypt(..) => None
  }
}

///|
/// A decoded PHC password hash (Effect `Password.PasswordHash`).
#derive(Eq, @debug.Debug)
pub(all) struct PasswordHash {
  algorithm : PasswordAlgorithm
  salt : Bytes
  hash : Bytes
}

///|
/// A password: a plain `String` or a `@Config.Redacted[String]` (Effect
/// `string | Redacted`). Hashed as UTF-8.
pub trait PasswordInput {
  fn password_utf8(Self) -> Bytes
}

///|
pub impl PasswordInput for String with fn password_utf8(self) {
  @utf8.encode(self)
}

///|
pub impl PasswordInput for @Config.Redacted[String] with fn password_utf8(self) {
  @utf8.encode(self.value())
}

///|
fn phc_params(algorithm : PasswordAlgorithm) -> String {
  match algorithm {
    Argon2id(memory~, passes~, parallelism~) =>
      "argon2id$v=19$m=\{memory},t=\{passes},p=\{parallelism}"
    Pbkdf2(hash~, iterations~) =>
      "pbkdf2-\{hash.name_suffix().to_lower()}$i=\{iterations}"
    Bcrypt(cost~) => "2b$\{cost}"
  }
}

///|
fn phc_b64_encode(bytes : BytesView) -> String {
  @base64.encode(bytes, padding=false)
}

///|
/// PHC B64 is standard Base64 without padding; re-encoding rejects non-canonical
/// trailing bits.
fn phc_b64_decode(text : String) -> Bytes? {
  if text.is_empty() {
    return None
  }
  for c in text {
    guard (c >= 'A' && c <= 'Z') ||
      (c >= 'a' && c <= 'z') ||
      (c >= '0' && c <= '9') ||
      c == '+' ||
      c == '/' else {
      return None
    }
  }
  let bytes = @base64.decode(text) catch { _ => return None }
  if phc_b64_encode(bytes) != text {
    return None
  }
  Some(bytes)
}

///|
/// Parse a canonical decimal (`0` or no leading zeros) that fits an `Int`.
fn phc_number(text : StringView) -> Int32? {
  if text.is_empty() || text.length() > 10 {
    return None
  }
  if text.length() > 1 && text.has_prefix("0") {
    return None
  }
  let mut v = 0L
  for c in text {
    guard c >= '0' && c <= '9' else { return None }
    v = v * 10L + (c.to_int() - '0'.to_int()).to_int64()
  }
  if v > 0x7fffffffL {
    return None
  }
  Some(v.to_int())
}

///|
/// Parse `key=value` pairs with exactly the given keys, in order.
fn phc_fields(text : StringView, keys : ArrayView[String]) -> Array[Int32]? {
  let parts = text.split(",").to_array()
  if parts.length() != keys.length() {
    return None
  }
  let out = []
  for i, part in parts {
    let prefix = keys[i] + "="
    guard part.has_prefix(prefix) else { return None }
    guard phc_number(part[prefix.length():]) is Some(n) else { return None }
    out.push(n)
  }
  Some(out)
}

///|
/// Decode an `argon2id` (v=19) or `pbkdf2-sha1/256/384/512` PHC string (Effect
/// `Password.decode`), or a `$2b$` bcrypt string (16-byte salt, 23-byte hash).
/// Fails with `InvalidArgument` for anything else, including non-canonical Base64
/// or an `l=` that disagrees with the hash length.
pub fn Password::decode(
  phc : String,
) -> @Concurrent.Outcome[PasswordHash, CryptoError] {
  let invalid = (description : String) => {
    invalid_argument("Password", "decode", description)
  }
  if phc.has_prefix("$2b$") {
    return match bcrypt_decode(phc) {
      Some(hash) => Success(hash)
      None => invalid("expected a $2b$ bcrypt string with a cost in 4..31")
    }
  }
  let parts : Array[StringView] = phc.split("$").to_array()
  let bad_format = "expected an argon2id (v=19) or pbkdf2 PHC string"
  guard parts.length() >= 5 && parts[0].is_empty() else {
    return invalid(bad_format)
  }
  let (algorithm, salt_text, hash_text, length) = if parts[1] == "argon2id" {
    guard parts.length() == 6 && parts[2] == "v=19" else {
      return invalid(bad_format)
    }
    guard phc_fields(parts[3], ["m", "t", "p"]) is Some(costs) else {
      return invalid(bad_format)
    }
    (
      PasswordAlgorithm::Argon2id(
        memory=costs[0],
        passes=costs[1],
        parallelism=costs[2],
      ),
      parts[4],
      parts[5],
      None,
    )
  } else if parts[1].has_prefix("pbkdf2-") {
    guard parts.length() == 5 else { return invalid(bad_format) }
    let hash = match parts[1] {
      "pbkdf2-sha1" => DigestAlgorithm::Sha1
      "pbkdf2-sha256" => Sha256
      "pbkdf2-sha384" => Sha384
      "pbkdf2-sha512" => Sha512
      _ => return invalid(bad_format)
    }
    let (iterations, length) = match phc_fields(parts[2], ["i"]) {
      Some(costs) => (costs[0], None)
      None =>
        match phc_fields(parts[2], ["i", "l"]) {
          Some(costs) => (costs[0], Some(costs[1]))
          None => return invalid(bad_format)
        }
    }
    (PasswordAlgorithm::Pbkdf2(hash~, iterations~), parts[3], parts[4], length)
  } else {
    return invalid(bad_format)
  }
  guard phc_b64_decode(salt_text.to_owned()) is Some(salt) &&
    phc_b64_decode(hash_text.to_owned()) is Some(hash) else {
    return invalid("salt and hash must be unpadded Base64")
  }
  if length is Some(l) && l != hash.length() {
    return invalid("l must equal the hash length")
  }
  Success({ algorithm, salt, hash, })
}

///|
/// Encode a PHC password hash (Effect `Password.encode`); PBKDF2 hashes carry their
/// length as `l=`. A `Bcrypt` algorithm renders a `$2b$` string from the raw salt
/// and hash, in bcrypt's own Base64 alphabet.
pub fn Password::encode(hash : PasswordHash) -> String {
  match hash.algorithm {
    Bcrypt(cost~) => {
      let c = if cost < 10 { "0\{cost}" } else { cost.to_string() }
      "$2b$\{c}$" + bcrypt_b64_encode(hash.salt) + bcrypt_b64_encode(hash.hash)
    }
    algorithm => {
      let length = match algorithm {
        Pbkdf2(..) => ",l=\{hash.hash.length()}"
        _ => ""
      }
      "$" +
      phc_params(algorithm) +
      length +
      "$" +
      phc_b64_encode(hash.salt) +
      "$" +
      phc_b64_encode(hash.hash)
    }
  }
}

///|
let bcrypt_alphabet : String = "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

///|
fn bcrypt_b64_encode(bytes : BytesView) -> String {
  let sb = StringBuilder()
  let mut acc = 0
  let mut bits = 0
  for b in bytes {
    acc = (acc << 8) | b.to_int()
    bits += 8
    while bits >= 6 {
      bits -= 6
      sb.write_char(bcrypt_alphabet.get_char((acc >> bits) & 0x3f).unwrap())
    }
    acc = acc & ((1 << bits) - 1)
  }
  if bits > 0 {
    sb.write_char(bcrypt_alphabet.get_char((acc << (6 - bits)) & 0x3f).unwrap())
  }
  sb.to_string()
}

///|
fn bcrypt_b64_decode(text : StringView, length : Int32) -> Bytes? {
  let out = FixedArray::make(length, b'\x00')
  let mut n = 0
  let mut acc = 0
  let mut bits = 0
  for c in text {
    guard bcrypt_alphabet.find(c.to_string()) is Some(index) else {
      return None
    }
    acc = (acc << 6) | index
    bits += 6
    if bits >= 8 {
      bits -= 8
      guard n < length else { return None }
      out[n] = ((acc >> bits) & 0xff).to_byte()
      n += 1
      acc = acc & ((1 << bits) - 1)
    }
  }
  guard n == length && acc == 0 else { return None }
  Some(fixed_to_bytes(out))
}

///|
/// Parse a `$2b$NN$<22-char salt><31-char hash>` string.
fn bcrypt_decode(stored : String) -> PasswordHash? {
  guard stored.length() == 60 && stored.has_prefix("$2b$") else { return None }
  guard bcrypt_cost(stored) is Some(cost) && cost >= 4 && cost <= 31 else {
    return None
  }
  guard bcrypt_b64_decode(stored.clamped_view(start=7, end=29), 16)
    is Some(salt) &&
    bcrypt_b64_decode(stored.clamped_view(start=29, end=60), 23) is Some(hash) else {
    return None
  }
  Some({ algorithm: Bcrypt(cost~), salt, hash, })
}

///|
fn is_bcrypt_string(stored : String) -> Bool {
  stored.has_prefix("$2b$") ||
  stored.has_prefix("$2y$") ||
  stored.has_prefix("$2a$")
}

///|
/// The cost of a `$2x$NN$` bcrypt string.
fn bcrypt_cost(stored : String) -> Int32? {
  guard stored.length() >= 7 && stored.get_char(6) == Some('$') else { None }
  let tens = stored.get_char(4).unwrap_or('x')
  let ones = stored.get_char(5).unwrap_or('x')
  guard tens >= '0' && tens <= '9' && ones >= '0' && ones <= '9' else { None }
  Some((tens.to_int() - '0'.to_int()) * 10 + (ones.to_int() - '0'.to_int()))
}

///|
let salt_length : Int32 = 16

///|
let hash_length : Int32 = 32

///|
let bcrypt_max_password : Int32 = 72

///|
/// Password service (Effect `Password`): hash new passwords with the configured
/// algorithm, verify stored hashes of any supported algorithm, and detect hashes that
/// should be upgraded.
pub struct Password {
  priv algorithm : PasswordAlgorithm
  priv kdf : Kdf
  priv random : SecureRandom
}

///|
/// Build a `Password` service (Effect `Password.layer`) hashing with `algorithm`,
/// deriving with `kdf` and drawing 16-byte salts from `random`.
pub fn Password::make(
  algorithm~ : PasswordAlgorithm,
  kdf~ : Kdf,
  random~ : SecureRandom,
) -> Password {
  { algorithm, kdf, random, }
}

///|
/// Hash `password` with a fresh 16-byte salt (Effect `Password.hash`): a PHC string
/// with a 32-byte hash for PBKDF2 / Argon2id, or a `$2b$` string for bcrypt. Fails
/// with `InvalidArgument` for a bcrypt password over 72 bytes (bcrypt would silently
/// ignore the rest) or a bcrypt cost outside 4..31, and `Unsupported` when the
/// `Kdf` does not provide the algorithm.
pub fn[P : PasswordInput] Password::hash(
  self : Password,
  password : P,
) -> @Concurrent.Outcome[String, CryptoError] {
  let secret = password.password_utf8()
  let salt = self.random.next_bytes(salt_length)
  match self.algorithm {
    Bcrypt(cost~) => {
      if secret.length() > bcrypt_max_password {
        return invalid_argument(
          "Password",
          "hash",
          "bcrypt only uses the first 72 password bytes; this password has \{secret.length()}",
        )
      }
      Success(@bcrypt.hash(password=secret, salt~, cost~)) catch {
        e =>
          invalid_argument(
            "Password",
            "hash",
            "bcrypt rejected the input: \{e}",
          )
      }
    }
    algorithm => {
      guard! algorithm.kdf_algorithm() is Some(kdf_algorithm)
      match
        self.kdf.derive_key(kdf_algorithm, secret, salt~, length=hash_length) {
        Success(hash) => Success(Password::encode({ algorithm, salt, hash, }))
        Failure(e) => crypto_fail("Password", "hash", e.reason())
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      }
    }
  }
}

///|
/// Check `password` against a stored hash in constant time (Effect
/// `Password.verify`). Accepts PHC strings of any algorithm and parameters, and
/// `$2b$` / `$2y$` bcrypt strings, regardless of the configured algorithm. Fails
/// with `InvalidArgument` for a malformed stored hash.
pub fn[P : PasswordInput] Password::verify(
  self : Password,
  password : P,
  stored : String,
) -> @Concurrent.Outcome[Bool, CryptoError] {
  let secret = password.password_utf8()
  if is_bcrypt_string(stored) {
    if secret.length() > bcrypt_max_password {
      return Success(false)
    }
    return Success(@bcrypt.verify(password=secret, hashed=stored)) catch {
      e => invalid_argument("Password", "decode", "invalid bcrypt hash: \{e}")
    }
  }
  match Password::decode(stored) {
    Success({ algorithm, salt, hash, }) => {
      guard! algorithm.kdf_algorithm() is Some(kdf_algorithm)
      match
        self.kdf.derive_key(kdf_algorithm, secret, salt~, length=hash.length()) {
        Success(derived) => Success(ct_equal(derived, hash))
        Failure(e) => crypto_fail("Password", "verify", e.reason())
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      }
    }
    Failure(e) => Failure(e)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
  }
}

///|
/// Whether a stored hash should be replaced on the next successful login (Effect
/// `Password.needsRehash`): its algorithm or cost parameters differ from the
/// configured ones, or its salt or hash length is not the current default.
pub fn Password::needs_rehash(
  self : Password,
  stored : String,
) -> @Concurrent.Outcome[Bool, CryptoError] {
  if is_bcrypt_string(stored) {
    guard stored.length() == 60 &&
      bcrypt_cost(stored) is Some(cost) &&
      cost >= 4 &&
      cost <= 31 &&
      bcrypt_b64_decode(stored.clamped_view(start=7, end=29), 16) is Some(_) &&
      bcrypt_b64_decode(stored.clamped_view(start=29, end=60), 23) is Some(_) else {
      return invalid_argument("Password", "decode", "invalid bcrypt hash")
    }
    return Success(
      !(self.algorithm is Bcrypt(cost=configured) && configured == cost) ||
      !stored.has_prefix("$2b$"),
    )
  }
  Password::decode(stored).map(decoded => {
    phc_params(decoded.algorithm) != phc_params(self.algorithm) ||
    decoded.salt.length() != salt_length ||
    decoded.hash.length() != hash_length
  })
}
