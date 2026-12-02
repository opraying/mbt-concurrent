///|
fn tar_octal_field(b : Bytes, off : Int32, len : Int32) -> String {
  let buf = StringBuilder()
  for i in off..<(off + len) {
    let c = b[i]
    if c == b'\x00' || c == b' ' {
      break
    }
    buf.write_char(c.to_char())
  }
  buf.to_string()
}

///|
test "Tar: ustar header layout and checksum are byte exact" {
  let archive = @Encoding.Tar::encode_bytes(
    [
      @Encoding.Tar::file_string(
        "a.txt",
        "hi",
        mode=0o644,
        mtime_secs=1700000000L,
      ),
    ][:],
  )
  // header + one data block + two zero end blocks
  assert_eq(archive.length(), 512 * 4)
  assert_eq(tar_octal_field(archive, 0, 100), "a.txt")
  assert_eq(tar_octal_field(archive, 100, 8), "0000644")
  assert_eq(tar_octal_field(archive, 124, 12), "00000000002")
  assert_eq(
    tar_octal_field(archive, 136, 12),
    (1700000000).to_string(radix=8).pad_start(11, '0'),
  )
  assert_eq(archive[156], b'0')
  assert_eq(archive[257:263].to_owned(), b"ustar\x00")
  assert_eq(archive[263:265].to_owned(), b"00")
  // Checksum: sum of the header bytes with the checksum field read as spaces.
  let mut sum = 0
  for i in 0..<512 {
    sum += if i >= 148 && i < 156 { 32 } else { archive[i].to_int() }
  }
  assert_eq(
    tar_octal_field(archive, 148, 8),
    sum.to_string(radix=8).pad_start(6, '0'),
  )
  assert_eq(archive[512:514].to_owned(), b"hi")
  for i in 514..<archive.length() {
    assert_eq(archive[i], b'\x00')
  }
}

///|
test "Tar: long, non-ASCII and link paths round trip via ustar prefix or PAX" {
  let dir150 = String::make(150, 'd')
  let entries = [
    @Encoding.Tar::file_string(dir150 + "/" + String::make(99, 'f'), "a"),
    @Encoding.Tar::file_string(String::make(300, 'x'), "b"),
    @Encoding.Tar::file_string("caf\u{e9}/\u{1F600}.txt", "c"),
    @Encoding.Tar::symlink("link", String::make(200, 't')),
    @Encoding.Tar::directory("only/dir"),
    @Encoding.Tar::file_string("empty", ""),
  ]
  let decoded = @Encoding.Tar::decode_bytes(
    @Encoding.Tar::encode_bytes(entries[:]),
  )
  assert_eq(decoded.length(), entries.length())
  for i, d in decoded {
    assert_eq(d.header.path, entries[i].header.path)
    assert_eq(d.header.link_target, entries[i].header.link_target)
    assert_eq(d.content, entries[i].content)
  }
  assert_eq(decoded[4].header.path, "only/dir/")
}

///|
test "Tar: property round trip of generated entries" {
  let name_gen = @Testing.Gen::string_of(
    @Testing.Gen::one_of(['a', 'b', '/', '.', '-', '\u{e9}', '_'][:]),
    max_len=40,
  ).map(s => "p" + s.replace_all(old="/", new="/q") + "z")
  let body_gen = @Testing.Gen::array_of(
    @Testing.Gen::int_between(0, 255),
    max_len=1100,
  )
  let entry_gen = name_gen.zip(body_gen).zip(@Testing.Gen::int_between(0, 4))
  let r = @Testing.check(
    @Testing.Gen::array_of(entry_gen, max_len=5),
    fn(specs) {
      let entries = specs.map(s => {
        let ((name, body), rep) = s
        let path = String::make(rep * 60, 'L') + name
        @Encoding.Tar::file(
          path,
          Bytes::makei(body.length(), i => body[i].to_byte()),
          mode=0o600,
        )
      })
      let bytes = @Encoding.Tar::encode_bytes(entries[:]) catch {
        _ => return false
      }
      if bytes.length() % 512 != 0 {
        return false
      }
      let back = @Encoding.Tar::decode_bytes(bytes) catch { _ => return false }
      back.length() == entries.length() &&
      back
      .mapi((i, e) => {
        e.header.path == entries[i].header.path &&
        e.content == entries[i].content &&
        e.header.size == entries[i].header.size &&
        e.header.mode == 0o600
      })
      .iter()
      .all(x => x)
    },
    runs=60,
    seed=5UL,
  )
  assert_true(r.is_passed())
}

