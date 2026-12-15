///|
/// Pure MoonBit Grafana Loki v3.7.11 Go-template engine for `| line_format` and `| label_format`.
/// Supports:
/// - Actions `{{ ... }}` and whitespace trimming `{{- ... -}}`
/// - Control flow: `if` / `else if` / `else` / `end`, `with` / `else` / `end`
/// - Pipelines `a | fn1 arg | fn2`, parenthesized sub-expressions, local variables `$x := ...`
/// - Built-in variables `.label`, `.__line__`/`__line__`, `.__timestamp__`/`__timestamp__`, `.`
/// - Full Loki v3.7 `template_functions` set (string, comparison, regex, Base64, JSON, math,
///   duration/bytes conversions, `printf`, and pure-MoonBit UTC date/time formatting & parsing).
priv enum TVal {
  Str(String)
  Int(Int64)
  Float(Double)
  Bool(Bool)
  Time(Int64) // Unix nanoseconds UTC
  List(Array[TVal])
  Obj(Map[String, TVal])
  Nil
}

///|
fn tval_is_truthy(v : TVal) -> Bool {
  match v {
    Bool(b) => b
    Str(s) => !s.is_empty()
    Int(n) => n != 0L
    Float(f) => f != 0.0
    Time(ns) => ns != 0L
    List(a) => !a.is_empty()
    Obj(m) => !m.is_empty()
    Nil => false
  }
}

///|
fn tval_to_string(v : TVal) -> String {
  match v {
    Str(s) => s
    Int(n) => n.to_string()
    Float(f) => format_metric_value(f)
    Bool(b) => if b { "true" } else { "false" }
    Time(ns) => format_utc_go_layout("2006-01-02T15:04:05Z", ns)
    List(arr) => {
      let buf = StringBuilder()
      buf.write_char('[')
      for i = 0; i < arr.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(' ')
        }
        buf.write_string(tval_to_string(arr[i]))
      }
      buf.write_char(']')
      buf.to_string()
    }
    Obj(_) => tval_to_json(v)
    Nil => ""
  }
}

///|
fn tval_to_int(v : TVal) -> Int64 {
  match v {
    Int(n) => n
    Float(f) => f.to_int64()
    Bool(b) => if b { 1L } else { 0L }
    Time(ns) => ns / 1_000_000_000L
    Str(s) =>
      match parse_int64_str(trim_ascii(s)) {
        Some(n) => n
        None => @string.parse_double(trim_ascii(s)).to_int64() catch { _ => 0L }
      }
    _ => 0L
  }
}

///|
fn tval_to_float(v : TVal) -> Double {
  match v {
    Float(f) => f
    Int(n) => n.to_double()
    Bool(b) => if b { 1.0 } else { 0.0 }
    Time(ns) => ns.to_double() / 1_000_000_000.0
    Str(s) => @string.parse_double(trim_ascii(s)) catch { _ => 0.0 }
    _ => 0.0
  }
}

///|
fn tval_to_time_ns(v : TVal) -> Int64 {
  match v {
    Time(ns) => ns
    Int(sec) => sec * 1_000_000_000L
    Float(sec) => (sec * 1_000_000_000.0).to_int64()
    Str(s) =>
      match parse_rfc3339_or_date("2006-01-02T15:04:05Z", s) {
        Some(ns) => ns
        None =>
          match parse_int64_str(trim_ascii(s)) {
            Some(sec) => sec * 1_000_000_000L
            None => 0L
          }
      }
    _ => 0L
  }
}

///|
fn tval_from_json(j : Json) -> TVal {
  match j {
    Null => Nil
    True => Bool(true)
    False => Bool(false)
    String(s) => Str(s)
    Number(n, ..) => {
      let iv = n.to_int64()
      if iv.to_double() == n {
        Int(iv)
      } else {
        Float(n)
      }
    }
    Array(arr) => List(arr.map(tval_from_json))
    Object(obj) => {
      let m : Map[String, TVal] = Map([])
      for k, v in obj {
        m[k] = tval_from_json(v)
      }
      Obj(m)
    }
  }
}

///|
fn tval_to_json(v : TVal) -> String {
  match v {
    Nil => "null"
    Bool(b) => if b { "true" } else { "false" }
    Int(n) => n.to_string()
    Float(f) => format_metric_value(f)
    Str(s) => "\"\{escape_quoted(s)}\""
    Time(ns) => "\"\{format_utc_go_layout("2006-01-02T15:04:05Z", ns)}\""
    List(arr) => {
      let buf = StringBuilder()
      buf.write_char('[')
      for i = 0; i < arr.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(tval_to_json(arr[i]))
      }
      buf.write_char(']')
      buf.to_string()
    }
    Obj(m) => {
      let keys : Array[String] = []
      for k, _ in m {
        keys.push(k)
      }
      keys.sort_by(lex_compare_string)
      let buf = StringBuilder()
      buf.write_char('{')
      for i = 0; i < keys.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_char('"')
        buf.write_string(escape_quoted(keys[i]))
        buf.write_string("\":")
        buf.write_string(tval_to_json(m[keys[i]]))
      }
      buf.write_char('}')
      buf.to_string()
    }
  }
}

///|
fn tval_equal(a : TVal, b : TVal) -> Bool {
  match (a, b) {
    (Nil, Nil) => true
    (Bool(x), Bool(y)) => x == y
    (Int(x), Int(y)) => x == y
    (Float(x), Float(y)) => x == y
    (Int(x), Float(y)) => x.to_double() == y
    (Float(x), Int(y)) => x == y.to_double()
    (Time(x), Time(y)) => x == y
    (Str(x), Str(y)) => x == y
    _ => tval_to_string(a) == tval_to_string(b)
  }
}

///|
fn tval_compare(a : TVal, b : TVal) -> Int32 {
  match (a, b) {
    (Int(x), Int(y)) => if x < y { -1 } else if x > y { 1 } else { 0 }
    (Float(x), Float(y)) => if x < y { -1 } else if x > y { 1 } else { 0 }
    (Int(x), Float(y)) => {
      let xf = x.to_double()
      if xf < y {
        -1
      } else if xf > y {
        1
      } else {
        0
      }
    }
    (Float(x), Int(y)) => {
      let yf = y.to_double()
      if x < yf {
        -1
      } else if x > yf {
        1
      } else {
        0
      }
    }
    (Time(x), Time(y)) => if x < y { -1 } else if x > y { 1 } else { 0 }
    _ => lex_compare_string(tval_to_string(a), tval_to_string(b))
  }
}

///|
// Pure MoonBit Howard Hinnant UTC civil date conversion (zero C FFI)
fn utc_civil_from_unix_sec(
  sec : Int64,
) -> (Int32, Int32, Int32, Int32, Int32, Int32, Int32) {
  let day_sec : Int64 = 86400L
  let mut days = sec / day_sec
  let mut rem = sec % day_sec
  if rem < 0L {
    rem = rem + day_sec
    days = days - 1L
  }
  let hour = (rem / 3600L).to_int()
  let minute = (rem % 3600L / 60L).to_int()
  let second = (rem % 60L).to_int()
  // Weekday: 1970-01-01 was Thursday (4); Sunday=0..Saturday=6
  let mut wday = ((days + 4L) % 7L).to_int()
  if wday < 0 {
    wday = wday + 7
  }
  let z = days + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = (doy - (153L * mp + 2L) / 5L + 1L).to_int()
  let m = (if mp < 10L { mp + 3L } else { mp - 9L }).to_int()
  let year = (y + (if m <= 2 { 1L } else { 0L })).to_int()
  (year, m, d, hour, minute, second, wday)
}

