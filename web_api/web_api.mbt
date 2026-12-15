///|
fn json_escape(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    match ch {
      '"' => buf.write_string("\\\"")
      '\\' => buf.write_string("\\\\")
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      _ => {
        let code = ch.to_int()
        if code < 0x20 {
          buf.write_string("\\u00")
          let hi = (code >> 4) & 0xF
          let lo = code & 0xF
          buf.write_char(
            (if hi < 10 { 48 + hi } else { 87 + hi }).to_char().unwrap(),
          )
          buf.write_char(
            (if lo < 10 { 48 + lo } else { 87 + lo }).to_char().unwrap(),
          )
        } else {
          buf.write_char(ch)
        }
      }
    }
  }
  buf.to_string()
}

///|
fn parse_opt_int64(raw : String) -> Int64? {
  let chars : Array[Char] = []
  for ch in raw {
    if ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' {
      chars.push(ch)
    }
  }
  let n = chars.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  let mut neg = false
  if chars[0] == '-' {
    neg = true
    i = 1
    if i >= n {
      return None
    }
  }
  let mut acc : Int64 = 0L
  while i < n {
    let c = chars[i]
    if c >= '0' && c <= '9' {
      acc = acc * 10L + (c.to_int() - 48).to_int64()
      i = i + 1
    } else {
      return None
    }
  }
  Some(if neg { -acc } else { acc })
}

///|
fn diagnostics_to_json(diags : Array[@moonlogql.Diagnostic]) -> String {
  let buf = StringBuilder()
  buf.write_char('[')
  for i = 0; i < diags.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    let d = diags[i]
    buf.write_string("{\"phase\":\"")
    buf.write_string(json_escape(d.phase))
    buf.write_string("\",\"message\":\"")
    buf.write_string(json_escape(d.message))
    buf.write_string("\",\"line\":")
    buf.write_string(d.span.start_line.to_string())
    buf.write_string(",\"col\":")
    buf.write_string(d.span.start_col.to_string())
    buf.write_string(",\"formatted\":\"")
    buf.write_string(json_escape(d.format()))
    buf.write_string("\"}")
  }
  buf.write_char(']')
  buf.to_string()
}

///|
fn result_type_name(res : @moonlogql.QueryResult) -> String {
  match res {
    Streams(_) => "streams"
    Vector(_) => "vector"
    Matrix(_) => "matrix"
    Scalar(_, _) => "scalar"
  }
}

///|
/// Return the semantic version of `Frank6068/moonlogql`.
#export_name("version")
pub fn version() -> String {
  @moonlogql.version()
}

///|
/// Return a rich multi-service Grafana Loki v3 Push API JSON dataset
/// (including Loki v3 Structured Metadata, JSON, logfmt with ANSI escapes, and nginx access logs).
#export_name("demo_dataset")
pub fn demo_dataset() -> String {
  let payload =
    #|{
    #|  "streams": [
    #|    {
    #|      "stream": { "env": "prod", "service": "checkout", "app": "api" },
    #|      "values": [
    #|        ["1700000010000000000", "{\"level\":\"INFO\",\"status\":200,\"latency\":\"24ms\",\"client_ip\":\"10.0.1.12\",\"msg\":\"order placed\"}", {"trace_id": "tr-901", "region": "us-east"}],
    #|        ["1700000025000000000", "{\"level\":\"ERROR\",\"status\":503,\"latency\":\"410ms\",\"client_ip\":\"10.0.1.45\",\"msg\":\"payment gateway timeout\"}", {"trace_id": "tr-902", "region": "us-east"}],
    #|        ["1700000040000000000", "{\"level\":\"ERROR\",\"status\":500,\"latency\":\"320ms\",\"client_ip\":\"10.0.1.88\",\"msg\":\"db pool exhausted\"}", {"trace_id": "tr-903", "region": "eu-west"}],
    #|        ["1700000055000000000", "{\"level\":\"WARN\",\"status\":429,\"latency\":\"85ms\",\"client_ip\":\"198.51.100.7\",\"msg\":\"rate limit hit\"}", {"trace_id": "tr-904", "region": "eu-west"}],
    #|        ["1700000080000000000", "{\"level\":\"ERROR\",\"status\":502,\"latency\":\"515ms\",\"client_ip\":\"10.0.2.19\",\"msg\":\"upstream reset\"}", {"trace_id": "tr-905", "region": "us-east"}],
    #|        ["1700000105000000000", "{\"level\":\"INFO\",\"status\":200,\"latency\":\"19ms\",\"client_ip\":\"10.0.2.21\",\"msg\":\"order placed\"}", {"trace_id": "tr-906", "region": "eu-west"}]
    #|      ]
    #|    },
    #|    {
    #|      "stream": { "env": "prod", "service": "auth", "app": "api" },
    #|      "values": [
    #|        ["1700000015000000000", "\u001b[32mlevel=INFO\u001b[0m user=alice status=200 latency=14ms msg=\"token issued\"", {"trace_id": "tr-a01", "region": "us-east"}],
    #|        ["1700000045000000000", "\u001b[31mlevel=ERROR\u001b[0m user=bob status=401 latency=62ms msg=\"invalid signature\"", {"trace_id": "tr-a02", "region": "eu-west"}],
    #|        ["1700000090000000000", "\u001b[31mlevel=ERROR\u001b[0m user=charlie status=500 latency=245ms msg=\"oidc timeout\"", {"trace_id": "tr-a03", "region": "us-east"}]
    #|      ]
    #|    },
    #|    {
    #|      "stream": { "env": "prod", "job": "nginx", "service": "gateway" },
    #|      "values": [
    #|        ["1700000020000000000", "10.0.1.12 - - [14/Nov/2023] \"POST /v1/checkout HTTP/1.1\" 200 1024", {"region": "us-east"}],
    #|        ["1700000050000000000", "10.0.1.45 - - [14/Nov/2023] \"POST /v1/checkout HTTP/1.1\" 503 512", {"region": "us-east"}],
    #|        ["1700000095000000000", "203.0.113.9 - - [14/Nov/2023] \"GET /v1/orders HTTP/1.1\" 500 768", {"region": "eu-west"}]
    #|      ]
    #|    }
    #|  ]
    #|}
  payload
}

