// Outputs of Effect v4.1.7 `effect/crypto` (SecureRandom.make with a fixed byte stream
// and a scripted Clock; Password.layer over Kdf.layerWebCrypto; Password.decode/encode),
// recorded with Node. Each SecureRandom row is time|uuidV7|ulid|uuidV4 in call order.

///|
let effect_mix : String =
  #|1000|00000000-03e8-710e-b358-7da2c7ec1136|00000000Z8BE0ABJQF2GWNX0X8|cdf2173c-6186-4bd0-b51a-3f6489aed3f8
  #|1000|00000000-03e8-710e-b358-7da3d9fe2348|00000000Z8BE0ABJQF2GWNX0X9|6d92b7dc-0126-4b70-95ba-df04294e7398
  #|1000|00000000-03e8-710e-b358-7da4799ec3e8|00000000Z8BE0ABJQF2GWNX0XA|0d32577c-a1c6-4b10-b55a-7fa4c9ee1338
  #|999|00000000-03e8-710e-b358-7da5193e6388|00000000Z8BE0ABJQF2GWNX0XB|add2f71c-4166-4bb0-95fa-1f44698eb3d8
  #|2000|00000000-07d0-7300-a54a-6f94b9de0328|00000001YG9NS9FF710RNN0XCT|bfe4092e-5378-4dc2-a70c-31567ba0c5ea
  #|2000|00000000-07d0-7300-a54a-6f95cbf0153a|00000001YG9NS9FF710RNN0XCV|5f84a9ce-f318-4d62-87ac-d1f61b40658a
  #|2001|00000000-07d1-75b2-97fc-21466b90b5da|00000001YHZWJ4JVMKQ3EG49TC|7196bbe0-052a-4f74-99be-e3082d52779c
  #|0|00000000-07d1-75b2-97fc-21477da2c7ec|00000001YHZWJ4JVMKQ3EG49TD|11365b80-a5ca-4f14-b95e-83a8cdf2173c
  #|-5|00000000-07d1-75b2-97fc-21481d42678c|00000001YHZWJ4JVMKQ3EG49TE|b1d6fb20-456a-4fb4-99fe-23486d92b7dc
  #|281474976710655|ffffffff-ffff-7704-a94e-7398bde2072c|7ZZZZZZZZZA5V9QG7518QN8YCY|c3e80d32-577c-41c6-ab10-355a7fa4c9ee
  #|281474976710656|ffffffff-ffff-7704-a94e-7399cff4193e|7ZZZZZZZZZA5V9QG7518QN8YCZ|6388add2-f71c-4166-8bb0-d5fa1f44698e
  #|281474976710655|ffffffff-ffff-7704-a94e-739a6f94b9de|7ZZZZZZZZZA5V9QG7518QN8YD0|03284d72-97bc-4106-ab50-759abfe4092e

///|
let effect_ones : String =
  #|1000|00000000-03e8-77ff-bfff-ffffffffffff|00000000Z8ZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|1000|00000000-03e8-7800-8000-0000ffffffff|00000000Z9ZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|1000|00000000-03e8-7800-8000-0001ffffffff|00000000ZAZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|999|00000000-03e8-7800-8000-0002ffffffff|00000000ZBZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|2000|00000000-07d0-77ff-bfff-ffffffffffff|00000001YGZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|2000|00000000-07d0-7800-8000-0000ffffffff|00000001YHZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|2001|00000000-07d1-77ff-bfff-ffffffffffff|00000001YJZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|0|00000000-07d1-7800-8000-0000ffffffff|00000001YKZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|-5|00000000-07d1-7800-8000-0001ffffffff|00000001YMZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|281474976710655|ffffffff-ffff-77ff-bfff-ffffffffffff|7ZZZZZZZZZZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|281474976710656|ffffffff-ffff-7800-8000-0000ffffffff|7ZZZZZZZZZZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff
  #|281474976710655|ffffffff-ffff-7800-8000-0001ffffffff|7ZZZZZZZZZZZZZZZZZZZZZZZZZ|ffffffff-ffff-4fff-bfff-ffffffffffff

