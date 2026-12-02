/// - **Overlay**: raii-async — Streaming byte compression & decompression codecs (gzip, raw deflate, zlib) over `moonbitlang/core/compress/{gzip,flate,zlib}` for `native+wasm+js`.

///|
fn copy_produced_bytes(buf : FixedArray[Byte], len : Int32) -> Bytes {
  if len <= 0 {
    return b""
  }
  let out : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  for i in 0..<len {
    out[i] = buf[i]
  }
  Bytes::from_array(out)
}

///|
fn clamp_codec_buffer(buffer_size : Int32) -> Int32 {
  if buffer_size < 1 {
    1
  } else {
    buffer_size
  }
}

///|
fn concat_bytes_pair(a : Bytes, b : Bytes) -> Bytes {
  if a.is_empty() {
    return b
  }
  if b.is_empty() {
    return a
  }
  let out : FixedArray[Byte] = FixedArray::make(
    a.length() + b.length(),
    b'\x00',
  )
  for i in 0..<a.length() {
    out[i] = a[i]
  }
  for i in 0..<b.length() {
    out[a.length() + i] = b[i]
  }
  Bytes::from_array(out)
}

///|
fn slice_bytes_from(bs : Bytes, start : Int32) -> Bytes {
  let len = bs.length() - start
  if len <= 0 {
    return b""
  }
  let out : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  for i in 0..<len {
    out[i] = bs[start + i]
  }
  Bytes::from_array(out)
}

///|
fn grow_codec_buffer(out_buf : Ref[FixedArray[Byte]]) -> Bool {
  let cur = out_buf.val.length()
  if cur >= 65536 {
    return false
  }
  let next = if cur < 32768 { cur * 2 } else { 65536 }
  out_buf.val = FixedArray::make(next, b'\x00')
  true
}

///|
/// Incrementally compress a stream of `Bytes` chunks into a single RFC 1952
/// gzip byte stream. Emits compressed chunks incrementally and flushes the
/// gzip trailer when upstream ends.
pub fn[E] Stream::compress_gzip(
  self : Stream[Bytes, E],
  level~ : Int32 = 6,
  buffer_size~ : Int32 = 16384,
) -> Stream[Bytes, E] {
  let cap = clamp_codec_buffer(buffer_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let enc = @gzip.Encoder::Encoder(level~)
    let out_buf : Ref[FixedArray[Byte]] = {
      val: FixedArray::make(cap, b'\x00'),
    }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let emitted : Array[Bytes] = []
            for bs in chunk {
              let mut pos : Int32 = 0
              let n = bs.length()
              while pos < n {
                let res = enc.step(
                  bs[pos:],
                  out_buf.val.mut_view(),
                  action=@flate.DeflateAction::Continue,
                )
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                if res.status is Done {
                  break
                }
                if res.consumed == 0 && res.produced == 0 {
                  if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                    continue
                  }
                  break
                }
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
          }
          End => {
            done.val = true
            let emitted : Array[Bytes] = []
            while !enc.is_finished() {
              let res = enc.step(
                b""[:],
                out_buf.val.mut_view(),
                action=@flate.DeflateAction::Finish,
              )
              if res.produced > 0 {
                emitted.push(copy_produced_bytes(out_buf.val, res.produced))
              }
              if res.status is Done {
                break
              }
              if res.produced == 0 && res.consumed == 0 {
                if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                  continue
                }
                break
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}

///|
/// Incrementally decompress a stream of RFC 1952 gzip `Bytes` chunks (including
/// concatenated multi-member gzip streams), verifying CRC-32 and ISIZE trailers.
/// Corrupt or truncated inputs halt the stream via `on_invalid`.
pub fn[E] Stream::decompress_gzip(
  self : Stream[Bytes, E],
  on_invalid~ : (String) -> E,
  buffer_size~ : Int32 = 16384,
) -> Stream[Bytes, E] {
  let cap = clamp_codec_buffer(buffer_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let dec = @gzip.Decoder::Decoder()
    let out_buf : Ref[FixedArray[Byte]] = {
      val: FixedArray::make(cap, b'\x00'),
    }
    let carry : Ref[Bytes] = { val: b"", }
    let done : Ref[Bool] = { val: false, }
    let saw_input : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let emitted : Array[Bytes] = []
            for bs in chunk {
              if bs.is_empty() {
                continue
              }
              saw_input.val = true
              let input = if carry.val.is_empty() {
                bs
              } else {
                let merged = concat_bytes_pair(carry.val, bs)
                carry.val = b""
                merged
              }
              let mut pos : Int32 = 0
              let n = input.length()
              while pos < n {
                let was_finished = dec.is_finished()
                if was_finished {
                  dec.reset()
                }
                let res = dec.step(input[pos:], out_buf.val.mut_view()) catch {
                  err => {
                    done.val = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("gzip decompress error: \{err.to_string()}"),
                      ),
                    )
                  }
                }
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                match res.status {
                  NeedMoreOutput =>
                    if res.consumed == 0 && res.produced == 0 {
                      if grow_codec_buffer(out_buf) {
                        continue
                      }
                      done.val = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid("gzip decompress error: decoder stalled"),
                        ),
                      )
                    } else {
                      continue
                    }
                  NeedMoreInput =>
                    if pos >= n {
                      break
                    } else if res.consumed == 0 && res.produced == 0 {
                      carry.val = slice_bytes_from(input, pos)
                      break
                    }
                  Done =>
                    if pos >= n {
                      break
                    } else if res.consumed == 0 &&
                      res.produced == 0 &&
                      was_finished {
                      done.val = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid(
                            "gzip decompress error: stalled at member boundary",
                          ),
                        ),
                      )
                    }
                }
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
          }
          End => {
            done.val = true
            let emitted : Array[Bytes] = []
            if !saw_input.val {
              return Halt(
                @Concurrent.Cause::fail(
                  on_invalid("gzip decompress error: empty input"),
                ),
              )
            }
            if !carry.val.is_empty() {
              let rem = carry.val
              carry.val = b""
              let mut pos : Int32 = 0
              let n = rem.length()
              while pos < n {
                if dec.is_finished() {
                  dec.reset()
                }
                let res = dec.step(rem[pos:], out_buf.val.mut_view()) catch {
                  err =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("gzip decompress error: \{err.to_string()}"),
                      ),
                    )
                }
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                if res.consumed == 0 && res.produced == 0 {
                  if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                    continue
                  }
                  return Halt(
                    @Concurrent.Cause::fail(
                      on_invalid("gzip decompress error: truncated stream"),
                    ),
                  )
                }
              }
            }
            if !dec.is_finished() {
              for ;; {
                let res = dec.step(b""[:], out_buf.val.mut_view()) catch {
                  err =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("gzip decompress error: \{err.to_string()}"),
                      ),
                    )
                }
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                match res.status {
                  NeedMoreOutput =>
                    if res.consumed == 0 && res.produced == 0 {
                      if grow_codec_buffer(out_buf) {
                        continue
                      }
                      break
                    } else {
                      continue
                    }
                  Done => break
                  NeedMoreInput => break
                }
              }
              if !dec.is_finished() {
                ignore(
                  dec.check_end() catch {
                    err =>
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid(
                            "gzip decompress error: \{err.to_string()}",
                          ),
                        ),
                      )
                  },
                )
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}