///|
test "Tar: empty, truncated and corrupt archives" {
  assert_true(@Encoding.Tar::decode_bytes(b"").is_empty())
  assert_true(
    @Encoding.Tar::decode_bytes(Bytes::make(1024, b'\x00')).is_empty(),
  )
  let archive = @Encoding.Tar::encode_bytes(
    [@Encoding.Tar::file("big.bin", Bytes::make(2000, b'\x07'))][:],
  )
  for cut in [100, 511, 600, 1500] {
    let failed = try {
      let _ = @Encoding.Tar::decode_bytes(archive[:cut])
      false
    } catch {
      @Encoding.TarError(_) => true
    }
    assert_true(failed, msg="cut \{cut}")
  }
  // A size field that is not octal is rejected (checksum fixed up to match).
  let bad = FixedArray::make(archive.length(), b'\x00')
  for i in 0..<archive.length() {
    bad[i] = archive[i]
  }
  bad[124] = b'9'
  let mut sum = 0
  for i in 0..<512 {
    sum += if i >= 148 && i < 156 { 32 } else { bad[i].to_int() }
  }
  let ck = sum.to_string(radix=8).pad_start(6, '0')
  for i, ch in ck.to_array() {
    bad[148 + i] = ch.to_int().to_byte()
  }
  bad[154] = b'\x00'
  bad[155] = b' '
  let bad_size = try {
    let _ = @Encoding.Tar::decode_bytes(Bytes::from_array(bad))
    false
  } catch {
    @Encoding.TarError(kind=InvalidHeader, ..) => true
    _ => false
  }
  assert_true(bad_size)
}

///|
async test "Tar: file_stream size mismatch fails the encoder" {
  let body : @Stream.Stream[Bytes, @Encoding.TarError] = @Stream.Stream::from_view(
    [b"abc"][:],
  )
  let res = @Stream.Stream::from_view(
      [@Encoding.Tar::file_stream("s", 5L, body)][:],
    )
    .pipe_through_channel(@Encoding.Tar::encode())
    .run_collect()
  match res {
    Failure(e) => assert_eq(e.kind(), SizeMismatch)
    _ => fail("expected SizeMismatch")
  }
}

///|
test "Zip: store and deflate round trip with CRC-32 and sizes" {
  let payload = Bytes::makei(5000, i => (i % 251).to_byte())
  let entries = [
    @Encoding.Zip::file("store.bin", payload, zip_method=Store),
    @Encoding.Zip::file("deflate.bin", payload, zip_method=Deflate),
    @Encoding.Zip::file_string("caf\u{e9}.txt", "h\u{e9}llo"),
    @Encoding.Zip::file("empty", b""),
    @Encoding.Zip::directory("d"),
  ]
  let archive = @Encoding.Zip::encode_bytes(entries[:])
  let back = @Encoding.Zip::decode_bytes(archive)
  assert_eq(back.length(), 5)
  assert_eq(back[0].content, Some(payload))
  assert_eq(back[0].header.zip_method, Store)
  assert_eq(back[1].content, Some(payload))
  assert_eq(back[1].header.zip_method, Deflate)
  // CRC-32 (IEEE) of the test payload "hello" style check vector.
  let check = @Encoding.Zip::decode_bytes(
    @Encoding.Zip::encode_bytes(
      [@Encoding.Zip::file_string("c", "123456789")][:],
    ),
  )
  assert_eq(check[0].header.crc32, Some(0xCBF43926U))
  assert_eq(back[2].header.path, "caf\u{e9}.txt")
  assert_eq(back[2].content, Some(@utf8.encode("h\u{e9}llo")))
  assert_eq(back[3].header.size, Some(0L))
  assert_eq(back[4].header.path, "d/")
  assert_eq(back[4].header.entry_type, Directory)
  assert_true(
    @Encoding.Zip::decode_bytes(@Encoding.Zip::encode_bytes([][:])).is_empty(),
  )
}

