/// - **Overlay**: ffi-paths — Filename helpers for the native amalgamation and wasm host imports.

///|
const SQLITE_OPEN_READONLY : Int32 = 0x00000001

///|
const SQLITE_OPEN_READWRITE : Int32 = 0x00000002

///|
const SQLITE_OPEN_CREATE : Int32 = 0x00000004

///|
fn c_string(s : String) -> Bytes {
  let raw = @utf8.encode(s)
  let arr : Array[Byte] = []
  for b in raw {
    arr.push(b)
  }
  arr.push(b'\x00')
  Bytes::from_array(arr)
}
