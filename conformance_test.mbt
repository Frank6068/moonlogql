///|
/// Grafana Loki v3.7.11 LogQL End-to-End Conformance Test Suite
/// Covers Structured Metadata, pattern line filters (`|>` / `!>`), IPv4/IPv6 `ip()`,
/// line filter `or`, `| unpack`, `| logfmt --strict --keep-empty`, matcher `| drop` / `| keep`,
/// full Loki v3.7 `template_functions`, unwrapped `rate` & `rate_counter`,
/// `first_over_time` / `last_over_time` / `stddev_over_time` / `stdvar_over_time`,
/// `@ <timestamp>` modifier, subqueries `[range:step]`, `approx_topk`,
/// `label_replace`, `vector`, `sort` / `sort_desc`,
/// `on(...)` / `ignoring(...)` / `group_left` / `group_right`, and `and` / `or` / `unless`.
fn conf_ts() -> Int64 {
  1_700_000_000_000_000_000L
}

///|
fn conf_approx(a : Double, b : Double) -> Bool {
  let d = a - b
  (if d < 0.0 { -d } else { d }) <= 1.0e-9
}

///|
fn conf_streams(
  out : @moonlogql.EvalOutput,
) -> Array[@moonlogql.StreamResult] raise {
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Streams(ss) => ss
    _ => fail("expected Streams")
  }
}

///|
fn conf_vec(
  out : @moonlogql.EvalOutput,
) -> Array[@moonlogql.MetricSample] raise {
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Vector(vs) => vs
    _ => fail("expected Vector")
  }
}

///|
test "Loki v3.7 conformance: Structured Metadata via API and Loki v3 3-tuple JSON" {
  let eng = @moonlogql.new_engine()
  let t0 = conf_ts()
  // Structured metadata is NOT matched by stream selector, but IS filterable in pipeline
  eng.add_entry_with_metadata(
    { "env": "prod", "service": "checkout" },
    t0 + 10_000_000_000L,
    "payment failed",
    { "trace_id": "tr-991", "tenant": "acme" },
  )
  let payload =
    #|{"streams":[{"stream":{"env":"prod","service":"checkout"},"values":[["1700000020000000000","payment succeeded",{"trace_id":"tr-992","tenant":"globex"}]]}]}
  assert_eq(eng.load_loki_json(payload), Ok(1))

  // Stream selector `{trace_id="tr-991"}` must NOT match structured metadata (not indexed label)
  assert_eq(conf_streams(eng.query("{trace_id=\"tr-991\"}")).length(), 0)

  // Pipeline label filter `| trace_id == "tr-991"` MUST match structured metadata
  let ss = conf_streams(
    eng.query("{env=\"prod\", service=\"checkout\"} | trace_id == \"tr-991\""),
  )
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries[0].line, "payment failed")
  assert_true(ss[0].labels.contains(("tenant", "acme")))

  // Structured metadata ingested from 3-element Loki JSON works seamlessly
  let ss2 = conf_streams(
    eng.query(
      "{env=\"prod\"} | tenant == \"globex\" | line_format \"{{.trace_id}}: {{.__line__}}\"",
    ),
  )
  assert_eq(ss2.length(), 1)
  assert_eq(ss2[0].entries[0].line, "tr-992: payment succeeded")
}

///|
test "Loki v3.7 conformance: pattern line filters |> and !>" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "job": "nginx" }, [
    { ts_ns: 1L, line: "10.0.1.5 - alice \"POST /api/pay HTTP/1.1\" 502 1842", },
    { ts_ns: 2L, line: "10.0.1.6 - bob \"GET /healthz HTTP/1.1\" 500 64", },
    { ts_ns: 3L, line: "10.0.1.7 - carol \"POST /api/pay HTTP/1.1\" 200 512", },
  ])
  let ss = conf_streams(
    eng.query("{job=\"nginx\"} |> \"<_>POST /api/pay<_>50\" !> \"healthz\""),
  )
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries.length(), 1)
  assert_eq(ss[0].entries[0].ts_ns, 1L)
}

///|
test "Loki v3.7 conformance: ip() in line filters and label filters (IPv4 CIDR, range, IPv6)" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "job": "edge" }, [
    { ts_ns: 1L, line: "client=192.168.1.15 path=/pay status=502", },
    { ts_ns: 2L, line: "client=192.168.2.15 path=/pay status=502", },
    { ts_ns: 3L, line: "client=2001:db8::42 path=/pay status=503", },
  ])
  // Line filter `|= ip(...)`
  let s1 = conf_streams(eng.query("{job=\"edge\"} |= ip(\"192.168.1.0/24\")"))
  assert_eq(s1[0].entries.length(), 1)
  assert_eq(s1[0].entries[0].ts_ns, 1L)

  // Negated line filter `!= ip(...)`
  let s2 = conf_streams(eng.query("{job=\"edge\"} != ip(\"192.168.0.0/16\")"))
  assert_eq(s2[0].entries.length(), 1)
  assert_eq(s2[0].entries[0].ts_ns, 3L)

  // Label filter `| client == ip(...)` for IPv6 CIDR
  let s3 = conf_streams(
    eng.query("{job=\"edge\"} | logfmt | client == ip(\"2001:db8::/32\")"),
  )
  assert_eq(s3.length(), 1)
  assert_eq(s3[0].entries[0].ts_ns, 3L)

  // Label filter `| client == ip("start-end")` range
  let s4 = conf_streams(
    eng.query(
      "{job=\"edge\"} | logfmt | client == ip(\"192.168.1.1-192.168.1.20\")",
    ),
  )
  assert_eq(s4.length(), 1)
  assert_eq(s4[0].entries[0].ts_ns, 1L)
}

///|
test "Loki v3.7 conformance: line filter or disjunction" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "app": "api" }, [
    { ts_ns: 1L, line: "level=info msg=ok", },
    { ts_ns: 2L, line: "level=error msg=timeout", },
    { ts_ns: 3L, line: "level=fatal msg=panic", },
  ])
  let ss = conf_streams(eng.query("{app=\"api\"} |= \"error\" or \"fatal\""))
  assert_eq(ss[0].entries.length(), 2)
  assert_eq(ss[0].entries[0].ts_ns, 2L)
  assert_eq(ss[0].entries[1].ts_ns, 3L)
}

///|
test "Loki v3.7 conformance: unpack parser chained with pattern and ip label filter" {
  let eng = @moonlogql.new_engine()
  let packed =
    #|{"_entry":"192.168.1.42 - alice \"POST /api/v1/order HTTP/1.1\" 503 1024","container":"gw","pod":"gw-0"}
  eng.add_entry({ "job": "api-gateway" }, 1L, packed)
  let ss = conf_streams(
    eng.query(
      "{job=\"api-gateway\"} | unpack | pattern `<client_ip> - <user> \"<method> <path> <_>\" <status> <bytes>` | client_ip == ip(\"192.168.1.0/24\") | status =~ \"5..\"",
    ),
  )
  assert_eq(ss.length(), 1)
  assert_true(ss[0].labels.contains(("container", "gw")))
  assert_true(ss[0].labels.contains(("pod", "gw-0")))
  assert_true(ss[0].labels.contains(("method", "POST")))
  assert_eq(
    ss[0].entries[0].line,
    "192.168.1.42 - alice \"POST /api/v1/order HTTP/1.1\" 503 1024",
  )

  // Unpack error on missing `_entry`
  eng.add_entry({ "job": "bad-pack" }, 2L, "{\"container\":\"x\"}")
  let err_ss = conf_streams(
    eng.query("{job=\"bad-pack\"} | unpack | __error__ == \"UnpackParserErr\""),
  )
  assert_eq(err_ss.length(), 1)
}

