///|
fn run_and_print(
  engine : @moonlogql.Engine,
  query : String,
  at_ns : Int64,
  show_loki_json~ : Bool = false,
) -> Unit {
  println("  Query : \{query}")
  let out = engine.query(query, at_ns~)
  match out.result {
    Some(res) => {
      println("  Result:")
      let pretty = res.format_pretty()
      for line in pretty.split("\n") {
        println("    \{line}")
      }
      if show_loki_json {
        println("  Loki API JSON:")
        println("    \{res.to_loki_json()}")
      }
    }
    None => {
      println("  Diagnostics:")
      for d in out.diagnostics {
        println("    \{d.format()}")
      }
    }
  }
}

///|
fn main {
  let engine = @moonlogql.new_engine()
  // Base timestamp: 2026-12-09T12:00:00Z in nanoseconds
  let t0 : Int64 = 1_796_817_600_000_000_000L
  let sec : Int64 = 1_000_000_000L

  // 1. Checkout microservice JSON logs (5-minute incident window)
  let checkout_lbls : Map[String, String] = {
    "env": "prod",
    "service": "checkout",
    "cluster": "us-east",
  }
  engine.add_stream(checkout_lbls, [
    {
      ts_ns: t0 + 10L * sec,
      line: "{\"level\":\"info\",\"method\":\"POST\",\"path\":\"/api/payment\",\"status\":200,\"latency_ms\":42,\"msg\":\"payment captured\"}",
    },
    {
      ts_ns: t0 + 45L * sec,
      line: "{\"level\":\"error\",\"method\":\"POST\",\"path\":\"/api/payment\",\"status\":502,\"latency_ms\":310,\"msg\":\"upstream gateway timeout\"}",
    },
    {
      ts_ns: t0 + 90L * sec,
      line: "{\"level\":\"info\",\"method\":\"GET\",\"path\":\"/api/cart\",\"status\":200,\"latency_ms\":18,\"msg\":\"cart loaded\"}",
    },
    {
      ts_ns: t0 + 150L * sec,
      line: "{\"level\":\"error\",\"method\":\"POST\",\"path\":\"/api/payment\",\"status\":503,\"latency_ms\":840,\"msg\":\"payment provider unavailable\"}",
    },
    {
      ts_ns: t0 + 210L * sec,
      line: "{\"level\":\"info\",\"method\":\"POST\",\"path\":\"/api/payment\",\"status\":200,\"latency_ms\":55,\"msg\":\"payment captured\"}",
    },
    {
      ts_ns: t0 + 260L * sec,
      line: "{\"level\":\"error\",\"method\":\"POST\",\"path\":\"/api/payment\",\"status\":500,\"latency_ms\":1200,\"msg\":\"payment ledger write failed\"}",
    },
  ])

  // 2. Auth microservice logfmt logs (with duration values)
  let auth_lbls : Map[String, String] = {
    "env": "prod",
    "service": "auth",
    "cluster": "us-east",
  }
  engine.add_stream(auth_lbls, [
    {
      ts_ns: t0 + 20L * sec,
      line: "level=info method=POST path=/login status=200 latency=15ms msg=\"session created\"",
    },
    {
      ts_ns: t0 + 110L * sec,
      line: "level=error method=POST path=/login status=500 latency=240ms msg=\"redis pool exhausted\"",
    },
    {
      ts_ns: t0 + 240L * sec,
      line: "level=info method=POST path=/refresh status=200 latency=25ms msg=\"token rotated\"",
    },
  ])

  // 3. Nginx edge gateway raw access logs (parsed via `| pattern`)
  let nginx_lbls : Map[String, String] = {
    "env": "prod",
    "service": "nginx",
    "cluster": "edge",
  }
  engine.add_stream(nginx_lbls, [
    {
      ts_ns: t0 + 15L * sec,
      line: "10.0.1.5 - alice [09/Dec/2026:12:00:15 +0000] \"POST /api/payment HTTP/1.1\" 200 512",
    },
    {
      ts_ns: t0 + 50L * sec,
      line: "10.0.1.9 - bob [09/Dec/2026:12:00:50 +0000] \"POST /api/payment HTTP/1.1\" 502 1842",
    },
    {
      ts_ns: t0 + 120L * sec,
      line: "10.0.1.5 - alice [09/Dec/2026:12:02:00 +0000] \"GET /api/cart HTTP/1.1\" 200 2048",
    },
    {
      ts_ns: t0 + 180L * sec,
      line: "10.0.1.12 - carol [09/Dec/2026:12:03:00 +0000] \"POST /api/payment HTTP/1.1\" 503 768",
    },
  ])

  // 4. ANSI-colored worker logs (cleaned via `| decolorize`)
  let worker_lbls : Map[String, String] = { "env": "prod", "service": "worker" }
  engine.add_entry(
    worker_lbls,
    t0 + 200L * sec,
    "\u{1b}[31mERROR\u{1b}[0m job=retry-42 retries=3",
  )

  // 5. Loki v3 packed log with Structured Metadata (`trace_id`, `tenant`)
  engine.add_entry_with_metadata(
    { "env": "prod", "service": "edge-pack" },
    t0 + 250L * sec,
    "{\"_entry\":\"10.0.1.9 - bob \\\"POST /api/payment HTTP/1.1\\\" 503 1842\",\"pod\":\"edge-01\"}",
    { "trace_id": "tr-88a1", "tenant": "acme" },
  )

  let eval_ts = t0 + 300L * sec // end of 5-minute window

  println(
    "======================================================================",
  )
  println(
    "  moonlogql v\{@moonlogql.version()} — Pure MoonBit Grafana Loki v3.7.11 LogQL Engine",
  )
  println(
    "  Loaded \{engine.stream_count()} streams / \{engine.entry_count()} log entries",
  )
  println(
    "======================================================================",
  )
  println("")

  println(
    "[Case 1] Log Pipeline: JSON Extraction + Numeric Filter + Line Format",
  )
  run_and_print(
    engine, "{env=\"prod\", service=\"checkout\"} |= \"payment\" | json | status >= 500 | line_format \"[{{.status}}] {{.method}} {{.path}} ({{.latency_ms}}ms): {{.msg}}\"",
    eval_ts,
  )
  println("")

  println("[Case 2] Log-to-Metric: 5m Error Rate (logs/sec) Grouped by Service")
  run_and_print(
    engine, "sum by (service) (rate({env=\"prod\", service=~\"checkout|auth\"} |~ \"50[0-9]\" [5m]))",
    eval_ts,
  )
  println("")

  println(
    "[Case 3] Unwrapped Metric Aggregation: P95 Checkout Latency & Avg Auth Duration",
  )
  run_and_print(
    engine, "quantile_over_time(0.95, {env=\"prod\", service=\"checkout\"} | json latency_ms | unwrap latency_ms [5m])",
    eval_ts,
  )
  run_and_print(
    engine, "avg_over_time({env=\"prod\", service=\"auth\"} | logfmt latency | unwrap duration_seconds(latency) [5m])",
    eval_ts,
  )
  println("")

  println(
    "[Case 4] Nginx `| pattern` Error Ratio (%) + Loki HTTP API v1 JSON + Decolorize + Diagnostics",
  )
  run_and_print(
    engine,
    "sum(count_over_time({env=\"prod\", service=\"nginx\"} | pattern \"<ip> - <_> [<_>] \\\"<method> <path> <_>\\\" <status> <bytes>\" | status >= 500 [5m])) / sum(count_over_time({env=\"prod\", service=\"nginx\"} [5m])) * 100",
    eval_ts,
    show_loki_json=true,
  )
  run_and_print(
    engine, "{env=\"prod\", service=\"worker\"} | decolorize | logfmt | retries >= 3",
    eval_ts,
  )
  run_and_print(engine, "quantile_over_time(1.5, {env=\"prod\"} [5m])", eval_ts)
  println("")

  println(
    "[Case 5] Loki v3.7.11: Structured Metadata + `unpack` + `ip()` + Template `if`/`date` + Subquery + `label_replace`",
  )
  run_and_print(
    engine, "{env=\"prod\", service=\"edge-pack\"} | trace_id == \"tr-88a1\" | unpack | pattern `<ip> - <user> \"<method> <path> <_>\" <status> <bytes>` | ip == ip(\"10.0.1.0/24\") | line_format `{{ __timestamp__ | date \"2006-01-02 15:04:05\" }} [{{ if ge (int .status) 500 }}CRIT{{ else }}OK{{ end }}] {{ .tenant | upper }} {{ .pod }} {{ .method }} {{ .path }}`",
    eval_ts,
  )
  run_and_print(
    engine, "label_replace(max_over_time(count_over_time({env=\"prod\", service=\"checkout\"} |= \"error\" [1m])[5m:1m]), \"tier\", \"$1-critical\", \"service\", \"(.*)\")",
    eval_ts,
  )
}
