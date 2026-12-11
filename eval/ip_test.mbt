///|
test "ip matcher single IPv4 exact match" {
  let m = @eval.parse_ip_matcher("192.168.1.5").unwrap()
  assert_true(m.matches_ip("192.168.1.5"))
  assert_false(m.matches_ip("192.168.1.6"))
  assert_false(m.matches_ip("not-an-ip"))
}

///|
test "ip matcher IPv4 CIDR /24 /0 /32 boundaries" {
  let c24 = @eval.parse_ip_matcher("192.168.1.0/24").unwrap()
  assert_true(c24.matches_ip("192.168.1.0"))
  assert_true(c24.matches_ip("192.168.1.255"))
  assert_false(c24.matches_ip("192.168.2.0"))

  let c0 = @eval.parse_ip_matcher("0.0.0.0/0").unwrap()
  assert_true(c0.matches_ip("8.8.8.8"))
  assert_false(c0.matches_ip("::1"))

  let c32 = @eval.parse_ip_matcher("10.0.0.1/32").unwrap()
  assert_true(c32.matches_ip("10.0.0.1"))
  assert_false(c32.matches_ip("10.0.0.2"))
}

///|
test "ip matcher IPv4 inclusive range" {
  let r = @eval.parse_ip_matcher("192.168.0.1-192.168.0.20").unwrap()
  assert_true(r.matches_ip("192.168.0.1"))
  assert_true(r.matches_ip("192.168.0.15"))
  assert_true(r.matches_ip("192.168.0.20"))
  assert_false(r.matches_ip("192.168.0.0"))
  assert_false(r.matches_ip("192.168.0.21"))
}

///|
test "ip matcher IPv6 single compressed CIDR range and IPv4-mapped" {
  let loop6 = @eval.parse_ip_matcher("::1").unwrap()
  assert_true(loop6.matches_ip("::1"))
  assert_true(loop6.matches_ip("0:0:0:0:0:0:0:1"))
  assert_true(loop6.matches_ip("[::1]"))
  assert_false(loop6.matches_ip("::2"))

  let c32 = @eval.parse_ip_matcher("2001:db8::/32").unwrap()
  assert_true(c32.matches_ip("2001:db8::1"))
  assert_true(c32.matches_ip("2001:0db8:ffff::1"))
  assert_false(c32.matches_ip("2001:db9::1"))

  let r6 = @eval.parse_ip_matcher("fe80::1-fe80::ff").unwrap()
  assert_true(r6.matches_ip("fe80::10"))
  assert_false(r6.matches_ip("fe80::100"))

  let mapped = @eval.parse_ip_matcher("::ffff:192.0.2.0/120").unwrap()
  assert_true(mapped.matches_ip("::ffff:192.0.2.42"))
  assert_false(mapped.matches_ip("::ffff:192.0.3.1"))
}

///|
test "ip matcher matches_line scans raw logs including ip:port and punctuation" {
  let m = @eval.parse_ip_matcher("10.0.1.0/24").unwrap()
  assert_true(m.matches_line("10.0.1.9 - bob \"POST /pay\" 502"))
  assert_true(m.matches_line("client=10.0.1.42:54321 status=500"))
  assert_false(m.matches_line("client=10.0.2.42:54321 status=200"))

  let m6 = @eval.parse_ip_matcher("2001:db8::/32").unwrap()
  assert_true(m6.matches_line("src=[2001:db8::dead:beef] ok"))
}

///|
test "ip matcher rejects invalid addresses prefixes and reversed ranges" {
  assert_true(@eval.parse_ip_matcher("") is Err(_))
  assert_true(@eval.parse_ip_matcher("999.1.1.1") is Err(_))
  assert_true(@eval.parse_ip_matcher("10.0.0.1/33") is Err(_))
  assert_true(@eval.parse_ip_matcher("2001:db8::/129") is Err(_))
  assert_true(@eval.parse_ip_matcher("10.0.0.20-10.0.0.10") is Err(_))
  assert_true(@eval.parse_ip_matcher("10.0.0.1-::1") is Err(_))
  assert_true(@eval.parse_ip_matcher("2001::1::2") is Err(_))
}

///|
test "ip matcher IPv6 unspecified :: and /0 /64 /128 CIDR prefixes" {
  let any6 = @eval.parse_ip_matcher("::/0").unwrap()
  assert_true(any6.matches_ip("::"))
  assert_true(any6.matches_ip("ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"))
  assert_false(any6.matches_ip("127.0.0.1"))

  let net64 = @eval.parse_ip_matcher("2001:db8:abcd:0012::/64").unwrap()
  assert_true(net64.matches_ip("2001:db8:abcd:12::1"))
  assert_true(net64.matches_ip("2001:db8:abcd:12:ffff:ffff:ffff:ffff"))
  assert_false(net64.matches_ip("2001:db8:abcd:13::1"))

  let host128 = @eval.parse_ip_matcher("fe80::1/128").unwrap()
  assert_true(host128.matches_ip("fe80::1"))
  assert_false(host128.matches_ip("fe80::2"))
}

///|
test "ip matcher full 8-group uncompressed IPv6 address" {
  let m = @eval.parse_ip_matcher("2001:0db8:0000:0000:0000:ff00:0042:8329").unwrap()
  assert_true(m.matches_ip("2001:db8::ff00:42:8329"))
  assert_false(m.matches_ip("2001:db8::ff00:42:8328"))
}

///|
test "ip matcher IPv4 class A /8 and class B /16 subnets" {
  let priv10 = @eval.parse_ip_matcher("10.0.0.0/8").unwrap()
  assert_true(priv10.matches_ip("10.255.255.254"))
  assert_false(priv10.matches_ip("11.0.0.1"))

  let priv172 = @eval.parse_ip_matcher("172.16.0.0/12").unwrap()
  assert_true(priv172.matches_ip("172.16.0.1"))
  assert_true(priv172.matches_ip("172.31.255.255"))
  assert_false(priv172.matches_ip("172.32.0.1"))
}

///|
test "ip matcher line scanner handles multiple IPs and ignores invalid dotted numbers" {
  let m = @eval.parse_ip_matcher("10.20.30.0/24").unwrap()
  assert_true(m.matches_line("fwd=8.8.8.8,10.20.30.99; ok"))
  assert_false(m.matches_line("version=10.20.30.40.50 invalid=999.20.30.1"))
  assert_true(m.matches_line("ip=10.20.30.5."))
  assert_true(m.matches_line("host=10.20.30.5:"))
}

///|
test "ip matcher rejects malformed CIDR slashes and bad hex groups" {
  assert_true(@eval.parse_ip_matcher("10.0.0.1/24/16") is Err(_))
  assert_true(@eval.parse_ip_matcher("10.0.0.1/abc") is Err(_))
  assert_true(@eval.parse_ip_matcher("2001:zzzz::1") is Err(_))
  assert_true(@eval.parse_ip_matcher("1.2.3") is Err(_))
  assert_true(@eval.parse_ip_matcher("1.2.3.4.5") is Err(_))
  assert_true(@eval.parse_ip_matcher("10.0.0.1-10.0.0.2-10.0.0.3") is Err(_))
}
