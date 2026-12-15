///|
test "conformance: PreparedQuery reuse, is_metric, and invalid query handling" {
  let eng = @eval.Engine::new()
  let t0 : Int64 = 1_700_000_000_000_000_000L
  let s1 : Int64 = 1_000_000_000L
  eng.add_stream(Map([("app", "api"), ("env", "prod")]), [
    { ts_ns: t0 + 10L * s1, line: "level=ERROR status=500 msg=boom", },
    { ts_ns: t0 + 20L * s1, line: "level=INFO status=200 msg=ok", },
    { ts_ns: t0 + 40L * s1, line: "level=ERROR status=503 msg=timeout", },
  ])

  let pq_log = @eval.prepare_query("{app=\"api\"} |= \"ERROR\" | logfmt").unwrap()
  assert_false(pq_log.is_metric())
  let r1 = eng.exec(pq_log, at_ns=t0 + 25L * s1)
  match r1.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(ss[0].entries.length(), 1)
    }
    _ => fail("expected Streams")
  }
  let r2 = eng.exec(pq_log, at_ns=t0 + 50L * s1)
  match r2.result {
    Some(Streams(ss)) => assert_eq(ss.length(), 2)
    _ => fail("expected 2 Streams")
  }

  let pq_metric = @eval.prepare_query(
    "count_over_time({app=\"api\"} |= \"ERROR\" [30s])",
  ).unwrap()
  assert_true(pq_metric.is_metric())
  let rm = eng.exec_range(pq_metric, t0 + 20L * s1, t0 + 50L * s1, 15L * s1)
  match rm.result {
    Some(Matrix(ms)) => {
      assert_eq(ms.length(), 1)
      assert_eq(ms[0].values.length(), 3)
      // At t0+20s: (t0-10s, t0+20s] -> 1 error (at +10s)
      assert_eq(ms[0].values[0].1, 1.0)
      // At t0+35s: (t0+5s, t0+35s] -> 1 error (at +10s)
      assert_eq(ms[0].values[1].1, 1.0)
      // At t0+50s: (t0+20s, t0+50s] -> 1 error (at +40s)
      assert_eq(ms[0].values[2].1, 1.0)
    }
    _ => fail("expected Matrix")
  }

  // Invalid syntax / validation returns Err(diagnostics)
  assert_true(@eval.prepare_query("{app=") is Err(_))
  assert_true(
    @eval.prepare_query(
      "quantile_over_time(1.5, {app=\"api\"} | unwrap x [5m])",
    )
    is Err(_),
  )
  // exec_range invalid bounds / step
  let bad_step = eng.exec_range(pq_metric, t0, t0 + 10L * s1, 0L)
  assert_false(bad_step.is_ok())
  let bad_bounds = eng.exec_range(pq_metric, t0 + 10L * s1, t0, s1)
  assert_false(bad_bounds.is_ok())
  let bad_qr = eng.query_range("{bad=", t0, t0 + s1, s1)
  assert_false(bad_qr.is_ok())
}

///|
test "conformance: binary-search windowing differential oracle with duplicate timestamps" {
  let eng = @eval.Engine::new()
  let base : Int64 = 1_700_000_000_000_000_000L
  let s1 : Int64 = 1_000_000_000L
  let entries : Array[@eval.LogEntry] = []
  // 200 entries with duplicate timestamps every 5th item (timestamps base + 0..199s)
  for i = 0; i < 200; i = i + 1 {
    let ts_sec = (i / 2 * 2).to_int64()
    entries.push({ ts_ns: base + ts_sec * s1, line: "seq=\{i}", })
  }
  eng.add_stream(Map([("app", "oracle")]), entries)
  let pq = @eval.prepare_query("count_over_time({app=\"oracle\"} [10s])").unwrap()

  // Compare engine binary-search count against naive O(N) reference across 25 probe timestamps
  for step = -5; step <= 215; step = step + 9 {
    let eval_ts = base + step.to_int64() * s1
    let win_start = eval_ts - 10L * s1
    let mut expected = 0
    for e in entries {
      if e.ts_ns > win_start && e.ts_ns <= eval_ts {
        expected = expected + 1
      }
    }
    let out = eng.exec(pq, at_ns=eval_ts)
    match out.result {
      Some(Vector(vs)) =>
        if expected == 0 {
          assert_eq(vs.length(), 0)
        } else {
          assert_eq(vs.length(), 1)
          assert_eq(vs[0].value, expected.to_double())
        }
      _ => fail("expected Vector")
    }
  }
}

