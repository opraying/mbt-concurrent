///|
async test "Xml: parse_events, parse_document, entities, CDATA, streaming channels" {
  let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><!-- note --><root id=\"1\"><item k=\"a&amp;b\">hi &lt;world&gt; <![CDATA[<raw>]]> &#65;&#x42;</item><empty/></root>"
  let events = @Encoding.Xml::parse_events(xml)
  assert_true(events.length() >= 7)

  let doc = @Encoding.Xml::parse_document(xml)
  match doc {
    Element(name="root", attributes=attrs, children=kids) => {
      assert_eq(attrs, [("id", "1")])
      assert_eq(kids.length(), 2)
      match kids[0] {
        Element(name="item", attributes=ia, children=ic) => {
          assert_eq(ia, [("k", "a&b")])
          assert_eq(ic, [@Encoding.XmlNode::Text("hi <world> <raw> AB")])
        }
        other => fail("expected item element, got \{other}")
      }
    }
    other => fail("expected root element, got \{other}")
  }

  // Round-trip via to_events -> encode -> decode -> elements
  let roundtrip = @Stream.Stream::from_view(@Encoding.Xml::to_events(doc)[:])
    .pipe_through_channel(@Encoding.Xml::encode())
    .pipe_through_channel(@Encoding.Xml::decode())
    .pipe_through_channel(@Encoding.Xml::elements())
    .run_collect()
  assert_eq(roundtrip, @Concurrent.Outcome::Success([doc]))

  // Depth=2 extracts direct child elements of root
  let items = @Stream.Stream::succeed(xml)
    .pipe_through_channel(@Encoding.Xml::decode_string())
    .pipe_through_channel(@Encoding.Xml::elements(depth=2))
    .run_collect()
  match items {
    Success(xs) => assert_eq(xs.length(), 2)
    other => fail("unexpected Xml elements(depth=2) outcome: \{other}")
  }

  // Mismatched tags rejected
  let mismatch = try {
    let _ = @Encoding.Xml::parse_document("<a></b>")
    false
  } catch {
    @Encoding.XmlError(kind=Syntax, ..) => true
    _ => false
  }
  assert_true(mismatch)
}

///|
async test "Tar: UStar + PAX long paths, file_stream, directory, symlink, hardlink, encode/decode" {
  let long_path = "very/deeply/nested/directory/structure/that/exceeds/one/hundred/bytes/in/length/so/pax/extended/header/is/used/file.txt"
  let streamed_body : @Stream.Stream[Bytes, @Encoding.TarError] = @Stream.Stream::from_view(
    [b"chunk1-", b"chunk2"][:],
  )
  let entries = [
    @Encoding.Tar::directory("dir"),
    @Encoding.Tar::file_string(
      "dir/hello.txt",
      "Hello TAR!",
      mode=0o640,
      uname="alice",
    ),
    @Encoding.Tar::file_stream("dir/stream.bin", 13L, streamed_body),
    @Encoding.Tar::symlink("dir/sym", "hello.txt"),
    @Encoding.Tar::hardlink("dir/hard", "dir/hello.txt"),
    @Encoding.Tar::file_string(long_path, "pax-body"),
  ]
  let archive = @Stream.Stream::from_view(entries[:])
    .pipe_through_channel(@Encoding.Tar::encode())
    .mk_bytes()
    .value_option()
    .unwrap()
  // TAR archive length must be a multiple of 512 bytes
  assert_eq(archive.length() % 512, 0)

  // Decode via streaming channel split across non-aligned chunks
  let mid = archive.length() / 2 + 13
  let decoded = @Stream.Stream::from_view(
      [archive[:mid].to_owned(), archive[mid:].to_owned()][:],
    )
    .pipe_through_channel(@Encoding.Tar::decode())
    .run_collect()
    .value_option()
    .unwrap()
  assert_eq(decoded.length(), 6)
  assert_eq(decoded[0].header.path, "dir/")
  assert_eq(decoded[0].header.entry_type, @Encoding.TarEntryType::Directory)
  assert_eq(decoded[1].header.path, "dir/hello.txt")
  assert_eq(decoded[1].header.mode, 0o640)
  assert_eq(decoded[1].header.uname, "alice")
  assert_eq(decoded[1].content, Some(b"Hello TAR!"))
  assert_eq(decoded[2].header.path, "dir/stream.bin")
  assert_eq(decoded[2].content, Some(b"chunk1-chunk2"))
  assert_eq(decoded[3].header.entry_type, @Encoding.TarEntryType::Symlink)
  assert_eq(decoded[3].header.link_target, Some("hello.txt"))
  assert_eq(decoded[4].header.entry_type, @Encoding.TarEntryType::Hardlink)
  assert_eq(decoded[4].header.link_target, Some("dir/hello.txt"))
  assert_eq(decoded[5].header.path, long_path)
  assert_eq(decoded[5].content, Some(b"pax-body"))

  // Corrupted header checksum rejected
  let bad = FixedArray::make(archive.length(), b'\x00')
  for i in 0..<archive.length() {
    bad[i] = archive[i]
  }
  bad[0] = b'Z'
  let corrupted = try {
    let _ = @Encoding.Tar::decode_bytes(Bytes::from_array(bad))
    false
  } catch {
    @Encoding.TarError(kind=InvalidHeader, ..) => true
    _ => false
  }
  assert_true(corrupted)
}

