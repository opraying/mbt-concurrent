/// - **Overlay**: higher-order — deterministic sample generation from a `Schema` (the pure half of the `@Testing.Gen` bridge).

///|
fn rand_between(rng : @Concurrent.SimRng, lo : Int32, hi : Int32) -> Int32 {
  if hi <= lo {
    lo
  } else {
    lo + rng.next_int(hi - lo + 1)
  }
}

///|
fn rand_int64(rng : @Concurrent.SimRng, lo : Int64, hi : Int64) -> Int64 {
  if hi <= lo {
    return lo
  }
  let base = lo.reinterpret_as_uint64()
  let span = hi.reinterpret_as_uint64() - base + 1UL
  let r = rng.next_u64()
  if span == 0UL {
    r.reinterpret_as_int64()
  } else {
    (base + r % span).reinterpret_as_int64()
  }
}

///|
fn distance(lo : Int64, hi : Int64) -> UInt64 {
  hi.reinterpret_as_uint64() - lo.reinterpret_as_uint64()
}

///|
fn gen_range(g : GenCtx, lo : Int64, hi : Int64, bounded : Bool) -> Int64 {
  if hi <= lo {
    return lo
  }
  let roll = g.rng.next_int(10)
  let zero_in = lo <= 0L && hi >= 0L
  if roll == 0 {
    return match g.rng.next_int(3) {
      0 => lo
      1 => hi
      _ => if zero_in { 0L } else { lo }
    }
  }
  if roll == 1 && !bounded {
    return rand_int64(g.rng, lo, hi)
  }
  let radius = (g.size.to_int64() * g.size.to_int64() + 4L).reinterpret_as_uint64()
  let center = if zero_in { 0L } else if lo > 0L { lo } else { hi }
  let down = @cmp.minimum(radius, distance(lo, center)).reinterpret_as_int64()
  let up = @cmp.minimum(radius, distance(center, hi)).reinterpret_as_int64()
  rand_int64(g.rng, center - down, center + up)
}

///|
fn floor_div(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  if a % b != 0L && (a < 0L) != (b < 0L) {
    q - 1L
  } else {
    q
  }
}

///|
/// Generate an integer in `[type_lo, type_hi]`, narrowed by the numeric hints of the checks.
fn gen_int64(g : GenCtx, type_lo : Int64, type_hi : Int64) -> Int64 {
  let mut lo = type_lo
  let mut hi = type_hi
  let mut multiple = 1L
  let mut bounded = false
  for h in g.hints {
    match h {
      Minimum(d, exclusive) =>
        if d >= type_lo.to_double() {
          bounded = true
          if d > type_hi.to_double() {
            lo = type_hi
          } else {
            let c = d.ceil()
            let mut v = c.to_int64()
            if exclusive && c == d && v < type_hi {
              v += 1L
            }
            if v > lo {
              lo = v
            }
          }
        }
      Maximum(d, exclusive) =>
        if d <= type_hi.to_double() {
          bounded = true
          if d < type_lo.to_double() {
            hi = type_lo
          } else {
            let f = d.floor()
            let mut v = f.to_int64()
            if exclusive && f == d && v > type_lo {
              v -= 1L
            }
            if v < hi {
              hi = v
            }
          }
        }
      MultipleOf(m) =>
        if m >= 1.0 && m == m.floor() && m < 4611686018427387904.0 {
          multiple = m.to_int64()
        }
      _ => ()
    }
  }
  if lo > hi {
    return lo
  }
  if multiple > 1L {
    let k_hi = floor_div(hi, multiple)
    let k_lo = -floor_div(-lo, multiple)
    if k_lo > k_hi {
      return lo
    }
    return gen_range(g, k_lo, k_hi, bounded) * multiple
  }
  gen_range(g, lo, hi, bounded)
}

