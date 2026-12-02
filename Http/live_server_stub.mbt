/// - **Overlay**: raii-async — JS target stub for live HTTP server (returns ServeError; in-process router.to_client() works on JS).

///|
#warnings("-unused_async")
async fn open_live_server(
  _host : String,
  _port : Int32,
  _max_connections : Int32?,
) -> @Concurrent.Outcome[HttpServer, HttpServerError] noraise {
  Failure(
    ServeError(
      "HttpServer::live is not supported on the js target; use HttpRouter::to_client() for in-process testing",
    ),
  )
}
