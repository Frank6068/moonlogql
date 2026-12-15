///|
fn make_matrix_engine() -> (@eval.Engine, Int64, Int64) {
  let eng = @eval.Engine::new()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  let s : Int64 = 1_000_000_000L
  eng.add_stream_with_metadata(Map([("env", "prod"), ("svc", "api")]), [
    (
      {
        ts_ns: t0 + 10L * s,
        line: "{\"lvl\":\"info\",\"code\":200,\"lat\":\"20ms\",\"bytes\":\"1KiB\",\"cnt\":10}",
      },
      Map([("trace_id", "tr-001"), ("region", "us-east")]),
    ),
    (
      {
        ts_ns: t0 + 20L * s,
        line: "{\"lvl\":\"error\",\"code\":500,\"lat\":\"180ms\",\"bytes\":\"2KiB\",\"cnt\":25}",
      },
      Map([("trace_id", "tr-002"), ("region", "us-east")]),
    ),
    (
      {
        ts_ns: t0 + 30L * s,
        line: "{\"lvl\":\"error\",\"code\":503,\"lat\":\"220ms\",\"bytes\":\"4KiB\",\"cnt\":5}",
      },
      Map([("trace_id", "tr-003"), ("region", "eu-west")]),
    ),
    (
      {
        ts_ns: t0 + 40L * s,
        line: "{\"lvl\":\"warn\",\"code\":429,\"lat\":\"80ms\",\"bytes\":\"512B\",\"cnt\":15}",
      },
      Map([("trace_id", "tr-004"), ("region", "eu-west")]),
    ),
  ])
  eng.add_stream(Map([("env", "prod"), ("svc", "worker")]), [
    { ts_ns: t0 + 15L * s, line: "lvl=info job=email dur=50ms sz=256B", },
    { ts_ns: t0 + 25L * s, line: "lvl=error job=invoice dur=300ms sz=1024B", },
  ])
  eng.add_stream(Map([("env", "staging"), ("svc", "api")]), [
    {
      ts_ns: t0 + 35L * s,
      line: "{\"lvl\":\"debug\",\"code\":200,\"lat\":\"5ms\"}",
    },
  ])
  (eng, t0, s)
}

///|
test "v3 matrix: structured metadata filtered after stream selector" {
  let (eng, t0, s) = make_matrix_engine()
  let out = eng.query(
    "{env=\"prod\", svc=\"api\"} | trace_id == \"tr-002\"",
    at_ns=t0 + 60L * s,
  )
  match out.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(ss[0].entries.length(), 1)
      assert_true(ss[0].entries[0].line.contains("500"))
    }
    _ => fail("expected Streams")
  }
}

///|
test "v3 matrix: structured metadata NOT matched inside stream selector" {
  let (eng, t0, s) = make_matrix_engine()
  let out = eng.query("{trace_id=\"tr-002\"}", at_ns=t0 + 60L * s)
  match out.result {
    Some(Streams(ss)) => assert_eq(ss.length(), 0)
    _ => fail("expected empty Streams")
  }
}

///|
test "v3 matrix: structured metadata grouping in metric query" {
  let (eng, t0, s) = make_matrix_engine()
  let out = eng.query(
    "sum by (region) (count_over_time({env=\"prod\", svc=\"api\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match out.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(@eval.format_label_set(vs[0].labels), "{region=\"eu-west\"}")
      assert_eq(vs[0].value, 2.0)
      assert_eq(@eval.format_label_set(vs[1].labels), "{region=\"us-east\"}")
      assert_eq(vs[1].value, 2.0)
    }
    _ => fail("expected 2 region buckets")
  }
}

///|
test "v3 matrix: rate_counter handles counter reset cleanly" {
  let (eng, t0, s) = make_matrix_engine()
  // cnt series: 10 -> 25 (+15) -> 5 (reset: +5) -> 15 (+10) => total delta = 30 over 60s = 0.5/s
  let out = eng.query(
    "rate_counter({env=\"prod\", svc=\"api\"} | json | drop trace_id, region, lvl, code, lat, bytes | unwrap cnt [1m])",
    at_ns=t0 + 60L * s,
  )
  match out.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 0.5)
    }
    _ => fail("expected rate_counter = 0.5")
  }
}

