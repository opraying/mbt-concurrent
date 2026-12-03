///|
fn raises(f : () -> Unit raise) -> Bool {
  f() catch {
    _ => return true
  }
  false
}

///|
test "SCRAM-SHA-256 matches the RFC 7677 test vector" {
  let scram = @SqlPg.ScramClient::new(
    "pencil",
    nonce="rOprNGfwEbeRWgbNEkqO",
    user="user",
  )
  assert_eq(scram.mechanism(), "SCRAM-SHA-256")
  assert_eq(scram.client_first(), "n,,n=user,r=rOprNGfwEbeRWgbNEkqO")
  let server_first = "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
  assert_eq(
    scram.client_final(server_first),
    "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=",
  )
  scram.verify_server_final("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=")
  assert_true(
    raises(() => {
      scram.verify_server_final(
        "v=AAAATRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=",
      )
    }),
  )
}

///|
test "SCRAM rejects nonce, iteration and error attacks" {
  let mk = () => {
    @SqlPg.ScramClient::new("pw", nonce="abc", max_iterations=10000)
  }
  assert_true(raises(() => ignore(mk().client_final("r=xyz123,s=AAAA,i=4096"))))
  assert_true(raises(() => ignore(mk().client_final("r=abc,s=AAAA,i=4096"))))
  assert_true(raises(() => ignore(mk().client_final("r=abcd,s=AAAA,i=10001"))))
  assert_true(raises(() => ignore(mk().client_final("r=abcd,s=AAAA,i=0"))))
  assert_true(raises(() => ignore(mk().client_final("e=other-error"))))
  assert_true(raises(() => ignore(mk().verify_server_final("v=AAAA"))))
}

///|
test "SCRAM channel binding headers" {
  let plus = @SqlPg.ScramClient::new(
    "pw",
    nonce="n1",
    binding=TlsServerEndPoint(b"\x01\x02"),
  )
  assert_eq(plus.mechanism(), "SCRAM-SHA-256-PLUS")
  assert_eq(plus.client_first(), "p=tls-server-end-point,,n=,r=n1")
  let final_ = plus.client_final("r=n1xx,s=AAAA,i=1")
  // c = base64("p=tls-server-end-point,," + 0x01 0x02)
  assert_true(
    final_.has_prefix("c=cD10bHMtc2VydmVyLWVuZC1wb2ludCwsAQI=,r=n1xx,p="),
  )
  let y = @SqlPg.ScramClient::new("pw", nonce="n1", binding=ClientSupports)
  assert_eq(y.client_first(), "y,,n=,r=n1")
  assert_true(y.client_final("r=n1xx,s=AAAA,i=1").has_prefix("c=eSws,"))
}

///|
test "MD5 password response matches node:crypto" {
  assert_eq(
    @SqlPg.md5_password("postgres", "test", b"\x01\x02\x03\x04"),
    "md5a5461c10b6d7d1eae2986aff9643ac57",
  )
}

///|
test "saslprep keeps ASCII and maps non-ASCII spaces" {
  assert_eq(@SqlPg.saslprep("pa ss"), "pa ss")
  assert_eq(@SqlPg.saslprep("a\u{00A0}b\u{00AD}c"), "a bc")
}