///|
fn unix_sec_from_utc_civil(
  year : Int32,
  month : Int32,
  day : Int32,
  hour : Int32,
  minute : Int32,
  second : Int32,
) -> Int64 {
  let y : Int64 = (year - (if month <= 2 { 1 } else { 0 })).to_int64()
  let era = (if y >= 0L { y } else { y - 399L }) / 400L
  let yoe = y - era * 400L
  let m_adj : Int64 = (if month > 2 { month - 3 } else { month + 9 }).to_int64()
  let doy = (153L * m_adj + 2L) / 5L + day.to_int64() - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  let days = era * 146097L + doe - 719468L
  days * 86400L +
  hour.to_int64() * 3600L +
  minute.to_int64() * 60L +
  second.to_int64()
}

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
fn pad4(n : Int32) -> String {
  if n < 10 {
    "000\{n}"
  } else if n < 100 {
    "00\{n}"
  } else if n < 1000 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
fn month_short(m : Int32) -> String {
  match m {
    1 => "Jan"
    2 => "Feb"
    3 => "Mar"
    4 => "Apr"
    5 => "May"
    6 => "Jun"
    7 => "Jul"
    8 => "Aug"
    9 => "Sep"
    10 => "Oct"
    11 => "Nov"
    12 => "Dec"
    _ => "Jan"
  }
}

///|
fn weekday_short(w : Int32) -> String {
  match w {
    0 => "Sun"
    1 => "Mon"
    2 => "Tue"
    3 => "Wed"
    4 => "Thu"
    5 => "Fri"
    6 => "Sat"
    _ => "Sun"
  }
}

///|
fn chars_starts_with_str(
  cs : Array[Char],
  offset : Int32,
  lit : String,
) -> Bool {
  let lc : Array[Char] = []
  for ch in lit {
    lc.push(ch)
  }
  chars_match_at(cs, offset, lc)
}

///|
fn format_utc_go_layout(layout : String, ts_ns : Int64) -> String {
  let sec = ts_ns / 1_000_000_000L
  let (year, month, day, hour, minute, second, wday) = utc_civil_from_unix_sec(
    sec,
  )
  let cs : Array[Char] = []
  for ch in layout {
    cs.push(ch)
  }
  let n = cs.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < n {
    if chars_starts_with_str(cs, i, "Z07:00") {
      buf.write_string("Z")
      i = i + 6
    } else if chars_starts_with_str(cs, i, "-07:00") {
      buf.write_string("+00:00")
      i = i + 6
    } else if chars_starts_with_str(cs, i, "2006") {
      buf.write_string(pad4(year))
      i = i + 4
    } else if chars_starts_with_str(cs, i, "Jan") {
      buf.write_string(month_short(month))
      i = i + 3
    } else if chars_starts_with_str(cs, i, "Mon") {
      buf.write_string(weekday_short(wday))
      i = i + 3
    } else if chars_starts_with_str(cs, i, "MST") {
      buf.write_string("UTC")
      i = i + 3
    } else if chars_starts_with_str(cs, i, "15") {
      buf.write_string(pad2(hour))
      i = i + 2
    } else if chars_starts_with_str(cs, i, "04") {
      buf.write_string(pad2(minute))
      i = i + 2
    } else if chars_starts_with_str(cs, i, "05") {
      buf.write_string(pad2(second))
      i = i + 2
    } else if chars_starts_with_str(cs, i, "01") {
      buf.write_string(pad2(month))
      i = i + 2
    } else if chars_starts_with_str(cs, i, "02") {
      buf.write_string(pad2(day))
      i = i + 2
    } else if chars_starts_with_str(cs, i, "06") {
      buf.write_string(pad2(year % 100))
      i = i + 2
    } else {
      buf.write_char(cs[i])
      i = i + 1
    }
  }
  buf.to_string()
}

///|
fn parse_tz_offset_sec(tz : String) -> Int64 {
  let t = trim_ascii(tz)
  if t == "UTC" || t == "GMT" || t == "Z" || t.is_empty() {
    return 0L
  }
  let cs : Array[Char] = []
  for ch in t {
    cs.push(ch)
  }
  let mut start = 0
  if t.has_prefix("UTC") || t.has_prefix("GMT") {
    start = 3
  }
  if start >= cs.length() {
    return 0L
  }
  let sign : Int64 = if cs[start] == '-' {
    start = start + 1
    -1L
  } else if cs[start] == '+' {
    start = start + 1
    1L
  } else {
    1L
  }
  let rest = chars_slice_to_string(cs, start, cs.length())
  let parts = split_char(rest, ':')
  let h = parse_nonneg_int(parts[0]).unwrap_or(0)
  let m = if parts.length() > 1 {
    parse_nonneg_int(parts[1]).unwrap_or(0)
  } else {
    0
  }
  sign * (h.to_int64() * 3600L + m.to_int64() * 60L)
}

///|
fn parse_rfc3339_or_date(_layout : String, raw : String) -> Int64? {
  // Extract YYYY, MM, DD, optional HH, mm, ss and optional timezone offset
  let s = trim_ascii(raw)
  let cs : Array[Char] = []
  for ch in s {
    cs.push(ch)
  }
  let nums : Array[Int32] = []
  let mut i = 0
  let n = cs.length()
  while i < n && nums.length() < 6 {
    if cs[i] >= '0' && cs[i] <= '9' {
      let start = i
      while i < n && cs[i] >= '0' && cs[i] <= '9' {
        i = i + 1
      }
      match parse_nonneg_int(chars_slice_to_string(cs, start, i)) {
        Some(v) => nums.push(v)
        None => ()
      }
    } else {
      i = i + 1
    }
  }
  if nums.length() < 3 {
    return None
  }
  let year = nums[0]
  let month = nums[1]
  let day = nums[2]
  let hour = if nums.length() > 3 { nums[3] } else { 0 }
  let minute = if nums.length() > 4 { nums[4] } else { 0 }
  let second = if nums.length() > 5 { nums[5] } else { 0 }
  // Check trailing timezone like `+08:00` or `-05:00`
  let mut tz_off : Int64 = 0L
  if i < n && (cs[i] == '+' || cs[i] == '-') {
    tz_off = parse_tz_offset_sec(chars_slice_to_string(cs, i, n))
  }
  let utc_sec = unix_sec_from_utc_civil(year, month, day, hour, minute, second) -
    tz_off
  Some(utc_sec * 1_000_000_000L)
}

///|
fn str_replace_all(haystack : String, old : String, repl : String) -> String {
  if old.is_empty() {
    return haystack
  }
  let hc : Array[Char] = []
  for ch in haystack {
    hc.push(ch)
  }
  let oc : Array[Char] = []
  for ch in old {
    oc.push(ch)
  }
  let buf = StringBuilder()
  let mut i = 0
  let n = hc.length()
  let m = oc.length()
  while i < n {
    if i + m <= n && chars_match_at(hc, i, oc) {
      buf.write_string(repl)
      i = i + m
    } else {
      buf.write_char(hc[i])
      i = i + 1
    }
  }
  buf.to_string()
}

///|
// Pure MoonBit RFC 4648 Base64 UTF-8 encode & decode
fn string_to_utf8_bytes(s : String) -> Array[Int32] {
  let out : Array[Int32] = []
  for ch in s {
    let cp = ch.to_int()
    if cp <= 0x7F {
      out.push(cp)
    } else if cp <= 0x7FF {
      out.push(0xC0 | (cp >> 6))
      out.push(0x80 | (cp & 0x3F))
    } else if cp <= 0xFFFF {
      out.push(0xE0 | (cp >> 12))
      out.push(0x80 | ((cp >> 6) & 0x3F))
      out.push(0x80 | (cp & 0x3F))
    } else {
      out.push(0xF0 | (cp >> 18))
      out.push(0x80 | ((cp >> 12) & 0x3F))
      out.push(0x80 | ((cp >> 6) & 0x3F))
      out.push(0x80 | (cp & 0x3F))
    }
  }
  out
}

///|
fn utf8_bytes_to_string(bytes : Array[Int32]) -> String {
  let buf = StringBuilder()
  let n = bytes.length()
  let mut i = 0
  while i < n {
    let b0 = bytes[i]
    if b0 < 0x80 {
      buf.write_char(b0.to_char().unwrap_or('?'))
      i = i + 1
    } else if (b0 & 0xE0) == 0xC0 && i + 1 < n {
      let cp = ((b0 & 0x1F) << 6) | (bytes[i + 1] & 0x3F)
      buf.write_char(cp.to_char().unwrap_or('?'))
      i = i + 2
    } else if (b0 & 0xF0) == 0xE0 && i + 2 < n {
      let cp = ((b0 & 0x0F) << 12) |
        ((bytes[i + 1] & 0x3F) << 6) |
        (bytes[i + 2] & 0x3F)
      buf.write_char(cp.to_char().unwrap_or('?'))
      i = i + 3
    } else if (b0 & 0xF8) == 0xF0 && i + 3 < n {
      let cp = ((b0 & 0x07) << 18) |
        ((bytes[i + 1] & 0x3F) << 12) |
        ((bytes[i + 2] & 0x3F) << 6) |
        (bytes[i + 3] & 0x3F)
      buf.write_char(cp.to_char().unwrap_or('?'))
      i = i + 4
    } else {
      i = i + 1
    }
  }
  buf.to_string()
}

///|
fn base64_encode(s : String) -> String {
  let alphabet : Array[Char] = []
  for ch in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" {
    alphabet.push(ch)
  }
  let bytes = string_to_utf8_bytes(s)
  let n = bytes.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < n {
    let b0 = bytes[i]
    let b1 = if i + 1 < n { bytes[i + 1] } else { 0 }
    let b2 = if i + 2 < n { bytes[i + 2] } else { 0 }
    let triple = (b0 << 16) | (b1 << 8) | b2
    buf.write_char(alphabet[(triple >> 18) & 0x3F])
    buf.write_char(alphabet[(triple >> 12) & 0x3F])
    if i + 1 < n {
      buf.write_char(alphabet[(triple >> 6) & 0x3F])
    } else {
      buf.write_char('=')
    }
    if i + 2 < n {
      buf.write_char(alphabet[triple & 0x3F])
    } else {
      buf.write_char('=')
    }
    i = i + 3
  }
  buf.to_string()
}