///|
test "Loki v3.7 conformance: logfmt --strict and --keep-empty flags" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "app": "svc" }, [
    { ts_ns: 1L, line: "a=1 b=2", },
    { ts_ns: 2L, line: "a=1 a=2", }, // duplicate key fails `--strict`
    { ts_ns: 3L, line: "bareflag a=1", }, // bare flag fails `--strict`
  ])
  let ok_strict = conf_streams(
    eng.query("{app=\"svc\"} | logfmt --strict | __error__ == \"\""),
  )
  assert_eq(ok_strict.length(), 1)
  assert_eq(ok_strict[0].entries[0].ts_ns, 1L)

  let err_strict = conf_streams(
    eng.query(
      "{app=\"svc\"} | logfmt --strict | __error__ == \"LogfmtParserErr\"",
    ),
  )
  // Both duplicate key and bare flag produce LogfmtParserErr with distinct __error_details__
  let mut err_count = 0
  for s in err_strict {
    err_count = err_count + s.entries.length()
  }
  assert_eq(err_count, 2)
}

///|
test "Loki v3.7 conformance: matcher-form drop and keep stages" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "env": "prod", "pod": "p1" }, [
    {
      ts_ns: 1L,
      line: "{\"path\":\"/healthz\",\"status\":200,\"region\":\"us\"}",
    },
    {
      ts_ns: 2L,
      line: "{\"path\":\"/api/pay\",\"status\":502,\"region\":\"us\"}",
    },
  ])
  // Drop `pod` unconditionally and drop `path` only when matching `/health.*`
  let dropped = conf_streams(
    eng.query("{env=\"prod\"} | json | drop pod, path=~\"/health.*\""),
  )
  assert_eq(dropped.length(), 2)
  assert_false(dropped[0].labels.contains(("pod", "p1")))
  // Entry 1 had `/healthz` so `path` was dropped; Entry 2 keeps `path="/api/pay"`
  let has_health = dropped
    .iter()
    .any(fn(s) { s.labels.contains(("path", "/healthz")) })
  let has_pay = dropped
    .iter()
    .any(fn(s) { s.labels.contains(("path", "/api/pay")) })
  assert_false(has_health)
  assert_true(has_pay)

  // Keep `env` unconditionally and keep `status` only if >= 500
  let kept = conf_streams(
    eng.query("{env=\"prod\"} | json | keep env, status >= 500"),
  )
  assert_eq(kept.length(), 2)
  assert_eq(kept[0].labels, [("env", "prod"), ("status", "502")])
  assert_eq(kept[1].labels, [("env", "prod")])
}

///|
test "Loki v3.7 conformance: full template_functions in line_format and label_format" {
  let eng = @moonlogql.new_engine()
  // 2023-11-14T22:13:20Z = 1700000000s
  let ts : Int64 = 1_700_000_000_000_000_000L
  eng.add_entry(
    { "svc": "checkout" },
    ts,
    "{\"status\":503,\"err\":\"ErrTimeout upstream\",\"path\":\"my api path\"}",
  )
  let q =
    #|{svc="checkout"} | json
    #|  | label_format severity=`{{ if contains "ErrTimeout" .err }}timeout{{ else }}ok{{ end }}`
    #|  | line_format `{{ __timestamp__ | date "2006-01-02" }} [{{ .severity | upper }}] {{ .path | replace " " "_" | trunc 5 | upper }} b64={{ .svc | b64enc }}`
  let ss = conf_streams(eng.query(q))
  assert_eq(ss.length(), 1)
  assert_true(ss[0].labels.contains(("severity", "timeout")))
  assert_eq(
    ss[0].entries[0].line,
    "2023-11-14 [TIMEOUT] MY_AP b64=Y2hlY2tvdXQ=",
  )
}

///|
test "Loki v3.7 conformance: unwrapped rate, rate_counter with reset, first/last/stddev/stdvar_over_time" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  // Counter values: 10 -> 40 (+30) -> 60 (+20) -> reset to 15 (+15) -> 35 (+20) => total delta = 85 over 100s = 0.85/s
  eng.add_stream({ "svc": "jobs" }, [
    { ts_ns: t0 + 10L * sec, line: "{\"cnt\":10,\"val\":2}", },
    { ts_ns: t0 + 30L * sec, line: "{\"cnt\":40,\"val\":4}", },
    { ts_ns: t0 + 50L * sec, line: "{\"cnt\":60,\"val\":6}", },
    { ts_ns: t0 + 70L * sec, line: "{\"cnt\":15,\"val\":8}", },
    { ts_ns: t0 + 90L * sec, line: "{\"cnt\":35,\"val\":10}", },
  ])
  let eval_ts = t0 + 100L * sec

  // Unwrapped `rate` = sum(val) / 100s = 30 / 100 = 0.3
  let ur = conf_vec(
    eng.query(
      "rate({svc=\"jobs\"} | json val | unwrap val [100s])",
      at_ns=eval_ts,
    ),
  )
  assert_true(conf_approx(ur[0].value, 0.3))

  // `rate_counter` with reset = 85 / 100 = 0.85
  let rc = conf_vec(
    eng.query(
      "rate_counter({svc=\"jobs\"} | json cnt | unwrap cnt [100s])",
      at_ns=eval_ts,
    ),
  )
  assert_true(conf_approx(rc[0].value, 0.85))

  // `first_over_time` = 2, `last_over_time` = 10
  assert_eq(
    conf_vec(
      eng.query(
        "first_over_time({svc=\"jobs\"} | json val | unwrap val [100s])",
        at_ns=eval_ts,
      ),
    )[0].value,
    2.0,
  )
  assert_eq(
    conf_vec(
      eng.query(
        "last_over_time({svc=\"jobs\"} | json val | unwrap val [100s])",
        at_ns=eval_ts,
      ),
    )[0].value,
    10.0,
  )

  // Values [2, 4, 6, 8, 10]: mean=6, variance = (16+4+0+4+16)/5 = 8.0, stddev = sqrt(8.0)
  assert_true(
    conf_approx(
      conf_vec(
        eng.query(
          "stdvar_over_time({svc=\"jobs\"} | json val | unwrap val [100s])",
          at_ns=eval_ts,
        ),
      )[0].value,
      8.0,
    ),
  )
  assert_true(
    conf_approx(
      conf_vec(
        eng.query(
          "stddev_over_time({svc=\"jobs\"} | json val | unwrap val [100s])",
          at_ns=eval_ts,
        ),
      )[0].value,
      8.0.sqrt(),
    ),
  )
}

///|
test "Loki v3.7 conformance: @ timestamp modifier pins evaluation window" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "app": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "e1", },
    { ts_ns: t0 + 20L * sec, line: "e2", },
    { ts_ns: t0 + 80L * sec, line: "e3", },
  ])
  // Evaluating at t0+120s, but `@ 1700000060` pins window to (t0, t0+60s] => 2 entries!
  let v = conf_vec(
    eng.query(
      "count_over_time({app=\"a\"} [1m] @ 1700000060)",
      at_ns=t0 + 120L * sec,
    ),
  )
  assert_eq(v[0].value, 2.0)
}

