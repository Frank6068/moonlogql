///|
fn parse_ok(src : String) -> @ast.Query raise {
  let pr = @parser.parse(src)
  assert_true(pr.is_ok())
  pr.query.unwrap()
}

///|
fn parse_err(src : String) -> Array[@ast.Diagnostic] raise {
  let pr = @parser.parse(src)
  assert_false(pr.is_ok())
  assert_true(pr.query is None)
  assert_true(!pr.diagnostics.is_empty())
  pr.diagnostics
}

///|
test "parse simple stream selector" {
  match parse_ok("{app=\"api\", env=\"prod\"}") {
    Log(lq) => {
      assert_eq(lq.selector.matchers.length(), 2)
      assert_eq(lq.selector.matchers[0].name, "app")
      assert_eq(lq.selector.matchers[0].op, Eq)
      assert_eq(lq.selector.matchers[0].value, "api")
      assert_eq(lq.stages.length(), 0)
    }
    _ => fail("expected Log query")
  }
}

///|
test "parse empty stream selector and trailing comma" {
  match parse_ok("{}") {
    Log(lq) => assert_eq(lq.selector.matchers.length(), 0)
    _ => fail("expected Log query")
  }
  match parse_ok("{env=\"prod\",}") {
    Log(lq) => assert_eq(lq.selector.matchers.length(), 1)
    _ => fail("expected Log query")
  }
}

///|
test "parse all four stream matcher operators" {
  match parse_ok("{a=\"1\", b!=\"2\", c=~\"3.*\", d!~\"4.*\"}") {
    Log(lq) => {
      assert_eq(lq.selector.matchers[0].op, Eq)
      assert_eq(lq.selector.matchers[1].op, Neq)
      assert_eq(lq.selector.matchers[2].op, Regex)
      assert_eq(lq.selector.matchers[3].op, NotRegex)
    }
    _ => fail("expected Log query")
  }
}

///|
test "parse chained line filters" {
  match
    parse_ok(
      "{app=\"web\"} |= \"error\" != \"timeout\" |~ \"50[0-9]\" !~ \"healthz\"",
    ) {
    Log(lq) => {
      assert_eq(lq.stages.length(), 4)
      assert_true(lq.stages[0] is LineFilter(Contains, "error", _))
      assert_true(lq.stages[1] is LineFilter(NotContains, "timeout", _))
      assert_true(lq.stages[2] is LineFilter(Regex, "50[0-9]", _))
      assert_true(lq.stages[3] is LineFilter(NotRegex, "healthz", _))
    }
    _ => fail("expected Log query")
  }
}

///|
test "parse json and logfmt stages with and without projections" {
  match parse_ok("{app=\"api\"} | json | logfmt") {
    Log(lq) => {
      assert_eq(lq.stages.length(), 2)
      match lq.stages[0] {
        JsonParser(maps, _) => assert_eq(maps.length(), 0)
        _ => fail("expected JsonParser")
      }
      match lq.stages[1] {
        LogfmtParser(maps, _) => assert_eq(maps.length(), 0)
        _ => fail("expected LogfmtParser")
      }
    }
    _ => fail("expected Log query")
  }
  match parse_ok("{app=\"api\"} | json role=\"user.role\", status") {
    Log(lq) =>
      match lq.stages[0] {
        JsonParser(maps, _) => {
          assert_eq(maps.length(), 2)
          assert_eq(maps[0].target, "role")
          assert_eq(maps[0].source, "user.role")
          assert_eq(maps[1].target, "status")
          assert_eq(maps[1].source, "status")
        }
        _ => fail("expected JsonParser")
      }
    _ => fail("expected Log query")
  }
}

///|
test "parse pattern and regexp stages with backtick raw strings" {
  match
    parse_ok(
      "{job=\"nginx\"} | pattern `<ip> - <user> \"<method> <path>\" <status>` | regexp `user=(?P<u>\\w+)`",
    ) {
    Log(lq) => {
      assert_eq(lq.stages.length(), 2)
      assert_true(lq.stages[0] is PatternParser(_, _))
      assert_true(lq.stages[1] is RegexpParser("user=(?P<u>\\w+)", _))
    }
    _ => fail("expected Log query")
  }
}

