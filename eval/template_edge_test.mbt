///|
test "template edge: whitespace trimming {{- and -}} with nested blocks" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([("a", "ok"), ("b", "")])
  assert_eq(
    @eval.render_template_full("pre   {{- .a -}}   post", "", ts, ts, lbls),
    "preokpost",
  )
  assert_eq(
    @eval.render_template_full(
      "  {{- if .b }}yes{{ else }}no{{ end -}}  ", "", ts, ts, lbls,
    ),
    "no",
  )
}

///|
test "template edge: printf specifiers %s %d %f %.2f %x %v %%" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([("name", "api"), ("code", "255"), ("lat", "1.2345")])
  assert_eq(
    @eval.render_template_full(
      "{{ printf \"%s=%d/%.2f/0x%x/0X%X/%%\" .name (int .code) (float .lat) (int .code) (int .code) }}",
      "", ts, ts, lbls,
    ),
    "api=255/1.23/0xff/0XFF/%",
  )
}

///|
test "template edge: math division/modulo by zero and arity fallbacks" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls : Map[String, String] = Map([])
  assert_eq(
    @eval.render_template_full(
      "{{div 10 0}}|{{mod 10 0}}|{{sub 5}}|{{div 5}}|{{mod 5}}|{{subf 5.0}}|{{divf 5.0}}|{{round 2.6}}|{{round}}|{{floor}}|{{ceil}}|{{max}}|{{min}}",
      "", ts, ts, lbls,
    ),
    "0|0|0|0|0|0|0|3|0|0|0|0|0",
  )
}

///|
test "template edge: boolean and/or/not short-circuit and mixed comparisons" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([("a", "hi"), ("b", "")])
  assert_eq(
    @eval.render_template_full(
      "{{not}}|{{not .a}}|{{not .b}}|{{and .a \"x\"}}|{{and .b \"x\"}}|{{or .b .a}}|{{or .b \"\"}}",
      "", ts, ts, lbls,
    ),
    "true|false|true|x||hi|",
  )
  assert_eq(
    @eval.render_template_full(
      "{{eq 1 2 1}}|{{eq 1 1.0}}|{{eq 1.0 1}}|{{eq \"a\" \"b\"}}|{{lt (unixToTime 10) (unixToTime 20)}}|{{lt \"a\" \"b\"}}",
      "", ts, ts, lbls,
    ),
    "true|true|true|false|true|true",
  )
}

///|
test "template edge: date months, weekdays, pre-1970 negative timestamps, and timezone offsets" {
  let lbls : Map[String, String] = Map([])
  // Test all 12 months + all 7 weekdays + pre-1970 UTC civil conversion + Z07:00
  let jan : Int64 = 0L // 1970-01-01 Thu
  let feb : Int64 = 31L * 86400L * 1_000_000_000L // 1970-02-01 Sun
  let mar : Int64 = 59L * 86400L * 1_000_000_000L // 1970-03-01 Sun
  let apr : Int64 = 90L * 86400L * 1_000_000_000L // 1970-04-01 Wed
  let may : Int64 = 120L * 86400L * 1_000_000_000L // 1970-05-01 Fri
  let jun : Int64 = 151L * 86400L * 1_000_000_000L // 1970-06-01 Mon
  let jul : Int64 = 181L * 86400L * 1_000_000_000L // 1970-07-01 Wed
  let aug : Int64 = 212L * 86400L * 1_000_000_000L // 1970-08-01 Sat
  let sep : Int64 = 243L * 86400L * 1_000_000_000L // 1970-09-01 Tue
  let oct : Int64 = 273L * 86400L * 1_000_000_000L // 1970-10-01 Thu
  let dec : Int64 = 334L * 86400L * 1_000_000_000L // 1970-12-01 Tue
  let pre1970 : Int64 = -100L * 1_000_000_000L // 1969-12-31T23:58:20Z

  assert_eq(
    @eval.render_template_full(
      "{{date \"Mon Jan Z07:00\" __timestamp__}}", "", jan, jan, lbls,
    ),
    "Thu Jan Z",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Mon Jan\" __timestamp__}}", "", feb, feb, lbls,
    ),
    "Sun Feb",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Jan\" __timestamp__}}", "", mar, mar, lbls,
    ),
    "Mar",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Mon Jan\" __timestamp__}}", "", apr, apr, lbls,
    ),
    "Wed Apr",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Mon Jan\" __timestamp__}}", "", may, may, lbls,
    ),
    "Fri May",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Mon Jan\" __timestamp__}}", "", jun, jun, lbls,
    ),
    "Mon Jun",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Jan\" __timestamp__}}", "", jul, jul, lbls,
    ),
    "Jul",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Mon Jan\" __timestamp__}}", "", aug, aug, lbls,
    ),
    "Sat Aug",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Mon Jan\" __timestamp__}}", "", sep, sep, lbls,
    ),
    "Tue Sep",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Jan\" __timestamp__}}", "", oct, oct, lbls,
    ),
    "Oct",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"Jan\" __timestamp__}}", "", dec, dec, lbls,
    ),
    "Dec",
  )
  assert_eq(
    @eval.render_template_full(
      "{{date \"2006-01-02T15:04:05Z\" __timestamp__}}", "", pre1970, pre1970, lbls,
    ),
    "1969-12-31T23:58:20Z",
  )
}