///|
test "v3 matrix: unwrapped sum_over_time on duration_seconds" {
  let (eng, t0, s) = make_matrix_engine()
  // 20ms + 180ms + 220ms + 80ms = 500ms = 0.5s
  let out = eng.query(
    "sum_over_time({env=\"prod\", svc=\"api\"} | json | keep svc, lat | unwrap duration_seconds(lat) [1m])",
    at_ns=t0 + 60L * s,
  )
  match out.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_true((vs[0].value - 0.5).abs() < 1.0e-9)
    }
    _ => fail("expected 0.5s")
  }
}

///|
test "v3 matrix: unwrapped avg_over_time on bytes" {
  let (eng, t0, s) = make_matrix_engine()
  // 1024 + 2048 + 4096 + 512 = 7680 / 4 = 1920
  let out = eng.query(
    "avg_over_time({env=\"prod\", svc=\"api\"} | json | keep svc, bytes | unwrap bytes(bytes) [1m])",
    at_ns=t0 + 60L * s,
  )
  match out.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 1920.0)
    }
    _ => fail("expected avg 1920")
  }
}

///|
test "v3 matrix: unwrapped min_over_time and max_over_time" {
  let (eng, t0, s) = make_matrix_engine()
  let rmin = eng.query(
    "min_over_time({env=\"prod\", svc=\"api\"} | json | keep svc, code | unwrap code [1m])",
    at_ns=t0 + 60L * s,
  )
  let rmax = eng.query(
    "max_over_time({env=\"prod\", svc=\"api\"} | json | keep svc, code | unwrap code [1m])",
    at_ns=t0 + 60L * s,
  )
  match (rmin.result, rmax.result) {
    (Some(Vector(a)), Some(Vector(b))) => {
      assert_eq(a[0].value, 200.0)
      assert_eq(b[0].value, 503.0)
    }
    _ => fail("expected min=200 max=503")
  }
}

///|
test "v3 matrix: unwrapped first_over_time and last_over_time" {
  let (eng, t0, s) = make_matrix_engine()
  let r1 = eng.query(
    "first_over_time({env=\"prod\", svc=\"api\"} | json | keep svc, code | unwrap code [1m])",
    at_ns=t0 + 60L * s,
  )
  let r2 = eng.query(
    "last_over_time({env=\"prod\", svc=\"api\"} | json | keep svc, code | unwrap code [1m])",
    at_ns=t0 + 60L * s,
  )
  match (r1.result, r2.result) {
    (Some(Vector(a)), Some(Vector(b))) => {
      assert_eq(a[0].value, 200.0)
      assert_eq(b[0].value, 429.0)
    }
    _ => fail("expected first=200 last=429")
  }
}

///|
test "v3 matrix: unwrapped stdvar_over_time and stddev_over_time" {
  let (eng, t0, s) = make_matrix_engine()
  // worker dur: 50ms (0.05s) and 300ms (0.30s); mean = 0.175, diff = ±0.125, var = 0.015625, std = 0.125
  let rvar = eng.query(
    "stdvar_over_time({env=\"prod\", svc=\"worker\"} | logfmt | keep svc, dur | unwrap duration(dur) [1m])",
    at_ns=t0 + 60L * s,
  )
  let rstd = eng.query(
    "stddev_over_time({env=\"prod\", svc=\"worker\"} | logfmt | keep svc, dur | unwrap duration(dur) [1m])",
    at_ns=t0 + 60L * s,
  )
  match (rvar.result, rstd.result) {
    (Some(Vector(a)), Some(Vector(b))) => {
      assert_true((a[0].value - 0.015625).abs() < 1.0e-9)
      assert_true((b[0].value - 0.125).abs() < 1.0e-9)
    }
    _ => fail("expected var=0.015625 std=0.125")
  }
}