///|
fn gen_double(g : GenCtx) -> Double {
  let mut lo = @double.neg_infinity
  let mut hi = @double.infinity
  let mut lo_excl = false
  let mut hi_excl = false
  let mut integral = false
  let mut multiple : Double? = None
  for h in g.hints {
    match h {
      Minimum(d, exclusive) =>
        if d > lo || (d == lo && exclusive) {
          lo = d
          lo_excl = exclusive
        }
      Maximum(d, exclusive) =>
        if d < hi || (d == hi && exclusive) {
          hi = d
          hi_excl = exclusive
        }
      Integral => integral = true
      MultipleOf(m) => if m > 0.0 { multiple = Some(m) }
      _ => ()
    }
  }
  let span = g.size.to_double() * 10.0 + 1.0
  let has_lo = lo != @double.neg_infinity
  let has_hi = hi != @double.infinity
  let flo = if has_lo { lo } else if has_hi { hi - 2.0 * span } else { -span }
  let fhi = if has_hi { hi } else { flo + 2.0 * span }
  let safe = 9007199254740991.0
  fn in_bounds(v : Double) -> Bool {
    let ok_lo = if !has_lo { true } else if lo_excl { v > lo } else { v >= lo }
    let ok_hi = if !has_hi { true } else if hi_excl { v < hi } else { v <= hi }
    ok_lo && ok_hi
  }

  fn int_in(a : Double, b : Double, a_excl : Bool, b_excl : Bool) -> Double? {
    let mut ia = @cmp.maximum(a.ceil(), -safe)
    if a_excl && ia == a {
      ia += 1.0
    }
    let mut ib = @cmp.minimum(b.floor(), safe)
    if b_excl && ib == b {
      ib -= 1.0
    }
    if ia > ib {
      None
    } else {
      Some(gen_range(g, ia.to_int64(), ib.to_int64(), true).to_double())
    }
  }

  match multiple {
    Some(m) =>
      match int_in(flo / m, fhi / m, has_lo && lo_excl, has_hi && hi_excl) {
        Some(k) => {
          let cand = k * m
          if in_bounds(cand) {
            return cand
          }
          if in_bounds((k + 1.0) * m) {
            return (k + 1.0) * m
          }
          if in_bounds((k - 1.0) * m) {
            return (k - 1.0) * m
          }
          return cand
        }
        None => return flo
      }
    None => ()
  }
  if integral {
    match int_in(flo, fhi, has_lo && lo_excl, has_hi && hi_excl) {
      Some(iv) => return iv
      None => return flo
    }
  }
  if g.rng.next_int(3) == 0 {
    match int_in(flo, fhi, has_lo && lo_excl, has_hi && hi_excl) {
      Some(iv) if in_bounds(iv) => return iv
      _ => ()
    }
  }
  let u = g.rng.next_double()
  let t = if has_lo && lo_excl && u == 0.0 { 0.5 } else { u }
  let x = flo + t * (fhi - flo)
  let rounded = (x * 1024.0).round() / 1024.0
  if in_bounds(rounded) && rounded >= flo && rounded <= fhi {
    rounded
  } else if in_bounds(x) {
    x
  } else {
    let mid = flo + (fhi - flo) * 0.5
    if in_bounds(mid) {
      mid
    } else {
      x
    }
  }
}

///|
let alphabet : String = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.,:/@#"

///|
let wide_chars : Array[Char] = ['é', 'ß', 'ñ', 'λ', '日', '本', 'Ж']

///|
fn gen_chars(
  g : GenCtx,
  n : Int32,
  source : String,
  wide : Bool,
  spaces : Bool,
) -> Array[Char] {
  let src = source.to_array()
  let out : Array[Char] = []
  for i in 0..<n {
    let roll = g.rng.next_int(20)
    if wide && roll == 0 {
      out.push(wide_chars[g.rng.next_int(wide_chars.length())])
    } else if spaces && roll == 1 && i > 0 && i < n - 1 {
      out.push(' ')
    } else {
      out.push(src[g.rng.next_int(src.length())])
    }
  }
  out
}

