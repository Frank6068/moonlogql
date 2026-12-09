///|
fn make_base_ts() -> Int64 {
  1_700_000_000_000_000_000L
}

///|
fn approx_eq(a : Double, b : Double, eps~ : Double = 1.0e-9) -> Bool {
  let d = a - b
  let abs_d = if d < 0.0 { -d } else { d }
  abs_d <= eps
}

///|
fn get_streams(out : @eval.EvalOutput) -> Array[@eval.StreamResult] raise {
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Streams(s) => s
    _ => fail("expected Streams result")
  }
}

///|
fn get_vector(out : @eval.EvalOutput) -> Array[@eval.MetricSample] raise {
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Vector(v) => v
    _ => fail("expected Vector result")
  }
}

///|
fn get_matrix(out : @eval.EvalOutput) -> Array[@eval.MatrixSeries] raise {
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Matrix(m) => m
    _ => fail("expected Matrix result")
  }
}

///|
fn get_scalar(out : @eval.EvalOutput) -> Double raise {
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Scalar(v, _) => v
    _ => fail("expected Scalar result")
  }
}

///|
test "lex_compare_string uses lexicographical not shortlex order" {
  // Shortlex would put "b" < "aa"; lexicographical puts "aa" < "b"
  assert_true(@eval.lex_compare_string("aa", "b") < 0)
  assert_true(@eval.lex_compare_string("b", "aa") > 0)
  assert_eq(@eval.lex_compare_string("env", "env"), 0)
  assert_true(@eval.lex_compare_string("app", "apple") < 0)
}

///|
test "canonical_labels sorts lexicographically and omits empty values" {
  let m : Map[String, String] = { "z": "1", "aa": "2", "b": "3", "empty": "" }
  assert_eq(@eval.canonical_labels(m), [("aa", "2"), ("b", "3"), ("z", "1")])
}

///|
test "utf8_byte_len counts ASCII and multibyte characters accurately" {
  assert_eq(@eval.utf8_byte_len("hello"), 5)
  assert_eq(@eval.utf8_byte_len("日志"), 6)
  assert_eq(@eval.utf8_byte_len("ok!日志"), 9)
}

///|
test "format_metric_value handles ints floats NaN and Inf" {
  assert_eq(@eval.format_metric_value(42.0), "42")
  assert_eq(@eval.format_metric_value(3.5), "3.5")
  assert_eq(@eval.format_metric_value(0.0 / 0.0), "NaN")
  assert_eq(@eval.format_metric_value(1.0 / 0.0), "+Inf")
  assert_eq(@eval.format_metric_value(-1.0 / 0.0), "-Inf")
}

///|
test "engine add_stream merges identical label sets chronologically" {
  let eng = @eval.Engine::new()
  eng.add_entry({ "env": "prod", "app": "api" }, 300L, "third")
  eng.add_entry({ "app": "api", "env": "prod" }, 100L, "first")
  eng.add_entry({ "env": "prod", "app": "api" }, 200L, "second")
  assert_eq(eng.stream_count(), 1)
  assert_eq(eng.entry_count(), 3)
  let ss = get_streams(eng.query("{app=\"api\"}"))
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries.map(fn(e) { e.line }), ["first", "second", "third"])
}

///|
test "stream selector eq neq regex and not-regex full anchoring" {
  let eng = @eval.Engine::new()
  eng.add_entry({ "env": "prod", "svc": "api" }, 10L, "a")
  eng.add_entry({ "env": "production", "svc": "api-v2" }, 20L, "b")
  eng.add_entry({ "env": "staging", "svc": "web" }, 30L, "c")

  // `=~ "prod"` must anchor full string and NOT match "production"
  assert_eq(get_streams(eng.query("{env=~\"prod\"}")).length(), 1)
  assert_eq(get_streams(eng.query("{env=~\"prod.*\"}")).length(), 2)
  assert_eq(get_streams(eng.query("{env!=\"staging\"}")).length(), 2)
  assert_eq(get_streams(eng.query("{svc!~\"api.*\"}")).length(), 1)
  assert_eq(get_streams(eng.query("{}")).length(), 3)
}

///|
test "line filters contains not-contains regex and not-regex" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "web" }, [
    { ts_ns: 1L, line: "ERROR payment timeout code=504", },
    { ts_ns: 2L, line: "ERROR healthz probe failed code=503", },
    { ts_ns: 3L, line: "INFO request ok code=200", },
    { ts_ns: 4L, line: "error payment declined code=502", },
  ])
  let s1 = get_streams(
    eng.query(
      "{app=\"web\"} |~ \"(?i)error\" != \"healthz\" |~ \"code=50[0-9]\"",
    ),
  )
  assert_eq(s1[0].entries.length(), 2)
  assert_eq(s1[0].entries[0].ts_ns, 1L)
  assert_eq(s1[0].entries[1].ts_ns, 4L)

  let s2 = get_streams(eng.query("{app=\"web\"} |= \"payment\" !~ \"504\""))
  assert_eq(s2[0].entries.length(), 1)
  assert_eq(s2[0].entries[0].ts_ns, 4L)
}

