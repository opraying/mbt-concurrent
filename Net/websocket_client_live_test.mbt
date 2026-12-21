///|
/// Serve each connection of a local TCP listener with the handler while the
/// body runs with the port.
async fn wsl_server(
  handler : async (@Net.Socket) -> Unit,
  body : async (Int32) -> Unit,
) -> Unit {
  guard @Net.SocketServer::listen(host="127.0.0.1", port=0) is Success(server) else {
    fail("listen failed")
  }
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        ignore(server.run(async fn(sock, _scope) { handler(sock) }, scope))
      })
      body(port)
      server.close()
    })
  })
  ignore(scope.close_sequential(Succeeded, 2000))
}

///|
/// Our WebSocket server: accept with the options and echo every message.
async fn wsl_echo_server(
  sock : @Net.Socket,
  options~ : @Net.WebSocketOptions = @Net.WebSocketOptions::new(
    keepalive_interval=None,
  ),
  protocols~ : Array[String] = [],
) -> Unit {
  @async.with_task_group(g => {
    match @Net.WebSocketConn::accept(sock, g, protocols~, options~) {
      Success(ws) => {
        wsc_echo(ws)
        ws.close()
      }
      _ => ()
    }
  })
}

///|
async test "WebSocket live: our client and server over TCP, with compression and a group" {
  let opts = @Net.WebSocketOptions::new(
    keepalive_interval=None,
    permessage_deflate=true,
  )
  wsl_server(sock => wsl_echo_server(sock, options=opts), async fn(port) {
    @async.with_task_group(g => {
      let ws = wsc_ok(
        @Net.WebSocketConn::connect(
          "ws://127.0.0.1:\{port}/x",
          group=g,
          options=opts,
        ),
      )
      assert_eq(ws.extensions(), "permessage-deflate")
      let big = Bytes::makei(300000, i => (i % 7).to_byte())
      wsc_ok(ws.send_bytes(big))
      assert_eq(wsc_ok(ws.recv()), Some(Binary(big)))
      wsc_ok(ws.send_text("done"))
      assert_eq(wsc_ok(ws.recv()), Some(Text("done")))
      wsc_ok(ws.ping(payload=b"alive"))
      wsc_ok(ws.send_close())
      assert_eq(wsc_ok(ws.recv()), None)
    })
  })
}

///|
async test "WebSocket live: with_connect keeps the default keepalive and closes with 1000" {
  wsl_server(sock => wsl_echo_server(sock), async fn(port) {
    let out = @Net.WebSocketConn::with_connect("ws://127.0.0.1:\{port}/", ws => {
      wsc_ok(ws.send_text("a"))
      Success(wsc_ok(ws.recv()))
    })
    assert_eq(out, Success(Some(Text("a"))))
  })
}

///|
async test "WebSocket live: our client against the moonbitlang/core/async websocket server" {
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
      let port = server.local_addr().port
      tg.spawn_bg(() => {
        defer server.close()
        let conn = server.accept()
        defer conn.close()
        let ws = @websocket.from_http_server(conn.read_request(), conn)
        for ;; {
          let msg = ws.recv() catch { _ => break }
          match msg.kind {
            Text => ws.send_text(msg.text.read_all())
            Binary => ws.send_binary(msg.read_all())
          }
        }
      })
      let ws = wsc_ok(@Net.WebSocketConn::connect("ws://127.0.0.1:\{port}/"))
      wsc_ok(ws.send_text("héllo"))
      assert_eq(wsc_ok(ws.recv()), Some(Text("héllo")))
      let big = Bytes::make(70000, b'q')
      wsc_ok(ws.send_bytes(big))
      assert_eq(wsc_ok(ws.recv()), Some(Binary(big)))
      wsc_ok(ws.send_close(code=1000))
    })
  })
}

