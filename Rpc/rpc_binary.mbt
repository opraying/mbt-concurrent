/// - **Overlay**: codec-holes — SchemaBinary hole codecs of the binary RPC
/// serialization: payloads, stream chunks and exits as SchemaBinary frames.

///|
/// The codec filling the schema-dependent holes of RPC messages for a binary
/// serialization (Effect `RpcSerialization.codecFor =
/// SchemaBinary.toCodecDirect`). On the `FromClient` / `FromServer` side a
/// filled hole travels as a base64 JSON string (request payloads, stream chunk
/// values as a one-element array) or as `ExitEncoded::Hole` (exits).
priv struct RpcHoleCodec {
  fingerprint : Bool
  layouts : Map[String, @Encoding.BinaryLayout]
}

///|
fn RpcHoleCodec::new(fingerprint : Bool) -> RpcHoleCodec {
  { fingerprint, layouts: Map([]), }
}

///|
/// Layouts of one procedure's holes.
priv struct RpcHoleRoute {
  exit : @Encoding.BinaryLayout
  chunk : @Encoding.BinaryLayout?
}

///|
fn RpcHoleCodec::cached(
  self : RpcHoleCodec,
  key : String,
  build : () -> @Encoding.BinaryLayout,
) -> @Encoding.BinaryLayout {
  match self.layouts.get(key) {
    Some(l) => l
    None => {
      let l = build()
      self.layouts[key] = l
      l
    }
  }
}

///|
/// Effect `Rpc.exitSchema`: the success (`Void` for streams and discarded
/// calls), the union of the error and middleware error schemas, and the
/// defect schema.
fn rpc_def_exit_layout(def : RpcDef, discard : Bool) -> @Encoding.BinaryLayout {
  let seen : Map[String, Bool] = Map([])
  let failures : Array[@Encoding.BinaryLayout] = []
  let add = fn(doc : @Schema.JsonSchemaDocument) {
    let key = doc.to_json().stringify()
    if !seen.contains(key) {
      seen[key] = true
      failures.push(@Encoding.BinaryLayout::from_json_schema(doc))
    }
  }
  add((def.error_json_schema)())
  for mw in def.middlewares {
    if mw.error_json_schema is Some(f) {
      add(f())
    }
  }
  let success = if def.is_stream || discard {
    @Encoding.BinaryLayout::undefined()
  } else {
    (def.success_layout)()
  }
  @Encoding.BinaryLayout::exit(
    success~,
    failure=@Encoding.BinaryLayout::union(failures),
    defect=(def.defect_layout)(),
  )
}

///|
/// The holes of a request for `def` (`None`: an unknown tag, answered with
/// Effect's `Exit(Never, Never, Defect)`).
fn RpcHoleCodec::route(
  self : RpcHoleCodec,
  def : RpcDef?,
  discard : Bool,
) -> RpcHoleRoute {
  match def {
    None => {
      let exit = self.cached("unknown", () => {
        @Encoding.BinaryLayout::exit(
          success=@Encoding.BinaryLayout::never(),
          failure=@Encoding.BinaryLayout::never(),
          defect=@Encoding.BinaryLayout::json(),
        )
      })
      { exit, chunk: None, }
    }
    Some(def) => {
      let tag = def.tag
      let exit = self.cached(
        (if discard { "discard-exit:" } else { "exit:" }) + tag,
        () => rpc_def_exit_layout(def, discard),
      )
      let chunk = if def.is_stream {
        Some(
          self.cached("chunk:" + tag, () => {
            @Encoding.BinaryLayout::non_empty_array((def.success_layout)())
          }),
        )
      } else {
        None
      }
      { exit, chunk, }
    }
  }
}

///|
fn RpcHoleCodec::payload_layout(
  self : RpcHoleCodec,
  def : RpcDef,
) -> @Encoding.BinaryLayout {
  self.cached("payload:" + def.tag, () => (def.payload_layout)())
}

///|
fn RpcHoleCodec::encode(
  self : RpcHoleCodec,
  layout : @Encoding.BinaryLayout,
  value : Json,
) -> Bytes raise @Encoding.EncodingError {
  layout.codec(fingerprint=self.fingerprint).encode(value)
}

///|
fn RpcHoleCodec::decode(
  self : RpcHoleCodec,
  layout : @Encoding.BinaryLayout,
  bytes : BytesView,
) -> Json raise @Encoding.EncodingError {
  layout.codec(fingerprint=self.fingerprint).decode(bytes)
}

///|
/// Fill a payload hole: the payload's JSON encoding becomes a base64 frame.
fn RpcHoleCodec::encode_payload(
  self : RpcHoleCodec,
  def : RpcDef,
  payload : Json,
) -> Json raise @Encoding.EncodingError {
  let bytes = self.encode(self.payload_layout(def), payload)
  Json::string(@Encoding.Base64::encode(bytes[:]))
}