///|
test "json parser flattens nested objects and marks invalid JSON with __error__" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "api" }, [
    {
      ts_ns: 1L,
      line: "{\"status\":500,\"user\":{\"role\":\"admin\"},\"ok\":false,\"tags\":[\"a\"]}",
    },
    { ts_ns: 2L, line: "not valid json", },
  ])
  let ok_res = get_streams(
    eng.query("{app=\"api\"} | json | __error__=\"\" | user_role==\"admin\""),
  )
  assert_eq(ok_res.length(), 1)
  assert_eq(ok_res[0].entries[0].ts_ns, 1L)

  let err_res = get_streams(
    eng.query("{app=\"api\"} | json | __error__==\"JSONParserErr\""),
  )
  assert_eq(err_res.length(), 1)
  assert_eq(err_res[0].entries[0].ts_ns, 2L)
}

///|
test "json parser explicit path projection with nested keys and array indices" {
  let eng = @eval.Engine::new()
  eng.add_entry(
    { "app": "api" },
    1L,
    "{\"user\":{\"role\":\"sre\"},\"items\":[{\"sku\":\"A1\"},{\"sku\":\"B2\"}],\"extra\":\"ignored\"}",
  )
  let ss = get_streams(
    eng.query(
      "{app=\"api\"} | json role=\"user.role\", second_sku=\"items[1].sku\"",
    ),
  )
  assert_eq(ss[0].labels, [
    ("app", "api"),
    ("role", "sre"),
    ("second_sku", "B2"),
  ])
}

///|
test "logfmt parser handles quoted escapes bare flags projection and errors" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "auth" }, [
    {
      ts_ns: 1L,
      line: "level=error msg=\"token \\\"expired\\\"\" debug code=401",
    },
    { ts_ns: 2L, line: "msg=\"unterminated quote", },
  ])
  let ok_res = get_streams(
    eng.query("{app=\"auth\"} | logfmt | debug==\"true\" and code == 401"),
  )
  assert_eq(ok_res.length(), 1)
  assert_true(ok_res[0].labels.contains(("msg", "token \"expired\"")))

  let proj = get_streams(
    eng.query("{app=\"auth\"} | logfmt code | __error__=\"\""),
  )
  assert_eq(proj[0].labels, [("app", "auth"), ("code", "401")])

  let err_res = get_streams(
    eng.query("{app=\"auth\"} | logfmt | __error__==\"LogfmtParserErr\""),
  )
  assert_eq(err_res.length(), 1)
  assert_eq(err_res[0].entries[0].ts_ns, 2L)
}

///|
test "pattern parser extracts nginx access log fields and ignores non-matching lines" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "job": "nginx" }, [
    {
      ts_ns: 1L,
      line: "10.0.1.5 - alice [09/Dec/2026:12:00:00 +0000] \"POST /pay HTTP/1.1\" 502 1842",
    },
    { ts_ns: 2L, line: "nginx worker reloaded cleanly", },
  ])
  let ss = get_streams(
    eng.query(
      "{job=\"nginx\"} | pattern `<ip> - <user> [<_>] \"<method> <path> <_>\" <status> <bytes>` | status >= 500",
    ),
  )
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].labels, [
    ("bytes", "1842"),
    ("ip", "10.0.1.5"),
    ("job", "nginx"),
    ("method", "POST"),
    ("path", "/pay"),
    ("status", "502"),
    ("user", "alice"),
  ])
}

///|
test "regexp parser extracts Go RE2 named groups" {
  let eng = @eval.Engine::new()
  eng.add_entry(
    { "app": "router" },
    1L,
    "svc=checkout-v2 latency=145ms status=503",
  )
  let ss = get_streams(
    eng.query(
      "{app=\"router\"} | regexp `svc=(?P<svc>[a-z0-9-]+)\\s+latency=(?P<lat>\\d+ms)\\s+status=(?P<st>\\d+)` | lat > 100ms",
    ),
  )
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].labels, [
    ("app", "router"),
    ("lat", "145ms"),
    ("st", "503"),
    ("svc", "checkout-v2"),
  ])
}

///|
test "label_format rename and template plus drop and keep" {
  let eng = @eval.Engine::new()
  eng.add_entry(
    { "env": "prod", "pod": "api-1", "node": "n1" },
    1L,
    "{\"level\":\"warn\",\"msg\":\"slow\"}",
  )
  let ss = get_streams(
    eng.query(
      "{env=\"prod\"} | json | label_format sev=level, tag=\"{{.env}}/{{.sev | upper}}\" | drop node, msg | keep env, sev, tag",
    ),
  )
  assert_eq(ss[0].labels, [
    ("env", "prod"),
    ("sev", "warn"),
    ("tag", "prod/WARN"),
  ])
}