///|
let effect_zeros : String =
  #|1000|00000000-03e8-7000-8000-000000000000|00000000Z80000000000000000|00000000-0000-4000-8000-000000000000
  #|1000|00000000-03e8-7000-8000-000100000000|00000000Z80000000000000001|00000000-0000-4000-8000-000000000000
  #|1000|00000000-03e8-7000-8000-000200000000|00000000Z80000000000000002|00000000-0000-4000-8000-000000000000
  #|999|00000000-03e8-7000-8000-000300000000|00000000Z80000000000000003|00000000-0000-4000-8000-000000000000
  #|2000|00000000-07d0-7000-8000-000000000000|00000001YG0000000000000000|00000000-0000-4000-8000-000000000000
  #|2000|00000000-07d0-7000-8000-000100000000|00000001YG0000000000000001|00000000-0000-4000-8000-000000000000
  #|2001|00000000-07d1-7000-8000-000000000000|00000001YH0000000000000000|00000000-0000-4000-8000-000000000000
  #|0|00000000-07d1-7000-8000-000100000000|00000001YH0000000000000001|00000000-0000-4000-8000-000000000000
  #|-5|00000000-07d1-7000-8000-000200000000|00000001YH0000000000000002|00000000-0000-4000-8000-000000000000
  #|281474976710655|ffffffff-ffff-7000-8000-000000000000|7ZZZZZZZZZ0000000000000000|00000000-0000-4000-8000-000000000000
  #|281474976710656|ffffffff-ffff-7000-8000-000100000000|7ZZZZZZZZZ0000000000000001|00000000-0000-4000-8000-000000000000
  #|281474976710655|ffffffff-ffff-7000-8000-000200000000|7ZZZZZZZZZ0000000000000002|00000000-0000-4000-8000-000000000000

///|
let effect_password : String =
  #|correct horse battery staple|$pbkdf2-sha256$i=1000,l=32$BRIfLDlGU2BteoeUoa67yA$wCzzis0O+c6VT4oWeaxYHL8BmqctiovnUln5HJq6PlI
  #|correct horse battery staple|$pbkdf2-sha1$i=1000,l=32$BRIfLDlGU2BteoeUoa67yA$bInNBysmNnKs8BNJ1CeOqPhGouLBUQNMO4+LC74b6iY
  #|correct horse battery staple|$pbkdf2-sha512$i=2000,l=32$BRIfLDlGU2BteoeUoa67yA$qj2IJbb5s935yBle3XB5rwbS7eTI7iSMOxbGW6dU3Kk
  #|correct horse battery staple|$pbkdf2-sha384$i=1500,l=32$BRIfLDlGU2BteoeUoa67yA$EkNXo5xJR5fWcLzEsKhGiy+6ZduC8PR0tx18MhOqhHc

///|
let effect_decode : String =
  #|$argon2id$v=19$m=65536,t=3,p=4$c2FsdHNhbHRzYWx0c2FsdA$aGFzaGhhc2hoYXNoaGFzaGhhc2hoYXNoaGFzaGhhc2g|ok:$argon2id$v=19$m=65536,t=3,p=4$c2FsdHNhbHRzYWx0c2FsdA$aGFzaGhhc2hoYXNoaGFzaGhhc2hoYXNoaGFzaGhhc2g
  #|$argon2id$v=18$m=1,t=1,p=1$c2FsdA$aGFzaA|err
  #|$pbkdf2-sha256$i=600000$c2FsdA$aGFzaA|ok:$pbkdf2-sha256$i=600000,l=4$c2FsdA$aGFzaA
  #|$pbkdf2-sha256$i=600000,l=4$c2FsdA$aGFzaA|ok:$pbkdf2-sha256$i=600000,l=4$c2FsdA$aGFzaA
  #|$pbkdf2-sha256$i=600000,l=5$c2FsdA$aGFzaA|err
  #|$pbkdf2-md5$i=1$c2FsdA$aGFzaA|err
  #|$pbkdf2-sha256$i=01$c2FsdA$aGFzaA|err
  #|$pbkdf2-sha256$i=1$c2FsdA==$aGFzaA|err
  #|$pbkdf2-sha256$i=1$c2FsdB$aGFzaA|err
  #|$pbkdf2-sha256$i=1$$aGFzaA|err
  #|$scrypt$ln=1$c2FsdA$aGFzaA|err
  #|$pbkdf2-sha1$i=4096$c2FsdA$aGFzaA|ok:$pbkdf2-sha1$i=4096,l=4$c2FsdA$aGFzaA