///|
async test "Zip: Store, Deflate, directory, file_stream, streaming encode/decode over core/archive/zip" {
  let streamed : @Stream.Stream[Bytes, @Encoding.ZipError] = @Stream.Stream::from_view(
    [b"streamed ", b"zip ", b"payload!"][:],
  )
  let entries = [
    @Encoding.Zip::directory("assets"),
    @Encoding.Zip::file_string(
      "assets/readme.txt", "Hello ZIP world! Hello ZIP world!",
    ),
    @Encoding.Zip::file("assets/raw.bin", b"\x01\x02\x03\x04", zip_method=Store),
    @Encoding.Zip::file_stream("assets/stream.txt", streamed, size=21L),
  ]
  let archive = @Stream.Stream::from_view(entries[:])
    .pipe_through_channel(@Encoding.Zip::encode())
    .mk_bytes()
    .value_option()
    .unwrap()
  // Starts with ZIP local file header signature PK\x03\x04
  assert_eq(archive[0], b'P')
  assert_eq(archive[1], b'K')
  assert_eq(archive[2], b'\x03')
  assert_eq(archive[3], b'\x04')

  let decoded = @Stream.Stream::succeed(archive)
    .pipe_through_channel(@Encoding.Zip::decode())
    .run_collect()
    .value_option()
    .unwrap()
  assert_eq(decoded.length(), 4)
  assert_eq(decoded[0].header.path, "assets/")
  assert_eq(decoded[0].header.entry_type, @Encoding.ZipEntryType::Directory)
  assert_eq(decoded[1].header.path, "assets/readme.txt")
  assert_eq(decoded[1].content, Some(b"Hello ZIP world! Hello ZIP world!"))
  assert_eq(decoded[1].header.zip_method, @Encoding.ZipMethod::Deflate)
  assert_eq(decoded[2].header.path, "assets/raw.bin")
  assert_eq(decoded[2].content, Some(b"\x01\x02\x03\x04"))
  assert_eq(decoded[2].header.zip_method, @Encoding.ZipMethod::Store)
  assert_eq(decoded[3].header.path, "assets/stream.txt")
  assert_eq(decoded[3].content, Some(b"streamed zip payload!"))

  // Sync encode_bytes / decode_bytes roundtrip
  let sync_bytes = @Encoding.Zip::encode_bytes(
    [@Encoding.Zip::file_string("a.txt", "alpha")][:],
  )
  let sync_dec = @Encoding.Zip::decode_bytes(sync_bytes)
  assert_eq(sync_dec.length(), 1)
  assert_eq(sync_dec[0].content, Some(b"alpha"))

  // Corrupt ZIP rejected
  let bad_zip = try {
    let _ = @Encoding.Zip::decode_bytes(b"not a zip archive")
    false
  } catch {
    @Encoding.ZipError(..) => true
  }
  assert_true(bad_zip)

  // Empty ZIP roundtrip
  let empty_zip = @Encoding.Zip::encode_bytes([][:])
  assert_eq(@Encoding.Zip::decode_bytes(empty_zip).length(), 0)

  // Streamed ZIP size mismatch fails cleanly
  let bad_stream = @Encoding.Zip::file_stream(
    "bad.txt",
    @Stream.Stream::succeed(b"short"),
    size=100L,
  )
  let bad_out = @Stream.Stream::succeed(bad_stream)
    .pipe_through_channel(@Encoding.Zip::encode())
    .mk_bytes()
  assert_true(bad_out.is_failure())

  // Streamed TAR size mismatch fails cleanly
  let bad_tar = @Encoding.Tar::file_stream(
    "bad.txt",
    100L,
    @Stream.Stream::succeed(b"short"),
  )
  let bad_tar_out = @Stream.Stream::succeed(bad_tar)
    .pipe_through_channel(@Encoding.Tar::encode())
    .mk_bytes()
  assert_true(bad_tar_out.is_failure())
}
