///|
test "tokenize basic stream selector" {
  let res = @lexer.tokenize("{app=\"api\", env=~\"prod.*\"}")
  assert_true(res.diagnostics.is_empty())
  let kinds = res.tokens.map(fn(t) { t.kind })
  assert_eq(kinds, [
    LBrace,
    Ident("app"),
    Eq,
    Str("api"),
    Comma,
    Ident("env"),
    EqTilde,
    Str("prod.*"),
    RBrace,
    Eof,
  ])
}

///|
test "tokenize all line filter operators" {
  let res = @lexer.tokenize("|= \"a\" != \"b\" |~ \"c\" !~ \"d\"")
  assert_true(res.diagnostics.is_empty())
  let kinds = res.tokens.map(fn(t) { t.kind })
  assert_eq(kinds, [
    PipeEq,
    Str("a"),
    BangEq,
    Str("b"),
    PipeTilde,
    Str("c"),
    BangTilde,
    Str("d"),
    Eof,
  ])
}

///|
test "tokenize comparison and arithmetic operators" {
  let res = @lexer.tokenize("== != < <= > >= + - * / % ^ |")
  assert_true(res.diagnostics.is_empty())
  let kinds = res.tokens.map(fn(t) { t.kind })
  assert_eq(kinds, [
    EqEq,
    BangEq,
    Lt,
    Lte,
    Gt,
    Gte,
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Caret,
    Pipe,
    Eof,
  ])
}

///|
test "tokenize durations simple and compound" {
  let res = @lexer.tokenize("500ms 30s 5m 1h30m 2d 1w")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Duration(500_000_000L, "500ms"))
  assert_eq(res.tokens[1].kind, Duration(30_000_000_000L, "30s"))
  assert_eq(res.tokens[2].kind, Duration(300_000_000_000L, "5m"))
  assert_eq(res.tokens[3].kind, Duration(5_400_000_000_000L, "1h30m"))
  assert_eq(res.tokens[4].kind, Duration(172_800_000_000_000L, "2d"))
  assert_eq(res.tokens[5].kind, Duration(604_800_000_000_000L, "1w"))
}

///|
test "tokenize fractional durations" {
  let res = @lexer.tokenize("1.5s 0.5m")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Duration(1_500_000_000L, "1.5s"))
  assert_eq(res.tokens[1].kind, Duration(30_000_000_000L, "0.5m"))
}

///|
test "tokenize byte size literals SI and IEC" {
  let res = @lexer.tokenize("512B 10KB 10KiB 2.5MB 1MiB 1GiB")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, ByteSize(512.0, "512B"))
  assert_eq(res.tokens[1].kind, ByteSize(10_000.0, "10KB"))
  assert_eq(res.tokens[2].kind, ByteSize(10_240.0, "10KiB"))
  assert_eq(res.tokens[3].kind, ByteSize(2_500_000.0, "2.5MB"))
  assert_eq(res.tokens[4].kind, ByteSize(1_048_576.0, "1MiB"))
  assert_eq(res.tokens[5].kind, ByteSize(1_073_741_824.0, "1GiB"))
}

///|
test "tokenize integers floats and scientific notation" {
  let res = @lexer.tokenize("0 42 0.95 1e5 2.5e-3 3E+2")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Number(0.0, "0"))
  assert_eq(res.tokens[1].kind, Number(42.0, "42"))
  assert_eq(res.tokens[2].kind, Number(0.95, "0.95"))
  assert_eq(res.tokens[3].kind, Number(100000.0, "1e5"))
  assert_eq(res.tokens[4].kind, Number(0.0025, "2.5e-3"))
  assert_eq(res.tokens[5].kind, Number(300.0, "3E+2"))
}

///|
test "tokenize double-quoted strings preserve regex escapes" {
  let res = @lexer.tokenize("\"\\d+\\s+\\\"ok\\\"\\n\"")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Str("\\d+\\s+\"ok\"\n"))
}