///|
fn b64_val(ch : Char) -> Int32 {
  let c = ch.to_int()
  if c >= 65 && c <= 90 {
    c - 65
  } else if c >= 97 && c <= 122 {
    c - 97 + 26
  } else if c >= 48 && c <= 57 {
    c - 48 + 52
  } else if ch == '+' || ch == '-' {
    62
  } else if ch == '/' || ch == '_' {
    63
  } else {
    -1
  }
}

///|
fn base64_decode(s : String) -> String {
  let vals : Array[Int32] = []
  for ch in s {
    if ch == '=' {
      break
    }
    let v = b64_val(ch)
    if v >= 0 {
      vals.push(v)
    }
  }
  let bytes : Array[Int32] = []
  let mut i = 0
  let n = vals.length()
  while i + 1 < n {
    let v0 = vals[i]
    let v1 = vals[i + 1]
    bytes.push((v0 << 2) | (v1 >> 4))
    if i + 2 < n {
      let v2 = vals[i + 2]
      bytes.push(((v1 & 0xF) << 4) | (v2 >> 2))
      if i + 3 < n {
        let v3 = vals[i + 3]
        bytes.push(((v2 & 0x3) << 6) | v3)
      }
    }
    i = i + 4
  }
  utf8_bytes_to_string(bytes)
}

///|
fn url_encode(s : String) -> String {
  let bytes = string_to_utf8_bytes(s)
  let buf = StringBuilder()
  for b in bytes {
    let unreserved = (b >= 65 && b <= 90) ||
      (b >= 97 && b <= 122) ||
      (b >= 48 && b <= 57) ||
      b == 45 ||
      b == 46 ||
      b == 95 ||
      b == 126
    if unreserved {
      buf.write_char(b.to_char().unwrap())
    } else {
      buf.write_char('%')
      buf.write_char(hex_upper((b >> 4) & 0xF))
      buf.write_char(hex_upper(b & 0xF))
    }
  }
  buf.to_string()
}

///|
fn hex_upper(n : Int32) -> Char {
  if n < 10 {
    (n + 48).to_char().unwrap()
  } else {
    (n - 10 + 65).to_char().unwrap()
  }
}

///|
fn hex_val(ch : Char) -> Int32 {
  let c = ch.to_int()
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 65 && c <= 70 {
    c - 65 + 10
  } else if c >= 97 && c <= 102 {
    c - 97 + 10
  } else {
    -1
  }
}

///|
fn url_decode(s : String) -> String {
  let cs : Array[Char] = []
  for ch in s {
    cs.push(ch)
  }
  let bytes : Array[Int32] = []
  let mut i = 0
  let n = cs.length()
  while i < n {
    if cs[i] == '%' && i + 2 < n {
      let h = hex_val(cs[i + 1])
      let l = hex_val(cs[i + 2])
      if h >= 0 && l >= 0 {
        bytes.push((h << 4) | l)
        i = i + 3
        continue
      }
    }
    if cs[i] == '+' {
      bytes.push(32)
      i = i + 1
    } else {
      for b in string_to_utf8_bytes(cs[i].to_string()) {
        bytes.push(b)
      }
      i = i + 1
    }
  }
  utf8_bytes_to_string(bytes)
}

///|
fn format_float_fixed(v : Double, prec : Int32) -> String {
  if v.is_nan() || v.is_inf() {
    return format_metric_value(v)
  }
  let neg = v < 0.0
  let abs_v = if neg { -v } else { v }
  let mut scale = 1.0
  for _i = 0; _i < prec; _i = _i + 1 {
    scale = scale * 10.0
  }
  let rounded = (abs_v * scale + 0.5).floor().to_int64()
  let scale_i = scale.to_int64()
  let whole = rounded / scale_i
  let frac = rounded % scale_i
  let buf = StringBuilder()
  if neg {
    buf.write_char('-')
  }
  buf.write_string(whole.to_string())
  if prec > 0 {
    buf.write_char('.')
    let fs = frac.to_string()
    let pad = prec - fs.length()
    for _p = 0; _p < pad; _p = _p + 1 {
      buf.write_char('0')
    }
    buf.write_string(fs)
  }
  buf.to_string()
}

///|
fn format_int_hex(n : Int64, upper : Bool) -> String {
  if n == 0L {
    return "0"
  }
  let neg = n < 0L
  let mut v = if neg { -n } else { n }
  let digits : Array[Char] = []
  let base_alpha = if upper { 65 } else { 97 }
  while v > 0L {
    let d = (v % 16L).to_int()
    let ch = if d < 10 {
      (48 + d).to_char().unwrap()
    } else {
      (base_alpha + d - 10).to_char().unwrap()
    }
    digits.push(ch)
    v = v / 16L
  }
  let buf = StringBuilder()
  if neg {
    buf.write_char('-')
  }
  for i = digits.length() - 1; i >= 0; i = i - 1 {
    buf.write_char(digits[i])
  }
  buf.to_string()
}

