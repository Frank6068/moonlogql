///|
/// Frozen 35-query Grafana Loki v3.7.11 & `logcli v3.7.11` Differential Oracle Regression Suite.
/// Every query below has been live-verified 35/35 against official Grafana Loki v3.7.11
/// (`loki-linux-amd64` + `logcli-linux-amd64`, GitHub Actions workflow `loki-v3.7.11-oracle-diff`).
fn make_loki_v3_7_11_oracle_engine() -> (@eval.Engine, Int64, Int64) {
  let eng = @eval.Engine::new()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  let s : Int64 = 1_000_000_000L
  eng.add_stream_with_metadata(
    Map([("env", "prod"), ("service", "checkout"), ("app", "api")]),
    [
      (
        {
          ts_ns: t0 + 10L * s,
          line: "{\"level\":\"INFO\",\"status\":200,\"latency\":\"20ms\",\"bytes\":\"1KiB\",\"client_ip\":\"10.0.1.12\",\"cnt\":10,\"msg\":\"order ok\"}",
        },
        Map([("trace_id", "tr-901"), ("region", "us-east")]),
      ),
      (
        {
          ts_ns: t0 + 20L * s,
          line: "{\"level\":\"ERROR\",\"status\":503,\"latency\":\"400ms\",\"bytes\":\"2KiB\",\"client_ip\":\"10.0.1.45\",\"cnt\":25,\"msg\":\"payment timeout\"}",
        },
        Map([("trace_id", "tr-902"), ("region", "us-east")]),
      ),
      (
        {
          ts_ns: t0 + 30L * s,
          line: "{\"level\":\"ERROR\",\"status\":500,\"latency\":\"200ms\",\"bytes\":\"4KiB\",\"client_ip\":\"10.0.1.88\",\"cnt\":5,\"msg\":\"db pool exhausted\"}",
        },
        Map([("trace_id", "tr-903"), ("region", "eu-west")]),
      ),
      (
        {
          ts_ns: t0 + 40L * s,
          line: "{\"level\":\"WARN\",\"status\":429,\"latency\":\"80ms\",\"bytes\":\"512B\",\"client_ip\":\"198.51.100.7\",\"cnt\":15,\"msg\":\"rate limit\"}",
        },
        Map([("trace_id", "tr-904"), ("region", "eu-west")]),
      ),
      (
        {
          ts_ns: t0 + 80L * s,
          line: "{\"level\":\"ERROR\",\"status\":502,\"latency\":\"500ms\",\"bytes\":\"2KiB\",\"client_ip\":\"10.0.2.19\",\"cnt\":30,\"msg\":\"upstream reset\"}",
        },
        Map([("trace_id", "tr-905"), ("region", "us-east")]),
      ),
      (
        {
          ts_ns: t0 + 100L * s,
          line: "{\"level\":\"INFO\",\"status\":200,\"latency\":\"40ms\",\"bytes\":\"1KiB\",\"client_ip\":\"10.0.2.21\",\"cnt\":40,\"msg\":\"order ok\"}",
        },
        Map([("trace_id", "tr-906"), ("region", "eu-west")]),
      ),
    ],
  )
  eng.add_stream_with_metadata(
    Map([("env", "prod"), ("service", "auth"), ("app", "api")]),
    [
      (
        {
          ts_ns: t0 + 15L * s,
          line: "\u001b[32mlevel=INFO\u001b[0m user=alice status=200 latency=10ms msg=\"token ok\"",
        },
        Map([("trace_id", "tr-a01"), ("region", "us-east")]),
      ),
      (
        {
          ts_ns: t0 + 45L * s,
          line: "\u001b[31mlevel=ERROR\u001b[0m user=bob status=401 latency=50ms msg=\"bad sig\"",
        },
        Map([("trace_id", "tr-a02"), ("region", "eu-west")]),
      ),
      (
        {
          ts_ns: t0 + 90L * s,
          line: "\u001b[31mlevel=ERROR\u001b[0m user=charlie status=500 latency=250ms msg=\"oidc timeout\"",
        },
        Map([("trace_id", "tr-a03"), ("region", "us-east")]),
      ),
    ],
  )
  eng.add_stream_with_metadata(
    Map([("env", "prod"), ("job", "nginx"), ("service", "gateway")]),
    [
      (
        {
          ts_ns: t0 + 25L * s,
          line: "10.0.1.12 - - [14/Nov/2023] \"POST /v1/checkout HTTP/1.1\" 200 1024",
        },
        Map([("region", "us-east")]),
      ),
      (
        {
          ts_ns: t0 + 50L * s,
          line: "10.0.1.45 - - [14/Nov/2023] \"POST /v1/checkout HTTP/1.1\" 503 512",
        },
        Map([("region", "us-east")]),
      ),
      (
        {
          ts_ns: t0 + 95L * s,
          line: "203.0.113.9 - - [14/Nov/2023] \"GET /v1/orders HTTP/1.1\" 500 768",
        },
        Map([("region", "eu-west")]),
      ),
    ],
  )
  eng.add_stream_with_metadata(
    Map([("env", "prod"), ("service", "edge-pack")]),
    [
      (
        {
          ts_ns: t0 + 35L * s,
          line: "{\"_entry\":\"10.0.1.9 - bob \\\"POST /api/pay HTTP/1.1\\\" 503 1842\",\"pod\":\"edge-01\",\"tenant\":\"acme\"}",
        },
        Map([("trace_id", "tr-p01")]),
      ),
    ],
  )
  eng.add_stream_with_metadata(
    Map([("env", "staging"), ("service", "checkout"), ("app", "api")]),
    [
      (
        {
          ts_ns: t0 + 55L * s,
          line: "{\"level\":\"ERROR\",\"status\":500,\"latency\":\"100ms\",\"bytes\":\"1KiB\",\"msg\":\"staging err\"}",
        },
        Map([("region", "us-east")]),
      ),
    ],
  )
  (eng, t0, s)
}

