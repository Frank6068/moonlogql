///|
/// Pre-compiled stream selector matcher (regexes compiled once per query).
priv enum CompiledMatcher {
  Eq(String, String)
  Neq(String, String)
  Regex(String, @re2.CompiledRegex)
  NotRegex(String, @re2.CompiledRegex)
}

///|
/// Pre-compiled right-hand literal inside label filter expressions.
priv enum CompiledFilterVal {
  Str(String)
  Number(Double)
  DurationNs(Int64)
  Bytes(Double)
  Regex(@re2.CompiledRegex)
  Ip(IpMatcher)
}

///|
/// Pre-compiled label filter boolean AST.
priv enum CompiledLabelExpr {
  Compare(String, @ast.LabelCmpOp, CompiledFilterVal)
  And(CompiledLabelExpr, CompiledLabelExpr)
  Or(CompiledLabelExpr, CompiledLabelExpr)
}

///|
priv enum CompiledDropItem {
  Name(String)
  Matcher(String, CompiledLabelExpr)
}

///|
priv enum CompiledLabelFmtItem {
  Rename(String, String)
  Template(String, CompiledTemplate)
}

///|
/// Pre-compiled LogQL pipeline stage (regexes, IP matchers, patterns, and templates compiled once).
priv enum CompiledStage {
  LineContains(String)
  LineNotContains(String)
  LineRegex(@re2.CompiledRegex)
  LineNotRegex(@re2.CompiledRegex)
  LinePattern(CompiledPattern)
  LineNotPattern(CompiledPattern)
  LineIp(IpMatcher, Bool) // matcher, negated
  LineOr(Array[CompiledStage])
  JsonParser(Array[@ast.LabelMapping])
  LogfmtParser(Bool, Bool, Array[@ast.LabelMapping]) // strict, keep_empty, mappings
  PatternParser(CompiledPattern)
  RegexpParser(@re2.CompiledRegex)
  Unpack
  LabelFilter(CompiledLabelExpr)
  LineFormat(CompiledTemplate)
  LabelFormat(Array[CompiledLabelFmtItem])
  Drop(Array[String])
  DropExpr(Array[CompiledDropItem])
  Keep(Array[String])
  KeepExpr(Array[CompiledDropItem])
  Decolorize
  Unwrap(String, @ast.UnwrapConv)
}

///|
priv struct CompiledLogQuery {
  selector : Array[CompiledMatcher]
  eq_matchers : Array[(String, String)]
  stages : Array[CompiledStage]
  has_unwrap : Bool
}

///|
priv enum CompiledMetricExpr {
  Number(Double)
  UnaryNeg(CompiledMetricExpr)
  RangeAgg(@ast.RangeAggOp, Double?, CompiledLogQuery, Int64, Int64?, Int64?) // op, phi?, lq, range_ns, offset_ns?, at_ns?
  Subquery(
    @ast.RangeAggOp,
    Double?,
    CompiledMetricExpr,
    Int64,
    Int64?,
    Int64?,
    Int64?,
  ) // op, phi?, inner, range_ns, step_ns?, offset_ns?, at_ns?
  VectorAgg(@ast.VectorAggOp, Int32?, @ast.Grouping, CompiledMetricExpr)
  Binary(
    @ast.MetricBinOp,
    Bool,
    @ast.VectorMatching?,
    CompiledMetricExpr,
    CompiledMetricExpr,
  )
  LabelReplace(CompiledMetricExpr, String, String, String, @re2.CompiledRegex)
  VectorFn(CompiledMetricExpr)
  Sort(CompiledMetricExpr, Bool)
}

///|
priv enum CompiledQuery {
  Log(CompiledLogQuery)
  Metric(CompiledMetricExpr)
}

///|
/// A parsed, statically validated, and pre-compiled LogQL query plan.
/// Regexes, IP CIDR matchers, patterns, and Loki Go-templates are compiled once
/// and reused across every log entry, range step, and subquery step.
pub struct PreparedQuery {
  source : String
  span : @ast.Span
  priv plan : CompiledQuery
}

///|
/// Return true when this prepared query evaluates to a metric (Vector/Scalar/Matrix)
/// rather than log streams.
pub fn PreparedQuery::is_metric(self : PreparedQuery) -> Bool {
  self.plan is Metric(_)
}