///|
fn eval_printf(fmt : String, args : Array[TVal]) -> String {
  let cs : Array[Char] = []
  for ch in fmt {
    cs.push(ch)
  }
  let n = cs.length()
  let buf = StringBuilder()
  let mut i = 0
  let mut ai = 0
  while i < n {
    if cs[i] == '%' && i + 1 < n {
      i = i + 1
      if cs[i] == '%' {
        buf.write_char('%')
        i = i + 1
        continue
      }
      let mut left_align = false
      let mut zero_pad = false
      while i < n && (cs[i] == '-' || cs[i] == '0') {
        if cs[i] == '-' {
          left_align = true
        } else {
          zero_pad = true
        }
        i = i + 1
      }
      let mut width = 0
      while i < n && cs[i] >= '0' && cs[i] <= '9' {
        width = width * 10 + (cs[i].to_int() - 48)
        i = i + 1
      }
      let mut prec = -1
      if i < n && cs[i] == '.' {
        i = i + 1
        prec = 0
        while i < n && cs[i] >= '0' && cs[i] <= '9' {
          prec = prec * 10 + (cs[i].to_int() - 48)
          i = i + 1
        }
      }
      if i < n {
        let verb = cs[i]
        i = i + 1
        let arg : TVal = if ai < args.length() {
          let v = args[ai]
          ai = ai + 1
          v
        } else {
          Nil
        }
        let raw = match verb {
          's' | 'v' => tval_to_string(arg)
          'q' => "\"\{escape_quoted(tval_to_string(arg))}\""
          'd' => tval_to_int(arg).to_string()
          'x' => format_int_hex(tval_to_int(arg), false)
          'X' => format_int_hex(tval_to_int(arg), true)
          'f' =>
            if prec >= 0 {
              format_float_fixed(tval_to_float(arg), prec)
            } else {
              format_float_fixed(tval_to_float(arg), 6)
            }
          'g' => format_metric_value(tval_to_float(arg))
          't' => if tval_is_truthy(arg) { "true" } else { "false" }
          _ => tval_to_string(arg)
        }
        let pad_len = width - raw.length()
        if pad_len > 0 {
          let pad_ch = if zero_pad && !left_align { '0' } else { ' ' }
          if left_align {
            buf.write_string(raw)
            for _p = 0; _p < pad_len; _p = _p + 1 {
              buf.write_char(' ')
            }
          } else {
            for _p = 0; _p < pad_len; _p = _p + 1 {
              buf.write_char(pad_ch)
            }
            buf.write_string(raw)
          }
        } else {
          buf.write_string(raw)
        }
      }
    } else {
      buf.write_char(cs[i])
      i = i + 1
    }
  }
  buf.to_string()
}

///|
// Template action tokenizer & AST
priv enum ActionTok {
  Ident(String)
  DotField(String) // `.foo` or `.` (empty string)
  Var(String) // `$x`
  Str(String)
  Int(Int64)
  Float(Double)
  Pipe
  LParen
  RParen
  Assign // `:=` or `=`
}

///|
fn tokenize_action(src : String) -> Array[ActionTok] {
  let cs : Array[Char] = []
  for ch in src {
    cs.push(ch)
  }
  let n = cs.length()
  let out : Array[ActionTok] = []
  let mut i = 0
  while i < n {
    let ch = cs[i]
    if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {
      i = i + 1
      continue
    }
    if ch == '|' {
      out.push(Pipe)
      i = i + 1
      continue
    }
    if ch == '(' {
      out.push(LParen)
      i = i + 1
      continue
    }
    if ch == ')' {
      out.push(RParen)
      i = i + 1
      continue
    }
    if ch == ':' && i + 1 < n && cs[i + 1] == '=' {
      out.push(Assign)
      i = i + 2
      continue
    }
    if ch == '=' {
      out.push(Assign)
      i = i + 1
      continue
    }
    if ch == '"' {
      i = i + 1
      let buf = StringBuilder()
      while i < n && cs[i] != '"' {
        if cs[i] == '\\' && i + 1 < n {
          match cs[i + 1] {
            'n' => buf.write_char('\n')
            'r' => buf.write_char('\r')
            't' => buf.write_char('\t')
            '"' => buf.write_char('"')
            '\\' => buf.write_char('\\')
            other => {
              buf.write_char('\\')
              buf.write_char(other)
            }
          }
          i = i + 2
        } else {
          buf.write_char(cs[i])
          i = i + 1
        }
      }
      if i < n && cs[i] == '"' {
        i = i + 1
      }
      out.push(Str(buf.to_string()))
      continue
    }
    if ch == '`' {
      i = i + 1
      let buf = StringBuilder()
      while i < n && cs[i] != '`' {
        buf.write_char(cs[i])
        i = i + 1
      }
      if i < n && cs[i] == '`' {
        i = i + 1
      }
      out.push(Str(buf.to_string()))
      continue
    }
    if ch == '.' {
      i = i + 1
      let buf = StringBuilder()
      while i < n &&
            (
              (cs[i] >= 'a' && cs[i] <= 'z') ||
              (cs[i] >= 'A' && cs[i] <= 'Z') ||
              (cs[i] >= '0' && cs[i] <= '9') ||
              cs[i] == '_' ||
              cs[i] == '.'
            ) {
        buf.write_char(cs[i])
        i = i + 1
      }
      out.push(DotField(buf.to_string()))
      continue
    }
    if ch == '$' {
      i = i + 1
      let buf = StringBuilder()
      while i < n &&
            (
              (cs[i] >= 'a' && cs[i] <= 'z') ||
              (cs[i] >= 'A' && cs[i] <= 'Z') ||
              (cs[i] >= '0' && cs[i] <= '9') ||
              cs[i] == '_'
            ) {
        buf.write_char(cs[i])
        i = i + 1
      }
      out.push(Var(buf.to_string()))
      continue
    }
    if (ch >= '0' && ch <= '9') ||
      (ch == '-' && i + 1 < n && cs[i + 1] >= '0' && cs[i + 1] <= '9') {
      let buf = StringBuilder()
      if ch == '-' {
        buf.write_char('-')
        i = i + 1
      }
      let mut is_float = false
      while i < n && ((cs[i] >= '0' && cs[i] <= '9') || cs[i] == '.') {
        if cs[i] == '.' {
          is_float = true
        }
        buf.write_char(cs[i])
        i = i + 1
      }
      let raw = buf.to_string()
      if is_float {
        let f = @string.parse_double(raw) catch { _ => 0.0 }
        out.push(Float(f))
      } else {
        out.push(Int(parse_int64_str(raw).unwrap_or(0L)))
      }
      continue
    }
    // Identifier
    let buf = StringBuilder()
    while i < n &&
          cs[i] != ' ' &&
          cs[i] != '\t' &&
          cs[i] != '\r' &&
          cs[i] != '\n' &&
          cs[i] != '|' &&
          cs[i] != '(' &&
          cs[i] != ')' {
      buf.write_char(cs[i])
      i = i + 1
    }
    let word = buf.to_string()
    if !word.is_empty() {
      out.push(Ident(word))
    } else {
      i = i + 1
    }
  }
  out
}

///|
priv enum TNode {
  Text(String)
  Action(Array[ActionTok])
  If(Array[ActionTok], Array[TNode], Array[TNode])
  With(Array[ActionTok], Array[TNode], Array[TNode])
}

///|
priv enum RawPart {
  RawText(String)
  RawAct(String)
}

///|
fn trim_right_ws(s : String) -> String {
  let cs : Array[Char] = []
  for ch in s {
    cs.push(ch)
  }
  let mut end = cs.length()
  while end > 0 &&
        (
          cs[end - 1] == ' ' ||
          cs[end - 1] == '\t' ||
          cs[end - 1] == '\r' ||
          cs[end - 1] == '\n'
        ) {
    end = end - 1
  }
  chars_slice_to_string(cs, 0, end)
}