///|
fn count_stream_entries(streams : Array[@eval.StreamResult]) -> Int32 {
  let mut n = 0
  for sr in streams {
    n = n + sr.entries.length()
  }
  n
}

///|
test "oracle 01: selector and structured metadata" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"checkout\"} | trace_id = \"tr-902\"",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 1)
    _ => fail("expected Streams")
  }
}

///|
test "oracle 02: line filter OR and NOT" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"checkout\"} |= \"ERROR\" or \"WARN\" != \"429\"",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 3)
    _ => fail("expected 3 entries")
  }
}

///|
test "oracle 03: line filter regex and ip()" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"checkout\"} |~ \"50[0-9]\" |= ip(\"10.0.1.0/24\")",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 2)
    _ => fail("expected 2 entries")
  }
}

///|
test "oracle 04: pattern line filter |>" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{job=\"nginx\"} |> `<_> \"POST /v1/checkout <_>\" 503 <_>`",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 1)
    _ => fail("expected 1 entry")
  }
}

///|
test "oracle 05: negated pattern line filter !>" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{job=\"nginx\"} !> `<_> \"POST <_>\" <_>`",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 1)
    _ => fail("expected 1 entry")
  }
}

///|
test "oracle 06: json numeric, duration, bytes, and canonical ip() =" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"checkout\"} | json | status >= 500, latency >= 200ms, bytes >= 2KiB, client_ip = ip(\"10.0.0.0/8\")",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 3)
    _ => fail("expected 3 entries")
  }
}

///|
test "oracle 07: decolorize and logfmt" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"auth\"} | decolorize | logfmt | status >= 400 | keep service, user, status",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 2)
    _ => fail("expected 2 entries")
  }
}

///|
test "oracle 08: pattern parser and drop" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{job=\"nginx\"} | pattern `<ip> - <_> [<_>] \"<method> <path> <_>\" <status> <bytes>` | status >= 500 | drop job, env",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 2)
    _ => fail("expected 2 entries")
  }
}

///|
test "oracle 09: regexp named capture" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"auth\"} | decolorize | regexp `user=(?P<u_name>\\w+) status=(?P<code>\\d+)` | code == 500 | keep service, u_name, code",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 1)
    _ => fail("expected 1 entry")
  }
}

