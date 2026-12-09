///|
/// 1-based source location span used across lexer, parser, validator, and evaluator diagnostics.
#derive(Eq, Debug)
pub(all) struct Span {
  start_line : Int32
  start_col : Int32
  end_line : Int32
  end_col : Int32
}

///|
/// Merge two spans from `start` through `end`.
pub fn Span::merge(start : Span, end : Span) -> Span {
  {
    start_line: start.start_line,
    start_col: start.start_col,
    end_line: end.end_line,
    end_col: end.end_col,
  }
}

///|
/// Structured error diagnostic with compilation/evaluation phase and source span.
#derive(Eq, Debug)
pub(all) struct Diagnostic {
  phase : String
  message : String
  span : Span
}

///|
/// Render diagnostic as `[phase] line:col: message`.
pub fn Diagnostic::format(self : Diagnostic) -> String {
  "[\{self.phase}] \{self.span.start_line}:\{self.span.start_col}: \{self.message}"
}

///|
/// Stream label matcher operator (`=`, `!=`, `=~`, `!~`).
#derive(Eq, Debug)
pub(all) enum MatchOp {
  Eq // =
  Neq // !=
  Regex // =~
  NotRegex // !~
}

///|
/// A single stream label matcher inside `{key="val", ...}`.
#derive(Eq, Debug)
pub(all) struct LabelMatcher {
  name : String
  op : MatchOp
  value : String
  span : Span
}

///|
/// Log stream selector `{app="api", env=~"prod.*"}`.
#derive(Eq, Debug)
pub(all) struct StreamSelector {
  matchers : Array[LabelMatcher]
  span : Span
}

///|
/// Log line filter operator (`|=`, `!=`, `|~`, `!~`).
#derive(Eq, Debug)
pub(all) enum LineFilterOp {
  Contains // |=
  NotContains // !=
  Regex // |~
  NotRegex // !~
}

///|
/// Comparison operator inside label filter expressions (`| status >= 500`).
#derive(Eq, Debug)
pub(all) enum LabelCmpOp {
  Eq // == or =
  Neq // !=
  Regex // =~
  NotRegex // !~
  Lt // <
  Lte // <=
  Gt // >
  Gte // >=
}

///|
/// Right-hand literal value in a label filter comparison.
#derive(Eq, Debug)
pub(all) enum FilterValue {
  Str(String)
  Number(Double)
  DurationNs(Int64)
  Bytes(Double)
}

///|
/// Boolean expression inside a label filter stage (`| status >= 500 and method != "GET"`).
#derive(Eq, Debug)
pub(all) enum LabelFilterExpr {
  Compare(String, LabelCmpOp, FilterValue, Span)
  And(LabelFilterExpr, LabelFilterExpr, Span)
  Or(LabelFilterExpr, LabelFilterExpr, Span)
}

///|
/// Conversion modifier for `| unwrap duration_seconds(latency)` etc.
#derive(Eq, Debug)
pub(all) enum UnwrapConv {
  Numeric
  Duration
  DurationSeconds
  Bytes
}

///|
/// Explicit field mapping in `| json field="a.b"` or `| label_format dst=src`.
#derive(Eq, Debug)
pub(all) struct LabelMapping {
  target : String
  source : String
  is_template : Bool
  span : Span
}

///|
/// A single LogQL log pipeline stage following a `{...}` stream selector.
#derive(Eq, Debug)
pub(all) enum PipelineStage {
  LineFilter(LineFilterOp, String, Span)
  JsonParser(Array[LabelMapping], Span)
  LogfmtParser(Array[LabelMapping], Span)
  PatternParser(String, Span)
  RegexpParser(String, Span)
  LabelFilter(LabelFilterExpr, Span)
  LineFormat(String, Span)
  LabelFormat(Array[LabelMapping], Span)
  Drop(Array[String], Span)
  Keep(Array[String], Span)
  Decolorize(Span)
  Unwrap(String, UnwrapConv, Span)
}

///|
/// Complete LogQL log pipeline query: stream selector + zero or more pipeline stages.
#derive(Eq, Debug)
pub(all) struct LogQuery {
  selector : StreamSelector
  stages : Array[PipelineStage]
  span : Span
}

///|
/// LogQL range aggregation function (log-to-metric conversion over `[duration]`).
#derive(Eq, Debug)
pub(all) enum RangeAggOp {
  CountOverTime
  Rate
  BytesOverTime
  BytesRate
  SumOverTime
  AvgOverTime
  MinOverTime
  MaxOverTime
  QuantileOverTime
  AbsentOverTime
}

///|
/// LogQL vector aggregation operator (`sum`, `avg`, `count`, `min`, `max`, `topk`, `bottomk`, `stdvar`, `stddev`).
#derive(Eq, Debug)
pub(all) enum VectorAggOp {
  Sum
  Avg
  Count
  Min
  Max
  Topk
  Bottomk
  Stdvar
  Stddev
}