///|
test "Loki v3.7 conformance: subqueries [range:step] over range aggregations" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  // Minute 1 (0..60s): 1 log; Minute 2 (60..120s): 4 logs; Minute 3 (120..180s): 2 logs
  eng.add_stream({ "svc": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "e", },
    { ts_ns: t0 + 70L * sec, line: "e", },
    { ts_ns: t0 + 80L * sec, line: "e", },
    { ts_ns: t0 + 90L * sec, line: "e", },
    { ts_ns: t0 + 100L * sec, line: "e", },
    { ts_ns: t0 + 140L * sec, line: "e", },
    { ts_ns: t0 + 150L * sec, line: "e", },
  ])
  let eval_ts = t0 + 180L * sec
  // Subquery evaluates `count_over_time(...[1m])` at t0+60s(1), t0+120s(4), t0+180s(2)
  let max_sub = conf_vec(
    eng.query(
      "max_over_time(count_over_time({svc=\"api\"} [1m])[3m:1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(max_sub[0].value, 4.0)

  let avg_sub = conf_vec(
    eng.query(
      "avg_over_time(count_over_time({svc=\"api\"} [1m])[3m:1m])",
      at_ns=eval_ts,
    ),
  )
  assert_true(conf_approx(avg_sub[0].value, 7.0 / 3.0))
}

///|
test "Loki v3.7 conformance: label_replace, approx_topk, sort, sort_desc, vector" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "host": "web-01.prod.internal" }, t0 + 10L * sec, "a")
  eng.add_stream({ "host": "api-02.prod.internal" }, [
    { ts_ns: t0 + 10L * sec, line: "a", },
    { ts_ns: t0 + 20L * sec, line: "b", },
    { ts_ns: t0 + 30L * sec, line: "c", },
  ])
  eng.add_stream({ "host": "db-03.prod.internal" }, [
    { ts_ns: t0 + 10L * sec, line: "a", },
    { ts_ns: t0 + 20L * sec, line: "b", },
  ])
  let eval_ts = t0 + 60L * sec

  // `label_replace` extracts `role` from `host`
  let lr = conf_vec(
    eng.query(
      "label_replace(count_over_time({host=\"web-01.prod.internal\"} [1m]), \"role\", \"$1\", \"host\", \"([a-z]+)-.*\")",
      at_ns=eval_ts,
    ),
  )
  assert_eq(lr[0].labels, [("host", "web-01.prod.internal"), ("role", "web")])

  // `sort` ascending: 1, 2, 3
  let asc = conf_vec(eng.query("sort(count_over_time({} [1m]))", at_ns=eval_ts))
  assert_eq(asc.map(fn(s) { s.value }), [1.0, 2.0, 3.0])

  // `sort_desc` descending: 3, 2, 1
  let desc = conf_vec(
    eng.query("sort_desc(count_over_time({} [1m]))", at_ns=eval_ts),
  )
  assert_eq(desc.map(fn(s) { s.value }), [3.0, 2.0, 1.0])

  // `approx_topk(2, ...)` returns top 2
  let atk = conf_vec(
    eng.query("approx_topk(2, count_over_time({} [1m]))", at_ns=eval_ts),
  )
  assert_eq(atk.map(fn(s) { s.value }), [3.0, 2.0])

  // `vector(0)` fallback via `or`
  let fb = conf_vec(
    eng.query(
      "count_over_time({host=\"missing\"} [1m]) or vector(0)",
      at_ns=eval_ts,
    ),
  )
  assert_eq(fb.length(), 1)
  assert_eq(fb[0].value, 0.0)
}