///|
fn trim_left_ws(s : String) -> String {
  let cs : Array[Char] = []
  for ch in s {
    cs.push(ch)
  }
  let mut start = 0
  while start < cs.length() &&
        (
          cs[start] == ' ' ||
          cs[start] == '\t' ||
          cs[start] == '\r' ||
          cs[start] == '\n'
        ) {
    start = start + 1
  }
  chars_slice_to_string(cs, start, cs.length())
}

///|
fn split_template_parts(tmpl : String) -> Array[RawPart] {
  let cs : Array[Char] = []
  for ch in tmpl {
    cs.push(ch)
  }
  let n = cs.length()
  let parts : Array[RawPart] = []
  let text_buf = StringBuilder()
  let mut i = 0
  let mut trim_next_left = false

  while i < n {
    if cs[i] == '{' && i + 1 < n && cs[i + 1] == '{' {
      let mut j = i + 2
      let mut found = -1
      let mut in_dq = false
      let mut in_bq = false
      while j + 1 < n {
        if cs[j] == '"' && !in_bq && (j == 0 || cs[j - 1] != '\\') {
          in_dq = !in_dq
        } else if cs[j] == '`' && !in_dq {
          in_bq = !in_bq
        } else if !in_dq && !in_bq && cs[j] == '}' && cs[j + 1] == '}' {
          found = j
          break
        }
        j = j + 1
      }
      if found >= 0 {
        let mut act_start = i + 2
        let mut trim_prev_right = false
        if act_start < found && cs[act_start] == '-' {
          trim_prev_right = true
          act_start = act_start + 1
        }
        let mut act_end = found
        let mut trim_after_left = false
        if act_end > act_start && cs[act_end - 1] == '-' {
          trim_after_left = true
          act_end = act_end - 1
        }
        let mut t = text_buf.to_string()
        text_buf.reset()
        if trim_next_left {
          t = trim_left_ws(t)
        }
        if trim_prev_right {
          t = trim_right_ws(t)
        }
        if !t.is_empty() {
          parts.push(RawText(t))
        }
        parts.push(RawAct(chars_slice_to_string(cs, act_start, act_end)))
        trim_next_left = trim_after_left
        i = found + 2
        continue
      }
    }
    text_buf.write_char(cs[i])
    i = i + 1
  }
  let mut tail = text_buf.to_string()
  if trim_next_left {
    tail = trim_left_ws(tail)
  }
  if !tail.is_empty() {
    parts.push(RawText(tail))
  }
  parts
}

///|
fn parse_template_nodes(
  parts : Array[RawPart],
  idx_ref : Ref[Int32],
  stop_on_else_or_end : Bool,
) -> (Array[TNode], String) {
  let nodes : Array[TNode] = []
  while idx_ref.val < parts.length() {
    match parts[idx_ref.val] {
      RawText(t) => {
        idx_ref.val = idx_ref.val + 1
        nodes.push(Text(t))
      }
      RawAct(raw) => {
        let toks = tokenize_action(raw)
        if toks.is_empty() {
          idx_ref.val = idx_ref.val + 1
          continue
        }
        match toks[0] {
          Ident("end") if stop_on_else_or_end => {
            idx_ref.val = idx_ref.val + 1
            return (nodes, "end")
          }
          Ident("else") if stop_on_else_or_end => {
            if toks.length() >= 2 && toks[1] is Ident("if") {
              // Treat `else if <cond>` as a nested `If` inside the else branch!
              return (nodes, "else_if")
            }
            idx_ref.val = idx_ref.val + 1
            return (nodes, "else")
          }
          Ident("if") => {
            idx_ref.val = idx_ref.val + 1
            let cond : Array[ActionTok] = []
            for k = 1; k < toks.length(); k = k + 1 {
              cond.push(toks[k])
            }
            let (then_nodes, term) = parse_template_nodes(parts, idx_ref, true)
            let else_nodes = parse_else_chain(parts, idx_ref, term)
            nodes.push(If(cond, then_nodes, else_nodes))
          }
          Ident("with") => {
            idx_ref.val = idx_ref.val + 1
            let expr : Array[ActionTok] = []
            for k = 1; k < toks.length(); k = k + 1 {
              expr.push(toks[k])
            }
            let (body_nodes, term) = parse_template_nodes(parts, idx_ref, true)
            let else_nodes = parse_else_chain(parts, idx_ref, term)
            nodes.push(With(expr, body_nodes, else_nodes))
          }
          _ => {
            idx_ref.val = idx_ref.val + 1
            nodes.push(Action(toks))
          }
        }
      }
    }
  }
  (nodes, "eof")
}

///|
fn parse_else_chain(
  parts : Array[RawPart],
  idx_ref : Ref[Int32],
  term : String,
) -> Array[TNode] {
  if term == "else" {
    let (enodes, _) = parse_template_nodes(parts, idx_ref, true)
    enodes
  } else if term == "else_if" {
    // Current part is `else if <cond>`
    match parts[idx_ref.val] {
      RawAct(raw) => {
        idx_ref.val = idx_ref.val + 1
        let toks = tokenize_action(raw)
        let cond : Array[ActionTok] = []
        for k = 2; k < toks.length(); k = k + 1 {
          cond.push(toks[k])
        }
        let (then_nodes, next_term) = parse_template_nodes(parts, idx_ref, true)
        let else_nodes = parse_else_chain(parts, idx_ref, next_term)
        [If(cond, then_nodes, else_nodes)]
      }
      _ => []
    }
  } else {
    []
  }
}

///|
priv struct TContext {
  line : String
  ts_ns : Int64
  eval_ts_ns : Int64
  labels : Map[String, String]
  vars : Map[String, TVal]
  dot : TVal
}

///|
fn TContext::resolve_dot_field(self : TContext, path : String) -> TVal {
  if path.is_empty() {
    return self.dot
  }
  if path == "__line__" {
    return Str(self.line)
  }
  if path == "__timestamp__" {
    return Time(self.ts_ns)
  }
  // If dot is an Obj (e.g. inside `with (fromJson ...)`), walk segments in dot first
  match self.dot {
    Obj(_) => {
      let segs = split_char(path, '.')
      let mut cur = self.dot
      let mut ok = true
      for seg in segs {
        match cur {
          Obj(m) =>
            match m.get(seg) {
              Some(nxt) => cur = nxt
              None => {
                ok = false
                break
              }
            }
          _ => {
            ok = false
            break
          }
        }
      }
      if ok {
        return cur
      }
    }
    _ => ()
  }
  match self.labels.get(path) {
    Some(v) => Str(v)
    None => Nil
  }
}