///|
/// Parse, statically validate, and compile a LogQL query; return JSON diagnostics.
#export_name("validate_query")
pub fn validate_query(query : String) -> String {
  match @moonlogql.prepare(query) {
    Ok(prepared) => {
      let m = if prepared.is_metric() { "true" } else { "false" }
      "{\"ok\":true,\"is_metric\":\{m},\"diagnostics\":[]}"
    }
    Err(diags) =>
      "{\"ok\":false,\"is_metric\":false,\"diagnostics\":\{diagnostics_to_json(diags)}}"
  }
}

///|
/// Ingest a Loki Push/Query JSON dataset and execute an instant LogQL query.
/// Pass an empty string for `at_ns_str` to default to the latest timestamp in the dataset.
#export_name("run_query")
pub fn run_query(
  loki_json : String,
  query : String,
  at_ns_str : String,
) -> String {
  let eng = @moonlogql.new_engine()
  match eng.load_loki_json(loki_json) {
    Err(msg) =>
      "{\"ok\":false,\"error\":\"\{json_escape(msg)}\",\"diagnostics\":[]}"
    Ok(_) => {
      let at_opt = parse_opt_int64(at_ns_str)
      let out = match at_opt {
        Some(ts) => eng.query(query, at_ns=ts)
        None => eng.query(query)
      }
      match out.result {
        Some(res) => {
          let rtype = result_type_name(res)
          let pretty = json_escape(res.format_pretty())
          let loki = res.to_loki_json()
          "{\"ok\":true,\"streams_loaded\":\{eng.stream_count()},\"entries_loaded\":\{eng.entry_count()},\"result_type\":\"\{rtype}\",\"pretty\":\"\{pretty}\",\"loki\":\{loki}}"
        }
        None =>
          "{\"ok\":false,\"error\":\"query failed validation or parsing\",\"diagnostics\":\{diagnostics_to_json(out.diagnostics)}}"
      }
    }
  }
}

///|
/// Ingest a Loki Push/Query JSON dataset and execute a LogQL range query over `[start, end]` by `step`.
#export_name("run_query_range")
pub fn run_query_range(
  loki_json : String,
  query : String,
  start_ns_str : String,
  end_ns_str : String,
  step_ns_str : String,
) -> String {
  let eng = @moonlogql.new_engine()
  match eng.load_loki_json(loki_json) {
    Err(msg) =>
      "{\"ok\":false,\"error\":\"\{json_escape(msg)}\",\"diagnostics\":[]}"
    Ok(_) => {
      let start_ns = match parse_opt_int64(start_ns_str) {
        Some(v) => v
        None =>
          return "{\"ok\":false,\"error\":\"invalid start_ns\",\"diagnostics\":[]}"
      }
      let end_ns = match parse_opt_int64(end_ns_str) {
        Some(v) => v
        None =>
          return "{\"ok\":false,\"error\":\"invalid end_ns\",\"diagnostics\":[]}"
      }
      let step_ns = match parse_opt_int64(step_ns_str) {
        Some(v) => v
        None =>
          return "{\"ok\":false,\"error\":\"invalid step_ns\",\"diagnostics\":[]}"
      }
      let out = eng.query_range(query, start_ns, end_ns, step_ns)
      match out.result {
        Some(res) => {
          let rtype = result_type_name(res)
          let pretty = json_escape(res.format_pretty())
          let loki = res.to_loki_json()
          "{\"ok\":true,\"streams_loaded\":\{eng.stream_count()},\"entries_loaded\":\{eng.entry_count()},\"result_type\":\"\{rtype}\",\"pretty\":\"\{pretty}\",\"loki\":\{loki}}"
        }
        None =>
          "{\"ok\":false,\"error\":\"range query failed\",\"diagnostics\":\{diagnostics_to_json(out.diagnostics)}}"
      }
    }
  }
}