///|
fn two_digits(n : Int32) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
fn gen_date(g : GenCtx) -> String {
  let y = rand_between(g.rng, 1970, 2099)
  let m = rand_between(g.rng, 1, 12)
  let d = rand_between(g.rng, 1, 28)
  "\{y}-\{two_digits(m)}-\{two_digits(d)}"
}

///|
fn gen_time(g : GenCtx) -> String {
  let base = "\{two_digits(g.rng.next_int(24))}:\{two_digits(g.rng.next_int(60))}:\{two_digits(g.rng.next_int(60))}"
  if g.rng.next_int(3) == 0 {
    "\{base}.\{rand_between(g.rng, 100, 999)}"
  } else {
    base
  }
}

///|
fn gen_format(g : GenCtx, format : String) -> String? {
  let hex = "0123456789abcdef"
  if format.has_prefix("uuid") {
    let version = if format.length() > 5 {
      format.to_array()[5]
    } else {
      "1345678".to_array()[g.rng.next_int(7)]
    }
    let c = gen_chars(g, 36, hex, false, false)
    c[8] = '-'
    c[13] = '-'
    c[18] = '-'
    c[23] = '-'
    c[14] = version
    c[19] = "89ab".to_array()[g.rng.next_int(4)]
    return Some(String::from_array(c))
  }
  match format {
    "guid" => {
      let c = gen_chars(g, 36, hex, false, false)
      c[8] = '-'
      c[13] = '-'
      c[18] = '-'
      c[23] = '-'
      Some(String::from_array(c))
    }
    "ulid" => {
      let c = gen_chars(g, 26, crockford, false, false)
      c[0] = "01234567".to_array()[g.rng.next_int(8)]
      Some(String::from_array(c))
    }
    "base64" | "base64url" => {
      let bytes = gen_bytes(g)
      let text = @base64.encode(bytes)
      if format == "base64" {
        Some(text)
      } else {
        Some(text.replace_all(old="+", new="-").replace_all(old="/", new="_"))
      }
    }
    "date" => Some(gen_date(g))
    "partial-time" => Some(gen_time(g))
    "date-time" => {
      let offset = match g.rng.next_int(3) {
        0 => "+02:00"
        1 => "-05:30"
        _ => "Z"
      }
      Some("\{gen_date(g)}T\{gen_time(g)}\{offset}")
    }
    "email" => {
      let local_part = String::from_array(
        gen_chars(
          g,
          rand_between(g.rng, 2, 8),
          "abcdefghijklmnopqrstuvwxyz0123456789",
          false,
          false,
        ),
      )
      let host = String::from_array(
        gen_chars(
          g,
          rand_between(g.rng, 2, 8),
          "abcdefghijklmnopqrstuvwxyz",
          false,
          false,
        ),
      )
      let tld = ["com", "org", "io", "dev"][g.rng.next_int(4)]
      Some("\{local_part}@\{host}.\{tld}")
    }
    "hex" => Some(@hex.encode(gen_bytes(g)))
    "number" => Some(gen_double(g.child()).to_string())
    "bigint" =>
      Some(
        gen_int64(g.child(), -9223372036854775807L - 1L, 9223372036854775807L).to_string(),
      )
    _ => None
  }
}

///|
fn gen_bytes(g : GenCtx) -> Bytes {
  let n = rand_between(g.rng, 0, @cmp.minimum(g.size, 24))
  Bytes::makei(n, _ => g.rng.next_int(256).to_byte())
}