///|
fn eval_template_func(
  name : String,
  args : Array[TVal],
  ctx : TContext,
) -> TVal {
  let last_str = fn() -> String {
    if args.is_empty() {
      ""
    } else {
      tval_to_string(args[args.length() - 1])
    }
  }
  match name {
    // Built-in special values
    "__line__" => Str(ctx.line)
    "__timestamp__" => Time(ctx.ts_ns)
    "now" => Time(ctx.eval_ts_ns)

    // Boolean & comparisons
    "not" => Bool(if args.is_empty() { true } else { !tval_is_truthy(args[0]) })
    "and" => {
      let mut res : TVal = Bool(true)
      for a in args {
        res = a
        if !tval_is_truthy(a) {
          return a
        }
      }
      res
    }
    "or" => {
      let mut res : TVal = Bool(false)
      for a in args {
        res = a
        if tval_is_truthy(a) {
          return a
        }
      }
      res
    }
    "eq" => {
      if args.length() < 2 {
        return Bool(false)
      }
      for i = 1; i < args.length(); i = i + 1 {
        if tval_equal(args[0], args[i]) {
          return Bool(true)
        }
      }
      Bool(false)
    }
    "ne" => Bool(args.length() >= 2 && !tval_equal(args[0], args[1]))
    "lt" => Bool(args.length() >= 2 && tval_compare(args[0], args[1]) < 0)
    "le" => Bool(args.length() >= 2 && tval_compare(args[0], args[1]) <= 0)
    "gt" => Bool(args.length() >= 2 && tval_compare(args[0], args[1]) > 0)
    "ge" => Bool(args.length() >= 2 && tval_compare(args[0], args[1]) >= 0)
    "contains" =>
      if args.length() >= 2 {
        Bool(tval_to_string(args[1]).contains(tval_to_string(args[0])))
      } else {
        Bool(false)
      }
    "hasPrefix" =>
      if args.length() >= 2 {
        Bool(tval_to_string(args[1]).has_prefix(tval_to_string(args[0])))
      } else {
        Bool(false)
      }
    "hasSuffix" =>
      if args.length() >= 2 {
        Bool(tval_to_string(args[1]).has_suffix(tval_to_string(args[0])))
      } else {
        Bool(false)
      }
    "regexMatch" =>
      if args.length() >= 2 {
        match @re2.compile_re2(tval_to_string(args[0])) {
          Ok(re) => Bool(re.is_match(tval_to_string(args[1])))
          Err(_) => Bool(false)
        }
      } else {
        Bool(false)
      }

    // String manipulation
    "upper" | "toupper" | "ToUpper" => Str(last_str().to_upper())
    "lower" | "tolower" | "ToLower" => Str(last_str().to_lower())
    "title" => {
      let s = last_str()
      let buf = StringBuilder()
      let mut cap_next = true
      for ch in s {
        if ch == ' ' || ch == '\t' || ch == '\n' || ch == '-' || ch == '_' {
          buf.write_char(ch)
          cap_next = true
        } else if cap_next {
          buf.write_string(ch.to_string().to_upper())
          cap_next = false
        } else {
          buf.write_string(ch.to_string().to_lower())
        }
      }
      Str(buf.to_string())
    }
    "trim" | "trimSpace" => Str(trim_ascii(last_str()))
    "trimAll" =>
      if args.length() >= 2 {
        let cut = tval_to_string(args[0])
        let cs : Array[Char] = []
        for ch in tval_to_string(args[1]) {
          cs.push(ch)
        }
        let mut lo = 0
        let mut hi = cs.length()
        while lo < hi && cut.contains(cs[lo].to_string()) {
          lo = lo + 1
        }
        while hi > lo && cut.contains(cs[hi - 1].to_string()) {
          hi = hi - 1
        }
        Str(chars_slice_to_string(cs, lo, hi))
      } else {
        Str(last_str())
      }
    "trimPrefix" =>
      if args.length() >= 2 {
        let pref = tval_to_string(args[0])
        let s = tval_to_string(args[1])
        if s.has_prefix(pref) {
          let sc : Array[Char] = []
          for ch in s {
            sc.push(ch)
          }
          let pc : Array[Char] = []
          for ch in pref {
            pc.push(ch)
          }
          Str(chars_slice_to_string(sc, pc.length(), sc.length()))
        } else {
          Str(s)
        }
      } else {
        Str(last_str())
      }
    "trimSuffix" =>
      if args.length() >= 2 {
        let suf = tval_to_string(args[0])
        let s = tval_to_string(args[1])
        if s.has_suffix(suf) {
          let sc : Array[Char] = []
          for ch in s {
            sc.push(ch)
          }
          let xc : Array[Char] = []
          for ch in suf {
            xc.push(ch)
          }
          Str(chars_slice_to_string(sc, 0, sc.length() - xc.length()))
        } else {
          Str(s)
        }
      } else {
        Str(last_str())
      }
    "replace" =>
      if args.length() >= 3 {
        Str(
          str_replace_all(
            tval_to_string(args[2]),
            tval_to_string(args[0]),
            tval_to_string(args[1]),
          ),
        )
      } else {
        Str(last_str())
      }
    "substr" =>
      if args.length() >= 3 {
        let start_i = tval_to_int(args[0]).to_int()
        let end_i = tval_to_int(args[1]).to_int()
        let cs : Array[Char] = []
        for ch in tval_to_string(args[2]) {
          cs.push(ch)
        }
        let n = cs.length()
        let lo = if start_i < 0 { 0 } else if start_i > n { n } else { start_i }
        let hi = if end_i < 0 || end_i > n {
          n
        } else if end_i < lo {
          lo
        } else {
          end_i
        }
        Str(chars_slice_to_string(cs, lo, hi))
      } else {
        Str(last_str())
      }
    "trunc" =>
      if args.length() >= 2 {
        let lim = tval_to_int(args[0]).to_int()
        let cs : Array[Char] = []
        for ch in tval_to_string(args[1]) {
          cs.push(ch)
        }
        let n = cs.length()
        if lim >= 0 {
          let hi = if lim < n { lim } else { n }
          Str(chars_slice_to_string(cs, 0, hi))
        } else {
          let keep = -lim
          let lo = if n - keep > 0 { n - keep } else { 0 }
          Str(chars_slice_to_string(cs, lo, n))
        }
      } else {
        Str(last_str())
      }
    "repeat" =>
      if args.length() >= 2 {
        let cnt = tval_to_int(args[0]).to_int()
        let s = tval_to_string(args[1])
        let buf = StringBuilder()
        for _k = 0; _k < cnt; _k = _k + 1 {
          buf.write_string(s)
        }
        Str(buf.to_string())
      } else {
        Str("")
      }
    "indent" | "nindent" =>
      if args.length() >= 2 {
        let spaces = tval_to_int(args[0]).to_int()
        let pad_buf = StringBuilder()
        for _k = 0; _k < spaces; _k = _k + 1 {
          pad_buf.write_char(' ')
        }
        let pad = pad_buf.to_string()
        let lines = split_char(tval_to_string(args[1]), '\n')
        let out = StringBuilder()
        if name == "nindent" {
          out.write_char('\n')
        }
        for k = 0; k < lines.length(); k = k + 1 {
          if k > 0 {
            out.write_char('\n')
          }
          out.write_string(pad)
          out.write_string(lines[k])
        }
        Str(out.to_string())
      } else {
        Str(last_str())
      }
    "alignLeft" | "alignRight" =>
      if args.length() >= 2 {
        let width = tval_to_int(args[0]).to_int()
        let s = tval_to_string(args[1])
        let pad = width - s.length()
        if pad <= 0 {
          Str(s)
        } else {
          let buf = StringBuilder()
          if name == "alignLeft" {
            buf.write_string(s)
            for _k = 0; _k < pad; _k = _k + 1 {
              buf.write_char(' ')
            }
          } else {
            for _k = 0; _k < pad; _k = _k + 1 {
              buf.write_char(' ')
            }
            buf.write_string(s)
          }
          Str(buf.to_string())
        }
      } else {
        Str(last_str())
      }
    "splitList" | "split" =>
      if args.length() >= 2 {
        let sep = tval_to_string(args[0])
        let src = tval_to_string(args[1])
        let parts : Array[TVal] = []
        if sep.length() == 1 {
          let mut sep_ch = ' '
          for ch in sep {
            sep_ch = ch
          }
          for seg in split_char(src, sep_ch) {
            parts.push(Str(seg))
          }
        } else {
          for seg in src.split(sep) {
            parts.push(Str(seg.to_owned()))
          }
        }
        List(parts)
      } else {
        List([])
      }
    "join" =>
      if args.length() >= 2 {
        let sep = tval_to_string(args[0])
        match args[1] {
          List(items) => {
            let buf = StringBuilder()
            for k = 0; k < items.length(); k = k + 1 {
              if k > 0 {
                buf.write_string(sep)
              }
              buf.write_string(tval_to_string(items[k]))
            }
            Str(buf.to_string())
          }
          other => Str(tval_to_string(other))
        }
      } else {
        Str("")
      }
    "cat" => {
      let buf = StringBuilder()
      for k = 0; k < args.length(); k = k + 1 {
        if k > 0 {
          buf.write_char(' ')
        }
        buf.write_string(tval_to_string(args[k]))
      }
      Str(buf.to_string())
    }
    "quote" => Str("\"\{escape_quoted(last_str())}\"")
    "squote" => Str("'\{last_str()}'")
    "len" =>
      if args.is_empty() {
        Int(0L)
      } else {
        match args[0] {
          Str(s) => Int(s.length().to_int64())
          List(a) => Int(a.length().to_int64())
          Obj(m) => Int(m.length().to_int64())
          _ => Int(0L)
        }
      }
    "printf" =>
      if args.is_empty() {
        Str("")
      } else {
        let rest : Array[TVal] = []
        for k = 1; k < args.length(); k = k + 1 {
          rest.push(args[k])
        }
        Str(eval_printf(tval_to_string(args[0]), rest))
      }
    "regexReplaceAll" =>
      if args.length() >= 3 {
        let pat = tval_to_string(args[0])
        let input = tval_to_string(args[1])
        let repl = tval_to_string(args[2])
        match @re2.compile_re2(pat) {
          Ok(re) => Str(re.replace_all(input, repl))
          Err(_) => Str(input)
        }
      } else {
        Str(last_str())
      }
    "regexReplaceAllLiteral" =>
      if args.length() >= 3 {
        let pat = tval_to_string(args[0])
        let input = tval_to_string(args[1])
        let repl = tval_to_string(args[2])
        match @re2.compile_re2(pat) {
          Ok(re) => Str(re.replace_all_literal(input, repl))
          Err(_) => Str(input)
        }
      } else {
        Str(last_str())
      }

    // Encoding & JSON
    "b64enc" => Str(base64_encode(last_str()))
    "b64dec" => Str(base64_decode(last_str()))
    "urlencode" => Str(url_encode(last_str()))
    "urldecode" => Str(url_decode(last_str()))
    "fromJson" => {
      let parsed : Json = @json.parse(last_str()) catch { _ => return Nil }
      tval_from_json(parsed)
    }
    "toJson" =>
      Str(if args.is_empty() { "null" } else { tval_to_json(args[0]) })
    "index" => {
      if args.length() < 2 {
        return Nil
      }
      let mut cur = args[0]
      for k = 1; k < args.length(); k = k + 1 {
        match cur {
          Obj(m) => cur = m.get(tval_to_string(args[k])).unwrap_or(Nil)
          List(arr) => {
            let idx = tval_to_int(args[k]).to_int()
            cur = if idx >= 0 && idx < arr.length() { arr[idx] } else { Nil }
          }
          _ => return Nil
        }
      }
      cur
    }

    // Fallbacks & Conversions
    "default" =>
      if args.length() >= 2 {
        if tval_is_truthy(args[1]) {
          args[1]
        } else {
          args[0]
        }
      } else if args.length() == 1 {
        args[0]
      } else {
        Nil
      }
    "coalesce" => {
      for a in args {
        if tval_is_truthy(a) {
          return a
        }
      }
      Nil
    }
    "int" | "int64" =>
      Int(if args.is_empty() { 0L } else { tval_to_int(args[0]) })
    "float" | "float64" =>
      Float(if args.is_empty() { 0.0 } else { tval_to_float(args[0]) })
    "toString" => Str(last_str())
    "bytes" =>
      Float(
        match @lexer.parse_byte_size(last_str()) {
          Some(b) => b
          None => tval_to_float(Str(last_str()))
        },
      )
    "duration" | "duration_seconds" =>
      Float(
        match @lexer.parse_duration_ns(last_str()) {
          Some(ns) => ns.to_double() / 1_000_000_000.0
          None => 0.0
        },
      )

    // Math
    "add" => {
      let mut acc = 0L
      for a in args {
        acc = acc + tval_to_int(a)
      }
      Int(acc)
    }
    "sub" =>
      Int(
        if args.length() >= 2 {
          tval_to_int(args[0]) - tval_to_int(args[1])
        } else {
          0L
        },
      )
    "mul" => {
      let mut acc = 1L
      for a in args {
        acc = acc * tval_to_int(a)
      }
      Int(acc)
    }
    "div" =>
      if args.length() >= 2 {
        let d = tval_to_int(args[1])
        Int(if d == 0L { 0L } else { tval_to_int(args[0]) / d })
      } else {
        Int(0L)
      }
    "mod" =>
      if args.length() >= 2 {
        let d = tval_to_int(args[1])
        Int(if d == 0L { 0L } else { tval_to_int(args[0]) % d })
      } else {
        Int(0L)
      }
    "addf" => {
      let mut acc = 0.0
      for a in args {
        acc = acc + tval_to_float(a)
      }
      Float(acc)
    }
    "subf" =>
      Float(
        if args.length() >= 2 {
          tval_to_float(args[0]) - tval_to_float(args[1])
        } else {
          0.0
        },
      )
    "mulf" => {
      let mut acc = 1.0
      for a in args {
        acc = acc * tval_to_float(a)
      }
      Float(acc)
    }
    "divf" =>
      Float(
        if args.length() >= 2 {
          tval_to_float(args[0]) / tval_to_float(args[1])
        } else {
          0.0
        },
      )
    "floor" =>
      Float(if args.is_empty() { 0.0 } else { tval_to_float(args[0]).floor() })
    "ceil" =>
      Float(if args.is_empty() { 0.0 } else { tval_to_float(args[0]).ceil() })
    "round" =>
      if args.length() >= 2 {
        let v = tval_to_float(args[0])
        let digits = tval_to_int(args[1]).to_int()
        let mut scale = 1.0
        for _d = 0; _d < digits; _d = _d + 1 {
          scale = scale * 10.0
        }
        Float((v * scale + 0.5).floor() / scale)
      } else if args.length() == 1 {
        Float((tval_to_float(args[0]) + 0.5).floor())
      } else {
        Float(0.0)
      }
    "max" =>
      if args.is_empty() {
        Int(0L)
      } else {
        let mut best = tval_to_int(args[0])
        for i = 1; i < args.length(); i = i + 1 {
          let v = tval_to_int(args[i])
          if v > best {
            best = v
          }
        }
        Int(best)
      }
    "min" =>
      if args.is_empty() {
        Int(0L)
      } else {
        let mut best = tval_to_int(args[0])
        for i = 1; i < args.length(); i = i + 1 {
          let v = tval_to_int(args[i])
          if v < best {
            best = v
          }
        }
        Int(best)
      }

    // Date & Time
    "unixEpoch" =>
      Int(
        if args.is_empty() {
          0L
        } else {
          tval_to_time_ns(args[0]) / 1_000_000_000L
        },
      )
    "unixEpochMillis" =>
      Int(
        if args.is_empty() {
          0L
        } else {
          tval_to_time_ns(args[0]) / 1_000_000L
        },
      )
    "unixEpochNanos" =>
      Int(if args.is_empty() { 0L } else { tval_to_time_ns(args[0]) })
    "unixToTime" =>
      Time(
        if args.is_empty() {
          0L
        } else {
          tval_to_int(args[0]) * 1_000_000_000L
        },
      )
    "date" =>
      if args.length() >= 2 {
        Str(
          format_utc_go_layout(
            tval_to_string(args[0]),
            tval_to_time_ns(args[1]),
          ),
        )
      } else {
        Str("")
      }
    "toDate" =>
      if args.length() >= 2 {
        Time(
          parse_rfc3339_or_date(
            tval_to_string(args[0]),
            tval_to_string(args[1]),
          ).unwrap_or(0L),
        )
      } else {
        Time(0L)
      }
    "toDateInZone" =>
      if args.length() >= 3 {
        let base = parse_rfc3339_or_date(
          tval_to_string(args[0]),
          tval_to_string(args[2]),
        ).unwrap_or(0L)
        let off = parse_tz_offset_sec(tval_to_string(args[1])) * 1_000_000_000L
        Time(base - off)
      } else {
        Time(0L)
      }

    // Fallback: treat unknown bare identifier as label lookup if no args
    other => if args.is_empty() { ctx.resolve_dot_field(other) } else { Nil }
  }
}