///|
test "conformance: unary plus and negative offset in Loki v3.7.11" {
  let eng = @eval.Engine::new()
  let base : Int64 = 1_700_000_000_000_000_000L
  let min : Int64 = 60_000_000_000L
  eng.add_stream(Map([("app", "svc")]), [
    { ts_ns: base + 1L * min, line: "status=200 lat=150ms delta=-20ms", },
    { ts_ns: base + 6L * min, line: "status=200 lat=250ms delta=-10ms", },
    { ts_ns: base + 7L * min, line: "status=500 lat=350ms delta=+5ms", },
  ])

  // Unary `+` on metric scalar and vector
  let u1 = eng.query("+42 + +8")
  match u1.result {
    Some(Scalar(v, _)) => assert_eq(v, 50.0)
    _ => fail("expected Scalar 50")
  }
  let u2 = eng.query(
    "+count_over_time({app=\"svc\"} | logfmt | status == +200 | lat >= +100ms [10m])",
    at_ns=base + 10L * min,
  )
  match u2.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(vs[0].value + vs[1].value, 2.0)
    }
    _ => fail("expected Vector")
  }

  // Negative `offset -5m` looks 5 minutes FORWARD relative to eval_ts (base + 3m -> window (base+3m, base+8m])
  let neg_off = eng.query(
    "count_over_time({app=\"svc\"} [5m] offset -5m)",
    at_ns=base + 3L * min,
  )
  match neg_off.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 2.0) // entries at +6m and +7m
    }
    _ => fail("expected Vector 2.0 for negative offset")
  }

  // Negative offset on subquery too: at base+4m with offset -4m -> base_ts=base+8m, [4m:2m] probes +6m and +8m (each [2m] sees 1 entry)
  let neg_sub = eng.query(
    "max_over_time(count_over_time({app=\"svc\"} [2m])[4m:2m] offset -4m)",
    at_ns=base + 4L * min,
  )
  match neg_sub.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].value, 1.0)
    }
    _ => fail("expected Vector 1.0 for negative subquery offset")
  }
}

///|
test "conformance: unwrapped count_over_time skips failed unwrap entries" {
  let eng = @eval.Engine::new()
  let base : Int64 = 1_700_000_000_000_000_000L
  eng.add_stream(Map([("app", "billing")]), [
    { ts_ns: base + 1_000_000_000L, line: "{\"lat\":\"120ms\"}", },
    { ts_ns: base + 2_000_000_000L, line: "{\"lat\":\"not-a-number\"}", },
    { ts_ns: base + 3_000_000_000L, line: "{\"other\":\"1\"}", },
    { ts_ns: base + 4_000_000_000L, line: "{\"lat\":\"240ms\"}", },
  ])
  // Unwrapped count_over_time must count ONLY the 2 valid unwrapped entries and NOT emit the __error__="unwrap_err" bucket!
  let out = eng.query(
    "count_over_time({app=\"billing\"} | json | unwrap duration_seconds(lat) [1m])",
    at_ns=base + 10_000_000_000L,
  )
  match out.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(@eval.format_label_set(vs[0].labels), "{app=\"billing\"}")
      assert_eq(vs[0].value, 2.0)
    }
    _ => fail("expected single valid bucket with count 2")
  }
}