///|
test "line_format supports labels __line__ upper lower trim" {
  let eng = @eval.Engine::new()
  eng.add_entry(
    { "svc": "api" },
    1L,
    "{\"lvl\":\"Error\",\"txt\":\"  boom  \"}",
  )
  let ss = get_streams(
    eng.query(
      "{svc=\"api\"} | json | line_format \"[{{.lvl | lower}}] {{.txt | trim}} :: {{.svc | upper}}\"",
    ),
  )
  assert_eq(ss[0].entries[0].line, "[error] boom :: API")
}

///|
test "decolorize strips ANSI escape codes before parsing" {
  let eng = @eval.Engine::new()
  eng.add_entry(
    { "app": "cli" },
    1L,
    "\u{1b}[1;31mlevel=error\u{1b}[0m \u{1b}[33mcode=500\u{1b}[0m",
  )
  let ss = get_streams(
    eng.query("{app=\"cli\"} | decolorize | logfmt | code == 500"),
  )
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries[0].line, "level=error code=500")
  assert_true(ss[0].labels.contains(("level", "error")))
}

///|
test "label filter supports duration byte size numeric and regex comparisons" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "gw" }, [
    { ts_ns: 1L, line: "lat=80ms size=512B path=/ok", },
    { ts_ns: 2L, line: "lat=350ms size=2KiB path=/api/v1/pay", },
    { ts_ns: 3L, line: "lat=1.2s size=4096 path=/api/v2/refund", },
  ])
  let ss = get_streams(
    eng.query(
      "{app=\"gw\"} | logfmt | lat >= 300ms and size >= 1KiB and path =~ \"/api/v[12]/.*\"",
    ),
  )
  assert_eq(ss.length(), 2)
}

///|
test "count_over_time rate bytes_over_time bytes_rate and window boundaries" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  // Boundary test: entry at t0 (exact start of (t0, t0+60s]) is excluded; entries at t0+10s..t0+60s included
  eng.add_stream({ "app": "a" }, [
    { ts_ns: t0, line: "old", },
    { ts_ns: t0 + 10L * sec, line: "12345", }, // 5 bytes
    { ts_ns: t0 + 30L * sec, line: "1234567890", }, // 10 bytes
    { ts_ns: t0 + 60L * sec, line: "12345", }, // 5 bytes
  ])
  let eval_ts = t0 + 60L * sec

  let cnt = get_vector(
    eng.query("count_over_time({app=\"a\"} [1m])", at_ns=eval_ts),
  )
  assert_eq(cnt[0].value, 3.0)

  let rt = get_vector(eng.query("rate({app=\"a\"} [1m])", at_ns=eval_ts))
  assert_true(approx_eq(rt[0].value, 3.0 / 60.0))

  let bot = get_vector(
    eng.query("bytes_over_time({app=\"a\"} [1m])", at_ns=eval_ts),
  )
  assert_eq(bot[0].value, 20.0)

  let br = get_vector(eng.query("bytes_rate({app=\"a\"} [1m])", at_ns=eval_ts))
  assert_true(approx_eq(br[0].value, 20.0 / 60.0))
}

///|
test "range aggregation offset shifts time window backward" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "e1", },
    { ts_ns: t0 + 20L * sec, line: "e2", },
    { ts_ns: t0 + 80L * sec, line: "e3", },
  ])
  // At t0 + 120s: [1m] covers (60s, 120s] => 1 entry; [1m] offset 1m covers (0s, 60s] => 2 entries
  let eval_ts = t0 + 120L * sec
  let now_v = get_vector(
    eng.query("count_over_time({app=\"a\"} [1m])", at_ns=eval_ts),
  )
  assert_eq(now_v[0].value, 1.0)
  let off_v = get_vector(
    eng.query("count_over_time({app=\"a\"} [1m] offset 1m)", at_ns=eval_ts),
  )
  assert_eq(off_v[0].value, 2.0)
}

