///|
fn render_t(
  tmpl : String,
  labels : Map[String, String],
  line~ : String = "raw line",
  ts_ns~ : Int64 = 1_700_000_000_000_000_000L,
  eval_ts~ : Int64 = 1_700_000_300_000_000_000L,
) -> String {
  @eval.render_template_full(tmpl, line, ts_ns, eval_ts, labels)
}

///|
test "template basic labels __line__ and whitespace trim" {
  let lbls : Map[String, String] = { "svc": "api", "status": "502" }
  assert_eq(render_t("  {{- .svc -}} : {{- .status -}}  ", lbls), "api:502")
  assert_eq(render_t("line={{ __line__ }}", lbls, line="boom"), "line=boom")
}

///|
test "template if else-if else control flow with boolean and comparison ops" {
  let tmpl = "{{ if eq .code \"500\" }}CRIT{{ else if ge (int .code) 400 }}WARN{{ else }}OK{{ end }}"
  assert_eq(render_t(tmpl, { "code": "500" }), "CRIT")
  assert_eq(render_t(tmpl, { "code": "404" }), "WARN")
  assert_eq(render_t(tmpl, { "code": "200" }), "OK")
}

///|
test "template contains hasPrefix hasSuffix and or not regexMatch" {
  let t1 = "{{ if and (contains \"Timeout\" .err) (hasPrefix \"Err\" .err) }}T{{ else }}F{{ end }}"
  assert_eq(render_t(t1, { "err": "ErrTimeout" }), "T")
  assert_eq(render_t(t1, { "err": "OtherTimeout" }), "F")

  let t2 = "{{ if or (hasSuffix \".json\" .file) (regexMatch \"^log-\\d+$\" .file) }}Y{{ else }}N{{ end }}"
  assert_eq(render_t(t2, { "file": "a.json" }), "Y")
  assert_eq(render_t(t2, { "file": "log-42" }), "Y")
  assert_eq(render_t(t2, { "file": "notes.txt" }), "N")
  assert_eq(render_t("{{ if not .missing }}absent{{ end }}", Map([])), "absent")
}

///|
test "template with block rebinds dot and supports else branch" {
  assert_eq(
    render_t("{{ with .user }}u={{ . }}{{ else }}anon{{ end }}", {
      "user": "alice",
    }),
    "u=alice",
  )
  assert_eq(
    render_t("{{ with .user }}u={{ . }}{{ else }}anon{{ end }}", Map([])),
    "anon",
  )
}

///|
test "template local variables and nested pipelines" {
  let tmpl = "{{ $p := .path | replace \" \" \"_\" | trunc 5 | upper }}[{{ $p }}]"
  assert_eq(render_t(tmpl, { "path": "my api path" }), "[MY_AP]")
}

///|
test "template string functions upper lower title trim trimAll trimPrefix trimSuffix" {
  assert_eq(render_t("{{ .s | toupper }}", { "s": "ab" }), "AB")
  assert_eq(render_t("{{ .s | tolower }}", { "s": "AB" }), "ab")
  assert_eq(render_t("{{ .s | title }}", { "s": "hello world" }), "Hello World")
  assert_eq(render_t("{{ .s | trimSpace }}", { "s": "  hi  " }), "hi")
  assert_eq(render_t("{{ .s | trimAll \"/\" }}", { "s": "///api///" }), "api")
  assert_eq(
    render_t("{{ .s | trimPrefix \"/v1\" }}", { "s": "/v1/pay" }),
    "/pay",
  )
  assert_eq(
    render_t("{{ .s | trimSuffix \".log\" }}", { "s": "app.log" }),
    "app",
  )
}

///|
test "template substr trunc positive and negative repeat indent alignLeft alignRight" {
  assert_eq(render_t("{{ substr 1 4 .s }}", { "s": "abcdef" }), "bcd")
  assert_eq(render_t("{{ .s | trunc 3 }}", { "s": "abcdef" }), "abc")
  assert_eq(render_t("{{ .s | trunc -2 }}", { "s": "abcdef" }), "ef")
  assert_eq(render_t("{{ repeat 3 \"ab\" }}", Map([])), "ababab")
  assert_eq(render_t("{{ indent 2 \"a\\nb\" }}", Map([])), "  a\n  b")
  assert_eq(render_t("{{ nindent 2 \"hi\" }}", Map([])), "\n  hi")
  assert_eq(render_t("[{{ alignLeft 5 \"hi\" }}]", Map([])), "[hi   ]")
  assert_eq(render_t("[{{ alignRight 5 \"hi\" }}]", Map([])), "[   hi]")
}

