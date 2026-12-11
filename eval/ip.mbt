///|
/// Pure MoonBit IPv4/IPv6 address representation (128-bit big-endian pair)
/// used by Grafana Loki LogQL `ip("<addr | CIDR | start-end>")` matchers.
#derive(Eq, Debug)
pub(all) struct IpAddr {
  hi : UInt64
  lo : UInt64
  is_v4 : Bool
}

///|
/// Compiled Loki `ip("...")` matcher supporting single IP, CIDR prefix, and IP ranges
/// for both IPv4 and IPv6.
#derive(Eq, Debug)
pub(all) struct IpMatcher {
  start : IpAddr
  end : IpAddr
  is_v4 : Bool
}

///|
fn ip_compare(a : IpAddr, b : IpAddr) -> Int32 {
  if a.hi < b.hi {
    -1
  } else if a.hi > b.hi {
    1
  } else if a.lo < b.lo {
    -1
  } else if a.lo > b.lo {
    1
  } else {
    0
  }
}

///|
fn parse_u8_decimal(s : String) -> Int32? {
  if s.is_empty() || s.length() > 3 {
    return None
  }
  let mut val = 0
  for ch in s {
    if ch >= '0' && ch <= '9' {
      val = val * 10 + (ch.to_int() - 48)
    } else {
      return None
    }
  }
  if val > 255 {
    None
  } else {
    Some(val)
  }
}

///|
fn parse_u16_hex(s : String) -> Int32? {
  if s.is_empty() || s.length() > 4 {
    return None
  }
  let mut val = 0
  for ch in s {
    let d = if ch >= '0' && ch <= '9' {
      ch.to_int() - 48
    } else if ch >= 'a' && ch <= 'f' {
      ch.to_int() - 97 + 10
    } else if ch >= 'A' && ch <= 'F' {
      ch.to_int() - 65 + 10
    } else {
      return None
    }
    val = (val << 4) | d
  }
  Some(val)
}

///|
fn split_char(s : String, sep : Char) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  for ch in s {
    if ch == sep {
      out.push(buf.to_string())
      buf.reset()
    } else {
      buf.write_char(ch)
    }
  }
  out.push(buf.to_string())
  out
}

///|
/// Parse an IPv4 dotted-quad string (e.g. `192.168.1.5`).
pub fn parse_ipv4(raw : String) -> IpAddr? {
  let parts = split_char(raw, '.')
  if parts.length() != 4 {
    return None
  }
  let mut acc : UInt64 = 0UL
  for p in parts {
    match parse_u8_decimal(p) {
      Some(b) => acc = (acc << 8) | b.to_uint64()
      None => return None
    }
  }
  Some({ hi: 0UL, lo: acc, is_v4: true, })
}