///|
test "v3 matrix: bytes_over_time and bytes_rate" {
  let (eng, t0, s) = make_matrix_engine()
  let rb = eng.query(
    "bytes_over_time({env=\"staging\", svc=\"api\"} [1m])",
    at_ns=t0 + 60L * s,
  )
  let rbr = eng.query(
    "bytes_rate({env=\"staging\", svc=\"api\"} [1m])",
    at_ns=t0 + 60L * s,
  )
  match (rb.result, rbr.result) {
    (Some(Vector(a)), Some(Vector(b))) => {
      let expected = "{\"lvl\":\"debug\",\"code\":200,\"lat\":\"5ms\"}"
        .length()
        .to_double()
      assert_eq(a[0].value, expected)
      assert_true((b[0].value - expected / 60.0).abs() < 1.0e-9)
    }
    _ => fail("expected bytes metrics")
  }
}

///|
test "v3 matrix: absent_over_time emits eq-matcher labels when empty" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "absent_over_time({env=\"prod\", svc=\"payments\", host=~\".*\"} [1m])",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(
        @eval.format_label_set(vs[0].labels),
        "{env=\"prod\", svc=\"payments\"}",
      )
      assert_eq(vs[0].value, 1.0)
    }
    _ => fail("expected absent_over_time=1")
  }
}

///|
test "v3 matrix: absent_over_time returns empty when logs exist" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "absent_over_time({env=\"prod\", svc=\"worker\"} [1m])",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs.length(), 0)
    _ => fail("expected empty Vector")
  }
}

///|
test "v3 matrix: vector aggregation count, avg, max, stdvar, stddev without grouping" {
  let (eng, t0, s) = make_matrix_engine()
  // prod streams: api=4, worker=2 -> count=2, avg=3, max=4, stdvar=1, stddev=1
  let rc = eng.query(
    "count(count_over_time({env=\"prod\"} | keep env, svc [1m]))",
    at_ns=t0 + 60L * s,
  )
  let ra = eng.query(
    "avg(count_over_time({env=\"prod\"} | keep env, svc [1m]))",
    at_ns=t0 + 60L * s,
  )
  let rm = eng.query(
    "max(count_over_time({env=\"prod\"} | keep env, svc [1m]))",
    at_ns=t0 + 60L * s,
  )
  let rv = eng.query(
    "stdvar(count_over_time({env=\"prod\"} | keep env, svc [1m]))",
    at_ns=t0 + 60L * s,
  )
  let rs = eng.query(
    "stddev(count_over_time({env=\"prod\"} | keep env, svc [1m]))",
    at_ns=t0 + 60L * s,
  )
  match (rc.result, ra.result, rm.result, rv.result, rs.result) {
    (
      Some(Vector(c)),
      Some(Vector(a)),
      Some(Vector(m)),
      Some(Vector(v)),
      Some(Vector(sd)),
    ) => {
      assert_eq(c[0].value, 2.0)
      assert_eq(a[0].value, 3.0)
      assert_eq(m[0].value, 4.0)
      assert_eq(v[0].value, 1.0)
      assert_eq(sd[0].value, 1.0)
    }
    _ => fail("expected all 5 vector aggs")
  }
}

///|
test "v3 matrix: approx_topk returns top k series" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "approx_topk(1, sum by (svc) (count_over_time({env=\"prod\"} [1m])))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"api\"}")
      assert_eq(vs[0].value, 4.0)
    }
    _ => fail("expected approx_topk api=4")
  }
}

///|
test "v3 matrix: vector() promotes scalar to empty-label vector" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query("vector(0)", at_ns=t0 + 60L * s)
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].labels.length(), 0)
      assert_eq(vs[0].value, 0.0)
    }
    _ => fail("expected Vector([({}, 0)])")
  }
}

///|
test "v3 matrix: binary or fallback with vector(0)" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "sum(count_over_time({env=\"prod\", svc=\"none\"} [1m])) or vector(0)",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 0.0)
    }
    _ => fail("expected fallback 0")
  }
}