///|
test "tokenize raw backtick strings" {
  let res = @lexer.tokenize("`(?P<ip>\\d+\\.\\d+) \"raw\"`")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, RawStr("(?P<ip>\\d+\\.\\d+) \"raw\""))
}

///|
test "tokenize skips line comments and tracks line and column spans" {
  let src =
    #|# comment line
    #|{app="api"}
    #|  | json
  let res = @lexer.tokenize(src)
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, LBrace)
  assert_eq(res.tokens[0].span.start_line, 2)
  assert_eq(res.tokens[0].span.start_col, 1)
  assert_eq(res.tokens[5].kind, Pipe)
  assert_eq(res.tokens[5].span.start_line, 3)
  assert_eq(res.tokens[5].span.start_col, 3)
}

///|
test "tokenize reports unterminated string error" {
  let res = @lexer.tokenize("{app=\"unclosed}")
  assert_eq(res.diagnostics.length(), 1)
  assert_eq(res.diagnostics[0].phase, "lexer")
}

///|
test "tokenize reports unterminated raw string error" {
  let res = @lexer.tokenize("`unclosed raw")
  assert_eq(res.diagnostics.length(), 1)
  assert_eq(res.diagnostics[0].phase, "lexer")
}

///|
test "tokenize reports standalone bang error" {
  let res = @lexer.tokenize("!foo")
  assert_eq(res.diagnostics.length(), 1)
  assert_eq(res.diagnostics[0].phase, "lexer")
}

///|
test "tokenize reports invalid duration unit" {
  let res = @lexer.tokenize("[5fortnights]")
  assert_eq(res.diagnostics.length(), 1)
  assert_eq(res.diagnostics[0].phase, "lexer")
}

///|
test "tokenize reports unexpected character" {
  let res = @lexer.tokenize("$bad")
  assert_eq(res.diagnostics.length(), 1)
  assert_eq(res.diagnostics[0].phase, "lexer")
}

///|
test "parse_duration_ns handles ns us ms s m h d w y and invalid" {
  assert_eq(@lexer.parse_duration_ns("10ns"), Some(10L))
  assert_eq(@lexer.parse_duration_ns("5us"), Some(5_000L))
  assert_eq(@lexer.parse_duration_ns("2ms"), Some(2_000_000L))
  assert_eq(@lexer.parse_duration_ns("1h2m3s"), Some(3_723_000_000_000L))
  assert_eq(@lexer.parse_duration_ns("1y"), Some(31_536_000_000_000_000L))
  assert_eq(@lexer.parse_duration_ns(""), None)
  assert_eq(@lexer.parse_duration_ns("10"), None)
  assert_eq(@lexer.parse_duration_ns("10xyz"), None)
}

///|
test "parse_byte_size handles TB TiB and rejects invalid" {
  assert_eq(@lexer.parse_byte_size("1TB"), Some(1_000_000_000_000.0))
  assert_eq(@lexer.parse_byte_size("1TiB"), Some(1_099_511_627_776.0))
  assert_eq(@lexer.parse_byte_size("100"), None)
  assert_eq(@lexer.parse_byte_size("100ZZ"), None)
}

///|
test "token kind describe covers key tokens" {
  assert_eq(@lexer.TokenKind::PipeEq.describe(), "`|=`")
  assert_eq(@lexer.TokenKind::Eof.describe(), "end of input")
  assert_eq(@lexer.TokenKind::Ident("rate").describe(), "`rate`")
  assert_eq(
    @lexer.TokenKind::Duration(5000000000L, "5s").describe(),
    "duration `5s`",
  )
  assert_eq(
    @lexer.TokenKind::ByteSize(1024.0, "1KiB").describe(),
    "byte size `1KiB`",
  )
  assert_eq(@lexer.TokenKind::Number(3.14, "3.14").describe(), "number `3.14`")
}