///|
/// Parse an IPv6 string (supporting `::` zero compression and IPv4-mapped tails like `::ffff:192.0.2.1`).
pub fn parse_ipv6(raw : String) -> IpAddr? {
  if raw.is_empty() || !raw.contains(":") {
    return None
  }
  let s = if raw.has_prefix("[") && raw.has_suffix("]") && raw.length() >= 2 {
    let cs : Array[Char] = []
    for ch in raw {
      cs.push(ch)
    }
    let buf = StringBuilder()
    for i = 1; i < cs.length() - 1; i = i + 1 {
      buf.write_char(cs[i])
    }
    buf.to_string()
  } else {
    raw
  }

  // Find at most one `::`
  let chars : Array[Char] = []
  for ch in s {
    chars.push(ch)
  }
  let n = chars.length()
  let mut dc_pos = -1
  let mut i = 0
  while i + 1 < n {
    if chars[i] == ':' && chars[i + 1] == ':' {
      if dc_pos != -1 {
        return None
      }
      dc_pos = i
      i = i + 2
      if i < n && chars[i] == ':' {
        return None
      }
    } else {
      i = i + 1
    }
  }

  let left_groups : Array[Int32] = []
  let right_groups : Array[Int32] = []

  fn parse_side(
    part : String,
    allow_v4_tail : Bool,
    dst : Array[Int32],
  ) -> Bool {
    if part.is_empty() {
      return true
    }
    let segs = split_char(part, ':')
    for idx = 0; idx < segs.length(); idx = idx + 1 {
      let seg = segs[idx]
      if allow_v4_tail && idx == segs.length() - 1 && seg.contains(".") {
        match parse_ipv4(seg) {
          Some(v4) => {
            dst.push(((v4.lo >> 16) & 0xFFFFUL).to_int())
            dst.push((v4.lo & 0xFFFFUL).to_int())
          }
          None => return false
        }
      } else {
        match parse_u16_hex(seg) {
          Some(g) => dst.push(g)
          None => return false
        }
      }
    }
    true
  }

  if dc_pos == -1 {
    if !parse_side(s, true, left_groups) || left_groups.length() != 8 {
      return None
    }
  } else {
    let lbuf = StringBuilder()
    for k = 0; k < dc_pos; k = k + 1 {
      lbuf.write_char(chars[k])
    }
    let rbuf = StringBuilder()
    for k = dc_pos + 2; k < n; k = k + 1 {
      rbuf.write_char(chars[k])
    }
    if !parse_side(lbuf.to_string(), false, left_groups) {
      return None
    }
    if !parse_side(rbuf.to_string(), true, right_groups) {
      return None
    }
    if left_groups.length() + right_groups.length() > 7 {
      return None
    }
  }

  let groups : Array[Int32] = []
  for g in left_groups {
    groups.push(g)
  }
  let zeros = 8 - left_groups.length() - right_groups.length()
  for _z = 0; _z < zeros; _z = _z + 1 {
    groups.push(0)
  }
  for g in right_groups {
    groups.push(g)
  }
  if groups.length() != 8 {
    return None
  }
  let mut hi : UInt64 = 0UL
  let mut lo : UInt64 = 0UL
  for k = 0; k < 4; k = k + 1 {
    hi = (hi << 16) | groups[k].to_uint64()
  }
  for k = 4; k < 8; k = k + 1 {
    lo = (lo << 16) | groups[k].to_uint64()
  }
  Some({ hi, lo, is_v4: false, })
}

///|
/// Parse either an IPv4 or IPv6 address string.
pub fn parse_ip_addr(raw : String) -> IpAddr? {
  let trimmed = trim_ascii(raw)
  if trimmed.contains(":") {
    parse_ipv6(trimmed)
  } else {
    parse_ipv4(trimmed)
  }
}

///|
fn u64_top_mask(bits : Int32) -> UInt64 {
  if bits <= 0 {
    0UL
  } else if bits >= 64 {
    0xFFFF_FFFF_FFFF_FFFFUL
  } else {
    0xFFFF_FFFF_FFFF_FFFFUL << (64 - bits)
  }
}