///|
/// A minimal HTTP CONNECT proxy for one tunnel: checks the request (and the
/// Basic credentials when auth is given), then pipes both ways.
async fn wsl_proxy(
  sock : @Net.Socket,
  auth~ : String? = None,
  seen : Ref[String],
) -> Unit {
  let buf = Buffer()
  while !@utf8.decode_lossy(buf.to_bytes()).contains("\r\n\r\n") {
    guard sock.read() is Success(Some(c)) else { return }
    buf.write_bytesview(c)
  }
  let head = @utf8.decode_lossy(buf.to_bytes())
  seen.val = head
  guard head.has_prefix("CONNECT 127.0.0.1:") else {
    ignore(sock.write(b"HTTP/1.1 400 Bad Request\r\n\r\n"))
    sock.close()
    return
  }
  if auth is Some(a) && !head.contains("Proxy-Authorization: Basic \{a}\r\n") {
    ignore(
      sock.write(
        b"HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n",
      ),
    )
    sock.close()
    return
  }
  let target = head[18:].to_owned()
  guard target.find(" ") is Some(sp) else { return }
  let mut port = 0
  for c in target[:sp] {
    port = port * 10 + (c.to_int() - '0'.to_int())
  }
  guard @Net.Socket::connect("127.0.0.1", port) is Success(up) else {
    ignore(sock.write(b"HTTP/1.1 502 Bad Gateway\r\n\r\n"))
    return
  }
  ignore(sock.write(b"HTTP/1.1 200 Connection established\r\n\r\n"))
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      while sock.read() is Success(Some(c)) {
        guard up.write(c) is Success(_) else { break }
      }
      up.close()
    })
    while up.read() is Success(Some(c)) {
      guard sock.write(c) is Success(_) else { break }
    }
    sock.close()
  })
}

///|
async test "WebSocket live: connect through an HTTP CONNECT proxy, with and without credentials" {
  wsl_server(sock => wsl_echo_server(sock), async fn(ws_port) {
    let seen : Ref[String] = { val: "", }
    wsl_server(sock => wsl_proxy(sock, seen), async fn(proxy_port) {
      let ws = wsc_ok(
        @Net.WebSocketConn::connect(
          "ws://127.0.0.1:\{ws_port}/tunnel",
          proxy="http://127.0.0.1:\{proxy_port}",
        ),
      )
      wsc_ok(ws.send_text("through"))
      assert_eq(wsc_ok(ws.recv()), Some(Text("through")))
      wsc_ok(ws.send_close())
      assert_true(
        seen.val.has_prefix("CONNECT 127.0.0.1:\{ws_port} HTTP/1.1\r\n"),
      )
      assert_false(seen.val.contains("Proxy-Authorization"))
    })
    let auth = @base64.encode(b"user:pa ss"[:])
    wsl_server(sock => wsl_proxy(sock, auth=Some(auth), seen), async fn(
      proxy_port,
    ) {
      let ws = wsc_ok(
        @Net.WebSocketConn::connect(
          "ws://127.0.0.1:\{ws_port}/",
          proxy="http://127.0.0.1:\{proxy_port}/",
          proxy_username="user",
          proxy_password="pa ss",
        ),
      )
      wsc_ok(ws.send_text("authed"))
      assert_eq(wsc_ok(ws.recv()), Some(Text("authed")))
      wsc_ok(ws.send_close())
      // wrong credentials: the proxy refuses with 407
      let refused = @Net.WebSocketConn::connect(
        "ws://127.0.0.1:\{ws_port}/",
        proxy="http://127.0.0.1:\{proxy_port}",
        proxy_username="user",
        proxy_password="wrong",
      )
      assert_true(refused is Failure(OpenError(msg)) && msg.contains("407"))
    })
  })
  // an unsupported proxy URL
  assert_true(
    @Net.WebSocketConn::connect("ws://127.0.0.1:1/", proxy="socks5://h:1")
    is Failure(OpenError(_)),
  )
}

///|
/// Whether node (22 or later, with the built-in WebSocket) can be run.
async fn wsl_node_available() -> Bool {
  let r = @process.run(
    "node",
    ["-e", "process.exit(typeof WebSocket === 'function' ? 0 : 3)"],
    stdout=Discard,
    stderr=Discard,
  ) catch {
    _ => return false
  }
  r.exit_code == 0
}

///|
/// Spawn "node --input-type=module -e script args" in the group (stdout piped).
async fn wsl_node(
  g : @async.TaskGroup,
  script : String,
  args : Array[String],
) -> @process.Process {
  @process.spawn(
    g,
    "node",
    ["--input-type=module", "-e", script] + args,
    stdout=Collect,
    stderr=Inherit,
    no_wait=true,
  )
}

///|
/// Read the child's stdout up to the first newline.
async fn wsl_read_line(p : @process.Process) -> String {
  let buf = Buffer()
  for ;; {
    let s = @utf8.decode_lossy(buf.to_bytes())
    if s.find("\n") is Some(i) {
      return s[:i].to_owned()
    }
    match p.stdout.read() {
      Some(c) => buf.write_bytesview(c)
      None => return s
    }
  }
}