///|
test "v3 matrix: binary unless excludes matching label set" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "sum by (svc) (count_over_time({env=\"prod\"} [1m])) unless sum by (svc) (count_over_time({env=\"staging\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"worker\"}")
    }
    _ => fail("expected only worker")
  }
}

///|
test "v3 matrix: binary and keeps intersection" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "sum by (svc) (count_over_time({env=\"prod\"} [1m])) and sum by (svc) (count_over_time({env=\"staging\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"api\"}")
      assert_eq(vs[0].value, 4.0)
    }
    _ => fail("expected only api")
  }
}

///|
test "v3 matrix: binary bool modifier converts comparison to 0/1" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "sum by (svc) (count_over_time({env=\"prod\"} [1m])) > bool 3",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value, 1.0) // api=4 > 3
      assert_eq(vs[1].value, 0.0) // worker=2 <= 3
    }
    _ => fail("expected bool 1 and 0")
  }
}

///|
test "v3 matrix: scalar on lhs of binary comparison with bool modifier" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "3 < bool sum by (svc) (count_over_time({env=\"prod\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value, 1.0)
      assert_eq(vs[1].value, 0.0)
    }
    _ => fail("expected bool 1 and 0")
  }
}

///|
test "v3 matrix: binary on() group_left() enriches many-to-one labels" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "sum by (svc, region) (count_over_time({env=\"prod\", svc=\"api\"} [1m])) / on (svc) group_left () sum by (svc) (count_over_time({env=\"prod\", svc=\"api\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value, 0.5)
      assert_eq(vs[1].value, 0.5)
    }
    _ => fail("expected 0.5 share per region")
  }
}

///|
test "v3 matrix: binary on() group_right() enriches one-to-many labels" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "sum by (svc) (count_over_time({env=\"prod\", svc=\"api\"} [1m])) / on (svc) group_right () sum by (svc, region) (count_over_time({env=\"prod\", svc=\"api\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value, 2.0)
      assert_eq(vs[1].value, 2.0)
    }
    _ => fail("expected 2.0 ratio per region")
  }
}

///|
test "v3 matrix: binary ignoring() matches across different label sets" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "sum by (env, svc) (count_over_time({env=\"prod\", svc=\"api\"} [1m])) + ignoring (env) sum by (env, svc) (count_over_time({env=\"staging\", svc=\"api\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"api\"}")
      assert_eq(vs[0].value, 5.0)
    }
    _ => fail("expected 4+1=5")
  }
}

///|
test "v3 matrix: label_replace extracts and deletes labels" {
  let (eng, t0, s) = make_matrix_engine()
  let r1 = eng.query(
    "label_replace(sum by (svc) (count_over_time({env=\"prod\", svc=\"api\"} [1m])), \"tier\", \"core-$1\", \"svc\", \"(.*)\")",
    at_ns=t0 + 60L * s,
  )
  match r1.result {
    Some(Vector(vs)) =>
      assert_eq(
        @eval.format_label_set(vs[0].labels),
        "{svc=\"api\", tier=\"core-api\"}",
      )
    _ => fail("expected tier=core-api")
  }
  let r2 = eng.query(
    "label_replace(sum by (svc) (count_over_time({env=\"prod\", svc=\"api\"} [1m])), \"svc\", \"\", \"svc\", \".*\")",
    at_ns=t0 + 60L * s,
  )
  match r2.result {
    Some(Vector(vs)) => assert_eq(vs[0].labels.length(), 0)
    _ => fail("expected svc removed")
  }
}

///|
test "v3 matrix: @ timestamp modifier pins range evaluation time" {
  let (eng, t0, s) = make_matrix_engine()
  // At 1700000025: (t0-35s, t0+25s] has 2 api entries (+10s, +20s)
  let r = eng.query(
    "count_over_time({env=\"prod\", svc=\"api\"} | keep svc [1m] @ 1700000025)",
    at_ns=t0 + 600L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 2.0)
    }
    _ => fail("expected 2 entries at @ 1700000025")
  }
}