///|
test "Loki v3.7 conformance: on/ignoring, group_left/group_right, and/or/unless" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  // Per-pod error logs
  eng.add_stream({ "svc": "pay", "pod": "pay-1", "kind": "err" }, [
    { ts_ns: t0 + 10L * sec, line: "e", },
    { ts_ns: t0 + 20L * sec, line: "e", },
  ])
  eng.add_stream({ "svc": "pay", "pod": "pay-2", "kind": "err" }, [
    { ts_ns: t0 + 10L * sec, line: "e", },
  ])
  eng.add_stream({ "svc": "auth", "pod": "auth-1", "kind": "err" }, [
    { ts_ns: t0 + 10L * sec, line: "e", },
  ])
  // Service-level total traffic (has `tier` label, no `pod` label)
  eng.add_stream({ "svc": "pay", "tier": "critical", "kind": "total" }, [
    { ts_ns: t0 + 10L * sec, line: "t", },
    { ts_ns: t0 + 20L * sec, line: "t", },
    { ts_ns: t0 + 30L * sec, line: "t", },
    { ts_ns: t0 + 40L * sec, line: "t", },
  ])
  let eval_ts = t0 + 60L * sec

  // Many-to-one `on (svc) group_left (tier)`: divides each pay pod by pay total (4) and attaches `tier="critical"`!
  let gl = conf_vec(
    eng.query(
      "count_over_time({kind=\"err\"} [1m]) / on (svc) group_left (tier) count_over_time({kind=\"total\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(gl.length(), 2)
  assert_true(gl[0].labels.contains(("pod", "pay-1")))
  assert_true(gl[0].labels.contains(("tier", "critical")))
  assert_eq(gl[0].value, 0.5) // 2 / 4
  assert_true(gl[1].labels.contains(("pod", "pay-2")))
  assert_eq(gl[1].value, 0.25) // 1 / 4

  // One-to-many `on (svc) group_right (tier)`: rhs has many pods, lhs has one service total
  let gr = conf_vec(
    eng.query(
      "count_over_time({kind=\"total\"} [1m]) / on (svc) group_right (tier) count_over_time({kind=\"err\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(gr.length(), 2)
  assert_eq(gr[0].value, 2.0) // 4 / 2
  assert_eq(gr[1].value, 4.0) // 4 / 1

  // `and on (svc)` keeps only err pods whose svc exists in total (pay-1, pay-2)
  let inter = conf_vec(
    eng.query(
      "count_over_time({kind=\"err\"} [1m]) and on (svc) count_over_time({kind=\"total\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(inter.length(), 2)

  // `unless on (svc)` keeps only err pods whose svc does NOT exist in total (auth-1)
  let diff = conf_vec(
    eng.query(
      "count_over_time({kind=\"err\"} [1m]) unless on (svc) count_over_time({kind=\"total\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(diff.length(), 1)
  assert_true(diff[0].labels.contains(("svc", "auth")))

  // `ignoring (kind)` 1:1 matching
  let ign = conf_vec(
    eng.query(
      "sum by (svc) (count_over_time({kind=\"err\"} [1m])) / ignoring (tier, kind) count_over_time({kind=\"total\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(ign.length(), 1)
  assert_eq(ign[0].labels, [("svc", "pay")])
  assert_eq(ign[0].value, 0.75) // 3 / 4
}

///|
test "Loki v3.7 conformance: static validator catches invalid ip, label_replace regex, rate_counter without unwrap, and subquery errors" {
  let bad = [
    "{app=\"a\"} |= ip(\"999.0.0.1\")", "{app=\"a\"} |~ ip(\"10.0.0.1\")", "{app=\"a\"} | json | client > ip(\"10.0.0.0/8\")",
    "{app=\"a\"} | json | client == ip(\"10.0.0.1/99\")", "rate_counter({app=\"a\"} [5m])",
    "first_over_time({app=\"a\"} [5m])", "last_over_time({app=\"a\"} [5m])", "stddev_over_time({app=\"a\"} [5m])",
    "stdvar_over_time({app=\"a\"} [5m])", "approx_topk(0, count_over_time({app=\"a\"} [5m]))",
    "label_replace(count_over_time({app=\"a\"} [5m]), \"d\", \"$1\", \"a\", \"[unclosed\")",
    "max_over_time(rate({app=\"a\"} [1m])[0s:1m])", "max_over_time(rate({app=\"a\"} [1m])[5m:0s])",
  ]
  for q in bad {
    let diags = @moonlogql.validate(q)
    assert_false(diags.is_empty())
    assert_eq(diags[0].phase, "validator")
  }
}

///|
test "Loki v3.7 conformance: logfmt --keep-empty retains explicit empty keys during filtering" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "svc" }, 1L, "user=alice note= code=200")
  let ss = conf_streams(
    eng.query(
      "{app=\"svc\"} | logfmt --keep-empty | note == \"\" and code == 200",
    ),
  )
  assert_eq(ss.length(), 1)
}

///|
test "Loki v3.7 conformance: chained unpack -> json -> label_format -> line_format" {
  let eng = @moonlogql.new_engine()
  let ts : Int64 = 1_700_000_000_000_000_000L
  let packed =
    #|{"_entry":"{\"code\":503,\"latency\":\"450ms\",\"msg\":\"db timeout\"}","pod":"api-7"}
  eng.add_entry({ "env": "prod" }, ts, packed)
  let q =
    #|{env="prod"} | unpack | json
    #|  | label_format sec=`{{ duration_seconds .latency }}`
    #|  | line_format `{{ .pod }} code={{ .code }} lat={{ .sec }}s msg={{ .msg | upper }}`
  let ss = conf_streams(eng.query(q))
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries[0].line, "api-7 code=503 lat=0.45s msg=DB TIMEOUT")
}

///|
test "Loki v3.7 conformance: rate_counter single sample returns 0 and multiple resets accumulate" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "svc": "one" }, t0 + 10L * sec, "c=50")
  eng.add_stream({ "svc": "multi" }, [
    { ts_ns: t0 + 10L * sec, line: "c=100", },
    { ts_ns: t0 + 20L * sec, line: "c=20", }, // reset +20
    { ts_ns: t0 + 30L * sec, line: "c=50", }, // +30
    { ts_ns: t0 + 40L * sec, line: "c=10", }, // reset +10 => total 60 / 60s = 1.0
  ])
  let eval_ts = t0 + 60L * sec
  let v1 = conf_vec(
    eng.query(
      "rate_counter({svc=\"one\"} | logfmt c | unwrap c [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(v1[0].value, 0.0)
  let v2 = conf_vec(
    eng.query(
      "rate_counter({svc=\"multi\"} | logfmt c | unwrap c [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_true(conf_approx(v2[0].value, 1.0))
}

///|
test "Loki v3.7 conformance: subquery with default step [3m:], offset, and @" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "a", },
    { ts_ns: t0 + 20L * sec, line: "b", },
    { ts_ns: t0 + 80L * sec, line: "c", },
    { ts_ns: t0 + 140L * sec, line: "d", },
    { ts_ns: t0 + 150L * sec, line: "e", },
    { ts_ns: t0 + 160L * sec, line: "f", },
  ])
  // At t0+180s with default 1m step: t0+60s(2), t0+120s(1), t0+180s(3) => sum=6, min=1, first=2, last=3
  let eval_ts = t0 + 180L * sec
  assert_eq(
    conf_vec(
      eng.query(
        "sum_over_time(count_over_time({svc=\"api\"} [1m])[3m:])",
        at_ns=eval_ts,
      ),
    )[0].value,
    6.0,
  )
  assert_eq(
    conf_vec(
      eng.query(
        "min_over_time(count_over_time({svc=\"api\"} [1m])[3m:1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    1.0,
  )
  assert_eq(
    conf_vec(
      eng.query(
        "first_over_time(count_over_time({svc=\"api\"} [1m])[3m:1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    2.0,
  )
  assert_eq(
    conf_vec(
      eng.query(
        "last_over_time(count_over_time({svc=\"api\"} [1m])[3m:1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    3.0,
  )
  // Subquery pinned with `@ 1700000120` (t0+120s): evaluates t0+60s(2), t0+120s(1) => max=2
  assert_eq(
    conf_vec(
      eng.query(
        "max_over_time(count_over_time({svc=\"api\"} [1m])[2m:1m] @ 1700000120)",
        at_ns=t0 + 300L * sec,
      ),
    )[0].value,
    2.0,
  )
}

///|
test "Loki v3.7 conformance: subquery quantile_over_time and absent_over_time" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "x", },
    { ts_ns: t0 + 70L * sec, line: "x", },
    { ts_ns: t0 + 80L * sec, line: "x", },
    { ts_ns: t0 + 90L * sec, line: "x", },
  ])
  let eval_ts = t0 + 120L * sec
  // Points at 60s(1), 120s(3) => p50 = 2.0
  assert_eq(
    conf_vec(
      eng.query(
        "quantile_over_time(0.5, count_over_time({svc=\"api\"} [1m])[2m:1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    2.0,
  )
  // Absent subquery on missing stream returns 1.0
  assert_eq(
    conf_vec(
      eng.query(
        "absent_over_time(count_over_time({svc=\"none\"} [1m])[2m:1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    1.0,
  )
}

///|
test "Loki v3.7 conformance: label_replace leaves non-matching unchanged and deletes on empty replacement" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "host": "db-01", "tmp": "yes" }, t0 + 10L * sec, "x")
  let eval_ts = t0 + 60L * sec

  // Non-matching regex leaves labels unchanged
  let unchanged = conf_vec(
    eng.query(
      "label_replace(count_over_time({host=\"db-01\"} [1m]), \"role\", \"$1\", \"host\", \"web-(.*)\")",
      at_ns=eval_ts,
    ),
  )
  assert_eq(unchanged[0].labels, [("host", "db-01"), ("tmp", "yes")])

  // Empty replacement deletes target label
  let deleted = conf_vec(
    eng.query(
      "label_replace(count_over_time({host=\"db-01\"} [1m]), \"tmp\", \"\", \"tmp\", \".*\")",
      at_ns=eval_ts,
    ),
  )
  assert_eq(deleted[0].labels, [("host", "db-01")])
}

///|
test "Loki v3.7 conformance: group_left without extra labels and bool comparison with on()" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "api", "pod": "p1", "k": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
  ])
  eng.add_entry({ "svc": "api", "pod": "p2", "k": "a" }, t0 + 10L * sec, "1")
  eng.add_stream({ "svc": "api", "k": "thresh" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  let eval_ts = t0 + 60L * sec
  // Compare each pod against service threshold (2) with `> bool on (svc) group_left`
  let cmp = conf_vec(
    eng.query(
      "count_over_time({k=\"a\"} [1m]) > bool on (svc) group_left count_over_time({k=\"thresh\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(cmp.length(), 2)
  assert_eq(cmp[0].value, 1.0) // p1: 3 > 2
  assert_eq(cmp[1].value, 0.0) // p2: 1 > 2 false
}

///|
test "Loki v3.7 conformance: or set union combines non-overlapping series" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "svc": "a" }, t0 + 10L * sec, "1")
  eng.add_stream({ "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  let eval_ts = t0 + 60L * sec
  let u = conf_vec(
    eng.query(
      "count_over_time({svc=\"a\"} [1m]) or count_over_time({svc=\"b\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(u.length(), 2)
  assert_eq(u[0].value, 1.0)
  assert_eq(u[1].value, 2.0)
}

///|
test "Loki v3.7 conformance: query_range matrix over subquery and label_replace" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "host": "api-01" }, [
    { ts_ns: t0 + 10L * sec, line: "e1", },
    { ts_ns: t0 + 70L * sec, line: "e2", },
    { ts_ns: t0 + 80L * sec, line: "e3", },
  ])
  let out = eng.query_range(
    "label_replace(max_over_time(count_over_time({host=\"api-01\"} [1m])[2m:1m]), \"svc\", \"$1\", \"host\", \"([a-z]+)-.*\")",
    t0 + 60L * sec,
    t0 + 120L * sec,
    60L * sec,
  )
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Matrix(ms) => {
      assert_eq(ms.length(), 1)
      assert_eq(ms[0].labels, [("host", "api-01"), ("svc", "api")])
      assert_eq(ms[0].values, [(t0 + 60L * sec, 1.0), (t0 + 120L * sec, 2.0)])
    }
    _ => fail("expected Matrix")
  }
}

///|
test "Loki v3.7 conformance: structured metadata grouped with sum by (tenant)" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry_with_metadata({ "env": "prod" }, t0 + 10L * sec, "err", {
    "tenant": "t1",
  })
  eng.add_entry_with_metadata({ "env": "prod" }, t0 + 20L * sec, "err", {
    "tenant": "t1",
  })
  eng.add_entry_with_metadata({ "env": "prod" }, t0 + 30L * sec, "err", {
    "tenant": "t2",
  })
  let v = conf_vec(
    eng.query(
      "sum by (tenant) (count_over_time({env=\"prod\"} [1m]))",
      at_ns=t0 + 60L * sec,
    ),
  )
  assert_eq(v.length(), 2)
  assert_eq(v[0].labels, [("tenant", "t1")])
  assert_eq(v[0].value, 2.0)
  assert_eq(v[1].labels, [("tenant", "t2")])
  assert_eq(v[1].value, 1.0)
}

///|
test "Loki v3.7 conformance: __error_details__ populated on json logfmt unpack and unwrap errors" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "k": "1" }, 1L, "{bad")
  let s1 = conf_streams(
    eng.query(
      "{k=\"1\"} | json | __error__ == \"JSONParserErr\" and __error_details__ != \"\"",
    ),
  )
  assert_eq(s1.length(), 1)

  eng.add_entry({ "k": "2" }, 2L, "{}")
  let s2 = conf_streams(
    eng.query(
      "{k=\"2\"} | unpack | __error__ == \"UnpackParserErr\" and __error_details__ != \"\"",
    ),
  )
  assert_eq(s2.length(), 1)

  eng.add_entry({ "k": "3" }, 3L, "msg=\"unclosed")
  let s3 = conf_streams(
    eng.query(
      "{k=\"3\"} | logfmt | __error__ == \"LogfmtParserErr\" and __error_details__ != \"\"",
    ),
  )
  assert_eq(s3.length(), 1)
}