///|
/// Grouping modifier for vector aggregation (`by (a, b)` or `without (pod)`).
#derive(Eq, Debug)
pub(all) enum Grouping {
  None
  By(Array[String])
  Without(Array[String])
}

///|
/// Binary operator for metric expressions.
#derive(Eq, Debug)
pub(all) enum MetricBinOp {
  Add
  Sub
  Mul
  Div
  Mod
  Pow
  Eq
  Neq
  Lt
  Lte
  Gt
  Gte
}

///|
/// LogQL metric expression AST.
#derive(Eq, Debug)
pub(all) enum MetricExpr {
  Number(Double, Span)
  RangeAgg(RangeAggOp, Double?, LogQuery, Int64, Int64?, Span) // op, quantile?, log_query, range_ns, offset_ns?, span
  VectorAgg(VectorAggOp, Int32?, Grouping, MetricExpr, Span) // op, k?, grouping, inner, span
  Binary(MetricBinOp, Bool, MetricExpr, MetricExpr, Span) // op, bool_mod, lhs, rhs, span
  UnaryNeg(MetricExpr, Span)
}

///|
/// Top-level LogQL query: either a Log Pipeline query or a Metric query.
#derive(Eq, Debug)
pub(all) enum Query {
  Log(LogQuery)
  Metric(MetricExpr)
}

///|
/// Extract span from a `MetricExpr`.
pub fn MetricExpr::span(self : MetricExpr) -> Span {
  match self {
    Number(_, s)
    | RangeAgg(_, _, _, _, _, s)
    | VectorAgg(_, _, _, _, s)
    | Binary(_, _, _, _, s)
    | UnaryNeg(_, s) => s
  }
}

///|
/// Extract span from a top-level `Query`.
pub fn Query::span(self : Query) -> Span {
  match self {
    Log(lq) => lq.span
    Metric(me) => me.span()
  }
}

///|
/// Format a `MatchOp` back to LogQL syntax.
pub fn MatchOp::to_logql(self : MatchOp) -> String {
  match self {
    Eq => "="
    Neq => "!="
    Regex => "=~"
    NotRegex => "!~"
  }
}

///|
/// Format a `LineFilterOp` back to LogQL syntax.
pub fn LineFilterOp::to_logql(self : LineFilterOp) -> String {
  match self {
    Contains => "|="
    NotContains => "!="
    Regex => "|~"
    NotRegex => "!~"
  }
}

///|
/// Format a `StreamSelector` back to LogQL syntax.
pub fn StreamSelector::to_logql(self : StreamSelector) -> String {
  let buf = StringBuilder()
  buf.write_char('{')
  for i = 0; i < self.matchers.length(); i = i + 1 {
    if i > 0 {
      buf.write_string(", ")
    }
    let m = self.matchers[i]
    buf.write_string(m.name)
    buf.write_string(m.op.to_logql())
    buf.write_string("\"\{m.value}\"")
  }
  buf.write_char('}')
  buf.to_string()
}

///|
/// Format a `RangeAggOp` name.
pub fn RangeAggOp::to_logql(self : RangeAggOp) -> String {
  match self {
    CountOverTime => "count_over_time"
    Rate => "rate"
    BytesOverTime => "bytes_over_time"
    BytesRate => "bytes_rate"
    SumOverTime => "sum_over_time"
    AvgOverTime => "avg_over_time"
    MinOverTime => "min_over_time"
    MaxOverTime => "max_over_time"
    QuantileOverTime => "quantile_over_time"
    AbsentOverTime => "absent_over_time"
  }
}

///|
/// Format a `VectorAggOp` name.
pub fn VectorAggOp::to_logql(self : VectorAggOp) -> String {
  match self {
    Sum => "sum"
    Avg => "avg"
    Count => "count"
    Min => "min"
    Max => "max"
    Topk => "topk"
    Bottomk => "bottomk"
    Stdvar => "stdvar"
    Stddev => "stddev"
  }
}

///|
/// Format a duration in nanoseconds into compact LogQL notation (e.g. `5m`, `30s`, `500ms`).
pub fn format_duration_ns(ns : Int64) -> String {
  let ms : Int64 = 1_000_000L
  let sec : Int64 = 1_000_000_000L
  let min : Int64 = 60L * sec
  let hour : Int64 = 3600L * sec
  let day : Int64 = 86400L * sec
  if ns == 0L {
    "0s"
  } else if ns % day == 0L {
    "\{ns / day}d"
  } else if ns % hour == 0L {
    "\{ns / hour}h"
  } else if ns % min == 0L {
    "\{ns / min}m"
  } else if ns % sec == 0L {
    "\{ns / sec}s"
  } else if ns % ms == 0L {
    "\{ns / ms}ms"
  } else {
    "\{ns}ns"
  }
}