///|
test "unwrapped sum avg min max and quantile_over_time" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "svc": "pay" }, [
    { ts_ns: t0 + 10L * sec, line: "{\"lat\":10}", },
    { ts_ns: t0 + 20L * sec, line: "{\"lat\":20}", },
    { ts_ns: t0 + 30L * sec, line: "{\"lat\":30}", },
    { ts_ns: t0 + 40L * sec, line: "{\"lat\":40}", },
    { ts_ns: t0 + 50L * sec, line: "{\"lat\":100}", },
  ])
  let eval_ts = t0 + 60L * sec
  assert_eq(
    get_vector(
      eng.query(
        "sum_over_time({svc=\"pay\"} | json lat | unwrap lat [1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    200.0,
  )
  assert_eq(
    get_vector(
      eng.query(
        "avg_over_time({svc=\"pay\"} | json lat | unwrap lat [1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    40.0,
  )
  assert_eq(
    get_vector(
      eng.query(
        "min_over_time({svc=\"pay\"} | json lat | unwrap lat [1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    10.0,
  )
  assert_eq(
    get_vector(
      eng.query(
        "max_over_time({svc=\"pay\"} | json lat | unwrap lat [1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    100.0,
  )
  // Sorted [10, 20, 30, 40, 100]: p0=10, p50=30, p75=40, p95=40 + 0.8*60 = 88, p100=100
  assert_eq(
    get_vector(
      eng.query(
        "quantile_over_time(0.0, {svc=\"pay\"} | json lat | unwrap lat [1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    10.0,
  )
  assert_eq(
    get_vector(
      eng.query(
        "quantile_over_time(0.5, {svc=\"pay\"} | json lat | unwrap lat [1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    30.0,
  )
  assert_true(
    approx_eq(
      get_vector(
        eng.query(
          "quantile_over_time(0.95, {svc=\"pay\"} | json lat | unwrap lat [1m])",
          at_ns=eval_ts,
        ),
      )[0].value,
      88.0,
    ),
  )
  assert_eq(
    get_vector(
      eng.query(
        "quantile_over_time(1.0, {svc=\"pay\"} | json lat | unwrap lat [1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    100.0,
  )
}

///|
test "unwrap duration_seconds bytes and unwrap_err filtering" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "svc": "cdn" }, [
    { ts_ns: t0 + 10L * sec, line: "dur=500ms sz=2KiB", },
    { ts_ns: t0 + 20L * sec, line: "dur=1.5s sz=4KiB", },
    { ts_ns: t0 + 30L * sec, line: "dur=invalid sz=bad", },
  ])
  let eval_ts = t0 + 60L * sec
  let dur_avg = get_vector(
    eng.query(
      "avg_over_time({svc=\"cdn\"} | logfmt dur | unwrap duration_seconds(dur) | __error__=\"\" [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(dur_avg.length(), 1)
  assert_true(approx_eq(dur_avg[0].value, 1.0))
  // Unwrapped label `dur` must be dropped from resulting metric labels
  assert_eq(dur_avg[0].labels, [("svc", "cdn")])

  let bytes_sum = get_vector(
    eng.query(
      "sum_over_time({svc=\"cdn\"} | logfmt sz | unwrap bytes(sz) | __error__=\"\" [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(bytes_sum[0].value, 6144.0)
}

///|
test "absent_over_time returns 1 with eq labels when empty and empty when present" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_entry({ "env": "prod", "svc": "api" }, t0 + 10L * sec, "alive")
  let eval_ts = t0 + 60L * sec

  let present = get_vector(
    eng.query(
      "absent_over_time({env=\"prod\", svc=\"api\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(present.length(), 0)

  let absent = get_vector(
    eng.query(
      "absent_over_time({env=\"prod\", svc=\"worker\", host=~\"h.*\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(absent.length(), 1)
  assert_eq(absent[0].value, 1.0)
  assert_eq(absent[0].labels, [("env", "prod"), ("svc", "worker")])
}

///|
test "vector aggregations sum avg count min max stdvar stddev with by and without" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  // Region us: pod-a=2, pod-b=4; Region eu: pod-c=6
  eng.add_stream({ "region": "us", "pod": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "x", },
    { ts_ns: t0 + 20L * sec, line: "x", },
  ])
  eng.add_stream({ "region": "us", "pod": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "x", },
    { ts_ns: t0 + 20L * sec, line: "x", },
    { ts_ns: t0 + 30L * sec, line: "x", },
    { ts_ns: t0 + 40L * sec, line: "x", },
  ])
  eng.add_stream({ "region": "eu", "pod": "c" }, [
    { ts_ns: t0 + 10L * sec, line: "x", },
    { ts_ns: t0 + 20L * sec, line: "x", },
    { ts_ns: t0 + 30L * sec, line: "x", },
    { ts_ns: t0 + 40L * sec, line: "x", },
    { ts_ns: t0 + 50L * sec, line: "x", },
    { ts_ns: t0 + 55L * sec, line: "x", },
  ])
  let eval_ts = t0 + 60L * sec

  let s_by = get_vector(
    eng.query("sum by (region) (count_over_time({} [1m]))", at_ns=eval_ts),
  )
  assert_eq(s_by.length(), 2)
  assert_eq(s_by[0].labels, [("region", "eu")])
  assert_eq(s_by[0].value, 6.0)
  assert_eq(s_by[1].labels, [("region", "us")])
  assert_eq(s_by[1].value, 6.0)

  let a_without = get_vector(
    eng.query("avg(count_over_time({} [1m])) without (pod)", at_ns=eval_ts),
  )
  assert_eq(a_without[0].value, 6.0)
  assert_eq(a_without[1].value, 3.0)

  assert_eq(
    get_vector(eng.query("count(count_over_time({} [1m]))", at_ns=eval_ts))[0].value,
    3.0,
  )
  assert_eq(
    get_vector(eng.query("min(count_over_time({} [1m]))", at_ns=eval_ts))[0].value,
    2.0,
  )
  assert_eq(
    get_vector(eng.query("max(count_over_time({} [1m]))", at_ns=eval_ts))[0].value,
    6.0,
  )
  // Values [2, 4, 6]: mean=4, variance = (4 + 0 + 4)/3 = 8/3
  assert_true(
    approx_eq(
      get_vector(eng.query("stdvar(count_over_time({} [1m]))", at_ns=eval_ts))[0].value,
      8.0 / 3.0,
    ),
  )
  assert_true(
    approx_eq(
      get_vector(eng.query("stddev(count_over_time({} [1m]))", at_ns=eval_ts))[0].value,
      (8.0 / 3.0).sqrt(),
    ),
  )
}

///|
test "topk and bottomk preserve labels and sort correctly" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_entry({ "svc": "a" }, t0 + 10L * sec, "1")
  eng.add_stream({ "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
  ])
  eng.add_stream({ "svc": "c" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  let eval_ts = t0 + 60L * sec

  let top2 = get_vector(
    eng.query("topk(2, count_over_time({} [1m]))", at_ns=eval_ts),
  )
  assert_eq(top2.length(), 2)
  assert_eq(top2[0].labels, [("svc", "b")])
  assert_eq(top2[0].value, 3.0)
  assert_eq(top2[1].labels, [("svc", "c")])
  assert_eq(top2[1].value, 2.0)

  let bot1 = get_vector(
    eng.query("bottomk(1, count_over_time({} [1m]))", at_ns=eval_ts),
  )
  assert_eq(bot1.length(), 1)
  assert_eq(bot1[0].labels, [("svc", "a")])
  assert_eq(bot1[0].value, 1.0)
}

///|
test "metric arithmetic unary power comparisons and bool modifier" {
  let eng = @eval.Engine::new()
  assert_eq(get_scalar(eng.query("1 + 2 * 3 ^ 2")), 19.0)
  assert_eq(get_scalar(eng.query("10 % 3")), 1.0)
  assert_eq(get_scalar(eng.query("-(4 + 6)")), -10.0)
  assert_eq(get_scalar(eng.query("5 > 3")), 1.0)
  assert_eq(get_scalar(eng.query("5 < 3")), 0.0)

  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  eng.add_entry({ "svc": "a" }, t0 + 10L * sec, "1")
  eng.add_stream({ "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
  ])
  let eval_ts = t0 + 60L * sec

  // Filter without bool keeps matching samples with original value
  let filt = get_vector(
    eng.query("count_over_time({} [1m]) > 2", at_ns=eval_ts),
  )
  assert_eq(filt.length(), 1)
  assert_eq(filt[0].labels, [("svc", "b")])
  assert_eq(filt[0].value, 3.0)

  // Comparison with bool returns 0/1 for every sample
  let bvec = get_vector(
    eng.query("count_over_time({} [1m]) >= bool 2", at_ns=eval_ts),
  )
  assert_eq(bvec.length(), 2)
  assert_eq(bvec[0].value, 0.0)
  assert_eq(bvec[1].value, 1.0)

  // Scalar on left side
  let sleft = get_vector(
    eng.query("10 - count_over_time({} [1m])", at_ns=eval_ts),
  )
  assert_eq(sleft[0].value, 9.0)
  assert_eq(sleft[1].value, 7.0)
}

///|
test "vector-vector label matching and empty-label broadcast error ratio" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "svc": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "ERR", },
    { ts_ns: t0 + 20L * sec, line: "OK", },
  ])
  eng.add_stream({ "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "ERR", },
    { ts_ns: t0 + 20L * sec, line: "ERR", },
    { ts_ns: t0 + 30L * sec, line: "ERR", },
    { ts_ns: t0 + 40L * sec, line: "OK", },
  ])
  let eval_ts = t0 + 60L * sec

  // Per-service error ratio (matched by `svc` label)
  let per_svc = get_vector(
    eng.query(
      "sum by (svc) (count_over_time({} |= \"ERR\" [1m])) / sum by (svc) (count_over_time({} [1m]))",
      at_ns=eval_ts,
    ),
  )
  assert_eq(per_svc.length(), 2)
  assert_eq(per_svc[0].value, 0.5) // svc=a: 1/2
  assert_eq(per_svc[1].value, 0.75) // svc=b: 3/4

  // Share of global traffic (broadcasting `{}` total across `by (svc)`)
  let share = get_vector(
    eng.query(
      "sum by (svc) (count_over_time({} [1m])) / sum(count_over_time({} [1m]))",
      at_ns=eval_ts,
    ),
  )
  assert_eq(share.length(), 2)
  assert_true(approx_eq(share[0].value, 2.0 / 6.0))
  assert_true(approx_eq(share[1].value, 4.0 / 6.0))
}

///|
test "query_range produces Matrix over stepped timestamps and Streams for log queries" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "e1", },
    { ts_ns: t0 + 35L * sec, line: "e2", },
    { ts_ns: t0 + 55L * sec, line: "e3", },
  ])

  let mat = get_matrix(
    eng.query_range(
      "count_over_time({app=\"api\"} [30s])",
      t0 + 30L * sec,
      t0 + 60L * sec,
      30L * sec,
    ),
  )
  assert_eq(mat.length(), 1)
  // At t0+30s: (0s, 30s] => 1; At t0+60s: (30s, 60s] => 2
  assert_eq(mat[0].values, [(t0 + 30L * sec, 1.0), (t0 + 60L * sec, 2.0)])

  let log_range = get_streams(
    eng.query_range("{app=\"api\"}", t0 + 20L * sec, t0 + 60L * sec, 10L * sec),
  )
  assert_eq(log_range[0].entries.length(), 2)

  // Invalid step / end < start
  assert_false(
    eng
    .query_range("count_over_time({app=\"api\"} [30s])", t0, t0 + sec, 0L)
    .is_ok(),
  )
  assert_false(
    eng
    .query_range("count_over_time({app=\"api\"} [30s])", t0 + sec, t0, sec)
    .is_ok(),
  )
}

///|
test "load_loki_json supports both push and query formats and rejects malformed JSON" {
  let eng = @eval.Engine::new()
  let push_json =
    #|{"streams":[{"stream":{"env":"prod","app":"a"},"values":[["1700000001000000000","hello"]]}]}
  assert_eq(eng.load_loki_json(push_json), Ok(1))

  let query_json =
    #|{"status":"success","data":{"resultType":"streams","result":[{"stream":{"env":"prod","app":"b"},"values":[["1700000002000000000","world"]]}]}}
  assert_eq(eng.load_loki_json(query_json), Ok(1))
  assert_eq(eng.entry_count(), 2)

  assert_true(eng.load_loki_json("{not json") is Err(_))
  assert_true(eng.load_loki_json("{\"unknown\":[]}") is Err(_))
}

///|
test "to_loki_json serializes Streams Vector Matrix and Scalar" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_entry({ "app": "x" }, t0 + 10L * sec, "hi \"loki\"")

  let s_json = eng.query("{app=\"x\"}").result.unwrap().to_loki_json()
  assert_true(s_json.contains("\"resultType\":\"streams\""))
  assert_true(s_json.contains("hi \\\"loki\\\""))

  let v_json = eng.query(
      "count_over_time({app=\"x\"} [1m])",
      at_ns=t0 + 60L * sec,
    ).result
    .unwrap()
    .to_loki_json()
  assert_true(v_json.contains("\"resultType\":\"vector\""))

  let m_json = eng.query_range(
      "count_over_time({app=\"x\"} [1m])",
      t0 + 60L * sec,
      t0 + 60L * sec,
      30L * sec,
    ).result
    .unwrap()
    .to_loki_json()
  assert_true(m_json.contains("\"resultType\":\"matrix\""))

  let sc_json = eng.query("42", at_ns=t0).result.unwrap().to_loki_json()
  assert_eq(
    sc_json, "{\"status\":\"success\",\"data\":{\"resultType\":\"scalar\",\"result\":[1700000000,\"42\"]}}",
  )
}

///|
test "static validator catches semantic errors with validator phase" {
  let eng = @eval.Engine::new()
  let bad_queries = [
    "{app=~\"[unclosed\"}", "{app=\"a\"} |~ \"(bad\"", "{app=\"a\"} | regexp \"(?P<x>[bad\"",
    "{app=\"a\"} | json | msg =~ \"(unclosed\"", "{app=\"a\"} | json | unwrap x",
    "sum_over_time({app=\"a\"} [5m])", "bytes_over_time({app=\"a\"} | unwrap x [5m])",
    "quantile_over_time(1.5, {app=\"a\"} | unwrap x [5m])", "topk(0, count_over_time({app=\"a\"} [5m]))",
    "count_over_time({app=\"a\"} [0s])",
  ]
  for q in bad_queries {
    let out = eng.query(q)
    assert_false(out.is_ok())
    assert_true(out.diagnostics[0].phase == "validator")
  }
}

///|
test "format_pretty covers Streams Vector Matrix Scalar and empty states" {
  let eng = @eval.Engine::new()
  assert_eq(
    eng.query("{app=\"none\"}").result.unwrap().format_pretty(),
    "(no matching log entries)",
  )
  assert_eq(
    eng.query("count_over_time({app=\"none\"} [5m])").result
    .unwrap()
    .format_pretty(),
    "(empty vector)",
  )
  assert_eq(
    eng.query_range("count_over_time({app=\"none\"} [5m])", 0L, 10L, 10L).result
    .unwrap()
    .format_pretty(),
    "(empty matrix)",
  )
  assert_true(
    eng.query("7", at_ns=0L).result.unwrap().format_pretty().contains("=> 7"),
  )
}

///|
test "json parser handles key sanitization for hyphenated and dotted keys" {
  let eng = @eval.Engine::new()
  eng.add_entry(
    { "app": "api" },
    1L,
    "{\"http-status\":201,\"meta\":{\"trace.id\":\"abc-1\"}}",
  )
  let ss = get_streams(
    eng.query(
      "{app=\"api\"} | json | http_status == 201 and meta_trace_id == \"abc-1\"",
    ),
  )
  assert_eq(ss.length(), 1)
}

///|
test "json parser rejects non-object JSON arrays and scalars with JSONParserErr" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "api" }, [
    { ts_ns: 1L, line: "[1, 2, 3]", },
    { ts_ns: 2L, line: "\"just a string\"", },
  ])
  let ss = get_streams(
    eng.query("{app=\"api\"} | json | __error__ == \"JSONParserErr\""),
  )
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries.length(), 2)
}

///|
test "logfmt parser handles empty value key and escapes" {
  let eng = @eval.Engine::new()
  eng.add_entry({ "app": "svc" }, 1L, "a= b=\"x\\ny\\tz\" flag")
  let ss = get_streams(eng.query("{app=\"svc\"} | logfmt | flag == \"true\""))
  assert_eq(ss.length(), 1)
  // Empty-valued label `a` is canonicalized away per Loki semantics
  assert_false(ss[0].labels.contains(("a", "")))
  assert_true(ss[0].labels.contains(("b", "x\ny\tz")))
}

///|
test "logfmt parser flags leading equals as LogfmtParserErr" {
  let eng = @eval.Engine::new()
  eng.add_entry({ "app": "svc" }, 1L, "=orphan_val")
  let ss = get_streams(
    eng.query("{app=\"svc\"} | logfmt | __error__ == \"LogfmtParserErr\""),
  )
  assert_eq(ss.length(), 1)
}

///|
test "pattern parser handles leading literal trailing capture and unicode" {
  let eng = @eval.Engine::new()
  eng.add_entry(
    { "app": "cn" },
    1L,
    "PREFIX [user=张三] msg=连接超时重试",
  )
  let ss = get_streams(
    eng.query(
      "{app=\"cn\"} | pattern \"PREFIX [user=<user>] msg=<msg>\" | user == \"张三\"",
    ),
  )
  assert_eq(ss.length(), 1)
  assert_true(ss[0].labels.contains(("msg", "连接超时重试")))
}

///|
test "pattern parser safely ignores invalid adjacent captures" {
  let eng = @eval.Engine::new()
  eng.add_entry({ "app": "x" }, 1L, "abcdef")
  let ss = get_streams(eng.query("{app=\"x\"} | pattern \"<a><b>\""))
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].labels, [("app", "x")])
}