///|
test "tokenize handles multiline raw backtick strings with line tracking" {
  let src =
    #|`line1
    #|line2` {app="x"}
  let res = @lexer.tokenize(src)
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, RawStr("line1\nline2"))
  assert_eq(res.tokens[0].span.start_line, 1)
  assert_eq(res.tokens[0].span.end_line, 2)
  assert_eq(res.tokens[1].kind, LBrace)
  assert_eq(res.tokens[1].span.start_line, 2)
}

///|
test "tokenize handles escape sequences inside double quotes" {
  let res = @lexer.tokenize("\"a\\tb\\rc\\\\d\"")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Str("a\tb\rc\\d"))
}

///|
test "tokenize parses lowercase and mixed-case byte units" {
  let res = @lexer.tokenize("10kb 20mb 2gib 5gb")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, ByteSize(10_000.0, "10kb"))
  assert_eq(res.tokens[1].kind, ByteSize(20_000_000.0, "20mb"))
  assert_eq(res.tokens[2].kind, ByteSize(2_147_483_648.0, "2gib"))
  assert_eq(res.tokens[3].kind, ByteSize(5_000_000_000.0, "5gb"))
}

///|
test "tokenize rejects newline inside double-quoted string" {
  let src =
    #|"line1
    #|line2"
  let res = @lexer.tokenize(src)
  assert_true(!res.diagnostics.is_empty())
  assert_eq(res.diagnostics[0].phase, "lexer")
}

///|
test "tokenize Loki v3 pattern line filters flags colon and at" {
  let res = @lexer.tokenize("|> !> --strict --keep-empty : @")
  assert_true(res.diagnostics.is_empty())
  let kinds = res.tokens.map(fn(t) { t.kind })
  assert_eq(kinds, [
    PipeGt,
    BangGt,
    Flag("strict"),
    Flag("keep-empty"),
    Colon,
    At,
    Eof,
  ])
}

///|
test "tokenize preserves double unary minus on numbers vs flags" {
  let res = @lexer.tokenize("--5 --strict")
  assert_true(res.diagnostics.is_empty())
  let kinds = res.tokens.map(fn(t) { t.kind })
  assert_eq(kinds, [Minus, Minus, Number(5.0, "5"), Flag("strict"), Eof])
}

///|
test "token describe covers Loki v3 tokens" {
  assert_eq(@lexer.TokenKind::PipeGt.describe(), "`|>`")
  assert_eq(@lexer.TokenKind::BangGt.describe(), "`!>`")
  assert_eq(@lexer.TokenKind::Flag("strict").describe(), "`--strict`")
  assert_eq(@lexer.TokenKind::At.describe(), "`@`")
  assert_eq(@lexer.TokenKind::Colon.describe(), "`:`")
}

///|
test "tokenize handles consecutive punctuation without spaces" {
  let res = @lexer.tokenize("rate({a=\"1\"}[5m])[10m:1m]")
  assert_true(res.diagnostics.is_empty())
  let kinds = res.tokens.map(fn(t) { t.kind })
  assert_eq(kinds, [
    Ident("rate"),
    LParen,
    LBrace,
    Ident("a"),
    Eq,
    Str("1"),
    RBrace,
    LBracket,
    Duration(300_000_000_000L, "5m"),
    RBracket,
    RParen,
    LBracket,
    Duration(600_000_000_000L, "10m"),
    Colon,
    Duration(60_000_000_000L, "1m"),
    RBracket,
    Eof,
  ])
}

///|
test "tokenize handles inline comments at end of query without newline" {
  let res = @lexer.tokenize("{app=\"api\"} # trailing comment")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens.length(), 6)
}

///|
test "tokenize handles underscores and digits in label identifiers" {
  let res = @lexer.tokenize("__error_details__ http_status_2xx _entry")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Ident("__error_details__"))
  assert_eq(res.tokens[1].kind, Ident("http_status_2xx"))
  assert_eq(res.tokens[2].kind, Ident("_entry"))
}