///|
fn eval_action_pipeline(
  toks : Array[ActionTok],
  ctx : TContext,
) -> (TVal, Bool) {
  if toks.is_empty() {
    return (Nil, false)
  }
  // Check variable assignment: `$x := <pipeline>`
  if toks.length() >= 3 {
    match (toks[0], toks[1]) {
      (Var(vname), Assign) => {
        let rest : Array[ActionTok] = []
        for k = 2; k < toks.length(); k = k + 1 {
          rest.push(toks[k])
        }
        let (val, _) = eval_action_pipeline(rest, ctx)
        ctx.vars[vname] = val
        return (val, true) // assignment produces no output text
      }
      _ => ()
    }
  }

  // Split top-level `|` pipeline commands (respecting parentheses)
  let cmds : Array[Array[ActionTok]] = []
  let cur : Array[ActionTok] = []
  let mut depth = 0
  for tok in toks {
    match tok {
      LParen => {
        depth = depth + 1
        cur.push(tok)
      }
      RParen => {
        depth = depth - 1
        cur.push(tok)
      }
      Pipe if depth == 0 => {
        cmds.push(cur.copy())
        cur.clear()
      }
      _ => cur.push(tok)
    }
  }
  if !cur.is_empty() {
    cmds.push(cur)
  }

  let mut piped : TVal? = None
  for cmd in cmds {
    let val = eval_action_cmd(cmd, piped, ctx)
    piped = Some(val)
  }
  (piped.unwrap_or(Nil), false)
}

