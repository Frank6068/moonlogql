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

///|
test "expand_match supports positional numbered braced and escaped dollar" {
  let re = @re2.compile_re2_full("([a-z]+)-(\\d+)").unwrap()
  assert_eq(re.expand_match("api-42", "${1}_v$2_$$"), Some("api_v42_$"))
  assert_eq(re.expand_match("no-match", "$1"), None)
}

///|
test "expand_match supports named capture references" {
  let re = @re2.compile_re2_full("(?P<env>prod|dev)-(?P<svc>[a-z]+)").unwrap()
  assert_eq(re.expand_match("prod-billing", "$svc/$env"), Some("billing/prod"))
}

///|
test "replace_all expands capture groups across all matches" {
  let re = @re2.compile_re2("a(x*)b").unwrap()
  assert_eq(re.replace_all("-ab-axxb-", "${1}W"), "-W-xxW-")
}

///|
test "replace_all_literal does not interpret dollar variables" {
  let re = @re2.compile_re2("a(x*)b").unwrap()
  assert_eq(re.replace_all_literal("-ab-axxb-", "$1"), "-$1-$1-")
}

///|
test "translate_re2 handles non-capturing groups and escaped backslash" {
  let tr = @re2.translate_re2("(?:foo|bar)\\\\d+")
  assert_eq(tr.pattern, "(?:foo|bar)\\\\d+")
  assert_eq(tr.group_names, [])
}

///|
test "compile_re2 matches unicode log text with named capture" {
  let re = @re2.compile_re2("用户=(?P<name>[^\\s]+)").unwrap()
  assert_eq(
    re.extract_named("事件 用户=张三 完成"),
    Some([("name", "张三")]),
  )
}

///|
test "compile_re2_full matches alternation with quantifiers" {
  let re = @re2.compile_re2_full("v[0-9]+\\.[0-9]+").unwrap()
  assert_true(re.is_match("v1.0"))
  assert_true(re.is_match("v12.34"))
  assert_false(re.is_match("prefix-v1.0"))
  assert_false(re.is_match("v1.0-rc1"))
}

///|
test "expand_match handles missing optional group gracefully" {
  let re = @re2.compile_re2_full("([a-z]+)(?:-(\\d+))?").unwrap()
  assert_eq(re.expand_match("svc", "$1:$2"), Some("svc:"))
  assert_eq(re.expand_match("svc-9", "$1:$2"), Some("svc:9"))
}

///|
test "expand_match handles group 0 whole match" {
  let re = @re2.compile_re2_full("[a-z]+").unwrap()
  assert_eq(re.expand_match("api", "prefix_$0"), Some("prefix_api"))
}

///|
test "replace_all leaves non-matching string unchanged" {
  let re = @re2.compile_re2("\\d+").unwrap()
  assert_eq(re.replace_all("no digits here", "X"), "no digits here")
  assert_eq(re.replace_all("a1b22c333", "[$0]"), "a[1]b[22]c[333]")
}

///|
test "replace_all_literal handles consecutive matches" {
  let re = @re2.compile_re2("ab").unwrap()
  assert_eq(re.replace_all_literal("ababab", "$0"), "$0$0$0")
}

///|
test "compile_re2 case-insensitive alternation with digits" {
  let re = @re2.compile_re2("(?i)(warn|error)_\\d+").unwrap()
  assert_true(re.is_match("WARN_42"))
  assert_true(re.is_match("Error_500"))
  assert_false(re.is_match("INFO_200"))
}

///|
test "compile_re2 shorthand \\D \\W \\S negated classes" {
  let re = @re2.compile_re2("\\D+\\S+").unwrap()
  assert_true(re.is_match("abc!"))
  assert_false(re.is_match("12345"))
}

///|
test "compile_re2 negated bracket with trailing hyphen" {
  let re = @re2.compile_re2("[^a-z-]+").unwrap()
  assert_true(re.is_match("123"))
  assert_false(re.is_match("abc-def"))
}

///|
test "translate_re2 preserves non-shorthand escape inside bracket class" {
  let tr = @re2.translate_re2("[\\.\\-]+")
  assert_eq(tr.pattern, "[\\.\\-]+")
  let re = @re2.compile_re2("[\\.\\-]+").unwrap()
  assert_true(re.is_match(".-."))
}

///|
test "extract_named omits unmatched optional named group" {
  let re = @re2.compile_re2("(?P<a>foo)(?:-(?P<b>bar))?").unwrap()
  assert_eq(re.extract_named("foo"), Some([("a", "foo")]))
  assert_eq(re.extract_named("foo-bar"), Some([("a", "foo"), ("b", "bar")]))
}

///|
test "expand_match supports braced named group and handles missing/empty keys" {
  let re = @re2.compile_re2_full("(?P<svc>[a-z]+)(?:-(?P<env>[a-z]+))?").unwrap()
  assert_eq(
    re.expand_match("api-prod", "${svc}:${env}:${99}:${}:${missing}:$missing"),
    Some("api:prod::::"),
  )
  assert_eq(re.expand_match("api", "${svc}:${env}"), Some("api:"))
}