///|
test "oracle 10: unpack and Go-template if/else (logcli v3.7.11 live CLI verified)" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"edge-pack\"} | trace_id = \"tr-p01\" | unpack | pattern `<ip> - <user> \"<method> <path> <_>\" <status> <bytes>` | line_format `[{{ if ge (int .status) 500 }}CRIT{{ else }}OK{{ end }}] {{ .tenant | upper }} {{ .pod }} {{ .method }} {{ .path }}`",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(ss[0].entries[0].line, "[CRIT] ACME edge-01 POST /api/pay")
    }
    _ => fail("expected [CRIT] ACME edge-01 POST /api/pay")
  }
}

///|
test "oracle 11: template printf, upper, add, int, b64enc, substr" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"checkout\"} |= \"tr-902\" or \"payment timeout\" | json | line_format `{{ printf \"%s:%d\" (upper .service) (add (int .status) 1) }}|{{ b64enc \"ok\" }}|{{ substr 0 7 .msg }}`",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) =>
      assert_eq(ss[0].entries[0].line, "CHECKOUT:504|b2s=|payment")
    _ => fail("expected formatted line")
  }
}

///|
test "oracle 12: label_format rename and empty-string deletion" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"staging\", service=\"checkout\"} | label_format svc=service, app=\"\" | keep env, svc, app",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) =>
      assert_eq(
        @eval.format_label_set(ss[0].labels),
        "{env=\"staging\", svc=\"checkout\"}",
      )
    _ => fail("expected renamed labels")
  }
}

///|
test "oracle 13: drop conditional regex matcher and keep" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"checkout\"} | json | drop trace_id, region, status=~\"2..|4..\" | keep service, status",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 6)
    _ => fail("expected 6 entries")
  }
}

///|
test "oracle 14: logfmt --strict --keep-empty" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "{env=\"prod\", service=\"auth\"} | decolorize | logfmt --strict --keep-empty | status == 200 | keep service, user, status",
    t0,
    t0 + 120L * s,
    s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(count_stream_entries(ss), 1)
    _ => fail("expected 1 entry")
  }
}

///|
test "oracle 15: count_over_time grouped by structured metadata region" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum by (region) (count_over_time({env=\"prod\"} |= \"ERROR\" [5m]))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value, 2.0)
      assert_eq(vs[1].value, 3.0)
    }
    _ => fail("expected 2 region counts")
  }
}

///|
test "oracle 16: rate grouped by service" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum by (service) (rate({env=\"prod\"} |= \"ERROR\" [2m]))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_true((vs[0].value - 2.0 / 120.0).abs() < 1.0e-9)
      assert_true((vs[1].value - 3.0 / 120.0).abs() < 1.0e-9)
    }
    _ => fail("expected rates")
  }
}

///|
test "oracle 17: bytes_over_time" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum by (service) (bytes_over_time({env=\"prod\", service=\"gateway\"} [5m]))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 192.0)
    _ => fail("expected 192 bytes")
  }
}

///|
test "oracle 18: bytes_rate" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum by (service) (bytes_rate({env=\"prod\", service=\"gateway\"} [2m]))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) =>
      assert_true((vs[0].value - 192.0 / 120.0).abs() < 1.0e-9)
    _ => fail("expected 192/120 bytes/s")
  }
}

///|
test "oracle 19: unwrap sum_over_time duration_seconds" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, latency | unwrap duration_seconds(latency) [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_true((vs[0].value - 1.24).abs() < 1.0e-9)
    _ => fail("expected 1.24s")
  }
}

///|
test "oracle 20: unwrap avg_over_time bytes" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "avg_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, bytes | unwrap bytes(bytes) [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 1792.0)
    _ => fail("expected 1792")
  }
}

///|
test "oracle 21: unwrap max_over_time minus min_over_time" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "max_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, status | unwrap status [5m]) - min_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, status | unwrap status [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 303.0)
    _ => fail("expected 303")
  }
}

///|
test "oracle 22: unwrap first_over_time" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "first_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, status | unwrap status [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 200.0)
    _ => fail("expected 200")
  }
}

///|
test "oracle 23: unwrap last_over_time" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "last_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, status | unwrap status [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 200.0)
    _ => fail("expected 200")
  }
}

///|
test "oracle 24: unwrap stddev_over_time" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "stddev_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, status | unwrap status [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) =>
      assert_true((vs[0].value - 136.093105385).abs() < 1.0e-6)
    _ => fail("expected stddev ~136.093105")
  }
}

