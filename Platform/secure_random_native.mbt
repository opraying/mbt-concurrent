/// - **Overlay**: raii-async — native entropy read for `secure_random_live`: 32 bytes from `/dev/urandom` via `moonbitlang/core/async/fs`.

///|
async fn secure_random_read_seed(size : Int32) -> Bytes {
  let file = @fs.open(secure_random_device, mode=ReadOnly)
  defer file.close()
  file.read_exactly(size)
}
