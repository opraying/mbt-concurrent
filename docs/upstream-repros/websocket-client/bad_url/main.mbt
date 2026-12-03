///|
/// @websocket.connect with a URL that has no scheme aborts the process
/// instead of raising (core/async/websocket/client.mbt).
async fn main {
  println("connecting to \"127.0.0.1:1/\"")
  let r = try {
    @async.with_timeout_opt(5000, () => {
      let c = @websocket.connect("127.0.0.1:1/")
      c.close()
    })
    |> ignore
    "connected"
  } catch {
    e => "connect raised \{e}"
  }
  println("not reached: \{r}")
}