///|
test "parse label filter boolean precedence and parentheses" {
  match
    parse_ok(
      "{app=\"api\"} | json | (status >= 500 or status == 429) and method != \"GET\"",
    ) {
    Log(lq) =>
      match lq.stages[1] {
        LabelFilter(
          And(Or(_, _, _), Compare("method", Neq, Str("GET"), _), _),
          _,
        ) => ()
        _ => fail("unexpected label filter AST")
      }
    _ => fail("expected Log query")
  }
}

///|
test "parse label filter with duration byte size and negative numbers" {
  match
    parse_ok(
      "{app=\"api\"} | json | latency > 250ms, bytes >= 10KiB, delta == -5",
    ) {
    Log(lq) =>
      match lq.stages[1] {
        LabelFilter(
          And(
            And(
              Compare("latency", Gt, DurationNs(250_000_000L), _),
              Compare("bytes", Gte, Bytes(10_240.0), _),
              _,
            ),
            Compare("delta", Eq, Number(-5.0), _),
            _,
          ),
          _,
        ) => ()
        _ => fail("unexpected literal types in label filter")
      }
    _ => fail("expected Log query")
  }
}

///|
test "parse line_format label_format drop keep decolorize" {
  let q = "{app=\"api\"} | decolorize | json | label_format svc=service, tag=\"{{.env}}-{{.svc}}\" | drop host, pod | keep svc, tag | line_format \"[{{.tag}}] {{.__line__}}\""
  match parse_ok(q) {
    Log(lq) => {
      assert_eq(lq.stages.length(), 6)
      assert_true(lq.stages[0] is Decolorize(_))
      assert_true(lq.stages[1] is JsonParser(_, _))
      match lq.stages[2] {
        LabelFormat(ms, _) => {
          assert_eq(ms.length(), 2)
          assert_eq(ms[0].target, "svc")
          assert_eq(ms[0].source, "service")
          assert_false(ms[0].is_template)
          assert_eq(ms[1].target, "tag")
          assert_true(ms[1].is_template)
        }
        _ => fail("expected LabelFormat")
      }
      assert_true(lq.stages[3] is Drop(["host", "pod"], _))
      assert_true(lq.stages[4] is Keep(["svc", "tag"], _))
      assert_true(lq.stages[5] is LineFormat("[{{.tag}}] {{.__line__}}", _))
    }
    _ => fail("expected Log query")
  }
}

///|
test "parse unwrap with numeric duration duration_seconds and bytes" {
  let q1 = "avg_over_time({app=\"api\"} | json | unwrap latency [5m])"
  let q2 = "avg_over_time({app=\"api\"} | json | unwrap duration(latency) [5m])"
  let q3 = "avg_over_time({app=\"api\"} | json | unwrap duration_seconds(latency) [5m])"
  let q4 = "sum_over_time({app=\"api\"} | json | unwrap bytes(resp_size) [5m])"
  for
    pair in [
      (q1, @ast.UnwrapConv::Numeric),
      (q2, Duration),
      (q3, DurationSeconds),
      (q4, Bytes),
    ] {
    match parse_ok(pair.0) {
      Metric(RangeAgg(_, _, lq, _, _, _)) =>
        match lq.stages[1] {
          Unwrap(_, conv, _) => assert_eq(conv, pair.1)
          _ => fail("expected Unwrap")
        }
      _ => fail("expected Metric RangeAgg")
    }
  }
}

///|
test "parse all range aggregation functions" {
  let queries : Array[(String, @ast.RangeAggOp)] = [
    ("count_over_time({a=\"1\"} [5m])", CountOverTime),
    ("rate({a=\"1\"} [1m])", Rate),
    ("bytes_over_time({a=\"1\"} [10m])", BytesOverTime),
    ("bytes_rate({a=\"1\"} [1h])", BytesRate),
    ("sum_over_time({a=\"1\"} | unwrap x [5m])", SumOverTime),
    ("avg_over_time({a=\"1\"} | unwrap x [5m])", AvgOverTime),
    ("min_over_time({a=\"1\"} | unwrap x [5m])", MinOverTime),
    ("max_over_time({a=\"1\"} | unwrap x [5m])", MaxOverTime),
    ("quantile_over_time(0.99, {a=\"1\"} | unwrap x [5m])", QuantileOverTime),
    ("absent_over_time({a=\"1\"} [5m])", AbsentOverTime),
  ]
  for pair in queries {
    match parse_ok(pair.0) {
      Metric(RangeAgg(op, _, _, _, _, _)) => assert_eq(op, pair.1)
      _ => fail("expected RangeAgg")
    }
  }
}