///|
test "template splitList join cat quote squote len" {
  assert_eq(
    render_t("{{ .s | splitList \",\" | join \"-\" }}", { "s": "a,b,c" }),
    "a-b-c",
  )
  assert_eq(
    render_t("{{ cat .a .b }}", { "a": "hello", "b": "loki" }),
    "hello loki",
  )
  assert_eq(
    render_t("{{ quote .a }} {{ squote .a }}", { "a": "hi" }),
    "\"hi\" 'hi'",
  )
  assert_eq(render_t("{{ len .a }}", { "a": "moonbit" }), "7")
}

///|
test "template printf formatting with strings ints padded ints and fixed floats" {
  assert_eq(
    render_t(
      "{{ printf \"%s:%04d %.2f%% %q %%\" .svc (int .code) (float .pct) .tag }}",
      { "svc": "api", "code": "52", "pct": "99.956", "tag": "v1" },
    ),
    "api:0052 99.96% \"v1\" %",
  )
}

///|
test "template regexReplaceAll and regexReplaceAllLiteral" {
  assert_eq(
    render_t(
      "{{ regexReplaceAll \"a(x*)b\" \"-ab-axxb-\" \"${1}W\" }}",
      Map([]),
    ),
    "-W-xxW-",
  )
  assert_eq(
    render_t(
      "{{ regexReplaceAllLiteral \"a(x*)b\" \"-ab-axxb-\" \"$1\" }}",
      Map([]),
    ),
    "-$1-$1-",
  )
}

///|
test "template base64 and url encode decode round-trip including UTF-8" {
  assert_eq(
    render_t("{{ \"hello loki\" | b64enc }}", Map([])),
    "aGVsbG8gbG9raQ==",
  )
  assert_eq(
    render_t("{{ \"aGVsbG8gbG9raQ==\" | b64dec }}", Map([])),
    "hello loki",
  )
  assert_eq(render_t("{{ \"日志\" | b64enc | b64dec }}", Map([])), "日志")
  assert_eq(render_t("{{ \"a b/c\" | urlencode }}", Map([])), "a%20b%2Fc")
  assert_eq(render_t("{{ \"a%20b%2Fc\" | urldecode }}", Map([])), "a b/c")
}

///|
test "template fromJson toJson index and with dot navigation" {
  let body = "{\"user\":{\"name\":\"alice\"},\"tags\":[\"sre\",\"prod\"]}"
  let tmpl = "{{ $j := fromJson .body }}{{ index $j \"user\" \"name\" }}:{{ index $j \"tags\" 1 }}"
  assert_eq(render_t(tmpl, { "body": body }), "alice:prod")

  let tmpl2 = "{{ with (fromJson .body) }}{{ .user.name }}{{ end }}"
  assert_eq(render_t(tmpl2, { "body": body }), "alice")
  assert_eq(
    render_t("{{ toJson (fromJson .body) }}", { "body": "{\"b\":1,\"a\":2}" }),
    "{\"a\":2,\"b\":1}",
  )
}

///|
test "template default coalesce numeric conversions bytes duration and math" {
  assert_eq(render_t("{{ .missing | default \"n/a\" }}", Map([])), "n/a")
  assert_eq(
    render_t("{{ .present | default \"n/a\" }}", { "present": "ok" }),
    "ok",
  )
  assert_eq(
    render_t("{{ coalesce .a .b \"fallback\" }}", { "b": "hit" }),
    "hit",
  )
  assert_eq(render_t("{{ bytes \"10KiB\" }}", Map([])), "10240")
  assert_eq(render_t("{{ duration_seconds \"250ms\" }}", Map([])), "0.25")
  assert_eq(
    render_t(
      "{{ add 10 20 5 }} {{ sub 10 3 }} {{ mul 4 5 }} {{ div 20 4 }} {{ mod 10 3 }}",
      Map([]),
    ),
    "35 7 20 5 1",
  )
  assert_eq(
    render_t(
      "{{ round 3.14159 2 }} {{ floor 3.9 }} {{ ceil 3.1 }} {{ max 1 9 4 }} {{ min 1 9 4 }}",
      Map([]),
    ),
    "3.14 3 4 9 1",
  )
}