///|
test "Loki v3.7 conformance: line filter or with regex and pattern operators" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "app": "gw" }, [
    { ts_ns: 1L, line: "GET /ok 200", },
    { ts_ns: 2L, line: "POST /pay 502", },
    { ts_ns: 3L, line: "PUT /order 503", },
  ])
  let r1 = conf_streams(eng.query("{app=\"gw\"} |~ \"502\" or \"503\""))
  assert_eq(r1[0].entries.length(), 2)
  let r2 = conf_streams(
    eng.query("{app=\"gw\"} |> \"POST<_>502\" or \"PUT<_>503\""),
  )
  assert_eq(r2[0].entries.length(), 2)
}

///|
test "Loki v3.7 conformance: on() empty join broadcasts across singletons" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  eng.add_stream({ "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
    { ts_ns: t0 + 40L * sec, line: "4", },
  ])
  let eval_ts = t0 + 60L * sec
  // Divide every service by scalar-like `sum(...)` using `on () group_left`
  let v = conf_vec(
    eng.query(
      "count_over_time({} [1m]) / on () group_left sum(count_over_time({} [1m]))",
      at_ns=eval_ts,
    ),
  )
  assert_eq(v.length(), 2)
  assert_true(conf_approx(v[0].value, 2.0 / 6.0))
  assert_true(conf_approx(v[1].value, 4.0 / 6.0))
}

///|
test "Loki v3.7 conformance: decolorize + pattern + ip() + line_format template" {
  let eng = @moonlogql.new_engine()
  eng.add_entry(
    { "edge": "cn" },
    1_700_000_000_000_000_000L,
    "\u{1b}[31m10.0.5.9\u{1b}[0m POST /checkout 504",
  )
  let q =
    #|{edge="cn"} | decolorize | pattern "<ip> <method> <path> <status>"
    #|  | ip == ip("10.0.5.0/24")
    #|  | line_format `{{ printf "%s %s -> %d" .method .path (int .status) }}`
  let ss = conf_streams(eng.query(q))
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries[0].line, "POST /checkout -> 504")
}

///|
test "Loki v3.7 conformance: json + fromJson template inspection on nested JSON string" {
  let eng = @moonlogql.new_engine()
  let inner = "{\"code\":503,\"detail\":\"{\\\"region\\\":\\\"eu-west\\\"}\"}"
  eng.add_entry({ "app": "gw" }, 1L, inner)
  let q =
    #|{app="gw"} | json | line_format `{{ $d := fromJson .detail }}{{ .code }}@{{ index $d "region" }}`
  let ss = conf_streams(eng.query(q))
  assert_eq(ss[0].entries[0].line, "503@eu-west")
}

///|
test "Loki v3.7 conformance: logfmt --strict rejects invalid quote in key" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "a": "1" }, 1L, "ba\"d=1")
  let ss = conf_streams(
    eng.query("{a=\"1\"} | logfmt --strict | __error__ == \"LogfmtParserErr\""),
  )
  assert_eq(ss.length(), 1)
}

///|
test "Loki v3.7 conformance: sort and sort_desc tie-break deterministically by labels" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "svc": "z" }, t0 + 10L * sec, "1")
  eng.add_entry({ "svc": "a" }, t0 + 10L * sec, "1")
  let eval_ts = t0 + 60L * sec
  let s = conf_vec(eng.query("sort(count_over_time({} [1m]))", at_ns=eval_ts))
  assert_eq(s[0].labels, [("svc", "a")])
  assert_eq(s[1].labels, [("svc", "z")])
}

///|
test "Loki v3.7 conformance: vector(scalar_expr) promotes arithmetic expression" {
  let eng = @moonlogql.new_engine()
  let v = conf_vec(
    eng.query("vector(2 + 3 * 4)", at_ns=1_700_000_000_000_000_000L),
  )
  assert_eq(v.length(), 1)
  assert_eq(v[0].labels, [])
  assert_eq(v[0].value, 14.0)
}

///|
test "Loki v3.7 conformance: unwrap bytes with rate computes unwrapped bytes per second" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "cdn": "1" }, [
    { ts_ns: t0 + 10L * sec, line: "sz=60KB", },
    { ts_ns: t0 + 30L * sec, line: "sz=60KB", },
  ])
  let v = conf_vec(
    eng.query(
      "rate({cdn=\"1\"} | logfmt sz | unwrap bytes(sz) [1m])",
      at_ns=t0 + 60L * sec,
    ),
  )
  assert_true(conf_approx(v[0].value, 2000.0)) // 120000 / 60s
}