///|
test "Zip: corrupt, truncated and oversized archives are rejected" {
  let archive = @Encoding.Zip::encode_bytes(
    [
      @Encoding.Zip::file_string(
        "a.txt",
        "hello world, hello zip",
        zip_method=Store,
      ),
    ][:],
  )
  // Flip one byte of the stored content: CRC mismatch.
  let bytes = FixedArray::make(archive.length(), b'\x00')
  for i in 0..<archive.length() {
    bytes[i] = archive[i]
  }
  let text = @utf8.encode("hello world")
  let mut at = -1
  for i in 0..<(archive.length() - text.length()) {
    if archive[i:i + text.length()].to_owned() == text {
      at = i
      break
    }
  }
  assert_true(at > 0)
  bytes[at] = b'J'
  let crc = try {
    let _ = @Encoding.Zip::decode_bytes(Bytes::from_array(bytes))
    None
  } catch {
    @Encoding.ZipError(_) as e => Some(e.kind())
  }
  assert_eq(crc, Some(Checksum))
  for cut in [0, 4, 30, archive.length() - 1] {
    let failed = try {
      let _ = @Encoding.Zip::decode_bytes(archive[:cut])
      false
    } catch {
      @Encoding.ZipError(_) => true
    }
    assert_true(failed, msg="cut \{cut}")
  }
  let garbage = try {
    let _ = @Encoding.Zip::decode_bytes(Bytes::make(200, b'\xAB'))
    false
  } catch {
    @Encoding.ZipError(_) => true
  }
  assert_true(garbage)
}

///|
async test "Zip: limits stop high-ratio archives (zip bomb guard)" {
  let bomb = @Encoding.Zip::encode_bytes(
    [
      @Encoding.Zip::file(
        "zeros",
        Bytes::make(1 << 20, b'\x00'),
        zip_method=Deflate,
      ),
    ][:],
  )
  assert_true(bomb.length() < 16384)
  let limited = try {
    let _ = @Encoding.Zip::decode_bytes_limited(bomb, max_entry_size=4096)
    None
  } catch {
    @Encoding.ZipError(_) as e => Some(e.kind())
  }
  assert_eq(limited, Some(LimitExceeded))
  let total = try {
    let _ = @Encoding.Zip::decode_bytes_limited(bomb, max_total_size=4096)
    None
  } catch {
    @Encoding.ZipError(_) as e => Some(e.kind())
  }
  assert_eq(total, Some(LimitExceeded))
  let many = @Encoding.Zip::encode_bytes(
    [@Encoding.Zip::file_string("a", "1"), @Encoding.Zip::file_string("b", "2")][:],
  )
  let too_many = try {
    let _ = @Encoding.Zip::decode_bytes_limited(many, max_entries=1)
    None
  } catch {
    @Encoding.ZipError(_) as e => Some(e.kind())
  }
  assert_eq(too_many, Some(LimitExceeded))
  assert_eq(@Encoding.Zip::decode_bytes(bomb).length(), 1)
  // Streaming decode bounds the buffered archive size.
  let streamed = @Stream.Stream::from_view(
      [bomb[:1000].to_owned(), bomb[1000:].to_owned()][:],
    )
    .pipe_through_channel(@Encoding.Zip::decode_limited(max_archive_size=1024))
    .run_collect()
  match streamed {
    Failure(e) => assert_eq(e.kind(), LimitExceeded)
    _ => fail("expected LimitExceeded")
  }
  let ok = @Stream.Stream::from_view([many][:])
    .pipe_through_channel(
      @Encoding.Zip::decode_limited(max_archive_size=1 << 20),
    )
    .run_collect()
  match ok {
    Success(es) => assert_eq(es.length(), 2)
    _ => fail("expected success")
  }
}