///|
test "parse range aggregation with offset clause" {
  match parse_ok("rate({app=\"api\"} [5m] offset 10m)") {
    Metric(RangeAgg(Rate, None, _, 300_000_000_000L, Some(600_000_000_000L), _)) =>
      ()
    _ => fail("expected RangeAgg with 10m offset")
  }
}

///|
test "parse vector aggregation with leading and trailing by/without" {
  match parse_ok("sum by (service, env) (rate({env=\"prod\"} [5m]))") {
    Metric(VectorAgg(Sum, None, By(["service", "env"]), _, _)) => ()
    _ => fail("expected sum by")
  }
  match parse_ok("avg(rate({env=\"prod\"} [5m])) without (pod)") {
    Metric(VectorAgg(Avg, None, Without(["pod"]), _, _)) => ()
    _ => fail("expected avg without")
  }
  match
    parse_ok(
      "topk(5, sum by (path) (count_over_time({app=\"web\"} | json [5m])))",
    ) {
    Metric(VectorAgg(Topk, Some(5), None, _, _)) => ()
    _ => fail("expected topk(5, ...)")
  }
  match
    parse_ok("bottomk by (region) (3, count_over_time({env=\"prod\"} [5m]))") {
    Metric(VectorAgg(Bottomk, Some(3), By(["region"]), _, _)) => ()
    _ => fail("expected bottomk by")
  }
}

///|
test "parse metric binary precedence arithmetic power unary and bool modifier" {
  match parse_ok("1 + 2 * 3 ^ 2") {
    Metric(
      Binary(
        Add,
        false,
        Number(1.0, _),
        Binary(
          Mul,
          false,
          Number(2.0, _),
          Binary(Pow, false, Number(3.0, _), Number(2.0, _), _),
          _,
        ),
        _,
      ),
    ) => ()
    _ => fail("unexpected operator precedence AST")
  }
  match parse_ok("-rate({app=\"a\"} [1m]) > bool 0.5") {
    Metric(
      Binary(
        Gt,
        true,
        UnaryNeg(RangeAgg(Rate, _, _, _, _, _), _),
        Number(0.5, _),
        _,
      ),
    ) => ()
    _ => fail("expected unary neg + bool comparison")
  }
}

///|
test "parse parenthesized metric ratio expression" {
  let q = "(sum(count_over_time({env=\"prod\"} |= \"ERR\" [5m])) / sum(count_over_time({env=\"prod\"} [5m]))) * 100"
  match parse_ok(q) {
    Metric(Binary(Mul, false, Binary(Div, false, _, _, _), Number(100.0, _), _)) =>
      ()
    _ => fail("expected ratio * 100")
  }
}

///|
test "parse rejects empty query" {
  let diags = parse_err("   # only comment")
  assert_eq(diags[0].phase, "parser")
}

///|
test "parse rejects missing closing brace in selector" {
  let _ = parse_err("{app=\"api\"")
}

///|
test "parse rejects invalid matcher operator" {
  let _ = parse_err("{app == \"api\"}")
}

///|
test "parse rejects missing range duration in rate" {
  let _ = parse_err("rate({app=\"api\"})")
}

///|
test "parse rejects non-duration inside brackets" {
  let _ = parse_err("rate({app=\"api\"} [42])")
}

///|
test "parse rejects unknown unwrap conversion function" {
  let _ = parse_err("avg_over_time({app=\"api\"} | unwrap bogus(x) [5m])")
}

///|
test "parse rejects unknown metric function" {
  let _ = parse_err("frobnicate({app=\"api\"} [5m])")
}

///|
test "parse rejects missing quantile arg in quantile_over_time" {
  let _ = parse_err("quantile_over_time({app=\"api\"} | unwrap x [5m])")
}

///|
test "parse rejects trailing garbage tokens" {
  let _ = parse_err("{app=\"api\"} extra_token")
}

///|
test "parse rejects malformed label_format missing equals" {
  let _ = parse_err("{app=\"api\"} | label_format foo bar")
}

///|
test "parse rejects malformed drop without label name" {
  let _ = parse_err("{app=\"api\"} | drop")
}

///|
test "parse rejects unclosed grouping paren" {
  let _ = parse_err("sum by (service (rate({a=\"1\"} [5m]))")
}

