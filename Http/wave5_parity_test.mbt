///|
test "Wave5 Cookie::make_cookie delegates to Cookie::make and raises CookiesError on invalid input" {
  let opts = @Http.CookieOptions::new(
    path="/",
    http_only=true,
    secure=true,
    same_site=Strict,
  )
  let via_make = @Http.Cookie::make("session", "a b=c", options=opts)
  let via_make_cookie = @Http.Cookie::make_cookie(
    "session",
    "a b=c",
    options=opts,
  )
  assert_eq(via_make_cookie, via_make)
  assert_eq(via_make_cookie.name, "session")
  assert_eq(via_make_cookie.value, "a b=c")
  assert_eq(via_make_cookie.value_encoded, "a%20b%3Dc")

  let raised_invalid_name = try {
    let _ = @Http.Cookie::make_cookie("bad name", "val")
    false
  } catch {
    @Http.CookiesError::InvalidCookieName("bad name") => true
    _ => false
  }
  assert_true(raised_invalid_name)

  let raised_invalid_path = try {
    let _ = @Http.Cookie::make_cookie(
      "ok",
      "val",
      options=@Http.CookieOptions::new(path="/bad;path"),
    )
    false
  } catch {
    @Http.CookiesError::InvalidCookiePath("/bad;path") => true
    _ => false
  }
  assert_true(raised_invalid_path)
}

///|
test "Wave5 Cookie::make_cookie_unsafe builds valid cookies without raising" {
  let opts = @Http.CookieOptions::new(path="/api", secure=true)
  let c = @Http.Cookie::make_cookie_unsafe("token", "hello world", options=opts)
  assert_eq(c.name, "token")
  assert_eq(c.value, "hello world")
  assert_eq(c.value_encoded, "hello%20world")
  assert_eq(c.options, Some(opts))
  assert_eq(c.serialize(), "token=hello%20world; Path=/api; Secure")
}

///|
test "panic Wave5 Cookie::make_cookie_unsafe aborts on invalid cookie name" {
  let _ = @Http.Cookie::make_cookie_unsafe("invalid;name", "value")
}