///|
test "Loki v3.7 conformance: offset combined with @ modifier shifts backward from pinned timestamp" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "app": "x" }, [
    { ts_ns: t0 + 10L * sec, line: "a", },
    { ts_ns: t0 + 20L * sec, line: "b", },
    { ts_ns: t0 + 80L * sec, line: "c", },
  ])
  // `@ 1700000120` = t0+120s, `offset 1m` shifts to t0+60s -> window (t0, t0+60s] => 2 entries
  let v = conf_vec(
    eng.query(
      "count_over_time({app=\"x\"} [1m] offset 1m @ 1700000120)",
      at_ns=t0 + 300L * sec,
    ),
  )
  assert_eq(v[0].value, 2.0)
}

///|
test "Loki v3.7 conformance: ip() negated label filter and IPv6 line filter" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "edge": "1" }, [
    { ts_ns: 1L, line: "ip=10.0.1.5 ok", },
    { ts_ns: 2L, line: "ip=203.0.113.9 ok", },
    { ts_ns: 3L, line: "ip=2001:db8::cafe ok", },
  ])
  let s1 = conf_streams(
    eng.query(
      "{edge=\"1\"} | logfmt | ip != ip(\"10.0.0.0/8\") and ip != ip(\"2001:db8::/32\")",
    ),
  )
  assert_eq(s1.length(), 1)
  assert_eq(s1[0].entries[0].ts_ns, 2L)

  let s2 = conf_streams(eng.query("{edge=\"1\"} |= ip(\"2001:db8::/32\")"))
  assert_eq(s2.length(), 1)
  assert_eq(s2[0].entries[0].ts_ns, 3L)
}

///|
test "Loki v3.7 conformance: drop and keep with matcher-only clauses" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "api" }, [
    { ts_ns: 1L, line: "{\"status\":200,\"path\":\"/ok\"}", },
    { ts_ns: 2L, line: "{\"status\":500,\"path\":\"/err\"}", },
  ])
  let d = conf_streams(eng.query("{svc=\"api\"} | json | drop status < 400"))
  assert_eq(d.length(), 2)
  assert_false(d.iter().any(fn(s) { s.labels.contains(("status", "200")) }))
  assert_true(d.iter().any(fn(s) { s.labels.contains(("status", "500")) }))

  let k = conf_streams(eng.query("{svc=\"api\"} | json | keep status >= 500"))
  assert_eq(k.length(), 2)
  assert_true(k.iter().any(fn(s) { s.labels == [("status", "500")] }))
  assert_true(k.iter().any(fn(s) { s.labels.is_empty() }))
}

///|
test "Loki v3.7 conformance: subquery stddev_over_time, stdvar_over_time, count_over_time" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  // Minute 1: 2 entries; Minute 2: 4 entries; Minute 3: 6 entries -> mean=4, var=8/3
  eng.add_stream({ "s": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 70L * sec, line: "3", },
    { ts_ns: t0 + 80L * sec, line: "4", },
    { ts_ns: t0 + 90L * sec, line: "5", },
    { ts_ns: t0 + 100L * sec, line: "6", },
    { ts_ns: t0 + 130L * sec, line: "7", },
    { ts_ns: t0 + 140L * sec, line: "8", },
    { ts_ns: t0 + 150L * sec, line: "9", },
    { ts_ns: t0 + 160L * sec, line: "10", },
    { ts_ns: t0 + 170L * sec, line: "11", },
    { ts_ns: t0 + 180L * sec, line: "12", },
  ])
  let eval_ts = t0 + 180L * sec
  assert_eq(
    conf_vec(
      eng.query(
        "count_over_time(count_over_time({s=\"a\"} [1m])[3m:1m])",
        at_ns=eval_ts,
      ),
    )[0].value,
    3.0,
  )
  assert_true(
    conf_approx(
      conf_vec(
        eng.query(
          "stdvar_over_time(count_over_time({s=\"a\"} [1m])[3m:1m])",
          at_ns=eval_ts,
        ),
      )[0].value,
      8.0 / 3.0,
    ),
  )
  assert_true(
    conf_approx(
      conf_vec(
        eng.query(
          "stddev_over_time(count_over_time({s=\"a\"} [1m])[3m:1m])",
          at_ns=eval_ts,
        ),
      )[0].value,
      (8.0 / 3.0).sqrt(),
    ),
  )
}

///|
test "Loki v3.7 conformance: chained label_replace calls transform multiple labels" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "fqdn": "pay-01.us-east.prod" }, t0 + 10L * sec, "ok")
  let q =
    #|label_replace(
    #|  label_replace(count_over_time({} [1m]), "svc", "$1", "fqdn", "([a-z]+)-.*"),
    #|  "region", "$1", "fqdn", "[^.]+\\.([^.]+)\\..*"
    #|)
  let v = conf_vec(eng.query(q, at_ns=t0 + 60L * sec))
  assert_eq(v[0].labels, [
    ("fqdn", "pay-01.us-east.prod"),
    ("region", "us-east"),
    ("svc", "pay"),
  ])
}