///|
/// Compile a Loki `ip("...")` specification (single IP, CIDR subnet, or `start-end` range).
pub fn parse_ip_matcher(pattern : String) -> Result[IpMatcher, String] {
  let trimmed = trim_ascii(pattern)
  if trimmed.is_empty() {
    return Err("empty IP matcher pattern")
  }
  // 1. CIDR notation: `192.168.1.0/24` or `2001:db8::/32`
  if trimmed.contains("/") {
    let parts = split_char(trimmed, '/')
    if parts.length() != 2 {
      return Err("invalid CIDR pattern `\{pattern}`")
    }
    let base = match parse_ip_addr(parts[0]) {
      Some(a) => a
      None => return Err("invalid IP address in CIDR `\{pattern}`")
    }
    let prefix = match parse_nonneg_int(parts[1]) {
      Some(p) => p
      None => return Err("invalid CIDR prefix length in `\{pattern}`")
    }
    if base.is_v4 {
      if prefix < 0 || prefix > 32 {
        return Err("IPv4 CIDR prefix must be 0..32 in `\{pattern}`")
      }
      let mask32 : UInt64 = if prefix == 0 {
        0UL
      } else {
        (0xFFFF_FFFFUL << (32 - prefix)) & 0xFFFF_FFFFUL
      }
      let inv32 : UInt64 = 0xFFFF_FFFFUL ^ mask32
      let s_lo = base.lo & mask32
      let e_lo = s_lo | inv32
      return Ok({
        start: { hi: 0UL, lo: s_lo, is_v4: true, },
        end: { hi: 0UL, lo: e_lo, is_v4: true, },
        is_v4: true,
      })
    } else {
      if prefix < 0 || prefix > 128 {
        return Err("IPv6 CIDR prefix must be 0..128 in `\{pattern}`")
      }
      let mask_hi = u64_top_mask(if prefix >= 64 { 64 } else { prefix })
      let mask_lo = u64_top_mask(if prefix > 64 { prefix - 64 } else { 0 })
      let inv_hi = 0xFFFF_FFFF_FFFF_FFFFUL ^ mask_hi
      let inv_lo = 0xFFFF_FFFF_FFFF_FFFFUL ^ mask_lo
      let s_hi = base.hi & mask_hi
      let s_lo = base.lo & mask_lo
      return Ok({
        start: { hi: s_hi, lo: s_lo, is_v4: false, },
        end: { hi: s_hi | inv_hi, lo: s_lo | inv_lo, is_v4: false, },
        is_v4: false,
      })
    }
  }

  // 2. Range notation: `192.168.0.1-192.168.0.20` or `2001:db8::1-2001:db8::ff`
  if trimmed.contains("-") {
    let parts = split_char(trimmed, '-')
    if parts.length() != 2 {
      return Err("invalid IP range pattern `\{pattern}`")
    }
    let lo_ip = match parse_ip_addr(parts[0]) {
      Some(a) => a
      None => return Err("invalid range start IP in `\{pattern}`")
    }
    let hi_ip = match parse_ip_addr(parts[1]) {
      Some(a) => a
      None => return Err("invalid range end IP in `\{pattern}`")
    }
    if lo_ip.is_v4 != hi_ip.is_v4 {
      return Err("IP range mixes IPv4 and IPv6 in `\{pattern}`")
    }
    if ip_compare(lo_ip, hi_ip) > 0 {
      return Err("IP range start exceeds end in `\{pattern}`")
    }
    return Ok({ start: lo_ip, end: hi_ip, is_v4: lo_ip.is_v4, })
  }

  // 3. Exact single IP
  match parse_ip_addr(trimmed) {
    Some(ip) => Ok({ start: ip, end: ip, is_v4: ip.is_v4, })
    None => Err("invalid IP address `\{pattern}`")
  }
}

///|
/// Return true if `candidate` is a valid IP matching this `IpMatcher`.
pub fn IpMatcher::matches_ip(self : IpMatcher, candidate : String) -> Bool {
  match parse_ip_addr(candidate) {
    Some(ip) =>
      ip.is_v4 == self.is_v4 &&
      ip_compare(ip, self.start) >= 0 &&
      ip_compare(ip, self.end) <= 0
    None => false
  }
}

///|
/// Scan a raw log line for any IPv4/IPv6 token matching this `IpMatcher`
/// (implements Grafana Loki `|= ip("...")` / `!= ip("...")`).
pub fn IpMatcher::matches_line(self : IpMatcher, line : String) -> Bool {
  let chars : Array[Char] = []
  for ch in line {
    chars.push(ch)
  }
  let n = chars.length()
  let mut i = 0
  while i < n {
    let c = chars[i]
    let is_ip_ch = (c >= '0' && c <= '9') ||
      (c >= 'a' && c <= 'f') ||
      (c >= 'A' && c <= 'F') ||
      c == '.' ||
      c == ':'
    if !is_ip_ch {
      i = i + 1
      continue
    }
    let start = i
    while i < n {
      let k = chars[i]
      let ok = (k >= '0' && k <= '9') ||
        (k >= 'a' && k <= 'f') ||
        (k >= 'A' && k <= 'F') ||
        k == '.' ||
        k == ':'
      if ok {
        i = i + 1
      } else {
        break
      }
    }
    let token = chars_slice_to_string(chars, start, i)
    if self.matches_ip(token) {
      return true
    }
    // Also handle `ipv4:port` (e.g. `10.0.1.5:8080`) or trailing colon/dot punctuation
    if token.contains(".") && token.contains(":") {
      let parts = split_char(token, ':')
      if parts.length() == 2 && self.matches_ip(parts[0]) {
        return true
      }
    }
    if token.has_suffix(":") || token.has_suffix(".") {
      let tchars : Array[Char] = []
      for ch in token {
        tchars.push(ch)
      }
      if tchars.length() > 1 {
        let stripped = chars_slice_to_string(tchars, 0, tchars.length() - 1)
        if self.matches_ip(stripped) {
          return true
        }
      }
    }
  }
  false
}