///|
let wsl_node_client : String =
  #|const url = process.argv[1];
  #|const ws = new WebSocket(url, ["chat", "other"]);
  #|ws.binaryType = "arraybuffer";
  #|const out = { msgs: [] };
  #|ws.onopen = () => {
  #|  out.protocol = ws.protocol;
  #|  out.extensions = ws.extensions;
  #|  ws.send("hello");
  #|  ws.send(new Uint8Array([0, 1, 255]));
  #|  ws.send("x".repeat(100000));
  #|  ws.send("héllo wörld €");
  #|};
  #|ws.onmessage = (e) => {
  #|  out.msgs.push(typeof e.data === "string"
  #|    ? "s:" + e.data.length + ":" + e.data.slice(0, 13)
  #|    : "b:" + Buffer.from(e.data).toString("hex"));
  #|  if (out.msgs.length === 4) ws.close(1000, "done");
  #|};
  #|ws.onclose = (e) => {
  #|  out.code = e.code; out.reason = e.reason; out.clean = e.wasClean;
  #|  console.log(JSON.stringify(out));
  #|  process.exit(0);
  #|};
  #|ws.onerror = (e) => { console.log(JSON.stringify({ error: String(e.message || e.type) })); process.exit(1); };
  #|setTimeout(() => { console.log(JSON.stringify({ timeout: true, out })); process.exit(2); }, 20000);

///|
async test "WebSocket live interop: Node's built-in WebSocket client against our server" {
  if !wsl_node_available() {
    return
  }
  for deflate in [false, true] {
    let opts = @Net.WebSocketOptions::new(
      keepalive_interval=None,
      permessage_deflate=deflate,
    )
    wsl_server(
      sock => wsl_echo_server(sock, options=opts, protocols=["chat"]),
      async fn(port) {
        @async.with_task_group(g => {
          let p = wsl_node(g, wsl_node_client, ["ws://127.0.0.1:\{port}/node"])
          let line = wsl_read_line(p)
          ignore(p.wait())
          let json = @json.parse(line) catch {
            _ => fail("bad output: \{line}")
          }
          guard json is Object(o) else { fail("bad output: \{line}") }
          assert_true(o.get("protocol") is Some(String("chat")), msg=line)
          let ext = match o.get("extensions") {
            Some(String(s)) => s
            _ => ""
          }
          if deflate {
            assert_eq(ext, "permessage-deflate", msg=line)
          } else {
            assert_eq(ext, "", msg=line)
          }
          guard o.get("msgs") is Some(Array(msgs)) else { fail(line) }
          let got = msgs.map(m => if m is String(s) { s } else { "?" })
          assert_eq(
            got,
            [
              "s:5:hello", "b:0001ff", "s:100000:xxxxxxxxxxxxx", "s:13:héllo wörld €",
            ],
            msg=line,
          )
          assert_true(o.get("code") is Some(Number(1000.0, ..)), msg=line)
          assert_true(o.get("clean") is Some(True), msg=line)
        })
      },
    )
  }
}