///|
test "parse rejects missing k in topk" {
  let _ = parse_err("topk(rate({a=\"1\"} [5m]))")
}

///|
test "parse rejects malformed offset without duration" {
  let _ = parse_err("rate({a=\"1\"} [5m] offset foo)")
}

///|
test "parse handles stdvar stddev count min max vector aggs" {
  for fn_name in ["stdvar", "stddev", "count", "min", "max"] {
    let q = "\{fn_name}(count_over_time({env=\"prod\"} [5m]))"
    assert_true(@parser.parse(q).is_ok())
  }
}

///|
test "parse empty by() grouping clause" {
  match parse_ok("sum by () (count_over_time({env=\"prod\"} [5m]))") {
    Metric(VectorAgg(Sum, None, By([]), _, _)) => ()
    _ => fail("expected sum by ()")
  }
}

///|
test "parse right-associative power operator" {
  match parse_ok("2 ^ 3 ^ 2") {
    Metric(
      Binary(
        Pow,
        false,
        Number(2.0, _),
        Binary(Pow, false, Number(3.0, _), Number(2.0, _), _),
        _,
      ),
    ) => ()
    _ => fail("expected right-associative power AST")
  }
}

///|
test "parse double unary negation" {
  match parse_ok("--5") {
    Metric(UnaryNeg(UnaryNeg(Number(5.0, _), _), _)) => ()
    _ => fail("expected double unary neg")
  }
}

///|
test "parse logfmt with explicit field projection" {
  match parse_ok("{app=\"auth\"} | logfmt user_id=\"uid\", status") {
    Log(lq) =>
      match lq.stages[0] {
        LogfmtParser(maps, _) => {
          assert_eq(maps.length(), 2)
          assert_eq(maps[0].target, "user_id")
          assert_eq(maps[0].source, "uid")
          assert_eq(maps[1].target, "status")
        }
        _ => fail("expected LogfmtParser")
      }
    _ => fail("expected Log query")
  }
}

///|
test "parse label filter with single equals and regex not-regex" {
  match parse_ok("{app=\"api\"} | json | env=\"prod\" and host!~\"canary.*\"") {
    Log(lq) =>
      match lq.stages[1] {
        LabelFilter(
          And(
            Compare("env", Eq, Str("prod"), _),
            Compare("host", NotRegex, Str("canary.*"), _),
            _,
          ),
          _,
        ) => ()
        _ => fail("unexpected label filter")
      }
    _ => fail("expected Log query")
  }
}

///|
test "parse rejects missing string after line filter" {
  let _ = parse_err("{app=\"api\"} |= 123")
}

///|
test "parse rejects missing closing paren in label filter" {
  let _ = parse_err("{app=\"api\"} | (status == 500")
}

///|
test "parse rejects missing closing bracket in range agg" {
  let _ = parse_err("rate({app=\"api\"} [5m)")
}

///|
test "parse rejects unwrap missing closing paren" {
  let _ = parse_err("avg_over_time({app=\"api\"} | unwrap bytes(sz [5m])")
}

///|
test "parse rejects label filter with invalid literal" {
  let _ = parse_err("{app=\"api\"} | status >= foo")
}

///|
test "parse Loki v3 pattern line filters and ip line filters" {
  match
    parse_ok(
      "{job=\"nginx\"} |> \"<_> 500 <_>\" !> \"healthz\" |= ip(\"10.0.0.0/8\")",
    ) {
    Log(lq) => {
      assert_eq(lq.stages.length(), 3)
      assert_true(lq.stages[0] is LineFilter(Pattern, "<_> 500 <_>", _))
      assert_true(lq.stages[1] is LineFilter(NotPattern, "healthz", _))
      assert_true(lq.stages[2] is LineFilterIp(Contains, "10.0.0.0/8", _))
    }
    _ => fail("expected Log query")
  }
}

///|
test "parse line filter or disjunction" {
  match
    parse_ok(
      "{app=\"web\"} |= \"error\" or \"fatal\" or ip(\"192.168.1.0/24\")",
    ) {
    Log(lq) =>
      match lq.stages[0] {
        LineFilterOr(branches, _) => assert_eq(branches.length(), 3)
        _ => fail("expected LineFilterOr")
      }
    _ => fail("expected Log query")
  }
}