///|
fn hole_bytes(hole : Json) -> Bytes raise @Encoding.EncodingError {
  guard hole is String(s) else {
    raise @Encoding.EncodingError::decode(
      module_name="RpcSerialization",
      "Expected a binary hole",
    )
  }
  @Encoding.Base64::decode(s[:])
}

///|
fn RpcHoleCodec::decode_payload(
  self : RpcHoleCodec,
  def : RpcDef,
  hole : Json,
) -> Json raise @Encoding.EncodingError {
  self.decode(self.payload_layout(def), hole_bytes(hole)[:])
}

///|
fn RpcHoleCodec::encode_exit(
  self : RpcHoleCodec,
  route : RpcHoleRoute,
  exit : ExitEncoded,
) -> ExitEncoded raise @Encoding.EncodingError {
  match exit {
    Hole(_) => exit
    _ => Hole(self.encode(route.exit, exit.to_json()))
  }
}

///|
fn RpcHoleCodec::decode_exit(
  self : RpcHoleCodec,
  route : RpcHoleRoute,
  exit : ExitEncoded,
) -> ExitEncoded raise @Encoding.EncodingError {
  guard exit is Hole(bytes) else { exit }
  match ExitEncoded::from_json(self.decode(route.exit, bytes[:])) {
    Ok(e) => e
    Err(msg) =>
      raise @Encoding.EncodingError::decode(module_name="RpcSerialization", msg)
  }
}

///|
fn RpcHoleCodec::encode_chunk(
  self : RpcHoleCodec,
  route : RpcHoleRoute,
  values : Array[Json],
) -> Array[Json] raise @Encoding.EncodingError {
  guard route.chunk is Some(layout) else {
    raise @Encoding.EncodingError::encode(
      module_name="RpcSerialization",
      "Chunk for a non-streaming procedure",
    )
  }
  let bytes = self.encode(layout, Json::array(values))
  [Json::string(@Encoding.Base64::encode(bytes[:]))]
}

///|
fn RpcHoleCodec::decode_chunk(
  self : RpcHoleCodec,
  route : RpcHoleRoute,
  values : Array[Json],
) -> Array[Json] raise @Encoding.EncodingError {
  guard route.chunk is Some(layout) && values is [hole] else {
    raise @Encoding.EncodingError::decode(
      module_name="RpcSerialization",
      "Expected one binary chunk hole",
    )
  }
  guard self.decode(layout, hole_bytes(hole)[:]) is Array(items) else {
    raise @Encoding.EncodingError::decode(
      module_name="RpcSerialization",
      "Expected an array of chunk values",
    )
  }
  items
}

///|
/// Server side of the holes: the route of each answered request, keyed by
/// `flight_key`.
priv struct RpcServerHoles {
  codec : RpcHoleCodec
  routes : Map[String, RpcHoleRoute]
}

///|
/// Wrap a server's `on_from_server` so that exits and chunks leave with their
/// holes filled; an encode failure answers the request with a defect exit
/// (Effect `Failed to encode response for RPC ...`).
fn RpcServerHoles::wrap_send(
  self : RpcServerHoles,
  send : async (Int32, FromServer) -> Unit noraise,
) -> async (Int32, FromServer) -> Unit noraise {
  async fn(client_id, msg) noraise {
    match msg {
      Exit(request_id~, exit~) => {
        let key = flight_key(client_id, request_id)
        let route = match self.routes.get(key) {
          Some(r) => {
            self.routes.remove(key)
            r
          }
          None => self.codec.route(None, false)
        }
        let out = self.codec.encode_exit(route, exit) catch {
          err => {
            let die = ExitEncoded::Failure([
              Die(
                Json::string(
                  "Failed to encode response for RPC: \{err.message()}",
                ),
              ),
            ])
            self.codec.encode_exit(route, die) catch {
              _ => {
                send(
                  client_id,
                  Defect(Json::string("Failed to encode RPC response exit")),
                )
                return
              }
            }
          }
        }
        send(client_id, Exit(request_id~, exit=out))
      }
      Chunk(request_id~, values~) => {
        let key = flight_key(client_id, request_id)
        let route = self.routes
          .get(key)
          .unwrap_or(self.codec.route(None, false))
        let encoded : Result[Array[Json], @Encoding.EncodingError] = Ok(
          self.codec.encode_chunk(route, values),
        ) catch {
          err => Err(err)
        }
        match encoded {
          Ok(holes) => send(client_id, Chunk(request_id~, values=holes))
          Err(err) =>
            send(
              client_id,
              Defect(
                Json::string(
                  "Failed to encode response for RPC: \{err.message()}",
                ),
              ),
            )
        }
      }
      other => send(client_id, other)
    }
  }
}

///|
fn RpcServerHoles::forget_client(
  self : RpcServerHoles,
  client_id : Int32,
) -> Unit {
  let prefix = "\{client_id}:"
  let stale : Array[String] = []
  for k, _ in self.routes {
    if k.has_prefix(prefix) {
      stale.push(k)
    }
  }
  for k in stale {
    self.routes.remove(k)
  }
}
