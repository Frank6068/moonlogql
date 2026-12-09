///|
test "translate_re2 converts Go named capture groups" {
  let tr = @re2.translate_re2("status=(?P<status>\\d+) user=(?P<user>\\w+)")
  assert_eq(
    tr.pattern,
    "status=(?<status>[[:digit:]]+) user=(?<user>[[:word:]]+)",
  )
  assert_eq(tr.group_names, ["status", "user"])
}

///|
test "translate_re2 supports native named capture groups" {
  let tr = @re2.translate_re2("(?<method>GET|POST)")
  assert_eq(tr.pattern, "(?<method>GET|POST)")
  assert_eq(tr.group_names, ["method"])
}

///|
test "translate_re2 converts shorthand classes outside brackets" {
  let tr = @re2.translate_re2("\\d\\D\\w\\W\\s\\S")
  assert_eq(
    tr.pattern,
    "[[:digit:]][^[:digit:]][[:word:]][^[:word:]][[:space:]][^[:space:]]",
  )
}

///|
test "translate_re2 converts shorthand classes inside brackets" {
  let tr = @re2.translate_re2("[\\d\\w\\s]+")
  assert_eq(tr.pattern, "[[:digit:][:word:][:space:]]+")
}

///|
test "translate_re2 wraps leading case-insensitive flag" {
  let tr = @re2.translate_re2("(?i)error|warn")
  assert_eq(tr.pattern, "(?i:error|warn)")
}

///|
test "translate_re2 escapes leading and trailing hyphens inside brackets" {
  let tr1 = @re2.translate_re2("[a-z-]+")
  assert_eq(tr1.pattern, "[a-z\\-]+")
  let tr2 = @re2.translate_re2("[-a-z]+")
  assert_eq(tr2.pattern, "[\\-a-z]+")
  let tr3 = @re2.translate_re2("[^-a-z]+")
  assert_eq(tr3.pattern, "[^\\-a-z]+")
}

///|
test "compile_re2 substring match works" {
  let re = @re2.compile_re2("err(or)?=\\d+").unwrap()
  assert_true(re.is_match("level=warn error=502 upstream"))
  assert_true(re.is_match("err=404"))
  assert_false(re.is_match("level=info status=200"))
}

///|
test "compile_re2_full anchors full string match" {
  let re = @re2.compile_re2_full("prod|staging").unwrap()
  assert_true(re.is_match("prod"))
  assert_true(re.is_match("staging"))
  assert_false(re.is_match("production"))
  assert_false(re.is_match("my-prod"))
}

///|
test "compile_re2 case-insensitive matching" {
  let re = @re2.compile_re2("(?i)timeout").unwrap()
  assert_true(re.is_match("Upstream TIMEOUT reached"))
  assert_true(re.is_match("connection timeout"))
  assert_false(re.is_match("connection ok"))
}

///|
test "compile_re2 extract_named captures multiple fields" {
  let re = @re2.compile_re2(
    "ip=(?P<ip>[\\d.]+)\\s+method=(?P<method>[A-Z]+)\\s+code=(?P<code>\\d{3})",
  ).unwrap()
  let extracted = re
    .extract_named("ts=1 ip=10.0.1.5 method=POST code=503 ok")
    .unwrap()
  assert_eq(extracted, [("ip", "10.0.1.5"), ("method", "POST"), ("code", "503")])
}

///|
test "compile_re2 extract_named returns None on non-match" {
  let re = @re2.compile_re2("user=(?P<user>\\w+)").unwrap()
  assert_true(re.extract_named("no user field here") is None)
}

///|
test "compile_re2 handles hyphenated identifiers inside character class" {
  let re = @re2.compile_re2("svc=(?P<svc>[a-z0-9-]+)").unwrap()
  let extracted = re.extract_named("svc=order-api-v2 ok").unwrap()
  assert_eq(extracted, [("svc", "order-api-v2")])
}

///|
test "compile_re2 rejects invalid unclosed group" {
  let res = @re2.compile_re2("(unclosed")
  assert_true(res is Err(_))
}

///|
test "compile_re2_full rejects invalid unclosed bracket" {
  let res = @re2.compile_re2_full("[a-z")
  assert_true(res is Err(_))
}

///|
test "compile_re2 handles escaped literal dot and slash" {
  let re = @re2.compile_re2("path=(?P<path>/api/v1\\.0/[\\w-]+)").unwrap()
  let extracted = re.extract_named("path=/api/v1.0/orders-list").unwrap()
  assert_eq(extracted, [("path", "/api/v1.0/orders-list")])
  assert_true(re.extract_named("path=/api/v1X0/orders") is None)
}

///|
test "compile_re2_full matches empty string with empty pattern" {
  let re = @re2.compile_re2_full("").unwrap()
  assert_true(re.is_match(""))
  assert_false(re.is_match("x"))
}