///|
test "parse unpack and logfmt with --strict and --keep-empty flags" {
  match
    parse_ok("{app=\"a\"} | unpack | logfmt --strict --keep-empty status, msg") {
    Log(lq) => {
      assert_eq(lq.stages.length(), 2)
      assert_true(lq.stages[0] is Unpack(_))
      match lq.stages[1] {
        LogfmtFlagsParser(true, true, maps, _) => assert_eq(maps.length(), 2)
        _ => fail("expected LogfmtFlagsParser(true, true)")
      }
    }
    _ => fail("expected Log query")
  }
  let _ = parse_err("{app=\"a\"} | logfmt --bogus")
}

///|
test "parse matcher-form drop and keep plus ip label filter" {
  match
    parse_ok(
      "{app=\"a\"} | json | client_ip == ip(\"10.0.0.0/8\") | drop pod, path=~\"/health.*\" | keep env, status >= 500",
    ) {
    Log(lq) => {
      assert_true(
        lq.stages[1]
        is LabelFilter(Compare("client_ip", Eq, Ip("10.0.0.0/8"), _), _),
      )
      assert_true(lq.stages[2] is DropExpr(_, _))
      assert_true(lq.stages[3] is KeepExpr(_, _))
    }
    _ => fail("expected Log query")
  }
}

///|
test "parse Loki v3 range aggregations at modifier and subqueries" {
  for
    q in [
      "rate_counter({a=\"1\"} | unwrap x [5m])", "first_over_time({a=\"1\"} | unwrap x [5m])",
      "last_over_time({a=\"1\"} | unwrap x [5m])", "stddev_over_time({a=\"1\"} | unwrap x [5m])",
      "stdvar_over_time({a=\"1\"} | unwrap x [5m])", "count_over_time({a=\"1\"} [5m] @ 1700000300)",
      "count_over_time({a=\"1\"} [5m] offset 1m @ 1700000300)", "max_over_time(rate({a=\"1\"} [1m])[5m:1m])",
      "avg_over_time(sum by (svc) (rate({a=\"1\"} [1m]))[10m:] offset 2m @ 1700000600)",
    ] {
    assert_true(@parser.parse(q).is_ok())
  }
}

///|
test "parse approx_topk label_replace vector sort and sort_desc" {
  assert_true(
    @parser.parse("approx_topk(5, count_over_time({a=\"1\"} [5m]))").is_ok(),
  )
  assert_true(
    @parser.parse(
      "label_replace(count_over_time({a=\"1\"} [5m]), \"dst\", \"$1\", \"a\", \"(.*)\")",
    ).is_ok(),
  )
  assert_true(@parser.parse("vector(0)").is_ok())
  assert_true(@parser.parse("sort(count_over_time({a=\"1\"} [5m]))").is_ok())
  assert_true(
    @parser.parse("sort_desc(count_over_time({a=\"1\"} [5m]))").is_ok(),
  )
}

///|
test "parse vector matching modifiers and logical set operators" {
  for
    q in [
      "count_over_time({a=\"1\"} [5m]) / on (svc) count_over_time({a=\"2\"} [5m])",
      "count_over_time({a=\"1\"} [5m]) + ignoring (pod) group_left (region) count_over_time({a=\"2\"} [5m])",
      "count_over_time({a=\"1\"} [5m]) * on (svc) group_right count_over_time({a=\"2\"} [5m])",
      "count_over_time({a=\"1\"} [5m]) and on (svc) count_over_time({a=\"2\"} [5m])",
      "count_over_time({a=\"1\"} [5m]) unless count_over_time({a=\"2\"} [5m])", "count_over_time({a=\"1\"} [5m]) or vector(0)",
    ] {
    assert_true(@parser.parse(q).is_ok())
  }
}

///|
test "parse binary precedence or lower than and/unless lower than comparison" {
  match parse_ok("1 == 1 or 2 == 2 and 3 == 3") {
    Metric(
      Binary(
        Or,
        false,
        Binary(Eq, false, _, _, _),
        Binary(And, false, _, _, _),
        _,
      ),
    ) => ()
    _ => fail("expected `or` lower precedence than `and`")
  }
  match parse_ok("1 + 2 unless 3 * 4") {
    Metric(
      Binary(
        Unless,
        false,
        Binary(Add, false, _, _, _),
        Binary(Mul, false, _, _, _),
        _,
      ),
    ) => ()
    _ => fail("expected `unless` lower precedence than arithmetic")
  }
}