///|
fn eval_action_arg(
  toks : Array[ActionTok],
  pos_ref : Ref[Int32],
  ctx : TContext,
) -> TVal {
  let tok = toks[pos_ref.val]
  pos_ref.val = pos_ref.val + 1
  match tok {
    Str(s) => Str(s)
    Int(n) => Int(n)
    Float(f) => Float(f)
    DotField(path) => ctx.resolve_dot_field(path)
    Var(v) => ctx.vars.get(v).unwrap_or(Nil)
    Ident("true") => Bool(true)
    Ident("false") => Bool(false)
    Ident("nil") => Nil
    Ident(name) => eval_template_func(name, [], ctx)
    LParen => {
      let inner : Array[ActionTok] = []
      let mut depth = 1
      while pos_ref.val < toks.length() && depth > 0 {
        let t = toks[pos_ref.val]
        pos_ref.val = pos_ref.val + 1
        match t {
          LParen => {
            depth = depth + 1
            inner.push(t)
          }
          RParen => {
            depth = depth - 1
            if depth > 0 {
              inner.push(t)
            }
          }
          _ => inner.push(t)
        }
      }
      let (v, _) = eval_action_pipeline(inner, ctx)
      v
    }
    _ => Nil
  }
}

///|
fn eval_action_cmd(
  cmd : Array[ActionTok],
  piped : TVal?,
  ctx : TContext,
) -> TVal {
  if cmd.is_empty() {
    return piped.unwrap_or(Nil)
  }
  match cmd[0] {
    Ident(fn_name) if fn_name != "true" &&
      fn_name != "false" &&
      fn_name != "nil" => {
      let args : Array[TVal] = []
      let pos_ref : Ref[Int32] = { val: 1, }
      while pos_ref.val < cmd.length() {
        args.push(eval_action_arg(cmd, pos_ref, ctx))
      }
      match piped {
        Some(p) => args.push(p)
        None => ()
      }
      eval_template_func(fn_name, args, ctx)
    }
    _ => {
      let pos_ref : Ref[Int32] = { val: 0, }
      eval_action_arg(cmd, pos_ref, ctx)
    }
  }
}

///|
fn exec_template_nodes(
  nodes : Array[TNode],
  ctx : TContext,
  out : StringBuilder,
) -> Unit {
  for node in nodes {
    match node {
      Text(t) => out.write_string(t)
      Action(toks) => {
        let (val, is_assign) = eval_action_pipeline(toks, ctx)
        if !is_assign {
          out.write_string(tval_to_string(val))
        }
      }
      If(cond, then_nodes, else_nodes) => {
        let (cval, _) = eval_action_pipeline(cond, ctx)
        if tval_is_truthy(cval) {
          exec_template_nodes(then_nodes, ctx, out)
        } else {
          exec_template_nodes(else_nodes, ctx, out)
        }
      }
      With(expr, body_nodes, else_nodes) => {
        let (wval, _) = eval_action_pipeline(expr, ctx)
        if tval_is_truthy(wval) {
          let child_ctx : TContext = {
            line: ctx.line,
            ts_ns: ctx.ts_ns,
            eval_ts_ns: ctx.eval_ts_ns,
            labels: ctx.labels,
            vars: ctx.vars,
            dot: wval,
          }
          exec_template_nodes(body_nodes, child_ctx, out)
        } else {
          exec_template_nodes(else_nodes, ctx, out)
        }
      }
    }
  }
}

///|
/// Pre-compiled Loki v3.7.11 Go-template AST reused across every log entry in a query.
pub struct CompiledTemplate {
  priv nodes : Array[TNode]
}

///|
/// Parse a Loki `line_format` / `label_format` template once into an executable AST.
pub fn compile_template(tmpl : String) -> CompiledTemplate {
  let parts = split_template_parts(tmpl)
  let idx_ref : Ref[Int32] = { val: 0, }
  let (nodes, _) = parse_template_nodes(parts, idx_ref, false)
  { nodes, }
}

///|
/// Execute a pre-compiled template against a single log entry and its label map.
pub fn CompiledTemplate::render(
  self : CompiledTemplate,
  line : String,
  ts_ns : Int64,
  eval_ts_ns : Int64,
  labels : Map[String, String],
) -> String {
  let dot_map : Map[String, TVal] = Map([])
  for k, v in labels {
    dot_map[k] = Str(v)
  }
  let ctx : TContext = {
    line,
    ts_ns,
    eval_ts_ns,
    labels,
    vars: Map([]),
    dot: Obj(dot_map),
  }
  let buf = StringBuilder()
  exec_template_nodes(self.nodes, ctx, buf)
  buf.to_string()
}

///|
/// Render a full Grafana Loki v3.7.11 Go-template expression with entry timestamp and labels.
pub fn render_template_full(
  tmpl : String,
  line : String,
  ts_ns : Int64,
  eval_ts_ns : Int64,
  labels : Map[String, String],
) -> String {
  compile_template(tmpl).render(line, ts_ns, eval_ts_ns, labels)
}