///|
test "template edge: with nested json object path traversal and fallback" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([
    ("payload", "{\"user\":{\"name\":\"alice\",\"roles\":[\"admin\",\"sre\"]}}"),
    ("env", "prod"),
  ])
  assert_eq(
    @eval.render_template_full(
      "{{with (fromJson .payload)}}{{.user.name}}:{{index .user.roles 1}}:{{.env}}:{{.user.missing}}{{end}}",
      "", ts, ts, lbls,
    ),
    "alice:sre:prod:",
  )
}

///|
test "template edge: regexReplaceAll, invalid regex fallback, toJson/fromJson edge types" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([("raw", "k1=10 k2=20")])
  assert_eq(
    @eval.render_template_full(
      "{{regexReplaceAll \"(\\\\d+)\" .raw \"[$1]\"}}|{{regexReplaceAll \"[bad\" .raw \"x\"}}|{{regexReplaceAllLiteral \"[bad\" .raw \"x\"}}|{{regexMatch \"[bad\" .raw}}|{{toJson}}|{{fromJson \"not-json\"}}",
      "", ts, ts, lbls,
    ),
    "k[1]=[10] k[2]=[20]|k1=10 k2=20|k1=10 k2=20|false|null|",
  )
  assert_eq(
    @eval.render_template_full(
      "{{toJson (unixToTime 1700000000)}}|{{toJson true}}|{{toJson false}}|{{len (fromJson \"[1,2,3]\")}}|{{len \"abcd\"}}|{{len}}|{{index (fromJson \"[10,20]\") 9}}",
      "", ts, ts, lbls,
    ),
    "\"2023-11-14T22:13:20Z\"|true|false|3|4|0|",
  )
}

///|
test "template edge: arity-short fallbacks and string helpers on edge inputs" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([("s", "hello")])
  assert_eq(
    @eval.render_template_full(
      "{{trimPrefix \"no_\" .s}}|{{trimSuffix \"_no\" .s}}|{{alignLeft 2 .s}}|{{alignRight 2 .s}}|{{replace \"x\"}}|{{substr 0}}|{{trunc 2}}|{{repeat 2}}|{{join \",\" .s}}|{{default \"only\"}}|{{default}}|{{coalesce \"\" \"\"}}|{{toString .s}}|{{duration \"bad\"}}|{{bytes \"123\"}}",
      "", ts, ts, lbls,
    ),
    "hello|hello|hello|hello|x|0|2||hello|only|||hello|0|123",
  )
  assert_eq(
    @eval.render_template_full(
      "{{unixEpoch}}|{{unixEpochMillis}}|{{unixEpochNanos}}|{{unixToTime}}|{{date \"2006\"}}|{{toDate \"2006\"}}|{{toDateInZone \"2006\"}}|{{now | unixEpoch}}",
      "", ts, ts, lbls,
    ),
    "0|0|0|1970-01-01T00:00:00Z||1970-01-01T00:00:00Z|1970-01-01T00:00:00Z|1700000000",
  )
}

///|
test "template edge: base64 padding lengths and invalid url escape handling" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls : Map[String, String] = Map([])
  // Lengths mod 3 == 0, 1, 2 for base64 encode/decode round-trip
  assert_eq(
    @eval.render_template_full(
      "{{b64dec (b64enc \"a\")}}|{{b64dec (b64enc \"ab\")}}|{{b64dec (b64enc \"abc\")}}|{{b64dec (b64enc \"abcd\")}}|{{urldecode \"a+b%20%2F%ZZ\"}}",
      "", ts, ts, lbls,
    ),
    "a|ab|abc|abcd|a b /%ZZ",
  )
}

///|
test "template edge: __line__ and dot access plus variable scoping" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([("svc", "edge")])
  assert_eq(
    @eval.render_template_full(
      "{{$v := (.__line__ | upper)}}[{{.svc}}] {{$v}} / {{__line__}}", "err=500",
      ts, ts, lbls,
    ),
    "[edge] ERR=500 / err=500",
  )
}