///|
test "parse at modifier before offset and offset before at" {
  assert_true(
    @parser.parse("rate({a=\"1\"} [5m] @ 1700000300 offset 1m)").is_ok(),
  )
  assert_true(
    @parser.parse("rate({a=\"1\"} [5m] offset 1m @ 1700000300.5)").is_ok(),
  )
}

///|
test "parse nested subquery inside vector aggregation" {
  let q = "sum by (svc) (max_over_time(rate({env=\"prod\"} [1m])[5m:30s]))"
  match parse_ok(q) {
    Metric(
      VectorAgg(
        Sum,
        None,
        By(["svc"]),
        Subquery(
          MaxOverTime,
          None,
          _,
          300_000_000_000L,
          Some(30_000_000_000L),
          None,
          None,
          _,
        ),
        _,
      ),
    ) => ()
    _ => fail("expected nested subquery in VectorAgg")
  }
}

///|
test "parse quantile_over_time subquery with default step" {
  match parse_ok("quantile_over_time(0.9, rate({a=\"1\"} [1m])[10m:])") {
    Metric(
      Subquery(
        QuantileOverTime,
        Some(0.9),
        _,
        600_000_000_000L,
        None,
        None,
        None,
        _,
      ),
    ) => ()
    _ => fail("expected quantile_over_time subquery")
  }
}

///|
test "parse empty on() and ignoring() label lists" {
  assert_true(@parser.parse("vector(1) + on () vector(2)").is_ok())
  assert_true(
    @parser.parse("vector(1) + ignoring () group_left vector(2)").is_ok(),
  )
}

///|
test "parse bool modifier combined with on() and group_left()" {
  let q = "count_over_time({a=\"1\"} [5m]) > bool on (svc) group_left (tier) count_over_time({a=\"2\"} [5m])"
  match parse_ok(q) {
    Metric(BinaryMatch(Gt, true, vm, _, _, _)) => {
      assert_true(vm.on)
      assert_eq(vm.labels, ["svc"])
      assert_eq(vm.card, ManyToOne(["tier"]))
    }
    _ => fail("expected BinaryMatch with bool and group_left")
  }
}

///|
test "parse logfmt --strict only and --keep-empty only" {
  match parse_ok("{a=\"1\"} | logfmt --strict") {
    Log(lq) =>
      assert_true(lq.stages[0] is LogfmtFlagsParser(true, false, [], _))
    _ => fail("expected LogfmtFlagsParser(true, false)")
  }
  match parse_ok("{a=\"1\"} | logfmt --keep-empty") {
    Log(lq) =>
      assert_true(lq.stages[0] is LogfmtFlagsParser(false, true, [], _))
    _ => fail("expected LogfmtFlagsParser(false, true)")
  }
}

///|
test "parse pattern line filter chained with json and unwrap" {
  assert_true(
    @parser.parse(
      "avg_over_time({app=\"gw\"} |> \"POST <_> 500\" | json latency | unwrap latency [5m])",
    ).is_ok(),
  )
}

///|
test "parse rejects malformed ip() calls" {
  let _ = parse_err("{a=\"1\"} |= ip(123)")
  let _ = parse_err("{a=\"1\"} |= ip(\"10.0.0.1\"")
  let _ = parse_err("{a=\"1\"} | client == ip")
}

///|
test "parse rejects malformed label_replace missing arguments" {
  let _ = parse_err("label_replace(vector(1), \"dst\", \"$1\")")
  let _ = parse_err("label_replace(vector(1), 123, \"$1\", \"s\", \".*\")")
}

///|
test "parse rejects malformed @ modifier" {
  let _ = parse_err("rate({a=\"1\"} [5m] @ notanumber)")
  let _ = parse_err("rate({a=\"1\"} [5m] @ )")
}

///|
test "parse rejects subquery missing colon" {
  let _ = parse_err("max_over_time(rate({a=\"1\"} [1m])[5m])")
}

///|
test "parse rejects approx_topk without k" {
  let _ = parse_err("approx_topk(count_over_time({a=\"1\"} [5m]))")
}

///|
test "parse rejects sort and vector without parens" {
  let _ = parse_err("sort count_over_time({a=\"1\"} [5m])")
  let _ = parse_err("vector 1")
}

///|
test "parse rejects incomplete on() modifier" {
  let _ = parse_err("vector(1) + on svc vector(2)")
  let _ = parse_err("vector(1) + ignoring (svc vector(2)")
}