///|
test "conformance: post-line_format filter, empty label_format deletion, keep/regexp edge cases" {
  let eng = @eval.Engine::new()
  let base : Int64 = 1_700_000_000_000_000_000L
  eng.add_stream(Map([("app", "edge"), ("tmp", "dropme")]), [
    { ts_ns: base + 1_000_000_000L, line: "user=alice code=500", },
    { ts_ns: base + 2_000_000_000L, line: "user=bob code=200", },
    { ts_ns: base + 3_000_000_000L, line: "unmatched raw line", },
  ])

  // Line filter AFTER line_format (bypasses leading line-filter fast path!)
  let post_filter = eng.query(
    "{app=\"edge\"} | regexp \"user=(?P<u_name>\\\\w+) code=(?P<code>\\\\d+)\" | line_format \"[{{.u_name}}:{{.code}}]\" |= \"500\"",
  )
  match post_filter.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(ss[0].entries.length(), 1)
      assert_eq(ss[0].entries[0].line, "[alice:500]")
    }
    _ => fail("expected filtered formatted stream")
  }

  // `label_format tmp=""` removes `tmp` label immediately; `keep` ignores missing labels
  let del_lbl = eng.query(
    "{app=\"edge\"} |= \"alice\" | label_format tmp=\"\" | keep app, tmp, nonexistent",
  )
  match del_lbl.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(@eval.format_label_set(ss[0].labels), "{app=\"edge\"}")
    }
    _ => fail("expected tmp removed")
  }

  // `keep` with conditional matcher where label is missing or present
  let keep_expr = eng.query(
    "{app=\"edge\"} |= \"alice\" | logfmt | keep app, missing_lbl, code >= 500, no_such == \"\"",
  )
  match keep_expr.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(
        @eval.format_label_set(ss[0].labels),
        "{app=\"edge\", code=\"500\"}",
      )
    }
    _ => fail("expected app and code kept")
  }
}

///|
test "conformance: label filter all comparison operators and failure fallbacks" {
  let eng = @eval.Engine::new()
  let base : Int64 = 1_700_000_000_000_000_000L
  eng.add_stream(Map([("app", "cmp")]), [
    { ts_ns: base + 1L, line: "num=10 dur=500ms sz=2KB txt=beta", },
    { ts_ns: base + 2L, line: "num=20 dur=1s sz=512 txt=alpha", },
    { ts_ns: base + 3L, line: "num=bad dur=bad sz=bad txt=gamma", },
  ])

  let q1 = eng.query(
    "{app=\"cmp\"} | logfmt | num != 20, num <= 15, dur == 500ms, txt <= \"beta\"",
  )
  match q1.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(ss[0].entries.length(), 1)
      assert_eq(ss[0].entries[0].ts_ns, base + 1L)
    }
    _ => fail("expected 1 match")
  }

  // Numeric byte comparison fallback + invalid bytes string
  let q2 = eng.query("{app=\"cmp\"} | logfmt | sz <= 1KB")
  match q2.result {
    Some(Streams(ss)) => {
      assert_eq(ss.length(), 1)
      assert_eq(ss[0].entries[0].ts_ns, base + 2L)
    }
    _ => fail("expected 512 <= 1KB match")
  }

  // Validator rejects regex label filter against non-string literal
  let bad_re = eng.query("{app=\"cmp\"} | num =~ 10")
  assert_false(bad_re.is_ok())
}

