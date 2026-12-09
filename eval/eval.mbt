///|
/// Pure MoonBit Grafana Loki LogQL query engine.
/// Stores timestamped log streams in memory and executes both Log Pipeline queries
/// and time-windowed Log-to-Metric queries (instant and range/matrix).
pub struct Engine {
  streams : Array[LogStream]
}

///|
/// Create a new empty LogQL query engine.
pub fn Engine::new() -> Engine {
  { streams: [], }
}

///|
/// Return the number of distinct log streams currently loaded.
pub fn Engine::stream_count(self : Engine) -> Int32 {
  self.streams.length()
}

///|
/// Return the total number of log entries across all streams.
pub fn Engine::entry_count(self : Engine) -> Int32 {
  let mut total = 0
  for s in self.streams {
    total = total + s.entries.length()
  }
  total
}

///|
/// Add a stream of timestamped entries with static stream labels.
/// If a stream with the exact same canonical labels already exists, entries are merged
/// and kept sorted chronologically.
pub fn Engine::add_stream(
  self : Engine,
  labels : Map[String, String],
  entries : Array[LogEntry],
) -> Unit {
  let canon = canonical_labels(labels)
  let key = format_label_set(canon)
  for existing in self.streams {
    if format_label_set(canonical_labels(existing.labels)) == key {
      for e in entries {
        existing.entries.push(e)
      }
      existing.entries.sort_by(fn(a, b) {
        if a.ts_ns < b.ts_ns {
          -1
        } else if a.ts_ns > b.ts_ns {
          1
        } else {
          0
        }
      })
      return
    }
  }
  let clean_labels : Map[String, String] = Map([])
  for pair in canon {
    clean_labels[pair.0] = pair.1
  }
  let copy_entries : Array[LogEntry] = []
  for e in entries {
    copy_entries.push(e)
  }
  copy_entries.sort_by(fn(a, b) {
    if a.ts_ns < b.ts_ns {
      -1
    } else if a.ts_ns > b.ts_ns {
      1
    } else {
      0
    }
  })
  self.streams.push({ labels: clean_labels, entries: copy_entries, })
}

///|
/// Append a single timestamped log line to the stream matching `labels`.
pub fn Engine::add_entry(
  self : Engine,
  labels : Map[String, String],
  ts_ns : Int64,
  line : String,
) -> Unit {
  self.add_stream(labels, [{ ts_ns, line, }])
}