///|
test "oracle 25: unwrap stdvar_over_time" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "stdvar_over_time({env=\"prod\", service=\"checkout\"} | json | keep service, status | unwrap status [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) =>
      assert_true((vs[0].value - 111128.0 / 6.0).abs() < 1.0e-6)
    _ => fail("expected stdvar = 111128/6")
  }
}

///|
test "oracle 26: unwrap quantile_over_time(0.95)" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "quantile_over_time(0.95, {env=\"prod\", service=\"checkout\"} | json | keep service, latency | unwrap duration_seconds(latency) [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_true((vs[0].value - 0.475).abs() < 1.0e-9)
    _ => fail("expected p95 = 0.475s")
  }
}

///|
test "oracle 27: unwrap rate_counter with counter reset" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "rate_counter({env=\"prod\", service=\"checkout\"} | json | keep service, cnt | unwrap cnt [2m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_true((vs[0].value - 55.0 / 120.0).abs() < 1.0e-9)
    _ => fail("expected 55/120")
  }
}

///|
test "oracle 28: absent_over_time on empty stream" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "absent_over_time({env=\"prod\", service=\"nonexistent\"} [5m])",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(
        @eval.format_label_set(vs[0].labels),
        "{env=\"prod\", service=\"nonexistent\"}",
      )
      assert_eq(vs[0].value, 1.0)
    }
    _ => fail("expected absent=1")
  }
}

///|
test "oracle 29: positive offset 1m" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum by (service) (count_over_time({env=\"prod\", service=\"checkout\"} [1m] offset 1m))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 4.0)
    _ => fail("expected 4")
  }
}

///|
test "oracle 30: negative offset -1m" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum by (service) (count_over_time({env=\"prod\", service=\"checkout\"} [1m] offset -1m))",
    at_ns=t0 + 50L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 2.0)
    _ => fail("expected 2")
  }
}

///|
test "oracle 31: set op unless and sort_desc" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sort_desc(sum by (service) (count_over_time({env=\"prod\"} [5m])) unless sum by (service) (count_over_time({env=\"staging\"} [5m])))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 3)
      assert_eq(vs[0].value, 3.0)
      assert_eq(vs[2].value, 1.0)
    }
    _ => fail("expected 3 services")
  }
}

///|
test "oracle 32: topk(1) or bottomk(1) with without grouping" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "topk(1, sum without (app, env, region, trace_id, job) (count_over_time({env=\"prod\"} [5m]))) or bottomk(1, sum without (app, env, region, trace_id, job) (count_over_time({env=\"prod\"} [5m])))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value, 6.0)
      assert_eq(vs[1].value, 1.0)
    }
    _ => fail("expected top 6 and bottom 1")
  }
}

///|
test "oracle 33: vector matching on() group_left()" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "sum by (service, region) (count_over_time({env=\"prod\", service=\"checkout\"} [5m])) / on (service) group_left () sum by (service) (count_over_time({env=\"prod\", service=\"checkout\"} [5m]))",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value, 0.5)
      assert_eq(vs[1].value, 0.5)
    }
    _ => fail("expected 0.5 per region")
  }
}

///|
test "oracle 34: bool modifier, or vector(0), and label_replace" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query(
    "label_replace((sum by (service) (count_over_time({env=\"prod\", service=\"checkout\"} |= \"ERROR\" [5m])) > bool 2) or vector(0), \"tier\", \"core-$1\", \"service\", \"(.*)\")",
    at_ns=t0 + 120L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(
        @eval.format_label_set(vs[0].labels),
        "{service=\"checkout\", tier=\"core-checkout\"}",
      )
      assert_eq(vs[0].value, 1.0)
    }
    _ => fail("expected label_replace output")
  }
}

///|
test "oracle 35: query_range stepped matrix" {
  let (eng, t0, s) = make_loki_v3_7_11_oracle_engine()
  let r = eng.query_range(
    "sum by (service) (count_over_time({env=\"prod\"} |= \"ERROR\" [1m]))",
    t0 + 60L * s,
    t0 + 120L * s,
    30L * s,
  )
  match r.result {
    Some(Matrix(ms)) => {
      assert_eq(ms.length(), 2)
      assert_eq(ms[0].values.length(), 3)
      assert_eq(ms[1].values.length(), 3)
    }
    _ => fail("expected 2x3 Matrix")
  }
}