///|
test "conformance: format_pretty, to_loki_json, escape_quoted, UTF-8 bytes, and Unicode lex order" {
  let eng = @eval.Engine::new()
  // Fractional nanosecond timestamp + control chars + 2/3/4-byte UTF-8
  let ts1 : Int64 = 1_700_000_000_500_000_000L
  let ts2 : Int64 = 1_700_000_010_000_000_000L
  eng.add_stream(Map([("app", "fmt"), ("z", "🚀")]), [
    { ts_ns: ts1, line: "café 中文 🚀\r\u0001\u001f", },
    { ts_ns: ts2, line: "plain", },
  ])
  eng.add_stream(Map([("app", "fmt"), ("z", "🔥")]), [
    { ts_ns: ts1, line: "second stream", },
  ])

  // UTF-8 byte length across 1, 2, 3, 4-byte code points: "a" (1) + "é" (2) + "中" (3) + "🚀" (4) = 10
  assert_eq(@eval.utf8_byte_len("aé中🚀"), 10)
  // Zero-alloc lex_compare_string with surrogate pairs (🚀 U+1F680 < 🔥 U+1F525 is false: 0x1F680 > 0x1F525)
  assert_true(@eval.lex_compare_string("🔥", "🚀") < 0)
  assert_true(@eval.lex_compare_string("🚀", "🔥") > 0)
  assert_eq(@eval.lex_compare_string("🚀a", "🚀a"), 0)

  // Streams pretty & JSON (multi-stream + multi-entry + control escapes)
  let r_streams = eng.query("{app=\"fmt\"}")
  let sr = r_streams.result.unwrap()
  let pretty_s = sr.format_pretty()
  assert_true(pretty_s.contains("{app=\"fmt\", z=\"🚀\"}"))
  assert_true(pretty_s.contains("plain"))
  let json_s = sr.to_loki_json()
  assert_true(json_s.contains("\\r"))
  assert_true(json_s.contains("\\u0001"))
  assert_true(json_s.contains("\\u001f"))

  // Vector pretty & JSON (multi-sample + fractional ts)
  let r_vec = eng.query("count_over_time({app=\"fmt\"} [1m])", at_ns=ts1)
  let vr = r_vec.result.unwrap()
  assert_true(vr.format_pretty().contains("=> 1"))
  assert_true(vr.to_loki_json().contains("1700000000.5"))

  // Matrix pretty & JSON (multi-series + multi-value)
  let r_mat = eng.query_range(
    "count_over_time({app=\"fmt\"} [1m])", ts1, ts2, 5_000_000_000L,
  )
  let mr = r_mat.result.unwrap()
  assert_true(mr.format_pretty().contains("=> ["))
  assert_true(mr.to_loki_json().contains("\"resultType\":\"matrix\""))

  // Scalar pretty & JSON
  let r_sc = eng.query("42.5", at_ns=ts2)
  let scr = r_sc.result.unwrap()
  assert_true(scr.format_pretty().contains("scalar("))
  assert_true(scr.to_loki_json().contains("\"resultType\":\"scalar\""))
}

///|
test "conformance: Engine::load_loki_json error paths and numeric timestamps" {
  let eng = @eval.Engine::new()
  // Valid payload with numeric timestamp, non-string label ignored, structured metadata with scalar & non-scalar
  let ok_json = "{\"streams\":[{\"stream\":{\"app\":\"num\",\"ignored\":123},\"values\":[[1700000000000000000,\"hello\",{\"trace\":\"t1\",\"arr\":[1]}],[1700000001000000000,\"world\",42]]}]}"
  match eng.load_loki_json(ok_json) {
    Ok(n) => assert_eq(n, 2)
    Err(e) => fail("unexpected err: \{e}")
  }

  // Error cases
  assert_true(eng.load_loki_json("[1,2,3]") is Err(_))
  assert_true(eng.load_loki_json("{\"data\":{}}") is Err(_))
  assert_true(eng.load_loki_json("{\"streams\":[42]}") is Err(_))
  assert_true(eng.load_loki_json("{\"streams\":[{\"values\":[]}]}") is Err(_))
  assert_true(eng.load_loki_json("{\"streams\":[{\"stream\":{}}]}") is Err(_))
  assert_true(
    eng.load_loki_json(
      "{\"streams\":[{\"stream\":{},\"values\":[[\"only1\"]]}]}",
    )
    is Err(_),
  )
  assert_true(
    eng.load_loki_json(
      "{\"streams\":[{\"stream\":{},\"values\":[[\"\",\"bad\"]]}]}",
    )
    is Err(_),
  )
  assert_true(
    eng.load_loki_json(
      "{\"streams\":[{\"stream\":{},\"values\":[[\"-\",\"bad\"]]}]}",
    )
    is Err(_),
  )
  assert_true(
    eng.load_loki_json(
      "{\"streams\":[{\"stream\":{},\"values\":[[\"abc\",\"bad\"]]}]}",
    )
    is Err(_),
  )
  assert_true(
    eng.load_loki_json(
      "{\"streams\":[{\"stream\":{},\"values\":[[\"100\",123]]}]}",
    )
    is Err(_),
  )
}