///|
test "label_format handles self-rename and missing source gracefully" {
  let eng = @eval.Engine::new()
  eng.add_entry({ "env": "prod" }, 1L, "hi")
  let ss = get_streams(
    eng.query("{env=\"prod\"} | label_format env=env, dst=missing_label"),
  )
  assert_eq(ss[0].labels, [("env", "prod")])
}

///|
test "line_format supports __line__ and preserves unknown braces" {
  let eng = @eval.Engine::new()
  eng.add_entry({ "env": "prod" }, 1L, "raw message")
  let ss = get_streams(
    eng.query(
      "{env=\"prod\"} | line_format \"{{.env}}: {{.__line__}} {{unclosed\"",
    ),
  )
  assert_eq(ss[0].entries[0].line, "prod: raw message {{unclosed")
}

///|
test "label filter supports string ordering operators and non-numeric graceful false" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "x" }, [
    { ts_ns: 1L, line: "ver=v1 num=abc", },
    { ts_ns: 2L, line: "ver=v2 num=10", },
    { ts_ns: 3L, line: "ver=v3 num=20", },
  ])
  let s1 = get_streams(
    eng.query("{app=\"x\"} | logfmt | ver >= \"v2\" and ver < \"v3\""),
  )
  assert_eq(s1.length(), 1)
  assert_eq(s1[0].entries[0].ts_ns, 2L)

  // Non-numeric "abc" does not crash and evaluates false for numeric comparisons
  let s2 = get_streams(eng.query("{app=\"x\"} | logfmt | num >= 10"))
  assert_eq(s2.length(), 2)
}

