///|
/// Lexicographical string comparison (character-by-character by Unicode scalar value,
/// zero-allocation UTF-16 decoder).
/// Note: MoonBit's built-in `String::compare` uses shortlex order; LogQL canonical label sets
/// require deterministic lexicographical ordering.
pub fn lex_compare_string(a : String, b : String) -> Int32 {
  let alen = a.length()
  let blen = b.length()
  let mut ia = 0
  let mut ib = 0
  while ia < alen && ib < blen {
    let ua = a[ia].to_int()
    let ca = if ua >= 0xD800 && ua <= 0xDBFF && ia + 1 < alen {
      let la = a[ia + 1].to_int()
      if la >= 0xDC00 && la <= 0xDFFF {
        ia = ia + 2
        0x10000 + ((ua - 0xD800) << 10) + (la - 0xDC00)
      } else {
        ia = ia + 1
        ua
      }
    } else {
      ia = ia + 1
      ua
    }
    let ub = b[ib].to_int()
    let cb = if ub >= 0xD800 && ub <= 0xDBFF && ib + 1 < blen {
      let lb = b[ib + 1].to_int()
      if lb >= 0xDC00 && lb <= 0xDFFF {
        ib = ib + 2
        0x10000 + ((ub - 0xD800) << 10) + (lb - 0xDC00)
      } else {
        ib = ib + 1
        ub
      }
    } else {
      ib = ib + 1
      ub
    }
    if ca < cb {
      return -1
    } else if ca > cb {
      return 1
    }
  }
  if ia < alen {
    1
  } else if ib < blen {
    -1
  } else {
    0
  }
}

///|
/// A single timestamped log entry (Unix timestamp in nanoseconds + raw log line).
#derive(Eq, Debug)
pub(all) struct LogEntry {
  ts_ns : Int64
  line : String
}

///|
/// A Loki-style log stream identified by a static label map and chronological entries.
#derive(Eq, Debug)
pub(all) struct LogStream {
  labels : Map[String, String]
  entries : Array[LogEntry]
}

///|
/// A single stream in a LogQL log query result (canonical sorted labels + entries).
#derive(Eq, Debug)
pub(all) struct StreamResult {
  labels : Array[(String, String)]
  entries : Array[LogEntry]
}

///|
/// A single instant vector sample in a LogQL metric query result.
#derive(Eq, Debug)
pub(all) struct MetricSample {
  labels : Array[(String, String)]
  ts_ns : Int64
  value : Double
}

///|
/// A single time series in a LogQL range-query matrix result.
#derive(Eq, Debug)
pub(all) struct MatrixSeries {
  labels : Array[(String, String)]
  values : Array[(Int64, Double)]
}

///|
/// Unified LogQL query result matching Grafana Loki's 4 HTTP API result types.
#derive(Eq, Debug)
pub(all) enum QueryResult {
  Streams(Array[StreamResult])
  Vector(Array[MetricSample])
  Matrix(Array[MatrixSeries])
  Scalar(Double, Int64)
}

///|
/// Complete evaluation result carrying either a `QueryResult` or structured diagnostics.
#derive(Eq, Debug)
pub(all) struct EvalOutput {
  result : QueryResult?
  diagnostics : Array[@ast.Diagnostic]
}

///|
/// Return true if evaluation succeeded with zero diagnostics.
pub fn EvalOutput::is_ok(self : EvalOutput) -> Bool {
  self.result is Some(_) && self.diagnostics.is_empty()
}

///|
/// Clone a label map.
fn clone_labels(src : Map[String, String]) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for k, v in src {
    out[k] = v
  }
  out
}

///|
/// Sort non-empty label pairs lexicographically by key (matching Loki's canonical label sets).
pub fn canonical_labels(
  labels : Map[String, String],
) -> Array[(String, String)] {
  let pairs : Array[(String, String)] = []
  for k, v in labels {
    if !v.is_empty() {
      pairs.push((k, v))
    }
  }
  pairs.sort_by(fn(a, b) { lex_compare_string(a.0, b.0) })
  pairs
}