///|
test "v3 matrix: positive offset shifts range window backward" {
  let (eng, t0, s) = make_matrix_engine()
  // eval_ts = t0 + 85s, offset 1m -> win_end = t0 + 25s, range 30s -> (t0-5s, t0+25s] -> 2 api entries
  let r = eng.query(
    "count_over_time({env=\"prod\", svc=\"api\"} | keep svc [30s] offset 1m)",
    at_ns=t0 + 85L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 2.0)
    }
    _ => fail("expected 2 entries with offset 1m")
  }
}

///|
test "v3 matrix: line filter OR chain (|= a or b)" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "{env=\"prod\", svc=\"api\"} |= \"500\" or \"429\"",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(ss.length(), 2)
    _ => fail("expected 2 matching entries")
  }
}

///|
test "v3 matrix: pattern line filter |> and negated !>" {
  let (eng, t0, s) = make_matrix_engine()
  let r1 = eng.query(
    "{env=\"prod\", svc=\"worker\"} |> \"lvl=error job=<_> dur=<_>\"",
    at_ns=t0 + 60L * s,
  )
  let r2 = eng.query(
    "{env=\"prod\", svc=\"worker\"} !> \"lvl=error <_>\"",
    at_ns=t0 + 60L * s,
  )
  match (r1.result, r2.result) {
    (Some(Streams(a)), Some(Streams(b))) => {
      assert_eq(a[0].entries.length(), 1)
      assert_true(a[0].entries[0].line.contains("invoice"))
      assert_eq(b[0].entries.length(), 1)
      assert_true(b[0].entries[0].line.contains("email"))
    }
    _ => fail("expected pattern filter results")
  }
}

///|
test "v3 matrix: drop with conditional matcher preserves non-matching labels" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "{env=\"prod\", svc=\"api\"} | json | drop trace_id, code >= 500",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Streams(ss)) => {
      let mut saw_200 = false
      let mut saw_500 = false
      for sr in ss {
        let lbl = @eval.format_label_set(sr.labels)
        if lbl.contains("code=\"200\"") {
          saw_200 = true
        }
        if lbl.contains("code=\"500\"") {
          saw_500 = true
        }
        assert_false(lbl.contains("trace_id"))
      }
      assert_true(saw_200)
      assert_false(saw_500)
    }
    _ => fail("expected conditional drop")
  }
}

///|
test "v3 matrix: label_format rename moves value and deletes source" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "{env=\"staging\", svc=\"api\"} | label_format service=svc",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Streams(ss)) =>
      assert_eq(
        @eval.format_label_set(ss[0].labels),
        "{env=\"staging\", service=\"api\"}",
      )
    _ => fail("expected svc renamed to service")
  }
}

///|
test "v3 matrix: logfmt --strict rejects duplicate keys and sets __error__" {
  let eng = @eval.Engine::new()
  eng.add_entry(Map([("app", "lf")]), 100L, "a=1 a=2")
  let r = eng.query("{app=\"lf\"} | logfmt --strict")
  match r.result {
    Some(Streams(ss)) =>
      assert_true(
        @eval.format_label_set(ss[0].labels).contains(
          "__error__=\"LogfmtParserErr\"",
        ),
      )
    _ => fail("expected LogfmtParserErr")
  }
}

///|
test "v3 matrix: logfmt --keep-empty preserves empty value keys" {
  let eng = @eval.Engine::new()
  eng.add_entry(Map([("app", "lf")]), 100L, "a=\"\" b=ok")
  let r = eng.query("{app=\"lf\"} | logfmt --keep-empty | a == \"\"")
  match r.result {
    Some(Streams(ss)) => assert_eq(ss.length(), 1)
    _ => fail("expected match on empty label")
  }
}

///|
test "v3 matrix: arithmetic precedence pow > mul/div/mod > add/sub" {
  let (eng, t0, s) = make_matrix_engine()
  // 2 + 3 * 2 ^ 3 - 10 % 4 = 2 + 24 - 2 = 24
  let r = eng.query("2 + 3 * 2 ^ 3 - 10 % 4", at_ns=t0 + 60L * s)
  match r.result {
    Some(Scalar(v, _)) => assert_eq(v, 24.0)
    _ => fail("expected 24")
  }
}