///|
test "label filter supports or disjunction and negation regex" {
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "x" }, [
    { ts_ns: 1L, line: "code=200 path=/health", },
    { ts_ns: 2L, line: "code=429 path=/api/pay", },
    { ts_ns: 3L, line: "code=503 path=/api/pay", },
    { ts_ns: 4L, line: "code=500 path=/health", },
  ])
  let ss = get_streams(
    eng.query(
      "{app=\"x\"} | logfmt | (code == 429 or code >= 500) and path !~ \"/health.*\"",
    ),
  )
  assert_eq(ss.length(), 2)
}

///|
test "unwrap duration alias matches duration_seconds and skips unparseable entries" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "svc": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "d=250ms", },
    { ts_ns: t0 + 20L * sec, line: "d=750ms", },
    { ts_ns: t0 + 30L * sec, line: "no_d=1", },
  ])
  let v = get_vector(
    eng.query(
      "sum_over_time({svc=\"api\"} | logfmt d | unwrap duration(d) | __error__=\"\" [1m])",
      at_ns=t0 + 60L * sec,
    ),
  )
  assert_eq(v.length(), 1)
  assert_true(approx_eq(v[0].value, 1.0))
}

///|
test "vector aggregation topk grouped by region selects top per group" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_entry({ "region": "us", "svc": "a" }, t0 + 10L * sec, "1")
  eng.add_stream({ "region": "us", "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  eng.add_entry({ "region": "eu", "svc": "c" }, t0 + 10L * sec, "1")
  eng.add_stream({ "region": "eu", "svc": "d" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
  ])
  let top = get_vector(
    eng.query(
      "topk by (region) (1, count_over_time({} [1m]))",
      at_ns=t0 + 60L * sec,
    ),
  )
  assert_eq(top.length(), 2)
  assert_eq(top[0].labels, [("region", "eu"), ("svc", "d")])
  assert_eq(top[0].value, 3.0)
  assert_eq(top[1].labels, [("region", "us"), ("svc", "b")])
  assert_eq(top[1].value, 2.0)
}

///|
test "unary negation on vector negates every sample" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_entry({ "svc": "a" }, t0 + 10L * sec, "1")
  let v = get_vector(
    eng.query("-count_over_time({svc=\"a\"} [1m])", at_ns=t0 + 60L * sec),
  )
  assert_eq(v[0].value, -1.0)
}