///|
/// Incrementally compress a stream of `Bytes` chunks into a raw RFC 1951
/// DEFLATE byte stream.
pub fn[E] Stream::compress_deflate(
  self : Stream[Bytes, E],
  level~ : Int32 = 6,
  buffer_size~ : Int32 = 16384,
) -> Stream[Bytes, E] {
  let cap = clamp_codec_buffer(buffer_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let enc = @flate.IncrementalEncoder::IncrementalEncoder(level~)
    let out_buf : Ref[FixedArray[Byte]] = {
      val: FixedArray::make(cap, b'\x00'),
    }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let emitted : Array[Bytes] = []
            for bs in chunk {
              let mut pos : Int32 = 0
              let n = bs.length()
              while pos < n {
                let res = enc.step(
                  bs[pos:],
                  out_buf.val.mut_view(),
                  action=@flate.DeflateAction::Continue,
                )
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                if res.status is Done {
                  break
                }
                if res.consumed == 0 && res.produced == 0 {
                  if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                    continue
                  }
                  break
                }
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
          }
          End => {
            done.val = true
            let emitted : Array[Bytes] = []
            while !enc.is_finished() {
              let res = enc.step(
                b""[:],
                out_buf.val.mut_view(),
                action=@flate.DeflateAction::Finish,
              )
              if res.produced > 0 {
                emitted.push(copy_produced_bytes(out_buf.val, res.produced))
              }
              if res.status is Done {
                break
              }
              if res.produced == 0 && res.consumed == 0 {
                if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                  continue
                }
                break
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}

///|
/// Incrementally decompress a stream of raw RFC 1951 DEFLATE `Bytes` chunks.
/// Corrupt, truncated, or trailing inputs halt the stream via `on_invalid`.
pub fn[E] Stream::decompress_deflate(
  self : Stream[Bytes, E],
  on_invalid~ : (String) -> E,
  buffer_size~ : Int32 = 16384,
) -> Stream[Bytes, E] {
  let cap = clamp_codec_buffer(buffer_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let dec = @flate.IncrementalDecoder::IncrementalDecoder()
    let out_buf : Ref[FixedArray[Byte]] = {
      val: FixedArray::make(cap, b'\x00'),
    }
    let carry : Ref[Bytes] = { val: b"", }
    let done : Ref[Bool] = { val: false, }
    let saw_input : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let emitted : Array[Bytes] = []
            for bs in chunk {
              if bs.is_empty() {
                continue
              }
              saw_input.val = true
              if dec.is_finished() {
                done.val = true
                return Halt(
                  @Concurrent.Cause::fail(
                    on_invalid("deflate decompress error: trailing data"),
                  ),
                )
              }
              let input = if carry.val.is_empty() {
                bs
              } else {
                let merged = concat_bytes_pair(carry.val, bs)
                carry.val = b""
                merged
              }
              let mut pos : Int32 = 0
              let n = input.length()
              while pos < n {
                let res = dec.step(input[pos:], out_buf.val.mut_view()) catch {
                  err => {
                    done.val = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid(
                          "deflate decompress error: \{err.to_string()}",
                        ),
                      ),
                    )
                  }
                }
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                match res.status {
                  NeedMoreOutput =>
                    if res.consumed == 0 && res.produced == 0 {
                      if grow_codec_buffer(out_buf) {
                        continue
                      }
                      done.val = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid(
                            "deflate decompress error: decoder stalled",
                          ),
                        ),
                      )
                    } else {
                      continue
                    }
                  NeedMoreInput =>
                    if pos >= n {
                      break
                    } else if res.consumed == 0 && res.produced == 0 {
                      carry.val = slice_bytes_from(input, pos)
                      break
                    }
                  Done =>
                    if pos < n {
                      done.val = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid("deflate decompress error: trailing data"),
                        ),
                      )
                    } else {
                      break
                    }
                }
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
          }
          End => {
            done.val = true
            let emitted : Array[Bytes] = []
            if !saw_input.val {
              return Halt(
                @Concurrent.Cause::fail(
                  on_invalid("deflate decompress error: empty input"),
                ),
              )
            }
            if !carry.val.is_empty() {
              let rem = carry.val
              carry.val = b""
              let mut pos : Int32 = 0
              let n = rem.length()
              while pos < n {
                let res = dec.step(rem[pos:], out_buf.val.mut_view()) catch {
                  err =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid(
                          "deflate decompress error: \{err.to_string()}",
                        ),
                      ),
                    )
                }
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                if res.consumed == 0 && res.produced == 0 {
                  if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                    continue
                  }
                  return Halt(
                    @Concurrent.Cause::fail(
                      on_invalid("deflate decompress error: truncated stream"),
                    ),
                  )
                }
                if res.status is Done {
                  if pos < n {
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("deflate decompress error: trailing data"),
                      ),
                    )
                  }
                  break
                }
              }
            }
            if !dec.is_finished() {
              for ;; {
                let res = dec.step(b""[:], out_buf.val.mut_view()) catch {
                  err =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid(
                          "deflate decompress error: \{err.to_string()}",
                        ),
                      ),
                    )
                }
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                match res.status {
                  NeedMoreOutput =>
                    if res.consumed == 0 && res.produced == 0 {
                      if grow_codec_buffer(out_buf) {
                        continue
                      }
                      break
                    } else {
                      continue
                    }
                  Done => break
                  NeedMoreInput => break
                }
              }
              if !dec.is_finished() {
                return Halt(
                  @Concurrent.Cause::fail(
                    on_invalid("deflate decompress error: truncated stream"),
                  ),
                )
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}