///|
test "template UTC date time functions __timestamp__ date unixEpoch toDate toDateInZone now" {
  // 2023-11-14T22:13:20Z == 1700000000s (Tuesday)
  let ts : Int64 = 1_700_000_000_000_000_000L
  assert_eq(
    render_t(
      "{{ __timestamp__ | date \"2006-01-02 15:04:05 Mon Jan MST\" }}",
      Map([]),
      ts_ns=ts,
    ),
    "2023-11-14 22:13:20 Tue Nov UTC",
  )
  assert_eq(
    render_t("{{ unixEpoch __timestamp__ }}", Map([]), ts_ns=ts),
    "1700000000",
  )
  assert_eq(
    render_t("{{ unixEpochMillis __timestamp__ }}", Map([]), ts_ns=ts),
    "1700000000000",
  )
  assert_eq(
    render_t("{{ unixToTime 0 | date \"2006-01-02\" }}", Map([])),
    "1970-01-01",
  )
  assert_eq(
    render_t(
      "{{ toDate \"2006-01-02 15:04:05\" \"2026-12-11 08:30:00\" | unixEpoch }}",
      Map([]),
    ),
    "1796977800",
  )
  assert_eq(
    render_t(
      "{{ toDateInZone \"2006-01-02 15:04:05\" \"UTC+8\" \"2026-12-11 08:30:00\" | date \"2006-01-02 15:04:05\" }}",
      Map([]),
    ),
    "2026-12-11 00:30:00",
  )
  assert_eq(
    render_t("{{ unixEpoch now }}", Map([]), eval_ts=1_700_000_300_000_000_000L),
    "1700000300",
  )
}

///|
test "template multi-arg eq and ne comparison semantics" {
  assert_eq(
    render_t("{{ if eq .c \"500\" \"502\" \"503\" }}5xx{{ end }}", {
      "c": "502",
    }),
    "5xx",
  )
  assert_eq(
    render_t("{{ if ne .c \"200\" }}non200{{ end }}", { "c": "404" }),
    "non200",
  )
  assert_eq(
    render_t("{{ if ne .c \"200\" }}non200{{ end }}", { "c": "200" }),
    "",
  )
}

///|
test "template lt le gt ge numeric and string comparisons" {
  assert_eq(
    render_t("{{ lt 3 5 }} {{ le 5 5 }} {{ gt 9 2 }} {{ ge 2 2 }}", Map([])),
    "true true true true",
  )
  assert_eq(render_t("{{ lt 5 3 }} {{ gt 2 9 }}", Map([])), "false false")
  assert_eq(
    render_t("{{ lt \"apple\" \"banana\" }} {{ gt \"z\" \"a\" }}", Map([])),
    "true true",
  )
}

///|
test "template float math addf subf mulf divf and safe zero division" {
  assert_eq(
    render_t(
      "{{ addf 1.5 2.5 }} {{ subf 5.5 2.0 }} {{ mulf 2.5 4.0 }} {{ divf 9.0 4.0 }}",
      Map([]),
    ),
    "4 3.5 10 2.25",
  )
  assert_eq(render_t("{{ div 10 0 }} {{ mod 10 0 }}", Map([])), "0 0")
}

///|
test "template printf left align boolean %t and %g formatting" {
  assert_eq(
    render_t(
      "[{{ printf \"%-5s\" \"hi\" }}] {{ printf \"%t %g\" true 2.5 }}",
      Map([]),
    ),
    "[hi   ] true 2.5",
  )
}

///|
test "template unixEpochNanos and leap year 2024-02-29 UTC formatting" {
  // 2024-02-29T12:00:00Z = 1709208000s (Thursday)
  let leap_ns : Int64 = 1_709_208_000_123_456_789L
  assert_eq(
    render_t("{{ unixEpochNanos __timestamp__ }}", Map([]), ts_ns=leap_ns),
    "1709208000123456789",
  )
  assert_eq(
    render_t(
      "{{ __timestamp__ | date \"2006-01-02 15:04:05 Mon 06 Z07:00\" }}",
      Map([]),
      ts_ns=leap_ns,
    ),
    "2024-02-29 12:00:00 Thu 24 Z",
  )
}

///|
test "template date with -07:00 offset layout and toDate RFC3339 offset parsing" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  assert_eq(
    render_t(
      "{{ __timestamp__ | date \"2006-01-02T15:04:05-07:00\" }}",
      Map([]),
      ts_ns=ts,
    ),
    "2023-11-14T22:13:20+00:00",
  )
  // 2026-12-11T08:00:00+08:00 == 2026-12-11T00:00:00Z
  assert_eq(
    render_t(
      "{{ toDate \"2006-01-02T15:04:05Z07:00\" \"2026-12-11T08:00:00+08:00\" | date \"2006-01-02 15:04:05\" }}",
      Map([]),
    ),
    "2026-12-11 00:00:00",
  )
}

///|
test "template pre-1970 negative Unix timestamp formats accurately" {
  // 1969-12-31T23:59:59Z == -1s
  let neg_ns : Int64 = -1_000_000_000L
  assert_eq(
    render_t(
      "{{ __timestamp__ | date \"2006-01-02 15:04:05 Mon\" }}",
      Map([]),
      ts_ns=neg_ns,
    ),
    "1969-12-31 23:59:59 Wed",
  )
}

