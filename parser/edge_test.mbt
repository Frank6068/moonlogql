///|
test "parser edge: unary plus, negative offset, and label filter unary +/-" {
  let r1 = @parser.parse("+count_over_time({app=\"a\"} [5m] offset -2m)")
  assert_true(r1.is_ok())
  let r2 = @parser.parse(
    "{app=\"a\"} | lat > +100ms, delta <= -50ms, code != 500",
  )
  assert_true(r2.is_ok())
  let r3 = @parser.parse("count_over_time({app=\"a\"} [5m]) != 0")
  assert_true(r3.is_ok())
  let r4 = @parser.parse("count_over_time({app=\"a\"} [5m]) <= 10")
  assert_true(r4.is_ok())
  let r5 = @parser.parse("sum without (a,) (count_over_time({app=\"a\"} [1m]))")
  assert_true(r5.is_ok())
}

///|
test "parser diagnostics: malformed binary expressions and grouping clauses" {
  let bad_queries = [
    "1 or", "1 and", "1 unless", "1 == ", "1 != ", "1 <= ", "1 + ", "1 * ", "2 ^ ",
    "-", "+", "1 + on(a", "1 + ignoring(", "sum by (", "sum by (a b) (count_over_time({app=\"a\"} [1m]))",
    "sum without (a, 123) (count_over_time({app=\"a\"} [1m]))",
  ]
  for q in bad_queries {
    let r = @parser.parse(q)
    assert_false(r.is_ok())
    assert_true(r.diagnostics.length() > 0)
  }
}

///|
test "parser diagnostics: malformed metric functions, label_replace, vector, sort, offset, @" {
  let bad_queries = [
    "label_replace", "label_replace(", "label_replace(1", "label_replace(1, \"dst\"",
    "label_replace(1, \"dst\", \"$1\"", "label_replace(1, \"dst\", \"$1\", \"src\"",
    "label_replace(1, \"dst\", \"$1\", \"src\", \".*\"", "label_replace(1, 123, \"$1\", \"src\", \".*\")",
    "vector 1", "vector(", "vector(1", "sort 1", "sort(", "sort(1", "sort_desc(1",
    "topk(5", "topk(5, ", "topk(not_num, count_over_time({a=\"1\"} [1m]))", "quantile_over_time(",
    "quantile_over_time(0.5", "quantile_over_time(0.5, {a=\"1\"} [1m]", "count_over_time {a=\"1\"} [1m]",
    "count_over_time({a=\"1\"}", "count_over_time({a=\"1\"} [1m] offset", "count_over_time({a=\"1\"} [1m] offset -",
    "count_over_time({a=\"1\"} [1m] @ bad)", "(1 + 2", "1 + )",
  ]
  for q in bad_queries {
    let r = @parser.parse(q)
    assert_false(r.is_ok())
    assert_true(r.diagnostics.length() > 0)
  }
}

///|
test "parser diagnostics: malformed label filters and unary +/- errors" {
  let bad_queries = [
    "{app=\"a\"} | (status == 200", "{app=\"a\"} | status == +\"bad\"", "{app=\"a\"} | status == -\"bad\"",
    "{app=\"a\"} | status ? 200", "{app=\"a\"} | 123 == 200", "{app=\"a\"} | status == )",
  ]
  for q in bad_queries {
    let r = @parser.parse(q)
    assert_false(r.is_ok())
    assert_true(r.diagnostics.length() > 0)
  }
}