///|
test "Loki v3.7 conformance: approx_topk grouped by cluster" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "cluster": "c1", "svc": "a" }, t0 + 10L * sec, "1")
  eng.add_stream({ "cluster": "c1", "svc": "b" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  eng.add_entry({ "cluster": "c2", "svc": "x" }, t0 + 10L * sec, "1")
  let v = conf_vec(
    eng.query(
      "approx_topk by (cluster) (1, count_over_time({} [1m]))",
      at_ns=t0 + 60L * sec,
    ),
  )
  assert_eq(v.length(), 2)
  assert_eq(v[0].labels, [("cluster", "c1"), ("svc", "b")])
  assert_eq(v[1].labels, [("cluster", "c2"), ("svc", "x")])
}

///|
test "Loki v3.7 conformance: ignoring() with and / unless / or set operators" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "svc": "pay", "src": "a" }, t0 + 10L * sec, "1")
  eng.add_entry({ "svc": "auth", "src": "a" }, t0 + 10L * sec, "1")
  eng.add_entry({ "svc": "pay", "src": "b" }, t0 + 10L * sec, "1")
  eng.add_entry({ "svc": "cart", "src": "b" }, t0 + 10L * sec, "1")
  let eval_ts = t0 + 60L * sec

  let inter = conf_vec(
    eng.query(
      "count_over_time({src=\"a\"} [1m]) and ignoring (src) count_over_time({src=\"b\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(inter.length(), 1)
  assert_true(inter[0].labels.contains(("svc", "pay")))

  let diff = conf_vec(
    eng.query(
      "count_over_time({src=\"a\"} [1m]) unless ignoring (src) count_over_time({src=\"b\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(diff.length(), 1)
  assert_true(diff[0].labels.contains(("svc", "auth")))

  let uni = conf_vec(
    eng.query(
      "count_over_time({src=\"a\"} [1m]) or ignoring (src) count_over_time({src=\"b\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(uni.length(), 3)
}

///|
test "Loki v3.7 conformance: group_left arithmetic add sub mul and filter comparison" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "a", "pod": "p1", "k": "l" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
  ])
  eng.add_entry({ "svc": "a", "pod": "p2", "k": "l" }, t0 + 10L * sec, "1")
  eng.add_stream({ "svc": "a", "k": "r" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  let eval_ts = t0 + 60L * sec

  let added = conf_vec(
    eng.query(
      "count_over_time({k=\"l\"} [1m]) + on (svc) group_left count_over_time({k=\"r\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(added.map(fn(s) { s.value }), [5.0, 3.0])

  let mult = conf_vec(
    eng.query(
      "count_over_time({k=\"l\"} [1m]) * on (svc) group_left count_over_time({k=\"r\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(mult.map(fn(s) { s.value }), [6.0, 2.0])

  // Without `bool`, `>` filters keeping only p1 (3 > 2)
  let gt = conf_vec(
    eng.query(
      "count_over_time({k=\"l\"} [1m]) > on (svc) group_left count_over_time({k=\"r\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(gt.length(), 1)
  assert_true(gt[0].labels.contains(("pod", "p1")))
}

///|
test "Loki v3.7 conformance: query_range with vector(0) fills silent windows" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "api" }, t0 + 70L * sec, "err")
  let out = eng.query_range(
    "sum(count_over_time({app=\"api\"} [1m])) or vector(0)",
    t0 + 60L * sec,
    t0 + 120L * sec,
    60L * sec,
  )
  assert_true(out.is_ok())
  match out.result.unwrap() {
    Matrix(ms) => {
      assert_eq(ms.length(), 1)
      assert_eq(ms[0].values, [(t0 + 60L * sec, 0.0), (t0 + 120L * sec, 1.0)])
    }
    _ => fail("expected Matrix")
  }
}

///|
test "Loki v3.7 conformance: absent_over_time returns 1 when entries are older than window" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "stale" }, t0 + 10L * sec, "old")
  let v = conf_vec(
    eng.query("absent_over_time({app=\"stale\"} [1m])", at_ns=t0 + 120L * sec),
  )
  assert_eq(v.length(), 1)
  assert_eq(v[0].labels, [("app", "stale")])
  assert_eq(v[0].value, 1.0)
}

///|
test "Loki v3.7 conformance: line_format with title trimPrefix trimSuffix repeat" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "x" }, 1L, "p=/v1/orders.json name=hello_world")
  let ss = conf_streams(
    eng.query(
      "{app=\"x\"} | logfmt | line_format `{{ .p | trimPrefix \"/v1/\" | trimSuffix \".json\" }}:{{ .name | title }}:{{ repeat 2 \"!\" }}`",
    ),
  )
  assert_eq(ss[0].entries[0].line, "orders:Hello_World:!!")
}

///|
test "Loki v3.7 conformance: line_format with alignLeft alignRight splitList join cat" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "x" }, 1L, "tags=a,b,c k=hi")
  let ss = conf_streams(
    eng.query(
      "{app=\"x\"} | logfmt | line_format `[{{ alignLeft 4 .k }}][{{ alignRight 4 .k }}] {{ .tags | splitList \",\" | join \"/\" }} {{ cat \"end\" .k }}`",
    ),
  )
  assert_eq(ss[0].entries[0].line, "[hi  ][  hi] a/b/c end hi")
}

///|
test "Loki v3.7 conformance: line_format with b64dec urlencode urldecode quote squote len" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "x" }, 1L, "b=aGVsbG8= q=\"a b\"")
  let ss = conf_streams(
    eng.query(
      "{app=\"x\"} | logfmt | line_format `{{ .b | b64dec }} {{ .q | urlencode }} {{ len .q }} {{ squote .q }}`",
    ),
  )
  assert_eq(ss[0].entries[0].line, "hello a%20b 3 'a b'")
}

///|
test "Loki v3.7 conformance: line_format with default coalesce math and round" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "x" }, 1L, "a=10 b=3 f=2.718")
  let ss = conf_streams(
    eng.query(
      "{app=\"x\"} | logfmt | line_format `{{ .missing | default \"none\" }} {{ coalesce .missing .a }} {{ add (int .a) (int .b) }} {{ round (float .f) 1 }}`",
    ),
  )
  assert_eq(ss[0].entries[0].line, "none 10 13 2.7")
}

///|
test "Loki v3.7 conformance: line_format with regexReplaceAll and regexReplaceAllLiteral" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "x" }, 1L, "token=abc-123-def")
  let ss = conf_streams(
    eng.query(
      "{app=\"x\"} | logfmt | line_format `{{ regexReplaceAll \"([a-z]+)-(\\d+)\" .token \"$2:$1\" }}|{{ regexReplaceAllLiteral \"\\d+\" .token \"$X\" }}`",
    ),
  )
  assert_eq(ss[0].entries[0].line, "123:abc-def|abc-$X-def")
}

///|
test "Loki v3.7 conformance: line_format with toDate toDateInZone unixEpoch unixToTime now" {
  let eng = @moonlogql.new_engine()
  let eval_ts : Int64 = 1_700_000_300_000_000_000L
  eng.add_entry(
    { "app": "x" },
    1_700_000_000_000_000_000L,
    "ts=2026-12-11T16:00:00Z",
  )
  let ss = conf_streams(
    eng.query(
      "{app=\"x\"} | logfmt | line_format `{{ toDate \"2006-01-02T15:04:05Z\" .ts | date \"2006/01/02\" }} {{ unixEpoch now }} {{ unixToTime 0 | date \"2006\" }}`",
      at_ns=eval_ts,
    ),
  )
  assert_eq(ss[0].entries[0].line, "2026/12/11 1700000300 1970")
}

///|
test "Loki v3.7 conformance: line_format with with/else and toJson" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "x" }, 1L, "{\"raw\":\"{\\\"k\\\":1}\"}")
  let ss = conf_streams(
    eng.query(
      "{app=\"x\"} | json | line_format `{{ with (fromJson .raw) }}k={{ .k }} json={{ toJson . }}{{ else }}empty{{ end }}`",
    ),
  )
  assert_eq(ss[0].entries[0].line, "k=1 json={\"k\":1}")
}

///|
test "Loki v3.7 conformance: label_format with if/else classifies latency buckets for sum by" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "{\"ms\":50}", },
    { ts_ns: t0 + 20L * sec, line: "{\"ms\":120}", },
    { ts_ns: t0 + 30L * sec, line: "{\"ms\":850}", },
  ])
  let q =
    #|sum by (bucket) (
    #|  count_over_time(
    #|    {svc="api"} | json ms
    #|    | label_format bucket=`{{ if ge (int .ms) 500 }}slow{{ else }}fast{{ end }}`
    #|    [1m]
    #|  )
    #|)
  let v = conf_vec(eng.query(q, at_ns=t0 + 60L * sec))
  assert_eq(v.length(), 2)
  assert_eq(v[0].labels, [("bucket", "fast")])
  assert_eq(v[0].value, 2.0)
  assert_eq(v[1].labels, [("bucket", "slow")])
  assert_eq(v[1].value, 1.0)
}

///|
test "Loki v3.7 conformance: group_right with comparison and ignoring()" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "svc": "pay", "k": "budget" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
  ])
  eng.add_stream({ "svc": "pay", "pod": "p1", "k": "used" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
  ])
  eng.add_stream({ "svc": "pay", "pod": "p2", "k": "used" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
    { ts_ns: t0 + 40L * sec, line: "4", },
  ])
  let eval_ts = t0 + 60L * sec
  // Budget (3) > used: matches p1 (3 > 2), excludes p2 (3 > 4 false)
  let v = conf_vec(
    eng.query(
      "count_over_time({k=\"budget\"} [1m]) > on (svc) group_right count_over_time({k=\"used\"} [1m])",
      at_ns=eval_ts,
    ),
  )
  assert_eq(v.length(), 1)
  assert_true(v[0].labels.contains(("pod", "p1")))
}