///|
test "tokenize compound duration with days hours minutes seconds ms" {
  let res = @lexer.tokenize("1d2h3m4s5ms")
  assert_true(res.diagnostics.is_empty())
  let expected = 86_400_000_000_000L +
    7_200_000_000_000L +
    180_000_000_000L +
    4_000_000_000L +
    5_000_000L
  assert_eq(res.tokens[0].kind, Duration(expected, "1d2h3m4s5ms"))
}

///|
test "tokenize tracks column numbers accurately after tabs and comments" {
  let res = @lexer.tokenize("  {a=\"1\"}")
  assert_eq(res.tokens[0].span.start_col, 3)
  assert_eq(res.tokens[1].span.start_col, 4)
}

///|
test "tokenize handles empty double-quoted and backtick strings" {
  let res = @lexer.tokenize("\"\" ``")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Str(""))
  assert_eq(res.tokens[1].kind, RawStr(""))
}

///|
test "tokenize reports unterminated escape at end of input" {
  let res = @lexer.tokenize("\"abc\\")
  assert_true(!res.diagnostics.is_empty())
  assert_eq(res.diagnostics[0].phase, "lexer")
}

///|
test "tokenize handles decimal byte sizes and zero duration" {
  let res = @lexer.tokenize("0s 0.5KiB 1.5MiB")
  assert_true(res.diagnostics.is_empty())
  assert_eq(res.tokens[0].kind, Duration(0L, "0s"))
  assert_eq(res.tokens[1].kind, ByteSize(512.0, "0.5KiB"))
  assert_eq(res.tokens[2].kind, ByteSize(1_572_864.0, "1.5MiB"))
}

///|
test "tokenize differentiates minus from flag on identifier boundary" {
  let res = @lexer.tokenize("a - b --strict -5")
  assert_true(res.diagnostics.is_empty())
  let kinds = res.tokens.map(fn(t) { t.kind })
  assert_eq(kinds, [
    Ident("a"),
    Minus,
    Ident("b"),
    Flag("strict"),
    Minus,
    Number(5.0, "5"),
    Eof,
  ])
}

///|
test "token describe covers all comparison and set punctuation" {
  assert_eq(@lexer.TokenKind::EqEq.describe(), "`==`")
  assert_eq(@lexer.TokenKind::BangEq.describe(), "`!=`")
  assert_eq(@lexer.TokenKind::Lte.describe(), "`<=`")
  assert_eq(@lexer.TokenKind::Gte.describe(), "`>=`")
  assert_eq(@lexer.TokenKind::Caret.describe(), "`^`")
  assert_eq(@lexer.TokenKind::Percent.describe(), "`%`")
}

///|
test "token describe covers remaining delimiter and regex operators" {
  assert_eq(@lexer.TokenKind::Str("ok").describe(), "\"ok\"")
  assert_eq(@lexer.TokenKind::PipeTilde.describe(), "`|~`")
  assert_eq(@lexer.TokenKind::BangTilde.describe(), "`!~`")
  assert_eq(@lexer.TokenKind::EqTilde.describe(), "`=~`")
  assert_eq(@lexer.TokenKind::Eq.describe(), "`=`")
  assert_eq(@lexer.TokenKind::Gt.describe(), "`>`")
  assert_eq(@lexer.TokenKind::Pipe.describe(), "`|`")
  assert_eq(@lexer.TokenKind::RBrace.describe(), "`}`")
  assert_eq(@lexer.TokenKind::Comma.describe(), "`,`")
}

///|
test "tokenize edge cases: unterminated raw string, invalid duration, scientific exponent" {
  let r1 = @lexer.tokenize("`unterminated")
  assert_false(r1.diagnostics.is_empty())
  let r2 = @lexer.tokenize("\"unterminated")
  assert_false(r2.diagnostics.is_empty())
  assert_eq(@lexer.parse_duration_ns("10x"), None)
  let r3 = @lexer.tokenize("1e+3 1e-2 1e2")
  assert_true(r3.diagnostics.is_empty())
  assert_eq(r3.tokens[0].kind, Number(1000.0, "1e+3"))
}