///|
test "template fromJson handles invalid JSON and out-of-bounds index safely" {
  assert_eq(render_t("{{ fromJson \"bad json\" }}", Map([])), "")
  assert_eq(
    render_t(
      "{{ $a := fromJson \"[10,20]\" }}{{ index $a 0 }}:{{ index $a 9 }}",
      Map([]),
    ),
    "10:",
  )
}

///|
test "template split with multi-character delimiter and join" {
  assert_eq(
    render_t("{{ \"a::b::c\" | split \"::\" | join \"/\" }}", Map([])),
    "a/b/c",
  )
}

///|
test "template substr clamping repeat zero and align overflow" {
  assert_eq(render_t("{{ substr -5 100 \"hi\" }}", Map([])), "hi")
  assert_eq(render_t("{{ substr 5 2 \"abcdef\" }}", Map([])), "")
  assert_eq(render_t("{{ repeat 0 \"x\" }}", Map([])), "")
  assert_eq(
    render_t(
      "{{ alignLeft 2 \"hello\" }}:{{ alignRight 2 \"hello\" }}",
      Map([]),
    ),
    "hello:hello",
  )
}

///|
test "template nested if inside else and multiple variables" {
  let tmpl = "{{ $a := .x | upper }}{{ $b := .y | lower }}{{ if eq $a \"ERR\" }}{{ if eq $b \"db\" }}DB_ERR{{ else }}OTHER_ERR{{ end }}{{ else }}OK{{ end }}"
  assert_eq(render_t(tmpl, { "x": "err", "y": "DB" }), "DB_ERR")
  assert_eq(render_t(tmpl, { "x": "err", "y": "web" }), "OTHER_ERR")
  assert_eq(render_t(tmpl, { "x": "info", "y": "db" }), "OK")
}

///|
test "template duration bytes and toString conversions" {
  assert_eq(render_t("{{ duration \"1m30s\" }}", Map([])), "90")
  assert_eq(render_t("{{ bytes \"2MB\" }}", Map([])), "2000000")
  assert_eq(render_t("{{ toString 42 }}", Map([])), "42")
}

///|
test "template len on list and object from fromJson" {
  assert_eq(render_t("{{ len (fromJson \"[1,2,3,4]\") }}", Map([])), "4")
  assert_eq(
    render_t("{{ len (fromJson \"{\\\"a\\\":1,\\\"b\\\":2}\") }}", Map([])),
    "2",
  )
}

///|
test "template base64 padding lengths 0 1 and 2" {
  assert_eq(
    render_t(
      "{{ \"a\" | b64enc }} {{ \"ab\" | b64enc }} {{ \"abc\" | b64enc }}",
      Map([]),
    ),
    "YQ== YWI= YWJj",
  )
  assert_eq(
    render_t(
      "{{ \"YQ==\" | b64dec }} {{ \"YWI=\" | b64dec }} {{ \"YWJj\" | b64dec }}",
      Map([]),
    ),
    "a ab abc",
  )
}

///|
test "template urlencode and urldecode plus sign and UTF-8" {
  assert_eq(render_t("{{ \"a+b\" | urldecode }}", Map([])), "a b")
  assert_eq(
    render_t("{{ \"日志\" | urlencode | urldecode }}", Map([])),
    "日志",
  )
}

///|
test "template quote escapes embedded quotes and backslashes" {
  assert_eq(render_t("{{ quote .s }}", { "s": "a\"b\\c" }), "\"a\\\"b\\\\c\"")
}

///|
test "template round default digits and negative float printf" {
  assert_eq(render_t("{{ round 4.6 }}", Map([])), "5")
  assert_eq(render_t("{{ printf \"%.1f\" -3.26 }}", Map([])), "-3.3")
}

///|
test "template trimPrefix and trimSuffix leave non-matching string intact" {
  assert_eq(render_t("{{ trimPrefix \"/v2\" \"/v1/x\" }}", Map([])), "/v1/x")
  assert_eq(render_t("{{ trimSuffix \".txt\" \"a.log\" }}", Map([])), "a.log")
}

///|
test "template and/or return actual Go-template operand values" {
  assert_eq(render_t("{{ or \"\" \"second\" \"third\" }}", Map([])), "second")
  assert_eq(render_t("{{ and \"first\" \"second\" }}", Map([])), "second")
  assert_eq(render_t("{{ and \"\" \"second\" }}", Map([])), "")
}

///|
test "template backtick raw string literal inside action" {
  assert_eq(
    render_t("{{ regexReplaceAll `\\d+` .s `#` }}", { "s": "id=123 port=80" }),
    "id=# port=#",
  )
}
