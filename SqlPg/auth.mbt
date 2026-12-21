/// - **Overlay**: c-procedural — PostgreSQL authentication: SCRAM-SHA-256(-PLUS) per RFC 5802/7677 with server-signature verification, and opt-in MD5 / cleartext responses.

///|
fn auth_error(message : String) -> @Sql.SqlError {
  @Sql.SqlError::make(
    AuthenticationError(
      @Sql.SqlErrorInfo::make(message~, operation="authenticate"),
    ),
  )
}

///|
fn[A] crypto_fail(
  o : @Concurrent.Outcome[A, @Crypto.CryptoError],
) -> A raise @Sql.SqlError {
  match o {
    Success(a) => a
    Failure(e) | FailureWithCleanup(e, _) => raise auth_error(e.message())
    _ => raise auth_error("crypto operation failed")
  }
}

///|
fn hmac_sha256(key : BytesView, data : BytesView) -> Bytes raise @Sql.SqlError {
  let k = crypto_fail(@Crypto.Mac::key(HmacSha256, key))
  @Crypto.Mac::make(@Crypto.SecureRandom::deterministic()).sign(k, data)
}

///|
fn sha256(data : BytesView) -> Bytes {
  @Crypto.Digest::make().digest(Sha256, data)
}

///|
/// The MD5 password response: `"md5" + hex(md5(hex(md5(password + user)) + salt))`.
pub fn md5_password(
  user : String,
  password : String,
  salt : BytesView,
) -> String {
  let d = @Crypto.Digest::make()
  let inner = d.digest_hex(Md5, @utf8.encode(password + user))
  let buf = @buffer.Buffer()
  buf.write_bytesview(@utf8.encode(inner))
  buf.write_bytesview(salt)
  "md5" + d.digest_hex(Md5, buf.to_bytes())
}