///|
test "conformance: parsers (json/logfmt/unpack/pattern/strip_ansi) edge cases" {
  // JSON booleans, nulls, arrays, nested missing paths
  let eng = @eval.Engine::new()
  eng.add_entry(
    Map([("app", "p")]),
    10L,
    "{\"ok\":true,\"no\":false,\"nil\":null,\"arr\":[1,2],\"nested\":{\"a\":1}}",
  )
  let r1 = eng.query(
    "{app=\"p\"} | json ok=\"ok\", miss=\"nested.missing\", badidx=\"arr[x]\", deep=\"ok.sub\"",
  )
  match r1.result {
    Some(Streams(ss)) =>
      assert_eq(
        @eval.format_label_set(ss[0].labels),
        "{app=\"p\", ok=\"true\"}",
      )
    _ => fail("expected ok=true")
  }

  // Unpack error paths (invalid JSON, non-object JSON, null/array inside unpack)
  let u_lbls : Map[String, String] = Map([])
  let _ = @eval.apply_unpack_parser("{not json", u_lbls)
  assert_eq(u_lbls.get("__error__"), Some("UnpackParserErr"))
  let u_lbls2 : Map[String, String] = Map([])
  let _ = @eval.apply_unpack_parser("[1,2]", u_lbls2)
  assert_eq(u_lbls2.get("__error__"), Some("UnpackParserErr"))
  let u_lbls3 : Map[String, String] = Map([])
  let unpacked = @eval.apply_unpack_parser(
    "{\"_entry\":\"inner\",\"arr\":[1],\"nil\":null,\"flag\":true}", u_lbls3,
  )
  assert_eq(unpacked, "inner")
  assert_eq(u_lbls3.get("flag"), Some("true"))

  // Logfmt wrapper + trailing whitespace + escaped \\ \r \x
  let lf_lbls : Map[String, String] = Map([])
  @eval.apply_logfmt_parser("k=\"a\\\\b\\r\\z\"   ", [], lf_lbls)
  assert_eq(lf_lbls.get("k"), Some("a\\b\r\\z"))

  // Pattern parser wrapper, invalid capture name, non-matching literal, match_pattern_line, render_template
  let pat_lbls : Map[String, String] = Map([])
  @eval.apply_pattern_parser("foo bar", "<a-b> <x>", pat_lbls)
  let pat_lbls2 : Map[String, String] = Map([])
  @eval.apply_pattern_parser("no-match", "prefix <v> suffix", pat_lbls2)
  assert_eq(pat_lbls2.get("v"), None)
  let pat_lbls3 : Map[String, String] = Map([])
  @eval.apply_pattern_parser("prefix only", "prefix <v> suffix", pat_lbls3)
  assert_eq(pat_lbls3.get("v"), None)
  assert_true(@eval.match_pattern_line("GET /health 200", "GET <_> 200"))
  assert_eq(
    @eval.render_template("hi {{.name}}", "raw", Map([("name", "loki")])),
    "hi loki",
  )

  // strip_ansi non-CSI escape sequence `\u001bX`
  assert_eq(@eval.strip_ansi("a\u001bXb"), "ab")
}

///|
test "conformance: IPv4/IPv6 parser and matcher error/uppercase edge cases" {
  assert_eq(@eval.parse_ipv4(""), None)
  assert_eq(@eval.parse_ipv4("1.2.3.4444"), None)
  assert_eq(@eval.parse_ipv4("1.2.3.ab"), None)
  assert_eq(@eval.parse_ipv6("no-colons"), None)
  assert_eq(@eval.parse_ipv6("2001:::1"), None)
  assert_eq(@eval.parse_ipv6("::ffff:999.0.0.1"), None)
  assert_eq(@eval.parse_ipv6("2001::zzzz"), None)
  assert_eq(@eval.parse_ipv6("1:2:3:4::5:6:7:8"), None)

  // Uppercase hex IPv6 + CIDR + range errors
  let m = @eval.parse_ip_matcher("2001:DB8::/32").unwrap()
  assert_true(m.matches_ip("2001:db8::CAFE"))
  assert_true(@eval.parse_ip_matcher("not_an_ip/24") is Err(_))
  assert_true(@eval.parse_ip_matcher("10.0.0.1-not_an_ip") is Err(_))
}