///|
fn compile_label_expr(expr : @ast.LabelFilterExpr) -> CompiledLabelExpr {
  match expr {
    And(l, r, _) => And(compile_label_expr(l), compile_label_expr(r))
    Or(l, r, _) => Or(compile_label_expr(l), compile_label_expr(r))
    Compare(name, op, fval, _) => {
      let cfv : CompiledFilterVal = match (op, fval) {
        (Regex, Str(pat)) | (NotRegex, Str(pat)) =>
          match @re2.compile_re2_full(pat) {
            Ok(re) => Regex(re)
            Err(_) => Str(pat)
          }
        (_, Str(s)) => Str(s)
        (_, Number(n)) => Number(n)
        (_, DurationNs(ns)) => DurationNs(ns)
        (_, Bytes(b)) => Bytes(b)
        (_, Ip(pat)) =>
          match parse_ip_matcher(pat) {
            Ok(m) => Ip(m)
            Err(_) => Str(pat)
          }
      }
      Compare(name, op, cfv)
    }
  }
}

///|
fn compile_stage(st : @ast.PipelineStage) -> CompiledStage {
  match st {
    LineFilter(op, pat, _) =>
      match op {
        Contains => LineContains(pat)
        NotContains => LineNotContains(pat)
        Regex =>
          match @re2.compile_re2(pat) {
            Ok(re) => LineRegex(re)
            Err(_) => LineContains(pat)
          }
        NotRegex =>
          match @re2.compile_re2(pat) {
            Ok(re) => LineNotRegex(re)
            Err(_) => LineNotContains(pat)
          }
        Pattern => LinePattern(compile_pattern_spec(pat))
        NotPattern => LineNotPattern(compile_pattern_spec(pat))
      }
    LineFilterIp(op, pat, _) =>
      match parse_ip_matcher(pat) {
        Ok(m) => LineIp(m, op is NotContains)
        Err(_) => LineContains(pat)
      }
    LineFilterOr(branches, _) => LineOr(branches.map(compile_stage))
    JsonParser(maps, _) => JsonParser(maps)
    LogfmtParser(maps, _) => LogfmtParser(false, false, maps)
    LogfmtFlagsParser(strict, keep_empty, maps, _) =>
      LogfmtParser(strict, keep_empty, maps)
    PatternParser(pat, _) => PatternParser(compile_pattern_spec(pat))
    RegexpParser(pat, _) =>
      match @re2.compile_re2(pat) {
        Ok(re) => RegexpParser(re)
        Err(_) => PatternParser(compile_pattern_spec(""))
      }
    Unpack(_) => Unpack
    LabelFilter(expr, _) => LabelFilter(compile_label_expr(expr))
    LineFormat(tmpl, _) => LineFormat(compile_template(tmpl))
    LabelFormat(mappings, _) => {
      let items : Array[CompiledLabelFmtItem] = []
      for m in mappings {
        if m.is_template {
          items.push(Template(m.target, compile_template(m.source)))
        } else {
          items.push(Rename(m.target, m.source))
        }
      }
      LabelFormat(items)
    }
    Drop(names, _) => Drop(names)
    DropExpr(items, _) => {
      let citems : Array[CompiledDropItem] = []
      for it in items {
        match it {
          Name(n) => citems.push(Name(n))
          Matcher(expr) =>
            match extract_filter_label_name(expr) {
              Some(lbl) => citems.push(Matcher(lbl, compile_label_expr(expr)))
              None => ()
            }
        }
      }
      DropExpr(citems)
    }
    Keep(names, _) => Keep(names)
    KeepExpr(items, _) => {
      let citems : Array[CompiledDropItem] = []
      for it in items {
        match it {
          Name(n) => citems.push(Name(n))
          Matcher(expr) =>
            match extract_filter_label_name(expr) {
              Some(lbl) => citems.push(Matcher(lbl, compile_label_expr(expr)))
              None => ()
            }
        }
      }
      KeepExpr(citems)
    }
    Decolorize(_) => Decolorize
    Unwrap(lbl, conv, _) => Unwrap(lbl, conv)
  }
}

