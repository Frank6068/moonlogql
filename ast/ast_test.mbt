///|
test "span merge spans start to end" {
  let a : @ast.Span = { start_line: 1, start_col: 2, end_line: 1, end_col: 5, }
  let b : @ast.Span = { start_line: 2, start_col: 1, end_line: 2, end_col: 10, }
  let merged = @ast.Span::merge(a, b)
  assert_eq(merged, { start_line: 1, start_col: 2, end_line: 2, end_col: 10, })
}

///|
test "diagnostic format renders phase line col message" {
  let d : @ast.Diagnostic = {
    phase: "parser",
    message: "expected `}`",
    span: { start_line: 3, start_col: 14, end_line: 3, end_col: 15, },
  }
  assert_eq(d.format(), "[parser] 3:14: expected `}`")
}

///|
test "match op and line filter op formatting" {
  assert_eq(@ast.MatchOp::Eq.to_logql(), "=")
  assert_eq(@ast.MatchOp::Neq.to_logql(), "!=")
  assert_eq(@ast.MatchOp::Regex.to_logql(), "=~")
  assert_eq(@ast.MatchOp::NotRegex.to_logql(), "!~")
  assert_eq(@ast.LineFilterOp::Contains.to_logql(), "|=")
  assert_eq(@ast.LineFilterOp::NotContains.to_logql(), "!=")
  assert_eq(@ast.LineFilterOp::Regex.to_logql(), "|~")
  assert_eq(@ast.LineFilterOp::NotRegex.to_logql(), "!~")
}

///|
test "stream selector to_logql formatting" {
  let sp : @ast.Span = {
    start_line: 1,
    start_col: 1,
    end_line: 1,
    end_col: 20,
  }
  let sel : @ast.StreamSelector = {
    matchers: [
      { name: "env", op: Eq, value: "prod", span: sp, },
      { name: "service", op: Regex, value: "api|web", span: sp, },
    ],
    span: sp,
  }
  assert_eq(sel.to_logql(), "{env=\"prod\", service=~\"api|web\"}")
}

///|
test "range agg op names" {
  assert_eq(@ast.RangeAggOp::CountOverTime.to_logql(), "count_over_time")
  assert_eq(@ast.RangeAggOp::Rate.to_logql(), "rate")
  assert_eq(@ast.RangeAggOp::BytesOverTime.to_logql(), "bytes_over_time")
  assert_eq(@ast.RangeAggOp::BytesRate.to_logql(), "bytes_rate")
  assert_eq(@ast.RangeAggOp::SumOverTime.to_logql(), "sum_over_time")
  assert_eq(@ast.RangeAggOp::AvgOverTime.to_logql(), "avg_over_time")
  assert_eq(@ast.RangeAggOp::MinOverTime.to_logql(), "min_over_time")
  assert_eq(@ast.RangeAggOp::MaxOverTime.to_logql(), "max_over_time")
  assert_eq(@ast.RangeAggOp::QuantileOverTime.to_logql(), "quantile_over_time")
  assert_eq(@ast.RangeAggOp::AbsentOverTime.to_logql(), "absent_over_time")
}

///|
test "vector agg op names" {
  assert_eq(@ast.VectorAggOp::Sum.to_logql(), "sum")
  assert_eq(@ast.VectorAggOp::Avg.to_logql(), "avg")
  assert_eq(@ast.VectorAggOp::Count.to_logql(), "count")
  assert_eq(@ast.VectorAggOp::Min.to_logql(), "min")
  assert_eq(@ast.VectorAggOp::Max.to_logql(), "max")
  assert_eq(@ast.VectorAggOp::Topk.to_logql(), "topk")
  assert_eq(@ast.VectorAggOp::Bottomk.to_logql(), "bottomk")
  assert_eq(@ast.VectorAggOp::Stdvar.to_logql(), "stdvar")
  assert_eq(@ast.VectorAggOp::Stddev.to_logql(), "stddev")
}

///|
test "format_duration_ns across units" {
  assert_eq(@ast.format_duration_ns(0L), "0s")
  assert_eq(@ast.format_duration_ns(500L), "500ns")
  assert_eq(@ast.format_duration_ns(250_000_000L), "250ms")
  assert_eq(@ast.format_duration_ns(30_000_000_000L), "30s")
  assert_eq(@ast.format_duration_ns(300_000_000_000L), "5m")
  assert_eq(@ast.format_duration_ns(7_200_000_000_000L), "2h")
  assert_eq(@ast.format_duration_ns(86_400_000_000_000L), "1d")
}

///|
test "query and metric_expr span accessors" {
  let sp : @ast.Span = { start_line: 1, start_col: 5, end_line: 1, end_col: 9, }
  let me : @ast.MetricExpr = Number(42.0, sp)
  assert_eq(me.span(), sp)
  let q : @ast.Query = Metric(me)
  assert_eq(q.span(), sp)
}

///|
test "Loki v3.7 pattern line filter ops format to |> and !>" {
  assert_eq(@ast.LineFilterOp::Pattern.to_logql(), "|>")
  assert_eq(@ast.LineFilterOp::NotPattern.to_logql(), "!>")
}

///|
test "Loki v3.7 range agg ops format cleanly" {
  assert_eq(@ast.RangeAggOp::RateCounter.to_logql(), "rate_counter")
  assert_eq(@ast.RangeAggOp::FirstOverTime.to_logql(), "first_over_time")
  assert_eq(@ast.RangeAggOp::LastOverTime.to_logql(), "last_over_time")
  assert_eq(@ast.RangeAggOp::StdvarOverTime.to_logql(), "stdvar_over_time")
  assert_eq(@ast.RangeAggOp::StddevOverTime.to_logql(), "stddev_over_time")
}

///|
test "Loki v3.7 vector agg approx_topk formats cleanly" {
  assert_eq(@ast.VectorAggOp::ApproxTopk.to_logql(), "approx_topk")
}

///|
test "MetricExpr span covers all v3.7 variants" {
  let sp : @ast.Span = {
    start_line: 1,
    start_col: 1,
    end_line: 1,
    end_col: 10,
  }
  let num : @ast.MetricExpr = Number(1.0, sp)
  assert_eq(@ast.MetricExpr::VectorFn(num, sp).span(), sp)
  assert_eq(@ast.MetricExpr::Sort(num, true, sp).span(), sp)
  assert_eq(
    @ast.MetricExpr::LabelReplace(num, "d", "$1", "s", ".*", sp).span(),
    sp,
  )
  assert_eq(
    @ast.MetricExpr::Subquery(MaxOverTime, None, num, 60L, None, None, None, sp).span(),
    sp,
  )
}