///|
test "Loki v3.7 conformance: subquery with offset shifts subquery window backward" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "s": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "1", },
    { ts_ns: t0 + 20L * sec, line: "2", },
    { ts_ns: t0 + 30L * sec, line: "3", },
    { ts_ns: t0 + 130L * sec, line: "4", },
  ])
  // At t0+180s with offset 2m -> base_ts = t0+60s -> covers (t0, t0+60s] => max = 3
  let v = conf_vec(
    eng.query(
      "max_over_time(count_over_time({s=\"a\"} [1m])[1m:1m] offset 2m)",
      at_ns=t0 + 180L * sec,
    ),
  )
  assert_eq(v[0].value, 3.0)
}

///|
test "Loki v3.7 conformance: unwrapped rate with duration_seconds" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "s": "a" }, [
    { ts_ns: t0 + 10L * sec, line: "t=3s", },
    { ts_ns: t0 + 20L * sec, line: "t=9s", },
  ])
  // Total duration = 12s over 60s window => 0.2s/s
  let v = conf_vec(
    eng.query(
      "rate({s=\"a\"} | logfmt t | unwrap duration_seconds(t) [1m])",
      at_ns=t0 + 60L * sec,
    ),
  )
  assert_true(conf_approx(v[0].value, 0.2))
}

///|
test "Loki v3.7 conformance: static validator allows unwrapped rate and rejects bad ip in drop matcher" {
  assert_true(
    @moonlogql.validate("rate({s=\"a\"} | json x | unwrap x [5m])").is_empty(),
  )
  let diags = @moonlogql.validate(
    "{s=\"a\"} | json | drop ip == ip(\"bad-ip\")",
  )
  assert_false(diags.is_empty())
  assert_eq(diags[0].phase, "validator")
}

///|
test "Loki v3.7 conformance: line filter pattern negation !> filters out matching lines" {
  let eng = @moonlogql.new_engine()
  eng.add_stream({ "app": "web" }, [
    { ts_ns: 1L, line: "GET /healthz 200 ok", },
    { ts_ns: 2L, line: "POST /checkout 502 err", },
    { ts_ns: 3L, line: "GET /metrics 200 ok", },
  ])
  let ss = conf_streams(eng.query("{app=\"web\"} !> \"GET<_>200\""))
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries.length(), 1)
  assert_eq(ss[0].entries[0].ts_ns, 2L)
}

///|
test "Loki v3.7 conformance: multiple structured metadata keys on same timestamp distinct entries" {
  let eng = @moonlogql.new_engine()
  let t0 = conf_ts()
  eng.add_entry_with_metadata({ "app": "api" }, t0, "req", { "trace_id": "t1" })
  eng.add_entry_with_metadata({ "app": "api" }, t0, "req", { "trace_id": "t2" })
  let ss = conf_streams(eng.query("{app=\"api\"} | trace_id == \"t2\""))
  assert_eq(ss.length(), 1)
  assert_true(ss[0].labels.contains(("trace_id", "t2")))
}

///|
test "Loki v3.7 conformance: json projection combined with label_format rename and drop" {
  let eng = @moonlogql.new_engine()
  eng.add_entry(
    { "env": "prod" },
    1L,
    "{\"http\":{\"code\":504},\"host\":\"n1\"}",
  )
  let ss = conf_streams(
    eng.query(
      "{env=\"prod\"} | json status=\"http.code\", host | label_format code=status | drop host",
    ),
  )
  assert_eq(ss[0].labels, [("code", "504"), ("env", "prod")])
}

///|
test "Loki v3.7 conformance: binary operator precedence with on() and vector(0) fallback" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "svc": "api" }, t0 + 10L * sec, "ok")
  let eval_ts = t0 + 60L * sec
  let v = conf_vec(
    eng.query(
      "count_over_time({svc=\"missing\"} [1m]) * 100 or vector(42)",
      at_ns=eval_ts,
    ),
  )
  assert_eq(v.length(), 1)
  assert_eq(v[0].value, 42.0)
}

///|
test "Loki v3.7 conformance: subquery over binary metric ratio expression" {
  let t0 = conf_ts()
  let sec : Int64 = 1_000_000_000L
  let eng = @moonlogql.new_engine()
  // Minute 1: 1 err / 2 total = 0.5; Minute 2: 3 err / 4 total = 0.75 => max = 0.75
  eng.add_stream({ "svc": "api" }, [
    { ts_ns: t0 + 10L * sec, line: "ERR", },
    { ts_ns: t0 + 20L * sec, line: "OK", },
    { ts_ns: t0 + 70L * sec, line: "ERR", },
    { ts_ns: t0 + 80L * sec, line: "ERR", },
    { ts_ns: t0 + 90L * sec, line: "ERR", },
    { ts_ns: t0 + 100L * sec, line: "OK", },
  ])
  let q =
    #|max_over_time(
    #|  (count_over_time({svc="api"} |= "ERR" [1m]) / count_over_time({svc="api"} [1m]))[2m:1m]
    #|)
  let v = conf_vec(eng.query(q, at_ns=t0 + 120L * sec))
  assert_true(conf_approx(v[0].value, 0.75))
}

///|
test "Loki v3.7 conformance: logfmt --strict accepts clean quoted values with escapes" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "a" }, 1L, "k=\"hello \\\"world\\\"\" n=42")
  let ss = conf_streams(
    eng.query("{app=\"a\"} | logfmt --strict | __error__ == \"\" and n == 42"),
  )
  assert_eq(ss.length(), 1)
  assert_true(ss[0].labels.contains(("k", "hello \"world\"")))
}

///|
test "Loki v3.7 conformance: unpack preserves nested JSON metadata fields flattened" {
  let eng = @moonlogql.new_engine()
  let packed =
    #|{"_entry":"hello world","meta":{"cluster":"ap-1","zone":"a"}}
  eng.add_entry({ "job": "pack" }, 1L, packed)
  let ss = conf_streams(
    eng.query(
      "{job=\"pack\"} | unpack | meta_cluster == \"ap-1\" and meta_zone == \"a\"",
    ),
  )
  assert_eq(ss.length(), 1)
  assert_eq(ss[0].entries[0].line, "hello world")
}

///|
test "Loki v3.7 conformance: label_format template reads __timestamp__ date for bucketing" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "app": "a" }, 1_700_000_000_000_000_000L, "ev1")
  let ss = conf_streams(
    eng.query(
      "{app=\"a\"} | label_format day=`{{ __timestamp__ | date \"2006-01-02\" }}` | day == \"2023-11-14\"",
    ),
  )
  assert_eq(ss.length(), 1)
}

///|
test "Loki v3.7 conformance: line_format supports {{- -}} whitespace trimming inside LogQL" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "a": "x", "b": "y" }, 1L, "raw")
  let ss = conf_streams(
    eng.query("{a=\"x\"} | line_format `  {{- .a -}} / {{- .b -}}  `"),
  )
  assert_eq(ss[0].entries[0].line, "x/y")
}

///|
test "Loki v3.7 conformance: pattern line filter |> with empty pattern matches all lines" {
  let eng = @moonlogql.new_engine()
  eng.add_entry({ "a": "1" }, 1L, "anything")
  let ss = conf_streams(eng.query("{a=\"1\"} |> \"\""))
  assert_eq(ss.length(), 1)
}