///|
fn compile_log_query(lq : @ast.LogQuery) -> CompiledLogQuery {
  let selector : Array[CompiledMatcher] = []
  let eq_matchers : Array[(String, String)] = []
  for m in lq.selector.matchers {
    match m.op {
      Eq => {
        selector.push(Eq(m.name, m.value))
        eq_matchers.push((m.name, m.value))
      }
      Neq => selector.push(Neq(m.name, m.value))
      Regex =>
        match @re2.compile_re2_full(m.value) {
          Ok(re) => selector.push(Regex(m.name, re))
          Err(_) => selector.push(Eq(m.name, m.value))
        }
      NotRegex =>
        match @re2.compile_re2_full(m.value) {
          Ok(re) => selector.push(NotRegex(m.name, re))
          Err(_) => selector.push(Neq(m.name, m.value))
        }
    }
  }
  let stages : Array[CompiledStage] = []
  let mut has_unwrap = false
  for st in lq.stages {
    if st is Unwrap(_, _, _) {
      has_unwrap = true
    }
    stages.push(compile_stage(st))
  }
  { selector, eq_matchers, stages, has_unwrap, }
}

///|
fn compile_metric_expr(expr : @ast.MetricExpr) -> CompiledMetricExpr {
  match expr {
    Number(n, _) => Number(n)
    UnaryNeg(inner, _) => UnaryNeg(compile_metric_expr(inner))
    RangeAgg(op, phi, lq, range_ns, offset_ns, _) =>
      RangeAgg(op, phi, compile_log_query(lq), range_ns, offset_ns, None)
    RangeAggAt(op, phi, lq, range_ns, offset_ns, at_ns, _) =>
      RangeAgg(op, phi, compile_log_query(lq), range_ns, offset_ns, Some(at_ns))
    Subquery(op, phi, inner, range_ns, step_ns, offset_ns, at_ns, _) =>
      Subquery(
        op,
        phi,
        compile_metric_expr(inner),
        range_ns,
        step_ns,
        offset_ns,
        at_ns,
      )
    VectorAgg(op, k, grp, inner, _) =>
      VectorAgg(op, k, grp, compile_metric_expr(inner))
    Binary(op, bool_mod, lhs, rhs, _) =>
      Binary(
        op,
        bool_mod,
        None,
        compile_metric_expr(lhs),
        compile_metric_expr(rhs),
      )
    BinaryMatch(op, bool_mod, vm, lhs, rhs, _) =>
      Binary(
        op,
        bool_mod,
        Some(vm),
        compile_metric_expr(lhs),
        compile_metric_expr(rhs),
      )
    LabelReplace(inner, dst, repl, src, regex, _) => {
      let compiled = match @re2.compile_re2_full(regex) {
        Ok(re) => re
        Err(_) => @re2.compile_re2_full(".*").unwrap()
      }
      LabelReplace(compile_metric_expr(inner), dst, repl, src, compiled)
    }
    VectorFn(inner, _) => VectorFn(compile_metric_expr(inner))
    Sort(inner, desc, _) => Sort(compile_metric_expr(inner), desc)
  }
}

///|
/// Parse, statically validate, and compile a LogQL query into a reusable `PreparedQuery`.
pub fn prepare_query(
  logql : String,
) -> Result[PreparedQuery, Array[@ast.Diagnostic]] {
  let pr = @parser.parse(logql)
  if !pr.is_ok() {
    return Err(pr.diagnostics)
  }
  let q = pr.query.unwrap()
  let vdiags = validate_query(q)
  if !vdiags.is_empty() {
    return Err(vdiags)
  }
  let plan : CompiledQuery = match q {
    Log(lq) => Log(compile_log_query(lq))
    Metric(me) => Metric(compile_metric_expr(me))
  }
  Ok({ source: logql, span: q.span(), plan, })
}

///|
/// Binary search: first index `i` in chronologically sorted `entries` where `entries[i].ts_ns > target`.
fn lower_bound_gt(entries : Array[LogEntry], target : Int64) -> Int32 {
  let mut lo = 0
  let mut hi = entries.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if entries[mid].ts_ns <= target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
/// Binary search: first index `i` in chronologically sorted `entries` where `entries[i].ts_ns >= target`.
fn lower_bound_ge(entries : Array[LogEntry], target : Int64) -> Int32 {
  let mut lo = 0
  let mut hi = entries.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if entries[mid].ts_ns < target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}