///|
/// Escape a string for safe inclusion inside JSON/LogQL double quotes.
fn escape_quoted(s : String) -> String {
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
          buf.write_char(hex_digit(hi))
          buf.write_char(hex_digit(lo))
        } else {
          buf.write_char(ch)
        }
      }
    }
  }
  buf.to_string()
}

///|
fn hex_digit(n : Int32) -> Char {
  if n < 10 {
    (n + 48).to_char().unwrap()
  } else {
    (n - 10 + 97).to_char().unwrap()
  }
}

///|
/// Format a canonical sorted label set as `{app="api", env="prod"}`.
pub fn format_label_set(pairs : Array[(String, String)]) -> String {
  let buf = StringBuilder()
  buf.write_char('{')
  for i = 0; i < pairs.length(); i = i + 1 {
    if i > 0 {
      buf.write_string(", ")
    }
    buf.write_string(pairs[i].0)
    buf.write_string("=\"")
    buf.write_string(escape_quoted(pairs[i].1))
    buf.write_char('"')
  }
  buf.write_char('}')
  buf.to_string()
}

///|
fn write_json_label_object(
  buf : StringBuilder,
  pairs : Array[(String, String)],
) -> Unit {
  buf.write_char('{')
  for i = 0; i < pairs.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_char('"')
    buf.write_string(escape_quoted(pairs[i].0))
    buf.write_string("\":\"")
    buf.write_string(escape_quoted(pairs[i].1))
    buf.write_char('"')
  }
  buf.write_char('}')
}

///|
/// Format a nanosecond timestamp as Loki/Prometheus JSON seconds (`1733700300` or float seconds).
fn format_ts_seconds(ts_ns : Int64) -> String {
  let sec_ns : Int64 = 1_000_000_000L
  if ts_ns % sec_ns == 0L {
    (ts_ns / sec_ns).to_string()
  } else {
    (ts_ns.to_double() / 1_000_000_000.0).to_string()
  }
}

///|
/// Format a Double cleanly for metric values (renders whole numbers without trailing `.0` noise
/// when small and exact, and handles NaN/Inf per Prometheus/Loki JSON conventions).
pub fn format_metric_value(v : Double) -> String {
  if v.is_nan() {
    "NaN"
  } else if v.is_inf() {
    if v > 0.0 {
      "+Inf"
    } else {
      "-Inf"
    }
  } else {
    let iv = v.to_int64()
    if iv.to_double() == v &&
      v > -9_007_199_254_740_992.0 &&
      v < 9_007_199_254_740_992.0 {
      iv.to_string()
    } else {
      v.to_string()
    }
  }
}