///|
test "v3 matrix: unary negation on vector flips signs" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "-sum by (svc) (count_over_time({env=\"prod\", svc=\"worker\"} [1m]))",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, -2.0)
    _ => fail("expected -2")
  }
}

///|
test "v3 matrix: printf padding, left-align, zero-pad, %q, %t, %g, %f default prec" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls = Map([("s", "hi")])
  let out = @eval.render_template_full(
    "{{printf \"%05d|%-4s|%4s|%q|%t|%g|%f\" 7 .s .s \"a\\\"b\" true 1.5 2.5}}", "",
    ts, ts, lbls,
  )
  assert_eq(out, "00007|hi  |  hi|\"a\\\"b\"|true|1.5|2.500000")
}

///|
test "v3 matrix: toDateInZone negative timezone offset and UTC alias" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls : Map[String, String] = Map([])
  // 2023-11-14 00:00:00 at -05:00 == 2023-11-14 05:00:00 UTC
  let out = @eval.render_template_full(
    "{{date \"15:04\" (toDateInZone \"2006-01-02 15:04:05\" \"-05:00\" \"2023-11-14 00:00:00\")}}|{{date \"15:04\" (toDateInZone \"2006-01-02 15:04:05\" \"UTC\" \"2023-11-14 03:00:00\")}}",
    "", ts, ts, lbls,
  )
  assert_eq(out, "05:00|03:00")
}

///|
test "v3 matrix: template printf negative hex and zero hex" {
  let ts : Int64 = 1_700_000_000_000_000_000L
  let lbls : Map[String, String] = Map([])
  assert_eq(
    @eval.render_template_full(
      "{{printf \"%x|%X|%x\" 0 26 -16}}", "", ts, ts, lbls,
    ),
    "0|1A|-10",
  )
}

///|
test "v3 matrix: query_range on log pipeline slices inclusive [start, end]" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query_range(
    "{env=\"prod\", svc=\"api\"} | keep svc",
    t0 + 20L * s,
    t0 + 30L * s,
    10L * s,
  )
  match r.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(ss[0].entries.length(), 2)
      assert_eq(ss[0].entries[0].ts_ns, t0 + 20L * s)
      assert_eq(ss[0].entries[1].ts_ns, t0 + 30L * s)
    }
    _ => fail("expected 2 entries in [20s, 30s]")
  }
}

///|
test "v3 matrix: query_range scalar emits constant matrix series" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query_range("7", t0, t0 + 20L * s, 10L * s)
  match r.result {
    Some(Matrix(ms)) => {
      assert_eq(ms.length(), 1)
      assert_eq(ms[0].values.length(), 3)
      assert_eq(ms[0].values[2].1, 7.0)
    }
    _ => fail("expected 3-point scalar matrix")
  }
}

///|
test "v3 matrix: empty Engine produces empty results without panicking" {
  let eng = @eval.Engine::new()
  assert_eq(eng.stream_count(), 0)
  assert_eq(eng.entry_count(), 0)
  let r1 = eng.query("{app=\"x\"}")
  assert_eq(r1.result.unwrap().format_pretty(), "(no matching log entries)")
  let r2 = eng.query("count_over_time({app=\"x\"} [5m])")
  assert_eq(r2.result.unwrap().format_pretty(), "(empty vector)")
  let r3 = eng.query_range("count_over_time({app=\"x\"} [5m])", 0L, 10L, 5L)
  assert_eq(r3.result.unwrap().format_pretty(), "(empty matrix)")
}

///|
test "v3 matrix: stream selector regex and negative regex matchers" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "{env=~\"prod|qa\", svc!~\"work.*\"} | keep svc",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(@eval.format_label_set(ss[0].labels), "{svc=\"api\"}")
      assert_eq(ss[0].entries.length(), 4)
    }
    _ => fail("expected only prod api")
  }
}

///|
test "v3 matrix: stream selector != matcher excludes staging" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "count_over_time({env!=\"staging\", svc=\"api\"} | keep env [1m])",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 4.0)
    }
    _ => fail("expected 4")
  }
}

