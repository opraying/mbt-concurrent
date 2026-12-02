///|
priv struct RedactableApiKey {
  value : String
}

///|
impl @Data.Redactable for RedactableApiKey with fn redact(self) {
  let n = self.value.length()
  if n <= 4 {
    "****"
  } else {
    "****" + self.value[n - 4:].to_owned()
  }
}

///|
priv struct RedactableLogin {
  user : String
  key : RedactableApiKey
}

///|
impl @Data.Redactable for RedactableLogin with fn redact(self) {
  "Login(user=\{self.user}, key=\{@Data.Redactable::redact(self.key)})"
}

///|
fn[A : @Data.Redactable] redactable_log_line(
  label : String,
  value : A,
) -> String {
  "\{label}: \{value.redact()}"
}

///|
test "Redactable: values supply their own log-safe text" {
  let key = RedactableApiKey::{ value: "sk-1234567890", }
  assert_eq(@Data.Redactable::redact(key), "****7890")
  assert_eq(
    @Data.Redactable::redact(RedactableApiKey::{ value: "abc", }),
    "****",
  )
  assert_eq(@Data.Redactable::redact(RedactableApiKey::{ value: "", }), "****")
  let login = RedactableLogin::{ user: "kee", key, }
  let line = redactable_log_line("auth", login)
  assert_eq(line, "auth: Login(user=kee, key=****7890)")
  assert_false(line.contains("sk-123456"))
}