///|
/// RFC 4013 SASLprep as PostgreSQL applies it, minus NFKC normalization: ASCII
/// passwords are unchanged; otherwise non-ASCII spaces map to U+0020 and
/// "commonly mapped to nothing" characters are removed.
pub fn saslprep(password : String) -> String {
  let mut ascii = true
  for c in password {
    if c.to_int() > 0x7F {
      ascii = false
      break
    }
  }
  if ascii {
    return password
  }
  let sb = StringBuilder()
  for c in password {
    let cp = c.to_int()
    match cp {
      0x00A0 | 0x1680 | 0x202F | 0x205F | 0x3000 => sb.write_char(' ')
      _ if cp >= 0x2000 && cp <= 0x200B => sb.write_char(' ')
      0x00AD
      | 0x034F
      | 0x1806
      | 0x180B
      | 0x180C
      | 0x180D
      | 0x200C
      | 0x200D
      | 0x2060
      | 0xFEFF => ()
      _ if cp >= 0xFE00 && cp <= 0xFE0F => ()
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// The channel-binding choice of a SCRAM exchange.
#derive(Eq, @debug.Debug)
pub(all) enum ScramBinding {
  /// No TLS: `n,,`.
  NoBinding
  /// TLS, but the server offered no -PLUS mechanism: `y,,` (lets the server detect a
  /// stripped -PLUS offer).
  ClientSupports
  /// SCRAM-SHA-256-PLUS with `tls-server-end-point` data.
  TlsServerEndPoint(Bytes)
}

///|
/// A client-side SCRAM-SHA-256 exchange.
pub struct ScramClient {
  priv user : String
  priv password : String
  priv nonce : String
  priv binding : ScramBinding
  priv max_iterations : Int32
  priv mut auth_message : String
  priv mut server_signature : Bytes
}

///|
/// Starts an exchange with a client `nonce` (printable, without commas; draw it from a
/// secure random source). PostgreSQL ignores the SCRAM user name and sends "".
pub fn ScramClient::new(
  password : String,
  nonce~ : String,
  binding~ : ScramBinding = NoBinding,
  user~ : String = "",
  max_iterations~ : Int32 = 1_000_000,
) -> ScramClient {
  {
    user,
    password: saslprep(password),
    nonce,
    binding,
    max_iterations,
    auth_message: "",
    server_signature: b"",
  }
}

///|
/// The SASL mechanism name for this exchange.
pub fn ScramClient::mechanism(self : ScramClient) -> String {
  match self.binding {
    TlsServerEndPoint(_) => "SCRAM-SHA-256-PLUS"
    _ => "SCRAM-SHA-256"
  }
}

///|
fn ScramClient::gs2_header(self : ScramClient) -> String {
  match self.binding {
    NoBinding => "n,,"
    ClientSupports => "y,,"
    TlsServerEndPoint(_) => "p=tls-server-end-point,,"
  }
}

///|
fn ScramClient::first_bare(self : ScramClient) -> String {
  "n=" + self.user + ",r=" + self.nonce
}

///|
/// The client-first message.
pub fn ScramClient::client_first(self : ScramClient) -> String {
  self.gs2_header() + self.first_bare()
}

///|
fn scram_attributes(message : String) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for part in message.split(",") {
    if part.length() >= 2 && part.code_unit_at(1) == '=' {
      out[part[:1].to_owned()] = part[2:].to_owned()
    }
  }
  out
}

///|
/// Answers the server-first message with the client-final message (with proof).
/// Rejects a server nonce that does not extend the client nonce, a malformed salt, and
/// iteration counts outside 1..max_iterations.
pub fn ScramClient::client_final(
  self : ScramClient,
  server_first : String,
) -> String raise @Sql.SqlError {
  let attrs = scram_attributes(server_first)
  if attrs.get("e") is Some(e) {
    raise auth_error("SCRAM server error: " + e)
  }
  guard attrs.get("r") is Some(server_nonce) &&
    server_nonce.has_prefix(self.nonce) &&
    server_nonce.length() > self.nonce.length() else {
    raise auth_error("SCRAM server nonce does not extend the client nonce")
  }
  guard attrs.get("s") is Some(salt_b64) else {
    raise auth_error("SCRAM server-first message has no salt")
  }
  let salt = @base64.decode(salt_b64) catch {
    _ => raise auth_error("SCRAM salt is not valid base64")
  }
  let iterations = match attrs.get("i") {
    Some(i) => @string.parse_int(i) catch { _ => -1 }
    None => -1
  }
  if iterations < 1 || iterations > self.max_iterations {
    raise auth_error("SCRAM iteration count \{iterations} is out of range")
  }
  let salted = crypto_fail(
    @Crypto.Kdf::make().derive_key(
      Pbkdf2(hash=Sha256, iterations~),
      @utf8.encode(self.password),
      salt=salt[:],
      length=32,
    ),
  )
  let client_key = hmac_sha256(salted, @utf8.encode("Client Key"))
  let stored_key = sha256(client_key)
  let cbind = @buffer.Buffer()
  cbind.write_bytesview(@utf8.encode(self.gs2_header()))
  if self.binding is TlsServerEndPoint(data) {
    cbind.write_bytesview(data)
  }
  let without_proof = "c=" +
    @base64.encode(cbind.to_bytes()) +
    ",r=" +
    server_nonce
  let auth_message = self.first_bare() +
    "," +
    server_first +
    "," +
    without_proof
  let client_signature = hmac_sha256(stored_key, @utf8.encode(auth_message))
  let proof = FixedArray::make(client_key.length(), b'\x00')
  for i in 0..<client_key.length() {
    proof[i] = client_key[i] ^ client_signature[i]
  }
  let server_key = hmac_sha256(salted, @utf8.encode("Server Key"))
  self.server_signature = hmac_sha256(server_key, @utf8.encode(auth_message))
  self.auth_message = auth_message
  without_proof + ",p=" + @base64.encode(Bytes::from_array(proof[:]))
}

///|
/// Verifies the server-final message's signature (constant-time). A server that cannot
/// prove knowledge of the password is rejected even after AuthenticationOk.
pub fn ScramClient::verify_server_final(
  self : ScramClient,
  server_final : String,
) -> Unit raise @Sql.SqlError {
  if self.auth_message == "" {
    raise auth_error("SCRAM server-final message before client-final")
  }
  let attrs = scram_attributes(server_final)
  if attrs.get("e") is Some(e) {
    raise auth_error("SCRAM server error: " + e)
  }
  guard attrs.get("v") is Some(v) else {
    raise auth_error("SCRAM server-final message has no verifier")
  }
  let got = @base64.decode(v) catch {
    _ => raise auth_error("SCRAM server signature is not valid base64")
  }
  if !@Crypto.Mac::timing_safe_equal(got, self.server_signature) {
    raise auth_error("SCRAM server signature mismatch")
  }
}