///|
test "conformance: Loki v3.7.11 Go-template functions comprehensive coverage" {
  let ts : Int64 = 1_700_000_000_000_000_000L // 2023-11-14T22:13:20Z (Tue Nov 14 2023)
  let lbls = Map([
    ("msg", "hello world"),
    ("num", "42"),
    ("flt", "3.75"),
    ("js", "{\"a\":1,\"f\":2.5,\"n\":null,\"arr\":[10,20]}"),
    ("pipe", "a|b"),
    ("empty", ""),
  ])

  // `|` inside quoted string is NOT treated as template pipeline separator
  assert_eq(
    @eval.render_template_full(
      "{{ replace \"a|b\" \"x|y\" .pipe }}", "", ts, ts, lbls,
    ),
    "x|y",
  )
  // `substr` negative start & negative end, `trunc` negative
  assert_eq(
    @eval.render_template_full(
      "{{ substr -2 5 .msg }}|{{ substr 6 -1 .msg }}|{{ trunc -5 .msg }}", "", ts,
      ts, lbls,
    ),
    "hello|world|world",
  )
  // Date layouts: Jan, Mon, MST, 06, -07:00, Z07:00 + unixEpoch variants + Time to_string
  let d = @eval.render_template_full(
    "{{ __timestamp__ }}|{{ date \"Mon Jan 02 06 15:04:05 MST -07:00\" __timestamp__ }}|{{ unixEpoch __timestamp__ }}|{{ unixEpochMillis __timestamp__ }}|{{ unixEpochNanos __timestamp__ }}",
    "", ts, ts, lbls,
  )
  assert_eq(
    d, "2023-11-14T22:13:20Z|Tue Nov 14 23 22:13:20 UTC +00:00|1700000000|1700000000000|1700000000000000000",
  )
  // `fromJson` / `toJson` / List / Obj / Nil / Float / `index` / `len` / `if` truthiness
  let j_out = @eval.render_template_full(
    "{{$o := fromJson .js}}{{toJson $o}}|{{index $o \"arr\"}}|{{len $o}}|{{len (index $o \"arr\")}}|{{if (int .num)}}yes{{end}}|{{if (float .flt)}}f{{end}}",
    "", ts, ts, lbls,
  )
  assert_eq(
    j_out, "{\"a\":1,\"arr\":[10,20],\"f\":2.5,\"n\":null}|[10 20]|4|2|yes|f",
  )
  // String helpers: title, trimAll, trimPrefix, trimSuffix, repeat, indent, nindent, alignLeft, alignRight, splitList multi-char, join, cat, quote, squote
  let s_out = @eval.render_template_full(
    "{{title \"foo_bar-baz\"}}|{{trimAll \"!\" \"!!hi!!\"}}|{{trimPrefix \"pre_\" \"pre_ok\"}}|{{trimSuffix \"_end\" \"ok_end\"}}|{{repeat 3 \"a\"}}|{{alignLeft 4 \"x\"}}|{{alignRight 4 \"x\"}}|{{join \";\" (splitList \"::\" \"a::b::c\")}}",
    "", ts, ts, lbls,
  )
  assert_eq(s_out, "Foo_Bar-Baz|hi|ok|ok|aaa|x   |   x|a;b;c")
  assert_eq(
    @eval.render_template_full("{{indent 2 \"a\\nb\"}}", "", ts, ts, lbls),
    "  a\n  b",
  )
  assert_eq(
    @eval.render_template_full("{{nindent 1 \"x\"}}", "", ts, ts, lbls),
    "\n x",
  )
  // Comparisons & boolean & regex & encoding & math & conversions
  let m_out = @eval.render_template_full(
    "{{eq nil nil}}|{{ne 1 2}}|{{lt 1 2.5}}|{{le 2.5 3}}|{{gt 3 2}}|{{ge 3 3}}|{{contains \"wo\" .msg}}|{{hasPrefix \"he\" .msg}}|{{hasSuffix \"ld\" .msg}}|{{regexMatch \"h.*d\" .msg}}",
    "", ts, ts, lbls,
  )
  assert_eq(m_out, "true|true|true|true|true|true|true|true|true|true")
  let math_out = @eval.render_template_full(
    "{{add 1 2 3}}|{{sub 10 4}}|{{mul 2 3 4}}|{{div 9 2}}|{{mod 9 4}}|{{max 1 9 3}}|{{min 5 2 8}}|{{floor 3.9}}|{{ceil 3.1}}|{{round 3.14159 2}}|{{addf 1.5 2.25}}|{{subf 5.5 2.0}}|{{mulf 2.0 3.5}}|{{divf 7.0 2.0}}",
    "", ts, ts, lbls,
  )
  assert_eq(math_out, "6|6|24|4|1|9|2|3|4|3.14|3.75|3.5|7|3.5")
  let conv_out = @eval.render_template_full(
    "{{b64dec (b64enc \"moon\")}}|{{urldecode (urlencode \"a b+c\")}}|{{duration_seconds \"250ms\"}}|{{bytes \"2KiB\"}}|{{int 3.9}}|{{int \"7.2\"}}|{{float 5}}|{{default \"fb\" .empty}}|{{coalesce .empty \"hit\"}}|{{cat \"a\" \"b\"}}|{{quote \"q\"}}|{{squote \"s\"}}",
    "", ts, ts, lbls,
  )
  assert_eq(conv_out, "moon|a b+c|0.25|2048|3|7|5|fb|hit|a b|\"q\"|'s'")
  // `with ... else ... end`, `if ... else if ... else ... end`, `unixToTime`, `toDate`, `toDateInZone`, `regexReplaceAllLiteral`
  let ctrl_out = @eval.render_template_full(
    "{{if eq .num \"1\"}}one{{else if eq .num \"42\"}}forty-two{{else}}other{{end}}|{{with .empty}}x{{else}}none{{end}}|{{unixEpoch (toDate \"2006-01-02\" \"2023-11-14\")}}|{{unixEpoch (unixToTime 1700000000)}}|{{unixEpoch (toDateInZone \"2006-01-02 15:04:05\" \"+02:00\" \"2023-11-14 02:00:00\")}}|{{regexReplaceAllLiteral \"\\\\d+\" \"id=42\" \"$1\"}}",
    "", ts, ts, lbls,
  )
  assert_eq(ctrl_out, "forty-two|none|1699920000|1700000000|1699920000|id=$1")
  // `tval_to_time_ns` on Int and RFC3339/epoch String
  assert_eq(
    @eval.render_template_full(
      "{{unixEpoch 1700000000}}|{{unixEpoch \"2023-11-14T22:13:20Z\"}}|{{unixEpoch \"1700000000\"}}",
      "", ts, ts, lbls,
    ),
    "1700000000|1700000000|1700000000",
  )
}

