///|
fn stress_make_bytes(size : Int32, fill : Byte) -> Bytes {
  Bytes::from_array(Array::make(size, fill)[:])
}

///|
async test "Http/live stress: keep-alive unread 32 KiB POST bodies stay framed (client + persistent connection)" {
  let router = @Http.HttpRouter::empty()
    .post("/protected", _req => {
      // Deliberately return 401 WITHOUT reading req.body!
      Success(@Http.HttpServerResponse::text("unauthorized", status=401))
    })
    .post("/echo", async fn(req) {
      match req.text() {
        Success(body) => Success(@Http.HttpServerResponse::text(body))
        Failure(err) => Failure(err)
        FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    })

  let outcome = @Http.HttpServer::with_live(router.to_http_app(), async fn(
    addr,
  ) {
    let base = addr.url()
    let payload_32k = stress_make_bytes(32 * 1024, b'A')

    // Part A: 5 sequential 32 KiB POSTs to /protected via single HttpClient::live(),
    // followed immediately by POST /echo with "ok-after-unread".
    let client = @Http.HttpClient::live()
    for _ in 0..<5 {
      let resp = expect_ok(
        client.execute(
          @Http.HttpClientRequest::post("\{base}/protected").body_bytes(
            payload_32k,
          ),
        ),
      )
      assert_eq(resp.status, 401)
      assert_eq(expect_ok(resp.text()), "unauthorized")
    }
    let echo_resp = expect_ok(
      client.execute(
        @Http.HttpClientRequest::post("\{base}/echo").body_text(
          "ok-after-unread",
        ),
      ),
    )
    assert_eq(echo_resp.status, 200)
    assert_eq(expect_ok(echo_resp.text()), "ok-after-unread")

    // Part B: Same 5 x 32 KiB unread POSTs + 6th POST /echo on ONE persistent
    // HTTP/1.1 keep-alive TCP ClientConnection to verify wire framing stays aligned.
    let conn = @http.ClientConnection::ClientConnection(base)
    defer conn.close()
    for _ in 0..<5 {
      let hdrs : Map[@http.CaseInsensitiveString, String] = Map([])
      hdrs[@http.CaseInsensitiveString("content-length")] = payload_32k
        .length()
        .to_string()
      conn.request(Post, "/protected", extra_headers=hdrs)
      conn.write(payload_32k[:])
      let resp_hdr = conn.end_request()
      assert_eq(resp_hdr.code, 401)
      let body_bytes = conn.read_all()
      assert_eq(@utf8.decode(body_bytes), "unauthorized")
    }
    let final_bytes = b"ok-after-unread"
    let final_hdrs : Map[@http.CaseInsensitiveString, String] = Map([])
    final_hdrs[@http.CaseInsensitiveString("content-length")] = final_bytes
      .length()
      .to_string()
    conn.request(Post, "/echo", extra_headers=final_hdrs)
    conn.write(final_bytes[:])
    let final_resp = conn.end_request()
    assert_eq(final_resp.code, 200)
    assert_eq(@utf8.decode(conn.read_all()), "ok-after-unread")

    Success(())
  })
  assert_true(outcome is Success(_))
}

///|
async test "Http/live stress: HEAD Content-Length parity with GET (BytesBody, StreamBody, 204)" {
  let payload = "Hello RFC 9110 section 9.3.2 HEAD Content-Length preservation!"
  let payload_len = @utf8.encode(payload).length().to_string()
  let router = @Http.HttpRouter::empty()
    .get("/payload", _req => Success(@Http.HttpServerResponse::text(payload)))
    .head("/payload", _req => Success(@Http.HttpServerResponse::text(payload)))
    .head("/stream-sized", _req => {
      let s : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_view(
        [b"12345", b"67890"][:],
      )
      Success(
        @Http.HttpServerResponse::stream(
          s,
          content_type="application/octet-stream",
          content_length=10L,
        ),
      )
    })
    .head("/no-content", _req => {
      Success(@Http.HttpServerResponse::empty(status=204))
    })

  let outcome = @Http.HttpServer::with_live(router.to_http_app(), async fn(
    addr,
  ) {
    let base = addr.url()
    let client = @Http.HttpClient::live()

    let get_resp = expect_ok(client.get("\{base}/payload"))
    assert_eq(get_resp.status, 200)
    assert_eq(get_resp.headers.get("content-length"), Some(payload_len))
    assert_eq(expect_ok(get_resp.text()), payload)

    let head_resp = expect_ok(client.head("\{base}/payload"))
    assert_eq(head_resp.status, 200)
    assert_eq(
      head_resp.headers.get("content-length"),
      get_resp.headers.get("content-length"),
    )
    assert_eq(expect_ok(head_resp.bytes()), b"")

    let stream_head = expect_ok(client.head("\{base}/stream-sized"))
    assert_eq(stream_head.status, 200)
    assert_eq(stream_head.headers.get("content-length"), Some("10"))
    assert_eq(expect_ok(stream_head.bytes()), b"")

    let no_content_head = expect_ok(client.head("\{base}/no-content"))
    assert_eq(no_content_head.status, 204)
    assert_eq(no_content_head.headers.get("content-length"), None)
    assert_eq(expect_ok(no_content_head.bytes()), b"")

    Success(())
  })
  assert_true(outcome is Success(_))
}

///|
async test "Http/live stress: multipart upload, gzip compression, SSE stream, and mid-stream scope cancellation" {
  let big_text = repeat_str("MoonBit live HTTP gzip compression payload! ", 40)
  let sse_emitted : Ref[Int32] = { val: 0, }

  let router = @Http.HttpRouter::empty()
    .post("/upload", async fn(req) {
      let mut field_title = ""
      let mut file_name = ""
      let mut file_size = 0
      let res = req
        .multipart()
        .run_for_each(async fn(part) {
          match part {
            Field(f) => if f.key == "title" { field_title = f.value }
            File(file) => {
              file_name = file.name
              match file.bytes() {
                Success(bs) => file_size = bs.length()
                Failure(err) => return Failure(err)
                FailureWithCleanup(err, c) => return FailureWithCleanup(err, c)
                Interrupted(r) => return Interrupted(r)
                InterruptedWithCleanup(r, c) =>
                  return InterruptedWithCleanup(r, c)
                Defect(d) => return Defect(d)
              }
            }
          }
          Success(())
        })
      match res {
        Success(_) =>
          Success(
            @Http.HttpServerResponse::json({
              "title": Json::string(field_title),
              "file": Json::string(file_name),
              "size": Json::number(file_size.to_double()),
            }),
          )
        Failure(err) => Success(err.to_response())
        FailureWithCleanup(err, _) => Success(err.to_response())
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    })
    .get("/compressed", _req => {
      Success(@Http.HttpServerResponse::text(big_text))
    })
    .get("/sse", _req => {
      let s : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_pull((
          _scope,
          _tg,
        ) => {
          let i : Ref[Int32] = { val: 0, }
          @Stream.Pull::new(async fn() {
            let idx = i.val
            if idx >= 100 {
              return End
            }
            i.val = idx + 1
            sse_emitted.val = sse_emitted.val + 1
            if idx >= 2 {
              let slept = @async.handle_cancellation(() => @async.sleep(30))
              if slept is None {
                return Halt(
                  @Concurrent.Cause::interrupt(UserRequested("sse cancelled")),
                )
              }
            }
            Emit([@utf8.encode("data: event-\{idx}\n\n")])
          })
        },
      )
      Success(
        @Http.HttpServerResponse::stream(s, content_type="text/event-stream"),
      )
    })
    .use_middleware(@Http.HttpMiddleware::compression(min_size=64))

  let outcome = @Http.HttpServer::with_live(router.to_http_app(), async fn(
    addr,
  ) {
    let base = addr.url()
    let client = @Http.HttpClient::live()

    // 1. Live over-the-wire multipart/form-data upload
    let form = @Http.FormData::empty()
      .append_field("title", "wave6-live-upload")
      .append_file(
        "doc",
        "notes.bin",
        stress_make_bytes(2048, b'Z'),
        content_type="application/octet-stream",
      )
    let upload_resp = expect_ok(
      client.execute(
        @Http.HttpClientRequest::post("\{base}/upload").body_form_data(form),
      ),
    )
    assert_eq(upload_resp.status, 200)
    assert_eq(expect_ok(upload_resp.json()), {
      "title": "wave6-live-upload",
      "file": "notes.bin",
      "size": 2048.0,
    })

    // 2. Live gzip middleware compression + real wire gzip decompression
    // Pass explicit Accept-Encoding: gzip so core http does not auto-decompress
    // and we can assert Content-Encoding: gzip + raw gzip wire bytes + @gzip.decompress.
    let gz_resp = expect_ok(
      client.execute(
        @Http.HttpClientRequest::get("\{base}/compressed").set_header(
          "accept-encoding", "gzip",
        ),
      ),
    )
    assert_eq(gz_resp.status, 200)
    assert_eq(gz_resp.headers.get("content-encoding"), Some("gzip"))
    let compressed_bytes = expect_ok(gz_resp.bytes())
    assert_true(compressed_bytes.length() < @utf8.encode(big_text).length())
    let inflated = @gzip.decompress(compressed_bytes[:])
    assert_eq(@utf8.decode(inflated), big_text)

    // Also verify default HttpClient::live() auto-decompresses gzip seamlessly!
    let auto_resp = expect_ok(client.get("\{base}/compressed"))
    assert_eq(auto_resp.status, 200)
    assert_eq(expect_ok(auto_resp.text()), big_text)

    // 3. Live chunked SSE stream + mid-stream client AsyncScope cancellation
    let stream_scope = @Async.AsyncScope::new()
    let sse_resp = expect_ok(
      client.execute(
        @Http.HttpClientRequest::get("\{base}/sse"),
        scope=stream_scope,
      ),
    )
    assert_eq(sse_resp.status, 200)
    let got_events : Array[String] = []
    let mut read_done = false
    let _ = sse_resp
      .stream()
      .run_for_each(async fn(chunk) {
        let s = @utf8.decode(chunk) catch { _ => "" }
        if s.length() > 0 {
          got_events.push(s)
        }
        if got_events.length() >= 2 && !read_done {
          read_done = true
          // Close the client scope mid-stream: must cancel cleanly without hanging!
          let _ = stream_scope.close_sequential(Succeeded, 2000)
        }
        Success(())
      })
    assert_true(got_events.length() >= 2)
    let joined = got_events.join("")
    assert_true(joined.contains("data: event-0"))
    // Ensure closing the scope terminated the stream early (did not wait for all 100 events)
    assert_true(got_events.length() < 50)

    Success(())
  })
  assert_true(outcome is Success(_))
}

///|
async test "Http/live stress: 40 concurrent requests against max_connections=8 and HttpClient::live_with" {
  let router = @Http.HttpRouter::empty().get("/item/:id", async fn(req) {
    let id = req.param("id").unwrap_or("0")
    let _ = @async.handle_cancellation(() => @async.sleep(5))
    Success(@Http.HttpServerResponse::text("item-\{id}"))
  })

  let outcome = @Http.HttpServer::with_live(
    router.to_http_app(),
    host="127.0.0.1",
    port=0,
    options=@Http.HttpServerOptions::new(max_connections=Some(8)),
    async fn(addr) {
      let base = addr.url()
      let client = @Http.HttpClient::live()
      let ok_count : Ref[Int32] = { val: 0, }

      @async.with_task_group(tg => {
        for i in 0..<40 {
          tg.spawn_bg(() => {
            let resp = expect_ok(client.get("\{base}/item/\{i}"))
            assert_eq(resp.status, 200)
            assert_eq(expect_ok(resp.text()), "item-\{i}")
            ok_count.val = ok_count.val + 1
          })
        }
      })
      assert_eq(ok_count.val, 40)

      // Also verify HttpClient::live_with(verify_tls=false) against localhost HTTP
      let opts_client = @Http.HttpClient::live_with(
        headers=@Http.Headers::from_input([("x-client", "live-with")][:]),
        verify_tls=false,
      )
      let r_opts = expect_ok(opts_client.get("\{base}/item/99"))
      assert_eq(r_opts.status, 200)
      assert_eq(expect_ok(r_opts.text()), "item-99")

      Success(())
    },
  )
  assert_true(outcome is Success(_))
}
