// Effect 4.2.0: Tar.encode({ omitEndOfArchive }).

///|
async test "Tar::encode omit_end_of_archive leaves out the two zero blocks" {
  let entries = [@Encoding.Tar::file_string("a.txt", "hi")]
  let full = @Stream.Stream::from_view(entries[:])
    .pipe_through_channel(@Encoding.Tar::encode())
    .mk_bytes()
    .value_option()
    .unwrap()
  let open = @Stream.Stream::from_view(entries[:])
    .pipe_through_channel(@Encoding.Tar::encode(omit_end_of_archive=true))
    .mk_bytes()
    .value_option()
    .unwrap()
  assert_eq(full.length(), open.length() + 1024)
  assert_eq(full[:open.length()].to_owned(), open)
  // Two open archives concatenated and closed still decode to both entries
  let second = @Stream.Stream::from_view(
      [@Encoding.Tar::file_string("b.txt", "yo")][:],
    )
    .pipe_through_channel(@Encoding.Tar::encode())
    .mk_bytes()
    .value_option()
    .unwrap()
  let joined = Bytes::from_array([..open, ..second])
  let decoded = @Encoding.Tar::decode_bytes(joined)
  assert_eq(decoded.map(e => e.header.path), ["a.txt", "b.txt"])
}