///|
test "conformance: metric edge cases (single quantile, scalar agg, tie-breaking, !=/<=, scalar subquery)" {
  let eng = @eval.Engine::new()
  let base : Int64 = 1_700_000_000_000_000_000L
  let s1 : Int64 = 1_000_000_000L
  // Two streams with equal counts to test tie-breaking in topk/bottomk/sort/sort_desc, plus unsorted values for quantile
  eng.add_stream(Map([("svc", "b")]), [
    { ts_ns: base + 1L * s1, line: "v=30", },
    { ts_ns: base + 2L * s1, line: "v=10", },
    { ts_ns: base + 3L * s1, line: "v=20", },
  ])
  eng.add_stream(Map([("svc", "a")]), [
    { ts_ns: base + 1L * s1, line: "v=50", },
    { ts_ns: base + 2L * s1, line: "v=50", },
    { ts_ns: base + 3L * s1, line: "v=50", },
  ])
  eng.add_stream(Map([("svc", "c")]), [{ ts_ns: base + 2L * s1, line: "v=99", }])

  // Single-element quantile_over_time + unsorted multi-element quantile_over_time
  let q_single = eng.query(
    "quantile_over_time(0.9, {svc=\"c\"} | logfmt | unwrap v [10s])",
    at_ns=base + 5L * s1,
  )
  match q_single.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 99.0)
    _ => fail("expected 99")
  }
  let q_unsorted = eng.query(
    "quantile_over_time(0.5, {svc=\"b\"} | logfmt | unwrap v [10s])",
    at_ns=base + 5L * s1,
  )
  match q_unsorted.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 20.0)
    _ => fail("expected median 20")
  }

  // Vector agg on scalar + min finding smaller element
  let sc_sum = eng.query("sum(5)", at_ns=base + 5L * s1)
  match sc_sum.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 5.0)
    _ => fail("expected sum(5)=5")
  }
  let min_v = eng.query(
    "min(count_over_time({svc=~\".+\"} [10s]))",
    at_ns=base + 5L * s1,
  )
  match min_v.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 1.0)
    _ => fail("expected min=1")
  }

  // Tie-breaking by canonical labels in topk, bottomk, sort, sort_desc
  let tk = eng.query(
    "topk(2, count_over_time({svc=~\".+\"} [10s]))",
    at_ns=base + 5L * s1,
  )
  match tk.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 2)
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"a\"}")
      assert_eq(@eval.format_label_set(vs[1].labels), "{svc=\"b\"}")
    }
    _ => fail("expected tie-broken topk")
  }
  let bk = eng.query(
    "bottomk(3, count_over_time({svc=~\".+\"} [10s]))",
    at_ns=base + 5L * s1,
  )
  match bk.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 3)
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"c\"}")
      assert_eq(@eval.format_label_set(vs[1].labels), "{svc=\"a\"}")
    }
    _ => fail("expected tie-broken bottomk")
  }
  let s_asc = eng.query(
    "sort(count_over_time({svc=~\".+\"} [10s]))",
    at_ns=base + 5L * s1,
  )
  match s_asc.result {
    Some(Vector(vs)) => {
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"c\"}")
      assert_eq(@eval.format_label_set(vs[1].labels), "{svc=\"a\"}")
    }
    _ => fail("expected sort tie-break")
  }
  let s_desc = eng.query(
    "sort_desc(count_over_time({svc=~\".+\"} [10s]))",
    at_ns=base + 5L * s1,
  )
  match s_desc.result {
    Some(Vector(vs)) => {
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"a\"}")
      assert_eq(@eval.format_label_set(vs[1].labels), "{svc=\"b\"}")
    }
    _ => fail("expected sort_desc tie-break")
  }

  // Metric comparison operators `!=` and `<=`
  let cmp_ne = eng.query(
    "count_over_time({svc=~\".+\"} [10s]) != 3",
    at_ns=base + 5L * s1,
  )
  match cmp_ne.result {
    Some(Vector(vs)) => {
      assert_eq(vs.length(), 1)
      assert_eq(@eval.format_label_set(vs[0].labels), "{svc=\"c\"}")
    }
    _ => fail("expected svc=c")
  }
  let cmp_le = eng.query(
    "count_over_time({svc=~\".+\"} [10s]) <= 1",
    at_ns=base + 5L * s1,
  )
  match cmp_le.result {
    Some(Vector(vs)) => assert_eq(vs.length(), 1)
    _ => fail("expected <= 1")
  }

  // Scalar subquery + absent_over_time on non-empty subquery + invalid quantile subquery
  let sc_sub = eng.query("avg_over_time((1 + 2)[3m:1m])", at_ns=base + 5L * s1)
  match sc_sub.result {
    Some(Vector(vs)) => assert_eq(vs[0].value, 3.0)
    _ => fail("expected scalar subquery = 3")
  }
  let abs_sub = eng.query(
    "absent_over_time((1 + 2)[2m:1m])",
    at_ns=base + 5L * s1,
  )
  match abs_sub.result {
    Some(Vector(vs)) => assert_eq(vs.length(), 0)
    _ => fail("expected empty absent_over_time on non-empty subquery")
  }
  let bad_sub_q = eng.query(
    "quantile_over_time(1.5, count_over_time({svc=\"a\"} [1m])[3m:1m])",
  )
  assert_false(bad_sub_q.is_ok())
}