///|
fn gen_string(g : GenCtx) -> String {
  let mut min = 0
  let mut max = -1
  let mut prefix = ""
  let mut suffix = ""
  let mut infix = ""
  let mut trimmed = false
  let mut upper = false
  let mut lower = false
  let mut capitalized = false
  let mut uncapitalized = false
  let mut ascii = false
  let mut format : String? = None
  for h in g.hints {
    match h {
      MinLength(n) | MinCodePoints(n) => if n > min { min = n }
      MaxLength(n) | MaxCodePoints(n) => if max < 0 || n < max { max = n }
      StartsWith(s) => prefix = s
      EndsWith(s) => suffix = s
      Includes(s) => infix = s
      Trimmed => trimmed = true
      Uppercased => upper = true
      Lowercased => lower = true
      Capitalized => capitalized = true
      Uncapitalized => uncapitalized = true
      Ascii => ascii = true
      Format(f) => format = Some(f)
      _ => ()
    }
  }
  if format is Some(f) && gen_format(g, f) is Some(s) {
    return s
  }
  let fixed = prefix.length() + suffix.length() + infix.length()
  let lo = @cmp.maximum(0, min - fixed)
  let hi = if max >= 0 {
    @cmp.maximum(lo, max - fixed)
  } else {
    lo + @cmp.minimum(g.size, 16)
  }
  let n = rand_between(g.rng, lo, hi)
  let chars = gen_chars(g, n, alphabet, !ascii, !trimmed)
  let cut = if n == 0 { 0 } else { g.rng.next_int(n + 1) }
  let sb = StringBuilder()
  sb.write_string(prefix)
  for i in 0..<cut {
    sb.write_char(chars[i])
  }
  sb.write_string(infix)
  for i in cut..<n {
    sb.write_char(chars[i])
  }
  sb.write_string(suffix)
  let mut s = sb.to_string()
  if upper {
    s = upper_string(s)
  }
  if lower {
    s = lower_string(s)
  }
  if capitalized {
    s = map_first(s, upper_char)
  }
  if uncapitalized {
    s = map_first(s, lower_char)
  }
  s
}

///|
fn gen_json(g : GenCtx) -> Json {
  let top = if g.size <= 1 { 4 } else { 6 }
  match g.rng.next_int(top) {
    0 => Json::null()
    1 => Json::boolean(g.rng.next_int(2) == 1)
    2 => Json::number(gen_range(g, -1000L, 1000L, true).to_double())
    3 => Json::string(gen_string(g.child()))
    4 => {
      let n = rand_between(g.rng, 0, @cmp.minimum(g.size, 4))
      let items : Array[Json] = []
      for _ in 0..<n {
        items.push(gen_json(g.smaller()))
      }
      Json::array(items)
    }
    _ => {
      let n = rand_between(g.rng, 0, @cmp.minimum(g.size, 4))
      let obj : Map[String, Json] = Map([])
      for _ in 0..<n {
        obj[String::from_array(
          gen_chars(g, rand_between(g.rng, 1, 6), alphabet, false, false),
        )] = gen_json(g.smaller())
      }
      Json::object(obj)
    }
  }
}

///|
/// Generate one sample value that satisfies this schema, drawing randomness from `rng`. `size`
/// bounds collection lengths, string lengths and number magnitudes. Checks are honoured: the
/// built-in ones steer generation and every check is verified, retrying up to 200 times; a
/// `SchemaError` is raised when no valid value is found or a custom leaf has no generator.
pub fn[A] Schema::generate(
  self : Schema[A],
  rng : @Concurrent.SimRng,
  size~ : Int32 = 30,
) -> A raise SchemaError {
  self.arb({ rng, size: @cmp.maximum(size, 0), hints: [], })
}

///|
/// Generate `count` deterministic sample values starting from `seed`, with sizes growing from 1.
pub fn[A] Schema::sample(
  self : Schema[A],
  seed~ : UInt64 = 1UL,
  count~ : Int32 = 10,
) -> Array[A] raise SchemaError {
  let rng = @Concurrent.SimRng::make(seed)
  let out : Array[A] = []
  for i in 0..<count {
    out.push(self.generate(rng, size=i + 1))
  }
  out
}