///|
fn eo_rows(data : String) -> Array[Array[StringView]] {
  let out = []
  for line in data.split("\n") {
    if line.length() > 0 {
      out.push(line.split("|").to_array())
    }
  }
  out
}

///|
fn eo_int64(s : StringView) -> Int64 {
  let mut v = 0L
  let mut neg = false
  for c in s {
    if c == '-' {
      neg = true
    } else {
      v = v * 10L + (c.to_int() - '0'.to_int()).to_int64()
    }
  }
  if neg {
    -v
  } else {
    v
  }
}

///|
fn eo_check_random(data : String, byte_at : (Int32) -> Byte) -> Unit raise {
  let cursor = Ref(0)
  let now = Ref(0L)
  let clock : @Concurrent.Clock = {
    now_ms: () => now.val,
    advance_ms: _ => (),
  }
  let random = @Crypto.SecureRandom::make(
    out => {
      for i in 0..<out.length() {
        out[i] = byte_at(cursor.val)
        cursor.val += 1
      }
    },
    clock~,
  )
  let rows = eo_rows(data)
  assert_eq(rows.length(), 12)
  for row in rows {
    now.val = eo_int64(row[0])
    assert_eq(random.uuid_v7(), row[1].to_owned())
    assert_eq(random.ulid(), row[2].to_owned())
    assert_eq(random.uuid_v4(), row[3].to_owned())
  }
}

///|
test "SecureRandom uuid_v7 / ulid / uuid_v4 match Effect byte for byte" {
  eo_check_random(effect_mix, c => ((c * 37 + 11) & 0xff).to_byte())
  eo_check_random(effect_ones, _ => b'\xff')
  eo_check_random(effect_zeros, _ => b'\x00')
}

///|
test "Password verifies PHC strings produced by Effect" {
  let password = @Crypto.Password::make(
    algorithm=@Crypto.PasswordAlgorithm::Pbkdf2(hash=Sha256, iterations=1000),
    kdf=@Crypto.Kdf::make(),
    random=@Crypto.SecureRandom::deterministic(),
  )
  let rows = eo_rows(effect_password)
  assert_eq(rows.length(), 4)
  for row in rows {
    let phc = row[1].to_owned()
    assert_eq(password.verify(row[0].to_owned(), phc), Success(true))
    assert_eq(password.verify("wrong", phc), Success(false))
    guard @Crypto.Password::decode(phc) is Success(decoded) else { fail(phc) }
    assert_eq(@Crypto.Password::encode(decoded), phc)
  }
  // The same salt stream and algorithm reproduce Effect's string exactly.
  let cursor = Ref(0)
  let salts = @Crypto.SecureRandom::make(
    out => {
      for i in 0..<out.length() {
        out[i] = ((cursor.val * 13 + 5) & 0xff).to_byte()
        cursor.val += 1
      }
    },
    clock=@Concurrent.Clock::fake(),
  )
  let same = @Crypto.Password::make(
    algorithm=Pbkdf2(hash=Sha256, iterations=1000),
    kdf=@Crypto.Kdf::make(),
    random=salts,
  )
  assert_eq(
    same.hash("correct horse battery staple"),
    Success(rows[0][1].to_owned()),
  )
}

///|
test "Password.decode accepts and rejects what Effect does" {
  let rows = eo_rows(effect_decode)
  assert_eq(rows.length(), 12)
  for row in rows {
    let got = match @Crypto.Password::decode(row[0].to_owned()) {
      Success(h) => "ok:" + @Crypto.Password::encode(h)
      Failure(e) => {
        assert_eq(e.module_name(), "Password")
        assert_eq(e.method_name(), "decode")
        assert_true(e.reason() is InvalidArgument(..))
        "err"
      }
      _ => "other"
    }
    assert_eq(got, row[1].to_owned())
  }
}