///|
test "scalar on left of vector comparison filters and supports bool" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_entry({ "svc": "a" }, t0 + 10L * sec, "1")
  eng.add_stream({ "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
  ])
  let eval_ts = t0 + 60L * sec
  let filt = get_vector(
    eng.query("2 < count_over_time({} [1m])", at_ns=eval_ts),
  )
  assert_eq(filt.length(), 1)
  assert_eq(filt[0].labels, [("svc", "b")])
  assert_eq(filt[0].value, 3.0)

  let bvec = get_vector(
    eng.query("2 < bool count_over_time({} [1m])", at_ns=eval_ts),
  )
  assert_eq(bvec[0].value, 0.0)
  assert_eq(bvec[1].value, 1.0)
}

///|
test "vector-vector comparison with and without bool" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "svc": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "ERR", },
    { ts_ns: t0 + 20L * sec, line: "ERR", },
  ])
  eng.add_stream({ "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "ERR", },
    { ts_ns: t0 + 20L * sec, line: "OK", },
  ])
  let eval_ts = t0 + 60L * sec
  // Only svc=a has ERR count == total count
  let eq_filt = get_vector(
    eng.query(
      "count_over_time({} |= \"ERR\" [1m]) == count_over_time({} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(eq_filt.length(), 1)
  assert_eq(eq_filt[0].labels, [("svc", "a")])

  let eq_bool = get_vector(
    eng.query(
      "count_over_time({} |= \"ERR\" [1m]) == bool count_over_time({} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(eq_bool.length(), 2)
  assert_eq(eq_bool[0].value, 1.0)
  assert_eq(eq_bool[1].value, 0.0)
}

///|
test "query_range over scalar expression produces singleton matrix series" {
  let eng = @eval.Engine::new()
  let mat = get_matrix(eng.query_range("2 + 3", 10L, 30L, 10L))
  assert_eq(mat.length(), 1)
  assert_eq(mat[0].labels, [])
  assert_eq(mat[0].values, [(10L, 5.0), (20L, 5.0), (30L, 5.0)])
}

///|
test "engine query defaults metric eval_ts to max loaded entry timestamp" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_stream({ "app": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "a", },
    { ts_ns: t0 + 20L * sec, line: "b", },
  ])
  // Without explicit `at_ns`, metric evaluates at t0+20s
  let v = get_vector(eng.query("count_over_time({app=\"api\"} [30s])"))
  assert_eq(v.length(), 1)
  assert_eq(v[0].ts_ns, t0 + 20L * sec)
  assert_eq(v[0].value, 2.0)
}

///|
test "bytes_over_time counts UTF-8 bytes for non-ASCII logs" {
  let t0 = make_base_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @eval.Engine::new()
  eng.add_entry({ "app": "i18n" }, t0 + 10L * sec, "错误:500") // 6 + 4 = 10 UTF-8 bytes
  let v = get_vector(
    eng.query("bytes_over_time({app=\"i18n\"} [1m])", at_ns=t0 + 60L * sec),
  )
  assert_eq(v[0].value, 10.0)
}