///|
fn parse_int64_str(raw : String) -> Int64? {
  let chars : Array[Char] = []
  for ch in raw {
    chars.push(ch)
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
  if neg {
    Some(-acc)
  } else {
    Some(acc)
  }
}

///|
/// Ingest logs directly from Grafana Loki Push API JSON (`{"streams":[...]}`)
/// or Loki Query API streams JSON (`{"status":"success","data":{"resultType":"streams","result":[...]}}`).
/// Returns the number of ingested log entries on success.
pub fn Engine::load_loki_json(
  self : Engine,
  raw_json : String,
) -> Result[Int32, String] {
  let parsed : Json = @json.parse(raw_json) catch {
    err => return Err("invalid Loki JSON: \{err}")
  }
  let stream_arr : Array[Json] = match parsed {
    Object(root) =>
      match root.get("streams") {
        Some(Array(arr)) => arr
        _ =>
          match root.get("data") {
            Some(Object(data)) =>
              match data.get("result") {
                Some(Array(arr)) => arr
                _ =>
                  return Err(
                    "expected `streams` or `data.result` array in Loki JSON",
                  )
              }
            _ =>
              return Err(
                "expected `streams` or `data.result` array in Loki JSON",
              )
          }
      }
    _ => return Err("expected top-level JSON object for Loki payload")
  }

  let mut ingested = 0
  for item in stream_arr {
    match item {
      Object(obj) => {
        let labels : Map[String, String] = Map([])
        match obj.get("stream") {
          Some(Object(lbl_obj)) =>
            for k, v in lbl_obj {
              match v {
                String(s) => labels[k] = s
                _ => ()
              }
            }
          _ => return Err("stream object missing `stream` label map")
        }
        let entries : Array[LogEntry] = []
        match obj.get("values") {
          Some(Array(vals)) =>
            for pair in vals {
              match pair {
                Array(items) if items.length() >= 2 => {
                  let ts_ns : Int64 = match items[0] {
                    String(ts_str) =>
                      match parse_int64_str(ts_str) {
                        Some(v) => v
                        None =>
                          return Err("invalid nanosecond timestamp `\{ts_str}`")
                      }
                    Number(n, ..) => n.to_int64()
                    _ => return Err("expected timestamp string in Loki values")
                  }
                  let line : String = match items[1] {
                    String(s) => s
                    _ => return Err("expected log line string in Loki values")
                  }
                  entries.push({ ts_ns, line, })
                  ingested = ingested + 1
                }
                _ => return Err("expected `[ts_ns, line]` pair in `values`")
              }
            }
          _ => return Err("stream object missing `values` array")
        }
        self.add_stream(labels, entries)
      }
      _ => return Err("expected JSON object for each stream entry")
    }
  }
  Ok(ingested)
}

///|
fn Engine::max_ts_ns(self : Engine) -> Int64 {
  let mut best : Int64 = 0L
  let mut has_any = false
  for s in self.streams {
    for e in s.entries {
      if !has_any || e.ts_ns > best {
        best = e.ts_ns
        has_any = true
      }
    }
  }
  best
}

///|
fn validate_label_filter_expr(
  expr : @ast.LabelFilterExpr,
  diags : Array[@ast.Diagnostic],
) -> Unit {
  match expr {
    And(lhs, rhs, _) | Or(lhs, rhs, _) => {
      validate_label_filter_expr(lhs, diags)
      validate_label_filter_expr(rhs, diags)
    }
    Compare(_, op, fval, span) =>
      match (op, fval) {
        (Regex, Str(pat)) | (NotRegex, Str(pat)) =>
          match @re2.compile_re2_full(pat) {
            Ok(_) => ()
            Err(msg) => diags.push({ phase: "validator", message: msg, span, })
          }
        (Regex, _) | (NotRegex, _) =>
          diags.push({
            phase: "validator",
            message: "regex label filter operator requires a string pattern",
            span,
          })
        _ => ()
      }
  }
}

///|
fn has_unwrap_stage(lq : @ast.LogQuery) -> Bool {
  for st in lq.stages {
    if st is Unwrap(_, _, _) {
      return true
    }
  }
  false
}

///|
fn validate_log_query(
  lq : @ast.LogQuery,
  allow_unwrap : Bool,
  diags : Array[@ast.Diagnostic],
) -> Unit {
  for m in lq.selector.matchers {
    match m.op {
      Regex | NotRegex =>
        match @re2.compile_re2_full(m.value) {
          Ok(_) => ()
          Err(msg) =>
            diags.push({ phase: "validator", message: msg, span: m.span, })
        }
      _ => ()
    }
  }
  for st in lq.stages {
    match st {
      LineFilter(Regex, pat, span) | LineFilter(NotRegex, pat, span) =>
        match @re2.compile_re2(pat) {
          Ok(_) => ()
          Err(msg) => diags.push({ phase: "validator", message: msg, span, })
        }
      RegexpParser(pat, span) =>
        match @re2.compile_re2(pat) {
          Ok(_) => ()
          Err(msg) => diags.push({ phase: "validator", message: msg, span, })
        }
      LabelFilter(expr, _) => validate_label_filter_expr(expr, diags)
      Unwrap(_, _, span) =>
        if !allow_unwrap {
          diags.push({
            phase: "validator",
            message: "`| unwrap` is only valid inside a range metric aggregation (e.g. `avg_over_time(... | unwrap latency [5m])`)",
            span,
          })
        }
      _ => ()
    }
  }
}

///|
fn validate_metric_expr(
  expr : @ast.MetricExpr,
  diags : Array[@ast.Diagnostic],
) -> Unit {
  match expr {
    Number(_, _) => ()
    UnaryNeg(inner, _) => validate_metric_expr(inner, diags)
    Binary(_, _, lhs, rhs, _) => {
      validate_metric_expr(lhs, diags)
      validate_metric_expr(rhs, diags)
    }
    VectorAgg(vop, k_opt, _, inner, span) => {
      if vop is Topk || vop is Bottomk {
        match k_opt {
          Some(k) if k >= 1 => ()
          _ =>
            diags.push({
              phase: "validator",
              message: "`\{vop.to_logql()}` requires `k >= 1`",
              span,
            })
        }
      }
      validate_metric_expr(inner, diags)
    }
    RangeAgg(rop, phi_opt, lq, range_ns, offset_ns, span) => {
      validate_log_query(lq, true, diags)
      if range_ns <= 0L {
        diags.push({
          phase: "validator",
          message: "range duration must be positive",
          span,
        })
      }
      match offset_ns {
        Some(off) if off < 0L =>
          diags.push({
            phase: "validator",
            message: "offset duration must be non-negative",
            span,
          })
        _ => ()
      }
      let unwrapped = has_unwrap_stage(lq)
      match rop {
        SumOverTime
        | AvgOverTime
        | MinOverTime
        | MaxOverTime
        | QuantileOverTime =>
          if !unwrapped {
            diags.push({
              phase: "validator",
              message: "`\{rop.to_logql()}` requires an `| unwrap <label>` stage",
              span,
            })
          }
        BytesOverTime | BytesRate =>
          if unwrapped {
            diags.push({
              phase: "validator",
              message: "`\{rop.to_logql()}` cannot be combined with `| unwrap`",
              span,
            })
          }
        _ => ()
      }
      if rop is QuantileOverTime {
        match phi_opt {
          Some(phi) if phi >= 0.0 && phi <= 1.0 => ()
          _ =>
            diags.push({
              phase: "validator",
              message: "`quantile_over_time` quantile must be between 0 and 1",
              span,
            })
        }
      }
    }
  }
}

///|
/// Statically validate a parsed LogQL query AST (regex syntax, durations, unwrap rules, quantiles).
pub fn validate_query(query : @ast.Query) -> Array[@ast.Diagnostic] {
  let diags : Array[@ast.Diagnostic] = []
  match query {
    Log(lq) => validate_log_query(lq, false, diags)
    Metric(me) => validate_metric_expr(me, diags)
  }
  diags
}

///|
fn match_stream_selector(
  labels : Map[String, String],
  selector : @ast.StreamSelector,
) -> Bool {
  for m in selector.matchers {
    let actual = labels.get(m.name).unwrap_or("")
    let matched = match m.op {
      Eq => actual == m.value
      Neq => actual != m.value
      Regex =>
        match @re2.compile_re2_full(m.value) {
          Ok(re) => re.is_match(actual)
          Err(_) => false
        }
      NotRegex =>
        match @re2.compile_re2_full(m.value) {
          Ok(re) => !re.is_match(actual)
          Err(_) => false
        }
    }
    if !matched {
      return false
    }
  }
  true
}

///|
fn compare_doubles(lhs : Double, op : @ast.LabelCmpOp, rhs : Double) -> Bool {
  match op {
    Eq => lhs == rhs
    Neq => lhs != rhs
    Lt => lhs < rhs
    Lte => lhs <= rhs
    Gt => lhs > rhs
    Gte => lhs >= rhs
    _ => false
  }
}

///|
fn compare_int64s(lhs : Int64, op : @ast.LabelCmpOp, rhs : Int64) -> Bool {
  match op {
    Eq => lhs == rhs
    Neq => lhs != rhs
    Lt => lhs < rhs
    Lte => lhs <= rhs
    Gt => lhs > rhs
    Gte => lhs >= rhs
    _ => false
  }
}

///|
fn eval_label_filter(
  expr : @ast.LabelFilterExpr,
  labels : Map[String, String],
) -> Bool {
  match expr {
    And(l, r, _) => eval_label_filter(l, labels) && eval_label_filter(r, labels)
    Or(l, r, _) => eval_label_filter(l, labels) || eval_label_filter(r, labels)
    Compare(name, op, fval, _) => {
      let actual = labels.get(name).unwrap_or("")
      match fval {
        Str(rhs) =>
          match op {
            Eq => actual == rhs
            Neq => actual != rhs
            Regex =>
              match @re2.compile_re2_full(rhs) {
                Ok(re) => re.is_match(actual)
                Err(_) => false
              }
            NotRegex =>
              match @re2.compile_re2_full(rhs) {
                Ok(re) => !re.is_match(actual)
                Err(_) => false
              }
            Lt => lex_compare_string(actual, rhs) < 0
            Lte => lex_compare_string(actual, rhs) <= 0
            Gt => lex_compare_string(actual, rhs) > 0
            Gte => lex_compare_string(actual, rhs) >= 0
          }
        Number(rhs) => {
          let parsed = @string.parse_double(actual) catch { _ => return false }
          compare_doubles(parsed, op, rhs)
        }
        DurationNs(rhs) =>
          match @lexer.parse_duration_ns(actual) {
            Some(lhs) => compare_int64s(lhs, op, rhs)
            None => false
          }
        Bytes(rhs) =>
          match @lexer.parse_byte_size(actual) {
            Some(lhs) => compare_doubles(lhs, op, rhs)
            None => {
              let parsed = @string.parse_double(actual) catch {
                _ => return false
              }
              compare_doubles(parsed, op, rhs)
            }
          }
      }
    }
  }
}

///|
fn eval_unwrap_value(raw : String, conv : @ast.UnwrapConv) -> Double? {
  match conv {
    Numeric => Some(@string.parse_double(raw)) catch { _ => None }
    Duration | DurationSeconds =>
      match @lexer.parse_duration_ns(raw) {
        Some(ns) => Some(ns.to_double() / 1_000_000_000.0)
        None => None
      }
    Bytes =>
      match @lexer.parse_byte_size(raw) {
        Some(b) => Some(b)
        None => Some(@string.parse_double(raw)) catch { _ => None }
      }
  }
}

///|
priv struct PipelineOutput {
  ts_ns : Int64
  line : String
  labels : Map[String, String]
  unwrapped : Double?
}

///|
fn eval_pipeline_entry(
  entry : LogEntry,
  base_labels : Map[String, String],
  stages : Array[@ast.PipelineStage],
) -> PipelineOutput? {
  let mut line = entry.line
  let labels = clone_labels(base_labels)
  let mut unwrapped : Double? = None

  for stage in stages {
    match stage {
      LineFilter(op, pat, _) => {
        let keep = match op {
          Contains => line.contains(pat)
          NotContains => !line.contains(pat)
          Regex =>
            match @re2.compile_re2(pat) {
              Ok(re) => re.is_match(line)
              Err(_) => false
            }
          NotRegex =>
            match @re2.compile_re2(pat) {
              Ok(re) => !re.is_match(line)
              Err(_) => false
            }
        }
        if !keep {
          return None
        }
      }
      JsonParser(mappings, _) => apply_json_parser(line, mappings, labels)
      LogfmtParser(mappings, _) => apply_logfmt_parser(line, mappings, labels)
      PatternParser(pat, _) => apply_pattern_parser(line, pat, labels)
      RegexpParser(pat, _) =>
        match @re2.compile_re2(pat) {
          Ok(re) =>
            match re.extract_named(line) {
              Some(pairs) =>
                for p in pairs {
                  labels[p.0] = p.1
                }
              None => ()
            }
          Err(_) => ()
        }
      LabelFilter(expr, _) =>
        if !eval_label_filter(expr, labels) {
          return None
        }
      LineFormat(tmpl, _) => line = render_template(tmpl, line, labels)
      LabelFormat(mappings, _) =>
        for m in mappings {
          if m.is_template {
            labels[m.target] = render_template(m.source, line, labels)
          } else {
            // Rename label: copy `source` -> `target` and remove `source`
            match labels.get(m.source) {
              Some(v) => {
                labels[m.target] = v
                if m.target != m.source {
                  labels.remove(m.source)
                }
              }
              None => ()
            }
          }
        }
      Drop(names, _) =>
        for name in names {
          labels.remove(name)
        }
      Keep(names, _) => {
        let kept : Map[String, String] = Map([])
        for name in names {
          match labels.get(name) {
            Some(v) => kept[name] = v
            None => ()
          }
        }
        labels.clear()
        for k, v in kept {
          labels[k] = v
        }
      }
      Decolorize(_) => line = strip_ansi(line)
      Unwrap(lbl, conv, _) => {
        match labels.get(lbl) {
          Some(raw) =>
            match eval_unwrap_value(raw, conv) {
              Some(v) => unwrapped = Some(v)
              None => {
                labels["__error__"] = "unwrap_err"
                unwrapped = None
              }
            }
          None => {
            labels["__error__"] = "unwrap_err"
            unwrapped = None
          }
        }
        // Per Loki spec, the unwrapped label is removed from resulting series labels
        labels.remove(lbl)
      }
    }
  }
  Some({ ts_ns: entry.ts_ns, line, labels, unwrapped, })
}

///|
fn Engine::eval_log_query_window(
  self : Engine,
  lq : @ast.LogQuery,
  min_ts_exclusive : Int64?,
  max_ts_inclusive : Int64?,
  min_ts_inclusive : Int64?,
) -> Array[StreamResult] {
  let buckets : Map[String, (Array[(String, String)], Array[LogEntry])] = Map([])
  for stream in self.streams {
    if !match_stream_selector(stream.labels, lq.selector) {
      continue
    }
    for entry in stream.entries {
      match min_ts_exclusive {
        Some(lo) if entry.ts_ns <= lo => continue
        _ => ()
      }
      match min_ts_inclusive {
        Some(lo) if entry.ts_ns < lo => continue
        _ => ()
      }
      match max_ts_inclusive {
        Some(hi) if entry.ts_ns > hi => continue
        _ => ()
      }
      match eval_pipeline_entry(entry, stream.labels, lq.stages) {
        Some(out) => {
          let canon = canonical_labels(out.labels)
          let key = format_label_set(canon)
          match buckets.get(key) {
            Some((_, arr)) => arr.push({ ts_ns: out.ts_ns, line: out.line, })
            None =>
              buckets[key] = (canon, [{ ts_ns: out.ts_ns, line: out.line, }])
          }
        }
        None => ()
      }
    }
  }
  let keys : Array[String] = []
  for k, _ in buckets {
    keys.push(k)
  }
  keys.sort_by(lex_compare_string)
  let results : Array[StreamResult] = []
  for k in keys {
    let (lbls, entries) = buckets[k]
    entries.sort_by(fn(a, b) {
      if a.ts_ns < b.ts_ns {
        -1
      } else if a.ts_ns > b.ts_ns {
        1
      } else {
        0
      }
    })
    results.push({ labels: lbls, entries, })
  }
  results
}

///|
priv enum MetricVal {
  Vec(Array[MetricSample])
  Sc(Double, Int64)
}

///|
fn compute_quantile(phi : Double, values : Array[Double]) -> Double {
  let sorted = values.copy()
  sorted.sort_by(fn(a, b) { if a < b { -1 } else if a > b { 1 } else { 0 } })
  let n = sorted.length()
  if n == 1 {
    return sorted[0]
  }
  let rank = phi * (n - 1).to_double()
  let lo = rank.floor().to_int()
  let hi = rank.ceil().to_int()
  if lo == hi {
    sorted[lo]
  } else {
    let frac = rank - lo.to_double()
    sorted[lo] + (sorted[hi] - sorted[lo]) * frac
  }
}

///|
fn Engine::eval_range_agg(
  self : Engine,
  op : @ast.RangeAggOp,
  phi_opt : Double?,
  lq : @ast.LogQuery,
  range_ns : Int64,
  offset_ns : Int64?,
  eval_ts : Int64,
) -> Array[MetricSample] {
  let win_end = eval_ts - offset_ns.unwrap_or(0L)
  let win_start = win_end - range_ns
  let range_sec = range_ns.to_double() / 1_000_000_000.0

  let buckets : Map[String, (Array[(String, String)], Array[PipelineOutput])] = Map([],
  )
  for stream in self.streams {
    if !match_stream_selector(stream.labels, lq.selector) {
      continue
    }
    for entry in stream.entries {
      if entry.ts_ns <= win_start || entry.ts_ns > win_end {
        continue
      }
      match eval_pipeline_entry(entry, stream.labels, lq.stages) {
        Some(out) => {
          let canon = canonical_labels(out.labels)
          let key = format_label_set(canon)
          match buckets.get(key) {
            Some((_, arr)) => arr.push(out)
            None => buckets[key] = (canon, [out])
          }
        }
        None => ()
      }
    }
  }

  if op is AbsentOverTime {
    if buckets.is_empty() {
      let synth : Map[String, String] = Map([])
      for m in lq.selector.matchers {
        if m.op is Eq {
          synth[m.name] = m.value
        }
      }
      return [{ labels: canonical_labels(synth), ts_ns: eval_ts, value: 1.0, }]
    } else {
      return []
    }
  }

  let keys : Array[String] = []
  for k, _ in buckets {
    keys.push(k)
  }
  keys.sort_by(lex_compare_string)

  let samples : Array[MetricSample] = []
  for k in keys {
    let (lbls, items) = buckets[k]
    match op {
      CountOverTime =>
        samples.push({
          labels: lbls,
          ts_ns: eval_ts,
          value: items.length().to_double(),
        })
      Rate =>
        samples.push({
          labels: lbls,
          ts_ns: eval_ts,
          value: items.length().to_double() / range_sec,
        })
      BytesOverTime => {
        let mut total_b = 0.0
        for item in items {
          total_b = total_b + utf8_byte_len(item.line).to_double()
        }
        samples.push({ labels: lbls, ts_ns: eval_ts, value: total_b, })
      }
      BytesRate => {
        let mut total_b = 0.0
        for item in items {
          total_b = total_b + utf8_byte_len(item.line).to_double()
        }
        samples.push({
          labels: lbls,
          ts_ns: eval_ts,
          value: total_b / range_sec,
        })
      }
      SumOverTime
      | AvgOverTime
      | MinOverTime
      | MaxOverTime
      | QuantileOverTime => {
        let vals : Array[Double] = []
        for item in items {
          match item.unwrapped {
            Some(v) => vals.push(v)
            None => ()
          }
        }
        if vals.is_empty() {
          continue
        }
        let agg_val : Double = match op {
          SumOverTime => {
            let mut sum = 0.0
            for v in vals {
              sum = sum + v
            }
            sum
          }
          AvgOverTime => {
            let mut sum = 0.0
            for v in vals {
              sum = sum + v
            }
            sum / vals.length().to_double()
          }
          MinOverTime => {
            let mut m = vals[0]
            for i = 1; i < vals.length(); i = i + 1 {
              if vals[i] < m {
                m = vals[i]
              }
            }
            m
          }
          MaxOverTime => {
            let mut m = vals[0]
            for i = 1; i < vals.length(); i = i + 1 {
              if vals[i] > m {
                m = vals[i]
              }
            }
            m
          }
          QuantileOverTime => compute_quantile(phi_opt.unwrap_or(0.5), vals)
          _ => 0.0
        }
        samples.push({ labels: lbls, ts_ns: eval_ts, value: agg_val, })
      }
      AbsentOverTime => ()
    }
  }
  samples
}

///|
fn group_labels(
  labels : Array[(String, String)],
  grouping : @ast.Grouping,
) -> Array[(String, String)] {
  match grouping {
    None => []
    By(keys) => {
      let out : Array[(String, String)] = []
      for pair in labels {
        if keys.contains(pair.0) {
          out.push(pair)
        }
      }
      out
    }
    Without(keys) => {
      let out : Array[(String, String)] = []
      for pair in labels {
        if !keys.contains(pair.0) {
          out.push(pair)
        }
      }
      out
    }
  }
}

///|
fn eval_vector_agg(
  op : @ast.VectorAggOp,
  k_opt : Int32?,
  grouping : @ast.Grouping,
  inner : MetricVal,
  eval_ts : Int64,
) -> Array[MetricSample] {
  let samples : Array[MetricSample] = match inner {
    Vec(arr) => arr
    Sc(v, ts) => [{ labels: [], ts_ns: ts, value: v, }]
  }
  if samples.is_empty() {
    return []
  }

  let groups : Map[String, (Array[(String, String)], Array[MetricSample])] = Map([],
  )
  for s in samples {
    let glbls = group_labels(s.labels, grouping)
    let gkey = format_label_set(glbls)
    match groups.get(gkey) {
      Some((_, arr)) => arr.push(s)
      None => groups[gkey] = (glbls, [s])
    }
  }
  let gkeys : Array[String] = []
  for k, _ in groups {
    gkeys.push(k)
  }
  gkeys.sort_by(lex_compare_string)

  if op is Topk || op is Bottomk {
    let k_limit = k_opt.unwrap_or(1)
    let out : Array[MetricSample] = []
    for gk in gkeys {
      let (_, grp_samples) = groups[gk]
      let sorted = grp_samples.copy()
      sorted.sort_by(fn(a, b) {
        let cmp = if op is Topk {
          if a.value > b.value {
            -1
          } else if a.value < b.value {
            1
          } else {
            0
          }
        } else if a.value < b.value {
          -1
        } else if a.value > b.value {
          1
        } else {
          0
        }
        if cmp != 0 {
          cmp
        } else {
          lex_compare_string(
            format_label_set(a.labels),
            format_label_set(b.labels),
          )
        }
      })
      let take = if k_limit < sorted.length() {
        k_limit
      } else {
        sorted.length()
      }
      for i = 0; i < take; i = i + 1 {
        out.push(sorted[i])
      }
    }
    return out
  }

  let out : Array[MetricSample] = []
  for gk in gkeys {
    let (glbls, grp_samples) = groups[gk]
    let n = grp_samples.length()
    let val : Double = match op {
      Sum => {
        let mut acc = 0.0
        for s in grp_samples {
          acc = acc + s.value
        }
        acc
      }
      Avg => {
        let mut acc = 0.0
        for s in grp_samples {
          acc = acc + s.value
        }
        acc / n.to_double()
      }
      Count => n.to_double()
      Min => {
        let mut m = grp_samples[0].value
        for i = 1; i < n; i = i + 1 {
          if grp_samples[i].value < m {
            m = grp_samples[i].value
          }
        }
        m
      }
      Max => {
        let mut m = grp_samples[0].value
        for i = 1; i < n; i = i + 1 {
          if grp_samples[i].value > m {
            m = grp_samples[i].value
          }
        }
        m
      }
      Stdvar | Stddev => {
        let mut sum = 0.0
        for s in grp_samples {
          sum = sum + s.value
        }
        let mean = sum / n.to_double()
        let mut sq = 0.0
        for s in grp_samples {
          let d = s.value - mean
          sq = sq + d * d
        }
        let variance = sq / n.to_double()
        if op is Stddev {
          variance.sqrt()
        } else {
          variance
        }
      }
      Topk | Bottomk => 0.0
    }
    out.push({ labels: glbls, ts_ns: eval_ts, value: val, })
  }
  out
}

///|
fn is_cmp_binop(op : @ast.MetricBinOp) -> Bool {
  match op {
    Eq | Neq | Lt | Lte | Gt | Gte => true
    _ => false
  }
}

///|
fn eval_arith_binop(op : @ast.MetricBinOp, a : Double, b : Double) -> Double {
  match op {
    Add => a + b
    Sub => a - b
    Mul => a * b
    Div => a / b
    Mod => a % b
    Pow => @math.pow(a, b)
    _ => 0.0
  }
}

///|
fn eval_cmp_binop(op : @ast.MetricBinOp, a : Double, b : Double) -> Bool {
  match op {
    Eq => a == b
    Neq => a != b
    Lt => a < b
    Lte => a <= b
    Gt => a > b
    Gte => a >= b
    _ => false
  }
}

///|
fn eval_binary_metric(
  op : @ast.MetricBinOp,
  bool_mod : Bool,
  lhs : MetricVal,
  rhs : MetricVal,
  eval_ts : Int64,
) -> MetricVal {
  let is_cmp = is_cmp_binop(op)
  match (lhs, rhs) {
    (Sc(a, _), Sc(b, _)) =>
      if is_cmp {
        Sc(if eval_cmp_binop(op, a, b) { 1.0 } else { 0.0 }, eval_ts)
      } else {
        Sc(eval_arith_binop(op, a, b), eval_ts)
      }
    (Vec(lv), Sc(b, _)) => {
      let out : Array[MetricSample] = []
      for s in lv {
        if is_cmp {
          let ok = eval_cmp_binop(op, s.value, b)
          if bool_mod {
            out.push({
              labels: s.labels,
              ts_ns: eval_ts,
              value: if ok {
                1.0
              } else {
                0.0
              },
            })
          } else if ok {
            out.push({ labels: s.labels, ts_ns: eval_ts, value: s.value, })
          }
        } else {
          out.push({
            labels: s.labels,
            ts_ns: eval_ts,
            value: eval_arith_binop(op, s.value, b),
          })
        }
      }
      Vec(out)
    }
    (Sc(a, _), Vec(rv)) => {
      let out : Array[MetricSample] = []
      for s in rv {
        if is_cmp {
          let ok = eval_cmp_binop(op, a, s.value)
          if bool_mod {
            out.push({
              labels: s.labels,
              ts_ns: eval_ts,
              value: if ok {
                1.0
              } else {
                0.0
              },
            })
          } else if ok {
            out.push({ labels: s.labels, ts_ns: eval_ts, value: s.value, })
          }
        } else {
          out.push({
            labels: s.labels,
            ts_ns: eval_ts,
            value: eval_arith_binop(op, a, s.value),
          })
        }
      }
      Vec(out)
    }
    (Vec(lv), Vec(rv)) => {
      // Broadcast empty-label singleton vector (e.g. `sum by (service) (err) / sum(total)`)
      if rv.length() == 1 &&
        rv[0].labels.is_empty() &&
        !(lv.length() == 1 && lv[0].labels.is_empty()) {
        return eval_binary_metric(
          op,
          bool_mod,
          Vec(lv),
          Sc(rv[0].value, eval_ts),
          eval_ts,
        )
      }
      if lv.length() == 1 &&
        lv[0].labels.is_empty() &&
        !(rv.length() == 1 && rv[0].labels.is_empty()) {
        return eval_binary_metric(
          op,
          bool_mod,
          Sc(lv[0].value, eval_ts),
          Vec(rv),
          eval_ts,
        )
      }
      let rmap : Map[String, MetricSample] = Map([])
      for rs in rv {
        rmap[format_label_set(rs.labels)] = rs
      }
      let out : Array[MetricSample] = []
      for ls in lv {
        let key = format_label_set(ls.labels)
        match rmap.get(key) {
          Some(rs) =>
            if is_cmp {
              let ok = eval_cmp_binop(op, ls.value, rs.value)
              if bool_mod {
                out.push({
                  labels: ls.labels,
                  ts_ns: eval_ts,
                  value: if ok {
                    1.0
                  } else {
                    0.0
                  },
                })
              } else if ok {
                out.push({ labels: ls.labels, ts_ns: eval_ts, value: ls.value, })
              }
            } else {
              out.push({
                labels: ls.labels,
                ts_ns: eval_ts,
                value: eval_arith_binop(op, ls.value, rs.value),
              })
            }
          None => ()
        }
      }
      Vec(out)
    }
  }
}

///|
fn Engine::eval_metric_at(
  self : Engine,
  expr : @ast.MetricExpr,
  eval_ts : Int64,
) -> MetricVal {
  match expr {
    Number(n, _) => Sc(n, eval_ts)
    UnaryNeg(inner, _) =>
      match self.eval_metric_at(inner, eval_ts) {
        Sc(v, ts) => Sc(-v, ts)
        Vec(samples) => {
          let out : Array[MetricSample] = []
          for s in samples {
            out.push({ labels: s.labels, ts_ns: s.ts_ns, value: -s.value, })
          }
          Vec(out)
        }
      }
    RangeAgg(op, phi_opt, lq, range_ns, offset_ns, _) =>
      Vec(self.eval_range_agg(op, phi_opt, lq, range_ns, offset_ns, eval_ts))
    VectorAgg(op, k_opt, grouping, inner, _) => {
      let iv = self.eval_metric_at(inner, eval_ts)
      Vec(eval_vector_agg(op, k_opt, grouping, iv, eval_ts))
    }
    Binary(op, bool_mod, lhs, rhs, _) => {
      let lv = self.eval_metric_at(lhs, eval_ts)
      let rv = self.eval_metric_at(rhs, eval_ts)
      eval_binary_metric(op, bool_mod, lv, rv, eval_ts)
    }
  }
}

///|
/// Execute an instant LogQL query (log pipeline or metric query) against loaded streams.
/// If `at_ns` is omitted, metric queries default to the latest log timestamp loaded in the engine,
/// and log pipeline queries evaluate over all loaded entries.
pub fn Engine::query(
  self : Engine,
  logql : String,
  at_ns? : Int64,
) -> EvalOutput {
  let pr = @parser.parse(logql)
  if !pr.is_ok() {
    return { result: None, diagnostics: pr.diagnostics, }
  }
  let q = pr.query.unwrap()
  let vdiags = validate_query(q)
  if !vdiags.is_empty() {
    return { result: None, diagnostics: vdiags, }
  }
  match q {
    Log(lq) => {
      let streams = self.eval_log_query_window(lq, None, at_ns, None)
      { result: Some(Streams(streams)), diagnostics: [], }
    }
    Metric(me) => {
      let eval_ts = at_ns.unwrap_or(self.max_ts_ns())
      let res : QueryResult = match self.eval_metric_at(me, eval_ts) {
        Vec(samples) => Vector(samples)
        Sc(v, ts) => Scalar(v, ts)
      }
      { result: Some(res), diagnostics: [], }
    }
  }
}

///|
/// Execute a LogQL range query over `[start_ns, end_ns]` with step `step_ns`.
/// Log queries return `Streams` within `[start_ns, end_ns]`; metric queries return a `Matrix`.
pub fn Engine::query_range(
  self : Engine,
  logql : String,
  start_ns : Int64,
  end_ns : Int64,
  step_ns : Int64,
) -> EvalOutput {
  let pr = @parser.parse(logql)
  if !pr.is_ok() {
    return { result: None, diagnostics: pr.diagnostics, }
  }
  let q = pr.query.unwrap()
  let vdiags = validate_query(q)
  if !vdiags.is_empty() {
    return { result: None, diagnostics: vdiags, }
  }
  if step_ns <= 0L {
    return {
      result: None,
      diagnostics: [
        {
          phase: "evaluator",
          message: "query_range step_ns must be positive",
          span: q.span(),
        },
      ],
    }
  }
  if end_ns < start_ns {
    return {
      result: None,
      diagnostics: [
        {
          phase: "evaluator",
          message: "query_range end_ns must be >= start_ns",
          span: q.span(),
        },
      ],
    }
  }
  match q {
    Log(lq) => {
      let streams = self.eval_log_query_window(
        lq,
        None,
        Some(end_ns),
        Some(start_ns),
      )
      { result: Some(Streams(streams)), diagnostics: [], }
    }
    Metric(me) => {
      let series_map : Map[
        String,
        (Array[(String, String)], Array[(Int64, Double)]),
      ] = Map([])
      let mut t = start_ns
      while t <= end_ns {
        match self.eval_metric_at(me, t) {
          Vec(samples) =>
            for s in samples {
              let key = format_label_set(s.labels)
              match series_map.get(key) {
                Some((_, pts)) => pts.push((t, s.value))
                None => series_map[key] = (s.labels, [(t, s.value)])
              }
            }
          Sc(v, _) => {
            let key = "{}"
            match series_map.get(key) {
              Some((_, pts)) => pts.push((t, v))
              None => series_map[key] = ([], [(t, v)])
            }
          }
        }
        t = t + step_ns
      }
      let keys : Array[String] = []
      for k, _ in series_map {
        keys.push(k)
      }
      keys.sort_by(lex_compare_string)
      let out : Array[MatrixSeries] = []
      for k in keys {
        let (lbls, pts) = series_map[k]
        out.push({ labels: lbls, values: pts, })
      }
      { result: Some(Matrix(out)), diagnostics: [], }
    }
  }
}