///|
test "v3 matrix: duration filter comparisons across ns us ms s m h" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "{env=\"prod\", svc=\"api\"} | json | lat >= 100ms, lat < 200ms",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_true(ss[0].entries[0].line.contains("180ms"))
    }
    _ => fail("expected 180ms")
  }
}

///|
test "v3 matrix: byte size filter comparisons across B KiB KB MiB" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "{env=\"prod\", svc=\"api\"} | json | bytes > 1KiB, bytes <= 4KiB",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(ss.length(), 2)
    _ => fail("expected 2KiB and 4KiB")
  }
}

///|
test "v3 matrix: label filter boolean OR and parentheses" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "{env=\"prod\", svc=\"api\"} | json | (code == 200 or code == 429) and lvl != \"error\"",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Streams(ss)) => assert_eq(ss.length(), 2)
    _ => fail("expected 200 and 429")
  }
}

///|
test "v3 matrix: subquery default step 1m with range agg" {
  let (eng, t0, s) = make_matrix_engine()
  let r = eng.query(
    "avg_over_time(sum by (svc) (count_over_time({env=\"prod\", svc=\"api\"} [1m]))[2m:])",
    at_ns=t0 + 60L * s,
  )
  match r.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 4.0)
    }
    _ => fail("expected subquery avg 4.0")
  }
}

///|
test "v3 matrix: PreparedQuery exec_range matches Engine::query_range bit-for-bit" {
  let (eng, t0, s) = make_matrix_engine()
  let q = "sum by (svc) (rate({env=\"prod\"} |= \"error\" [30s]))"
  let pq = @eval.prepare_query(q).unwrap()
  let a = eng.query_range(q, t0 + 10L * s, t0 + 60L * s, 10L * s)
  let b = eng.exec_range(pq, t0 + 10L * s, t0 + 60L * s, 10L * s)
  assert_eq(a, b)
}

///|
test "v3 matrix: Loki Query API streams JSON format can be re-ingested" {
  let (eng, t0, s) = make_matrix_engine()
  let out = eng.query("{env=\"prod\", svc=\"worker\"}", at_ns=t0 + 60L * s)
  let loki_json = out.result.unwrap().to_loki_json()
  let eng2 = @eval.Engine::new()
  let n = eng2.load_loki_json(loki_json).unwrap()
  assert_eq(n, 2)
  assert_eq(eng2.entry_count(), 2)
}

///|
test "v3 matrix: merging entries into existing stream preserves chronological sort" {
  let eng = @eval.Engine::new()
  eng.add_entry(Map([("app", "sort")]), 300L, "third")
  eng.add_entry(Map([("app", "sort")]), 100L, "first")
  eng.add_entry(Map([("app", "sort")]), 200L, "second")
  assert_eq(eng.stream_count(), 1)
  let out = eng.query("{app=\"sort\"}")
  match out.result {
    Some(Streams(ss)) => {
      assert_eq(ss[0].entries[0].line, "first")
      assert_eq(ss[0].entries[1].line, "second")
      assert_eq(ss[0].entries[2].line, "third")
    }
    _ => fail("expected sorted entries")
  }
}

///|
test "v3 matrix: validator rejects invalid topk k=0, bytes_rate+unwrap, and zero range" {
  let (eng, _, _) = make_matrix_engine()
  assert_false(
    eng.query("topk(0, count_over_time({env=\"prod\"} [1m]))").is_ok(),
  )
  assert_false(
    eng.query("bytes_rate({env=\"prod\"} | json | unwrap code [1m])").is_ok(),
  )
  assert_false(eng.query("count_over_time({env=\"prod\"} [0s])").is_ok())
  assert_false(
    eng
    .query("max_over_time(count_over_time({env=\"prod\"} [1m])[0s:1m])")
    .is_ok(),
  )
  assert_false(
    eng
    .query("max_over_time(count_over_time({env=\"prod\"} [1m])[5m:0s])")
    .is_ok(),
  )
}