///|
/// A Node WebSocket echo server written against the RFC (framing by hand,
/// permessage-deflate with node:zlib, no context takeover on either side).
let wsl_node_server : String =
  #|import net from "node:net";
  #|import crypto from "node:crypto";
  #|import zlib from "node:zlib";
  #|const TAIL = Buffer.from([0, 0, 255, 255]);
  #|const SYNC = { finishFlush: zlib.constants.Z_SYNC_FLUSH };
  #|function frame(op, payload, rsv1) {
  #|  const n = payload.length, b0 = 0x80 | (rsv1 ? 0x40 : 0) | op;
  #|  const head = n < 126 ? Buffer.from([b0, n])
  #|    : n < 65536 ? Buffer.from([b0, 126, n >> 8, n & 255])
  #|    : Buffer.from([b0, 127, 0, 0, 0, 0, n >>> 24, (n >> 16) & 255, (n >> 8) & 255, n & 255]);
  #|  return Buffer.concat([head, payload]);
  #|}
  #|const CRLF2 = Buffer.from([13, 10, 13, 10]);
  #|const srv = net.createServer((sock) => {
  #|  let buf = Buffer.alloc(0), up = false, deflate = false, parts = [], op = 0, comp = false;
  #|  sock.on("error", () => {});
  #|  sock.on("data", (d) => {
  #|    buf = Buffer.concat([buf, d]);
  #|    if (!up) {
  #|      const end = buf.indexOf(CRLF2);
  #|      if (end < 0) return;
  #|      const lines = buf.subarray(0, end).toString("latin1").split(String.fromCharCode(13, 10));
  #|      buf = buf.subarray(end + 4);
  #|      const hdr = (name) => { const l = lines.find((x) => x.toLowerCase().startsWith(name + ":")); return l ? l.slice(name.length + 1).trim() : ""; };
  #|      deflate = hdr("sec-websocket-extensions").includes("permessage-deflate");
  #|      const accept = crypto.createHash("sha1").update(hdr("sec-websocket-key") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64");
  #|      const resp = ["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade", "Sec-WebSocket-Accept: " + accept];
  #|      if (deflate) resp.push("Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover");
  #|      sock.write(resp.join(String.fromCharCode(13, 10)) + String.fromCharCode(13, 10, 13, 10));
  #|      up = true;
  #|    }
  #|    for (;;) {
  #|      if (buf.length < 2) return;
  #|      const b0 = buf[0], b1 = buf[1];
  #|      let len = b1 & 127, off = 2;
  #|      if (len === 126) { if (buf.length < 4) return; len = buf.readUInt16BE(2); off = 4; }
  #|      else if (len === 127) { if (buf.length < 10) return; len = Number(buf.readBigUInt64BE(2)); off = 10; }
  #|      if (!(b1 & 128)) { sock.destroy(); return; }
  #|      if (buf.length < off + 4 + len) return;
  #|      const mask = buf.subarray(off, off + 4);
  #|      const data = Buffer.from(buf.subarray(off + 4, off + 4 + len));
  #|      for (let i = 0; i < len; i++) data[i] ^= mask[i & 3];
  #|      buf = buf.subarray(off + 4 + len);
  #|      const opcode = b0 & 15, fin = (b0 & 128) !== 0;
  #|      if (opcode === 8) { sock.end(frame(8, data.subarray(0, 2), false)); return; }
  #|      if (opcode === 9) { sock.write(frame(10, data, false)); continue; }
  #|      if (opcode === 10) continue;
  #|      if (opcode !== 0) { op = opcode; comp = (b0 & 64) !== 0; parts = []; }
  #|      parts.push(data);
  #|      if (!fin) continue;
  #|      let msg = Buffer.concat(parts);
  #|      if (comp) msg = zlib.inflateRawSync(Buffer.concat([msg, TAIL]), SYNC);
  #|      let out = msg, rsv1 = false;
  #|      if (deflate) { out = zlib.deflateRawSync(msg, SYNC).subarray(0, -4); rsv1 = true; }
  #|      sock.write(frame(op, out, rsv1));
  #|    }
  #|  });
  #|});
  #|srv.listen(0, "127.0.0.1", () => process.stdout.write(srv.address().port + "\n"));
  #|setTimeout(() => process.exit(0), 30000);

///|
async test "WebSocket live interop: our client against a Node echo server (zlib permessage-deflate)" {
  if !wsl_node_available() {
    return
  }
  @async.with_timeout(30000, () => {
    @async.with_task_group(g => {
      let p = wsl_node(g, wsl_node_server, [])
      defer p.cancel()
      let port = wsl_read_line(p)
      for deflate in [false, true] {
        let ws = wsc_ok(
          @Net.WebSocketConn::connect(
            "ws://127.0.0.1:\{port}/",
            group=g,
            options=@Net.WebSocketOptions::new(
              keepalive_interval=None,
              permessage_deflate=deflate,
            ),
          ),
        )
        assert_eq(
          ws.extensions(),
          if deflate {
            "permessage-deflate; server_no_context_takeover; client_no_context_takeover"
          } else {
            ""
          },
        )
        let fox = "The quick brown fox jumps over the lazy dog. "
        let mut long = ""
        for i in 0..<300 {
          long = long + fox + i.to_string()
        }
        for m in ["Hello", "Hello", long, "", "héllo wörld €𝄞"] {
          wsc_ok(ws.send_text(m))
          assert_eq(wsc_ok(ws.recv()), Some(Text(m)))
        }
        let bin = Bytes::makei(80000, i => (i * 13 % 256).to_byte())
        wsc_ok(ws.send_bytes(bin))
        assert_eq(wsc_ok(ws.recv()), Some(Binary(bin)))
        wsc_ok(ws.ping(payload=b"node"))
        wsc_ok(ws.send_close(code=4000, reason="bye"))
        assert_eq(wsc_ok(ws.recv()), None)
      }
    })
  })
}

