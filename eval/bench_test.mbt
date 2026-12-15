///|
fn make_bench_engine(n_per_stream : Int32) -> @eval.Engine {
  let eng = @eval.Engine::new()
  let base_ts : Int64 = 1_700_000_000_000_000_000L
  let step_ns : Int64 = 1_000_000_000L // 1s between log entries
  let services = ["auth", "billing", "checkout", "search"]
  for sidx = 0; sidx < services.length(); sidx = sidx + 1 {
    let svc = services[sidx]
    let entries : Array[@eval.LogEntry] = []
    for i = 0; i < n_per_stream; i = i + 1 {
      let ts = base_ts + i.to_int64() * step_ns
      let status = if i % 10 == 0 {
        503
      } else if i % 4 == 0 {
        404
      } else {
        200
      }
      let level = if status >= 500 {
        "ERROR"
      } else if status >= 400 {
        "WARN"
      } else {
        "INFO"
      }
      let latency = 12 + (i * 7 + sidx * 13) % 240
      let ip_last = 10 + i % 200
      let line = "{\"level\":\"\{level}\",\"service\":\"\{svc}\",\"status\":\{status},\"latency\":\"\{latency}ms\",\"client_ip\":\"10.0.1.\{ip_last}\",\"msg\":\"request completed\"}"
      entries.push({ ts_ns: ts, line, })
    }
    eng.add_stream(
      Map([("env", "prod"), ("app", "api"), ("service", svc)]),
      entries,
    )
  }
  eng
}

///|
fn make_pattern_bench_engine(n : Int32) -> @eval.Engine {
  let eng = @eval.Engine::new()
  let base_ts : Int64 = 1_700_000_000_000_000_000L
  let entries : Array[@eval.LogEntry] = []
  for i = 0; i < n; i = i + 1 {
    let ts = base_ts + i.to_int64() * 1_000_000_000L
    let method_s = if i % 2 == 0 { "GET" } else { "POST" }
    let status = if i % 5 == 0 { 502 } else { 200 }
    let ip = if i % 3 == 0 {
      "10.24.0.\{i % 250}"
    } else {
      "192.168.1.\{i % 250}"
    }
    let lat = 5 + i % 120
    entries.push({
      ts_ns: ts,
      line: "\{ip} - \{method_s} /v1/orders/\{i} \{status} \{lat}ms",
    })
  }
  eng.add_stream(Map([("app", "gateway"), ("env", "prod")]), entries)
  eng
}

///|
test "bench: parse + validate + prepare complex metric query" (b : @bench.T) {
  let q = "topk(5, sum by (service) (quantile_over_time(0.95, {env=\"prod\", app=~\"api|gateway\"} |= \"request\" != \"health\" | json | status >= 500 | unwrap duration_seconds(latency) [5m])))"
  b.bench(fn() { b.keep(@eval.prepare_query(q)) })
}

///|
test "bench: log pipeline 1000 entries (unprepared Engine::query)" (
  b : @bench.T,
) {
  let eng = make_bench_engine(250) // 4 streams x 250 = 1000 entries
  let q = "{env=\"prod\", app=~\"api|web\"} |= \"ERROR\" | json | client_ip == ip(\"10.0.0.0/8\") | status >= 500 | line_format \"[{{.service | upper}}] {{.status}} {{.latency}}\""
  b.bench(fn() { b.keep(eng.query(q)) })
}

///|
test "bench: log pipeline 1000 entries (pre-compiled PreparedQuery::exec)" (
  b : @bench.T,
) {
  let eng = make_bench_engine(250) // 4 streams x 250 = 1000 entries
  let q = "{env=\"prod\", app=~\"api|web\"} |= \"ERROR\" | json | client_ip == ip(\"10.0.0.0/8\") | status >= 500 | line_format \"[{{.service | upper}}] {{.status}} {{.latency}}\""
  let prepared = @eval.prepare_query(q).unwrap()
  b.bench(fn() { b.keep(eng.exec(prepared)) })
}

///|
test "bench: pattern + IP + regex + template pipeline 1000 entries" (
  b : @bench.T,
) {
  let eng = make_pattern_bench_engine(1000)
  let q = "{app=\"gateway\"} |~ \"POST|GET\" |= ip(\"10.0.0.0/8\") | pattern \"<ip> - <method> <path> <status> <latency>\" | status >= 500 | line_format \"{{.method}} {{.path}} ({{.status}})\""
  let prepared = @eval.prepare_query(q).unwrap()
  b.bench(fn() { b.keep(eng.exec(prepared)) })
}

///|
test "bench: binary-search range quantile_over_time over 2000 entries" (
  b : @bench.T,
) {
  let eng = make_bench_engine(500) // 4 streams x 500 = 2000 entries spanning 500s
  let q = "quantile_over_time(0.95, {env=\"prod\"} |= \"ERROR\" | json | unwrap duration_seconds(latency) [1m])"
  let prepared = @eval.prepare_query(q).unwrap()
  let at_ns : Int64 = 1_700_000_000_000_000_000L + 499_000_000_000L
  b.bench(fn() { b.keep(eng.exec(prepared, at_ns~)) })
}

///|
test "bench: 20-step query_range matrix over 2000 entries" (b : @bench.T) {
  let eng = make_bench_engine(500) // 4 streams x 500 = 2000 entries
  let q = "sum by (service) (rate({env=\"prod\"} |= \"ERROR\" [1m]))"
  let prepared = @eval.prepare_query(q).unwrap()
  let base_ts : Int64 = 1_700_000_000_000_000_000L
  let start_ns = base_ts + 60_000_000_000L
  let end_ns = base_ts + 440_000_000_000L
  let step_ns : Int64 = 20_000_000_000L // 20 steps
  b.bench(fn() { b.keep(eng.exec_range(prepared, start_ns, end_ns, step_ns)) })
}

///|
test "bench: [5m:1m] subquery over 2000 entries" (b : @bench.T) {
  let eng = make_bench_engine(500)
  let q = "max_over_time(sum by (service) (rate({env=\"prod\"} |= \"ERROR\" [1m]))[5m:1m])"
  let prepared = @eval.prepare_query(q).unwrap()
  let at_ns : Int64 = 1_700_000_000_000_000_000L + 499_000_000_000L
  b.bench(fn() { b.keep(eng.exec(prepared, at_ns~)) })
}

///|
test "bench: alerting rule 10s window over 2000 entries (Engine::query)" (
  b : @bench.T,
) {
  let eng = make_bench_engine(500)
  let q = "sum by (service) (count_over_time({env=\"prod\", app=~\"api|web\"} |= \"ERROR\" | json | client_ip == ip(\"10.0.0.0/8\") [10s]))"
  let at_ns : Int64 = 1_700_000_000_000_000_000L + 499_000_000_000L
  b.bench(fn() { b.keep(eng.query(q, at_ns~)) })
}

///|
test "bench: alerting rule 10s window over 2000 entries (PreparedQuery::exec)" (
  b : @bench.T,
) {
  let eng = make_bench_engine(500)
  let q = "sum by (service) (count_over_time({env=\"prod\", app=~\"api|web\"} |= \"ERROR\" | json | client_ip == ip(\"10.0.0.0/8\") [10s]))"
  let prepared = @eval.prepare_query(q).unwrap()
  let at_ns : Int64 = 1_700_000_000_000_000_000L + 499_000_000_000L
  b.bench(fn() { b.keep(eng.exec(prepared, at_ns~)) })
}