///|
/// Serialize a `QueryResult` into Grafana Loki HTTP API v1 JSON format:
/// `{"status":"success","data":{"resultType":"...","result":[...]}}`.
pub fn QueryResult::to_loki_json(self : QueryResult) -> String {
  let buf = StringBuilder()
  buf.write_string("{\"status\":\"success\",\"data\":{\"resultType\":\"")
  match self {
    Streams(streams) => {
      buf.write_string("streams\",\"result\":[")
      for i = 0; i < streams.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(',')
        }
        let sr = streams[i]
        buf.write_string("{\"stream\":")
        write_json_label_object(buf, sr.labels)
        buf.write_string(",\"values\":[")
        for j = 0; j < sr.entries.length(); j = j + 1 {
          if j > 0 {
            buf.write_char(',')
          }
          let e = sr.entries[j]
          buf.write_string("[\"")
          buf.write_string(e.ts_ns.to_string())
          buf.write_string("\",\"")
          buf.write_string(escape_quoted(e.line))
          buf.write_string("\"]")
        }
        buf.write_string("]}")
      }
      buf.write_string("]}}")
    }
    Vector(samples) => {
      buf.write_string("vector\",\"result\":[")
      for i = 0; i < samples.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(',')
        }
        let s = samples[i]
        buf.write_string("{\"metric\":")
        write_json_label_object(buf, s.labels)
        buf.write_string(",\"value\":[")
        buf.write_string(format_ts_seconds(s.ts_ns))
        buf.write_string(",\"")
        buf.write_string(format_metric_value(s.value))
        buf.write_string("\"]}")
      }
      buf.write_string("]}}")
    }
    Matrix(series) => {
      buf.write_string("matrix\",\"result\":[")
      for i = 0; i < series.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(',')
        }
        let ms = series[i]
        buf.write_string("{\"metric\":")
        write_json_label_object(buf, ms.labels)
        buf.write_string(",\"values\":[")
        for j = 0; j < ms.values.length(); j = j + 1 {
          if j > 0 {
            buf.write_char(',')
          }
          let (ts, val) = ms.values[j]
          buf.write_char('[')
          buf.write_string(format_ts_seconds(ts))
          buf.write_string(",\"")
          buf.write_string(format_metric_value(val))
          buf.write_string("\"]")
        }
        buf.write_string("]}")
      }
      buf.write_string("]}}")
    }
    Scalar(val, ts_ns) => {
      buf.write_string("scalar\",\"result\":[")
      buf.write_string(format_ts_seconds(ts_ns))
      buf.write_string(",\"")
      buf.write_string(format_metric_value(val))
      buf.write_string("\"]}}")
    }
  }
  buf.to_string()
}

///|
/// Format a `QueryResult` in concise, human-readable CLI output.
pub fn QueryResult::format_pretty(self : QueryResult) -> String {
  let buf = StringBuilder()
  match self {
    Streams(streams) =>
      if streams.is_empty() {
        buf.write_string("(no matching log entries)")
      } else {
        for i = 0; i < streams.length(); i = i + 1 {
          if i > 0 {
            buf.write_char('\n')
          }
          let sr = streams[i]
          buf.write_string(format_label_set(sr.labels))
          for e in sr.entries {
            buf.write_string("\n  [\{e.ts_ns}] \{e.line}")
          }
        }
      }
    Vector(samples) =>
      if samples.is_empty() {
        buf.write_string("(empty vector)")
      } else {
        for i = 0; i < samples.length(); i = i + 1 {
          if i > 0 {
            buf.write_char('\n')
          }
          let s = samples[i]
          buf.write_string(
            "\{format_label_set(s.labels)} => \{format_metric_value(s.value)}",
          )
        }
      }
    Matrix(series) =>
      if series.is_empty() {
        buf.write_string("(empty matrix)")
      } else {
        for i = 0; i < series.length(); i = i + 1 {
          if i > 0 {
            buf.write_char('\n')
          }
          let ms = series[i]
          buf.write_string(format_label_set(ms.labels))
          buf.write_string(" => [")
          for j = 0; j < ms.values.length(); j = j + 1 {
            if j > 0 {
              buf.write_string(", ")
            }
            let (ts, val) = ms.values[j]
            buf.write_string(
              "(\{format_ts_seconds(ts)}s: \{format_metric_value(val)})",
            )
          }
          buf.write_char(']')
        }
      }
    Scalar(val, ts_ns) =>
      buf.write_string(
        "scalar(\{format_ts_seconds(ts_ns)}s) => \{format_metric_value(val)}",
      )
  }
  buf.to_string()
}

///|
/// Compute the UTF-8 byte length of a MoonBit string (for `bytes_over_time` / `bytes_rate`).
pub fn utf8_byte_len(s : String) -> Int32 {
  let mut total = 0
  for ch in s {
    let cp = ch.to_int()
    if cp <= 0x7F {
      total = total + 1
    } else if cp <= 0x7FF {
      total = total + 2
    } else if cp <= 0xFFFF {
      total = total + 3
    } else {
      total = total + 4
    }
  }
  total
}