///|
/// A Node TLS terminator in front of a plain TCP port, with the TLS test
/// keys shipped with moonbitlang/core; prints its port, or "nokeys".
let wsl_node_tls : String =
  #|import tls from "node:tls";
  #|import net from "node:net";
  #|import fs from "node:fs";
  #|import os from "node:os";
  #|import path from "node:path";
  #|const home = process.env.MOON_HOME || path.join(os.homedir(), ".moon");
  #|const dir = path.join(home, "lib", "core", "async", "tls", "test_keys");
  #|if (!fs.existsSync(path.join(dir, "key.pem"))) { console.log("nokeys"); process.exit(0); }
  #|const upstream = Number(process.argv[1]);
  #|const srv = tls.createServer({ key: fs.readFileSync(path.join(dir, "key.pem")), cert: fs.readFileSync(path.join(dir, "cert.pem")) }, (s) => {
  #|  const u = net.connect(upstream, "127.0.0.1");
  #|  s.pipe(u); u.pipe(s);
  #|  s.on("error", () => u.destroy()); u.on("error", () => s.destroy());
  #|});
  #|srv.listen(0, "127.0.0.1", () => process.stdout.write(srv.address().port + "\n"));
  #|setTimeout(() => process.exit(0), 30000);

///|
async test "WebSocket live interop: wss:// through a Node TLS server" {
  if !wsl_node_available() {
    return
  }
  wsl_server(sock => wsl_echo_server(sock), async fn(ws_port) {
    @async.with_task_group(g => {
      let p = wsl_node(g, wsl_node_tls, [ws_port.to_string()])
      defer p.cancel()
      let line = wsl_read_line(p)
      if line == "nokeys" {
        return
      }
      let ws = wsc_ok(
        @Net.WebSocketConn::connect(
          "wss://127.0.0.1:\{line}/secure",
          trust=NoVerification,
          timeout=@Concurrent.Duration::seconds(10L),
        ),
      )
      wsc_ok(ws.send_text("over tls"))
      assert_eq(wsc_ok(ws.recv()), Some(Text("over tls")))
      wsc_ok(ws.send_close())
      // the test certificate is self-signed: the system roots reject it
      let strict = @Net.WebSocketConn::connect(
        "wss://127.0.0.1:\{line}/secure",
        timeout=@Concurrent.Duration::seconds(10L),
      )
      assert_true(strict is Failure(UpgradeError(_) | OpenError(_)))
      // wss:// through an HTTP CONNECT proxy: TLS runs inside the tunnel
      let seen : Ref[String] = { val: "", }
      wsl_server(sock => wsl_proxy(sock, seen), async fn(proxy_port) {
        let tunneled = wsc_ok(
          @Net.WebSocketConn::connect(
            "wss://127.0.0.1:\{line}/via-proxy",
            trust=NoVerification,
            proxy="http://127.0.0.1:\{proxy_port}",
            timeout=@Concurrent.Duration::seconds(10L),
          ),
        )
        wsc_ok(tunneled.send_text("tls in tunnel"))
        assert_eq(wsc_ok(tunneled.recv()), Some(Text("tls in tunnel")))
        wsc_ok(tunneled.send_close())
        assert_true(seen.val.has_prefix("CONNECT 127.0.0.1:\{line} HTTP/1.1"))
      })
    })
  })
}

///|
async test "TLS live: close wakes a pending read on a TLS socket (Node TLS server)" {
  if !wsl_node_available() {
    return
  }
  // the upstream never writes, so the client's read can only end through close
  wsl_server(
    sock => {
      while sock.read() is Success(Some(_)) {

      }
    },
    async fn(plain_port) {
      @async.with_task_group(g => {
        let p = wsl_node(g, wsl_node_tls, [plain_port.to_string()])
        defer p.cancel()
        let line = wsl_read_line(p)
        if line == "nokeys" {
          return
        }
        let mut tls_port = 0
        for c in line {
          tls_port = tls_port * 10 + (c.to_int() - '0'.to_int())
        }
        let sock = wsc_ok(
          @Net.Socket::connect_tls(
            "127.0.0.1",
            tls_port,
            trust=NoVerification,
            timeout=@Concurrent.Duration::seconds(10L),
          ),
        )
        let reader = g.spawn(() => sock.read())
        for _ in 0..<8 {
          @async.pause()
        }
        sock.close()
        assert_true(reader.wait() is Success(None))
        assert_true(sock.write_string("late") is Failure(WriteError(_)))
      })
    },
  )
}