///|
/// Incrementally compress a stream of `Bytes` chunks into an RFC 1950 zlib
/// byte stream (header + DEFLATE blocks + Adler-32 trailer).
pub fn[E] Stream::compress_zlib(
  self : Stream[Bytes, E],
  level~ : Int32 = 6,
  buffer_size~ : Int32 = 16384,
) -> Stream[Bytes, E] {
  let cap = clamp_codec_buffer(buffer_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let enc = @zlib.Encoder::Encoder(level~)
    let out_buf : Ref[FixedArray[Byte]] = {
      val: FixedArray::make(cap, b'\x00'),
    }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let emitted : Array[Bytes] = []
            for bs in chunk {
              let mut pos : Int32 = 0
              let n = bs.length()
              while pos < n {
                let res = enc.step(
                  bs[pos:],
                  out_buf.val.mut_view(),
                  action=@flate.DeflateAction::Continue,
                )
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                if res.status is Done {
                  break
                }
                if res.consumed == 0 && res.produced == 0 {
                  if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                    continue
                  }
                  break
                }
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
          }
          End => {
            done.val = true
            let emitted : Array[Bytes] = []
            while !enc.is_finished() {
              let res = enc.step(
                b""[:],
                out_buf.val.mut_view(),
                action=@flate.DeflateAction::Finish,
              )
              if res.produced > 0 {
                emitted.push(copy_produced_bytes(out_buf.val, res.produced))
              }
              if res.status is Done {
                break
              }
              if res.produced == 0 && res.consumed == 0 {
                if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                  continue
                }
                break
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}

///|
/// Incrementally decompress a stream of RFC 1950 zlib `Bytes` chunks,
/// verifying header and Adler-32 trailer. Corrupt, truncated, or trailing
/// inputs halt the stream via `on_invalid`.
pub fn[E] Stream::decompress_zlib(
  self : Stream[Bytes, E],
  on_invalid~ : (String) -> E,
  buffer_size~ : Int32 = 16384,
) -> Stream[Bytes, E] {
  let cap = clamp_codec_buffer(buffer_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let dec = @zlib.Decoder::Decoder()
    let out_buf : Ref[FixedArray[Byte]] = {
      val: FixedArray::make(cap, b'\x00'),
    }
    let carry : Ref[Bytes] = { val: b"", }
    let done : Ref[Bool] = { val: false, }
    let saw_input : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let emitted : Array[Bytes] = []
            for bs in chunk {
              if bs.is_empty() {
                continue
              }
              saw_input.val = true
              if dec.is_finished() {
                done.val = true
                return Halt(
                  @Concurrent.Cause::fail(
                    on_invalid("zlib decompress error: trailing data"),
                  ),
                )
              }
              let input = if carry.val.is_empty() {
                bs
              } else {
                let merged = concat_bytes_pair(carry.val, bs)
                carry.val = b""
                merged
              }
              let mut pos : Int32 = 0
              let n = input.length()
              while pos < n {
                let res = dec.step(input[pos:], out_buf.val.mut_view()) catch {
                  err => {
                    done.val = true
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("zlib decompress error: \{err.to_string()}"),
                      ),
                    )
                  }
                }
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                match res.status {
                  NeedMoreOutput =>
                    if res.consumed == 0 && res.produced == 0 {
                      if grow_codec_buffer(out_buf) {
                        continue
                      }
                      done.val = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid("zlib decompress error: decoder stalled"),
                        ),
                      )
                    } else {
                      continue
                    }
                  NeedMoreInput =>
                    if pos >= n {
                      break
                    } else if res.consumed == 0 && res.produced == 0 {
                      carry.val = slice_bytes_from(input, pos)
                      break
                    }
                  Done =>
                    if pos < n || !dec.unused_input().is_empty() {
                      done.val = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid("zlib decompress error: trailing data"),
                        ),
                      )
                    } else {
                      break
                    }
                }
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
          }
          End => {
            done.val = true
            let emitted : Array[Bytes] = []
            if !saw_input.val {
              return Halt(
                @Concurrent.Cause::fail(
                  on_invalid("zlib decompress error: empty input"),
                ),
              )
            }
            if !carry.val.is_empty() {
              let rem = carry.val
              carry.val = b""
              let mut pos : Int32 = 0
              let n = rem.length()
              while pos < n {
                let res = dec.step(rem[pos:], out_buf.val.mut_view()) catch {
                  err =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("zlib decompress error: \{err.to_string()}"),
                      ),
                    )
                }
                pos = pos + res.consumed
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                if res.consumed == 0 && res.produced == 0 {
                  if res.status is NeedMoreOutput && grow_codec_buffer(out_buf) {
                    continue
                  }
                  return Halt(
                    @Concurrent.Cause::fail(
                      on_invalid("zlib decompress error: truncated stream"),
                    ),
                  )
                }
                if res.status is Done {
                  if pos < n || !dec.unused_input().is_empty() {
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("zlib decompress error: trailing data"),
                      ),
                    )
                  }
                  break
                }
              }
            }
            if !dec.is_finished() {
              for ;; {
                let res = dec.step(b""[:], out_buf.val.mut_view()) catch {
                  err =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("zlib decompress error: \{err.to_string()}"),
                      ),
                    )
                }
                if res.produced > 0 {
                  emitted.push(copy_produced_bytes(out_buf.val, res.produced))
                }
                match res.status {
                  NeedMoreOutput =>
                    if res.consumed == 0 && res.produced == 0 {
                      if grow_codec_buffer(out_buf) {
                        continue
                      }
                      break
                    } else {
                      continue
                    }
                  Done => break
                  NeedMoreInput => break
                }
              }
              if !dec.is_finished() {
                ignore(
                  dec.check_end() catch {
                    err =>
                      return Halt(
                        @Concurrent.Cause::fail(
                          on_invalid(
                            "zlib decompress error: \{err.to_string()}",
                          ),
                        ),
                      )
                  },
                )
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
            return End
          }
          Halt(c) => {
            if !is_cancelled_pull(c) {
              done.val = true
            }
            return Halt(c)
          }
        }
      }
    })
  })
}
