///|
priv struct PrimaryKeyUser {
  id : Int32
  name : String
}

///|
impl @Data.PrimaryKey for PrimaryKeyUser with fn primary_key(self) {
  "user:\{self.id}"
}

///|
priv enum PrimaryKeyRequest {
  GetUser(Int32)
  ListUsers(page~ : Int32)
}

///|
impl @Data.PrimaryKey for PrimaryKeyRequest with fn primary_key(self) {
  match self {
    GetUser(id) => "GetUser:\{id}"
    ListUsers(page~) => "ListUsers:\{page}"
  }
}

///|
fn[A : @Data.PrimaryKey] primary_key_dedupe(items : Array[A]) -> Array[String] {
  let seen : Map[String, Unit] = Map([])
  for item in items {
    seen[item.primary_key()] = ()
  }
  seen.keys().collect()
}

///|
test "PrimaryKey: stable string identity usable generically" {
  let alice = PrimaryKeyUser::{ id: 1, name: "Alice", }
  let renamed = PrimaryKeyUser::{ id: 1, name: "Alicia", }
  let bob = PrimaryKeyUser::{ id: 2, name: "Bob", }
  assert_eq(@Data.PrimaryKey::primary_key(alice), "user:1")
  assert_eq(
    @Data.PrimaryKey::primary_key(alice),
    @Data.PrimaryKey::primary_key(renamed),
  )
  assert_true(alice.name != renamed.name)
  assert_true(
    @Data.PrimaryKey::primary_key(alice) != @Data.PrimaryKey::primary_key(bob),
  )
  assert_eq(primary_key_dedupe([alice, bob, renamed]), ["user:1", "user:2"])
  assert_eq(
    primary_key_dedupe([
      GetUser(7),
      ListUsers(page=2),
      GetUser(7),
      ListUsers(page=3),
    ]),
    ["GetUser:7", "ListUsers:2", "ListUsers:3"],
  )
}
