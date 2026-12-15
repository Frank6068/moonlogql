///|
test "facade version and parse" {
  assert_eq(@moonlogql.version(), "0.1.0")
  assert_true(@moonlogql.parse("{env=\"prod\"} | json | status >= 500").is_ok())
  assert_false(@moonlogql.parse("{env=\"prod\"").is_ok())
}

///|
test "facade validate detects syntax regex and unwrap errors" {
  assert_true(
    @moonlogql.validate("sum by (svc) (rate({env=\"prod\"} [5m]))").is_empty(),
  )
  assert_false(@moonlogql.validate("{env=~\"[bad\"}").is_empty())
  assert_false(
    @moonlogql.validate("avg_over_time({env=\"prod\"} [5m])").is_empty(),
  )
  assert_false(
    @moonlogql.validate(
      "quantile_over_time(1.5, {env=\"prod\"} | unwrap x [5m])",
    ).is_empty(),
  )
  assert_false(
    @moonlogql.validate("{env=\"prod\"} | json | unwrap x").is_empty(),
  )
}

///|
test "facade end-to-end log pipeline and metric query" {
  let eng = @moonlogql.new_engine()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  let sec : Int64 = 1_000_000_000L
  eng.add_stream({ "env": "prod", "svc": "orders" }, [
    { ts_ns: t0 + 10L * sec, line: "{\"status\":200,\"ms\":20}", },
    { ts_ns: t0 + 20L * sec, line: "{\"status\":500,\"ms\":180}", },
    { ts_ns: t0 + 30L * sec, line: "{\"status\":503,\"ms\":220}", },
  ])
  let log_out = eng.query(
    "{env=\"prod\", svc=\"orders\"} | json | status >= 500 | line_format \"err={{.status}} ms={{.ms}}\"",
  )
  assert_true(log_out.is_ok())
  match log_out.result.unwrap() {
    Streams(ss) => {
      assert_eq(ss.length(), 2)
      assert_eq(ss[0].entries[0].line, "err=500 ms=180")
      assert_eq(ss[1].entries[0].line, "err=503 ms=220")
    }
    _ => fail("expected Streams")
  }

  let metric_out = eng.query(
    "avg_over_time({env=\"prod\", svc=\"orders\"} | json ms | unwrap ms [1m])",
    at_ns=t0 + 60L * sec,
  )
  assert_true(metric_out.is_ok())
  match metric_out.result.unwrap() {
    Vector(vs) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 140.0)
    }
    _ => fail("expected Vector")
  }
}

///|
test "facade loki json round-trip ingest and export" {
  let payload =
    #|{"streams":[{"stream":{"env":"prod","app":"billing"},"values":[["1700000010000000000","{\"code\":500}"],["1700000020000000000","{\"code\":200}"]]}]}
  let eng = @moonlogql.new_engine()
  let count = eng.load_loki_json(payload).unwrap()
  assert_eq(count, 2)
  let out = eng.query(
    "count_over_time({env=\"prod\", app=\"billing\"} |= \"500\" [1m])",
    at_ns=1_700_000_060_000_000_000L,
  )
  let json_out = out.result.unwrap().to_loki_json()
  assert_eq(
    json_out, "{\"status\":\"success\",\"data\":{\"resultType\":\"vector\",\"result\":[{\"metric\":{\"app\":\"billing\",\"env\":\"prod\"},\"value\":[1700000060,\"1\"]}]}}",
  )
}

///|
test "facade format_labels deterministic output" {
  assert_eq(
    @moonlogql.format_labels([("app", "api"), ("env", "prod")]),
    "{app=\"api\", env=\"prod\"}",
  )
}

///|
test "facade query_range matrix for rolling 5m error rate" {
  let eng = @moonlogql.new_engine()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  let sec : Int64 = 1_000_000_000L
  eng.add_stream({ "env": "prod", "svc": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "ERROR a", },
    { ts_ns: t0 + 70L * sec, line: "ERROR b", },
    { ts_ns: t0 + 80L * sec, line: "ERROR c", },
  ])
  let out = eng.query_range(
    "sum by (svc) (count_over_time({env=\"prod\"} |= \"ERROR\" [1m]))",
    t0 + 60L * sec,
    t0 + 120L * sec,
    60L * sec,
  )
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Matrix(ms) => {
      assert_eq(ms.length(), 1)
      assert_eq(ms[0].labels, [("svc", "api")])
      assert_eq(ms[0].values, [(t0 + 60L * sec, 1.0), (t0 + 120L * sec, 2.0)])
    }
    _ => fail("expected Matrix")
  }
}

///|
test "facade end-to-end nginx pattern to bytes_over_time and topk" {
  let eng = @moonlogql.new_engine()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  let sec : Int64 = 1_000_000_000L
  eng.add_stream({ "job": "nginx" }, [
    {
      ts_ns: t0 + 10L * sec,
      line: "1.1.1.1 - - [t] \"GET /a HTTP/1.1\" 200 100",
    },
    {
      ts_ns: t0 + 20L * sec,
      line: "1.1.1.2 - - [t] \"GET /b HTTP/1.1\" 500 200",
    },
    {
      ts_ns: t0 + 30L * sec,
      line: "1.1.1.3 - - [t] \"GET /b HTTP/1.1\" 502 300",
    },
  ])
  let out = eng.query(
    "topk(1, sum by (path) (count_over_time({job=\"nginx\"} | pattern `<ip> - <_> [<_>] \"<method> <path> <_>\" <status> <bytes>` [1m])))",
    at_ns=t0 + 60L * sec,
  )
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Vector(vs) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].labels, [("path", "/b")])
      assert_eq(vs[0].value, 2.0)
    }
    _ => fail("expected Vector")
  }
}

///|
test "facade full SRE pipeline decolorize logfmt drop unwrap quantile" {
  let eng = @moonlogql.new_engine()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  let sec : Int64 = 1_000_000_000L
  eng.add_stream({ "env": "prod", "svc": "db" }, [
    {
      ts_ns: t0 + 10L * sec,
      line: "\u{1b}[32mlevel=info\u{1b}[0m q=select ms=10",
    },
    {
      ts_ns: t0 + 20L * sec,
      line: "\u{1b}[33mlevel=warn\u{1b}[0m q=update ms=50",
    },
    {
      ts_ns: t0 + 30L * sec,
      line: "\u{1b}[31mlevel=error\u{1b}[0m q=insert ms=90",
    },
  ])
  let out = eng.query(
    "quantile_over_time(0.5, {env=\"prod\", svc=\"db\"} | decolorize | logfmt ms | unwrap ms [1m])",
    at_ns=t0 + 60L * sec,
  )
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Vector(vs) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 50.0)
    }
    _ => fail("expected Vector")
  }
}

///|
test "facade validate reports syntax error and prepare compiles reusable plan" {
  assert_false(@moonlogql.validate("{env=\"prod\"").is_empty())
  let eng = @moonlogql.new_engine()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  eng.add_entry({ "app": "checkout" }, t0 + 1_000_000_000L, "status=500")
  let pq = @moonlogql.prepare(
    "count_over_time({app=\"checkout\"} |= \"500\" [1m])",
  ).unwrap()
  assert_true(pq.is_metric())
  let out = eng.exec(pq, at_ns=t0 + 10_000_000_000L)
  match out.result.unwrap() {
    Vector(vs) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 1.0)
    }
    _ => fail("expected Vector")
  }
}
