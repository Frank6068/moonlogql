///|
/// Result of parsing a LogQL query string.
#derive(Eq, Debug)
pub(all) struct ParseResult {
  query : @ast.Query?
  diagnostics : Array[@ast.Diagnostic]
}

///|
/// Return true if parsing succeeded with zero diagnostics.
pub fn ParseResult::is_ok(self : ParseResult) -> Bool {
  self.query is Some(_) && self.diagnostics.is_empty()
}

///|
priv struct Parser {
  tokens : Array[@lexer.Token]
  mut pos : Int32
  diagnostics : Array[@ast.Diagnostic]
}

///|
fn Parser::new(lex_res : @lexer.LexResult) -> Parser {
  let diagnostics : Array[@ast.Diagnostic] = []
  for d in lex_res.diagnostics {
    diagnostics.push(d)
  }
  { tokens: lex_res.tokens, pos: 0, diagnostics, }
}

///|
fn Parser::peek(self : Parser) -> @lexer.Token {
  if self.pos < self.tokens.length() {
    self.tokens[self.pos]
  } else {
    self.tokens[self.tokens.length() - 1]
  }
}

///|
fn Parser::advance(self : Parser) -> @lexer.Token {
  let tok = self.peek()
  if !(tok.kind is Eof) {
    self.pos = self.pos + 1
  }
  tok
}

///|
fn Parser::add_error(self : Parser, message : String, span : @ast.Span) -> Unit {
  self.diagnostics.push({ phase: "parser", message, span, })
}

///|
fn parse_range_agg_op(name : String) -> @ast.RangeAggOp? {
  match name {
    "count_over_time" => Some(CountOverTime)
    "rate" => Some(Rate)
    "rate_counter" => Some(RateCounter)
    "bytes_over_time" => Some(BytesOverTime)
    "bytes_rate" => Some(BytesRate)
    "sum_over_time" => Some(SumOverTime)
    "avg_over_time" => Some(AvgOverTime)
    "min_over_time" => Some(MinOverTime)
    "max_over_time" => Some(MaxOverTime)
    "first_over_time" => Some(FirstOverTime)
    "last_over_time" => Some(LastOverTime)
    "stdvar_over_time" => Some(StdvarOverTime)
    "stddev_over_time" => Some(StddevOverTime)
    "quantile_over_time" => Some(QuantileOverTime)
    "absent_over_time" => Some(AbsentOverTime)
    _ => None
  }
}

///|
fn parse_vector_agg_op(name : String) -> @ast.VectorAggOp? {
  match name {
    "sum" => Some(Sum)
    "avg" => Some(Avg)
    "count" => Some(Count)
    "min" => Some(Min)
    "max" => Some(Max)
    "topk" => Some(Topk)
    "bottomk" => Some(Bottomk)
    "approx_topk" => Some(ApproxTopk)
    "stdvar" => Some(Stdvar)
    "stddev" => Some(Stddev)
    _ => None
  }
}

///|
/// Parse any LogQL query string (either a Log Pipeline query or a Metric query).
pub fn parse(source : String) -> ParseResult {
  let lex_res = @lexer.tokenize(source)
  let p = Parser::new(lex_res)
  if p.peek().kind is Eof {
    p.add_error("empty LogQL query", p.peek().span)
    return { query: None, diagnostics: p.diagnostics, }
  }
  let q_opt : @ast.Query? = if p.peek().kind is LBrace {
    match p.parse_log_query() {
      Some(lq) => Some(Log(lq))
      None => None
    }
  } else {
    match p.parse_metric_expr() {
      Some(me) => Some(Metric(me))
      None => None
    }
  }
  if !(p.peek().kind is Eof) {
    p.add_error(
      "unexpected trailing token \{p.peek().kind.describe()}",
      p.peek().span,
    )
  }
  if p.diagnostics.is_empty() {
    { query: q_opt, diagnostics: p.diagnostics, }
  } else {
    { query: None, diagnostics: p.diagnostics, }
  }
}

///|
fn Parser::expect_string(
  self : Parser,
  context : String,
) -> (String, @ast.Span)? {
  let tok = self.peek()
  match tok.kind {
    Str(s) | RawStr(s) => {
      let _ = self.advance()
      Some((s, tok.span))
    }
    _ => {
      self.add_error(
        "expected string literal \{context}, found \{tok.kind.describe()}",
        tok.span,
      )
      None
    }
  }
}

///|
fn Parser::expect_ident(
  self : Parser,
  context : String,
) -> (String, @ast.Span)? {
  let tok = self.peek()
  match tok.kind {
    Ident(s) => {
      let _ = self.advance()
      Some((s, tok.span))
    }
    _ => {
      self.add_error(
        "expected identifier \{context}, found \{tok.kind.describe()}",
        tok.span,
      )
      None
    }
  }
}

///|
/// Parse `{app="api", env=~"prod.*"}`.
fn Parser::parse_stream_selector(self : Parser) -> @ast.StreamSelector? {
  if !(self.peek().kind is LBrace) {
    self.add_error(
      "expected `{` to start stream selector, found \{self.peek().kind.describe()}",
      self.peek().span,
    )
    return None
  }
  let lb = self.advance()
  let matchers : Array[@ast.LabelMatcher] = []
  if !(self.peek().kind is RBrace) {
    while true {
      let (name, nspan) = match self.expect_ident("as label name") {
        Some(p) => p
        None => return None
      }
      let op_tok = self.peek()
      let op : @ast.MatchOp = match op_tok.kind {
        Eq => {
          let _ = self.advance()
          Eq
        }
        BangEq => {
          let _ = self.advance()
          Neq
        }
        EqTilde => {
          let _ = self.advance()
          Regex
        }
        BangTilde => {
          let _ = self.advance()
          NotRegex
        }
        _ => {
          self.add_error(
            "expected label matcher operator (`=`, `!=`, `=~`, `!~`), found \{op_tok.kind.describe()}",
            op_tok.span,
          )
          return None
        }
      }
      let (val, vspan) = match self.expect_string("for label matcher value") {
        Some(p) => p
        None => return None
      }
      matchers.push({
        name,
        op,
        value: val,
        span: @ast.Span::merge(nspan, vspan),
      })
      if self.peek().kind is Comma {
        let _ = self.advance()
        if self.peek().kind is RBrace {
          break
        }
      } else {
        break
      }
    }
  }
  if !(self.peek().kind is RBrace) {
    self.add_error(
      "expected `}` to close stream selector, found \{self.peek().kind.describe()}",
      self.peek().span,
    )
    return None
  }
  let rb = self.advance()
  Some({ matchers, span: @ast.Span::merge(lb.span, rb.span), })
}

///|
fn Parser::parse_ip_call(self : Parser) -> (String, @ast.Span)? {
  let ip_tok = self.advance() // `ip`
  if !(self.peek().kind is LParen) {
    self.add_error(
      "expected `(` after `ip`, found \{self.peek().kind.describe()}",
      self.peek().span,
    )
    return None
  }
  let _ = self.advance()
  let (pat, _) = match self.expect_string("inside `ip(...)`") {
    Some(p) => p
    None => return None
  }
  if !(self.peek().kind is RParen) {
    self.add_error(
      "expected `)` to close `ip(...)`, found \{self.peek().kind.describe()}",
      self.peek().span,
    )
    return None
  }
  let rp = self.advance()
  Some((pat, @ast.Span::merge(ip_tok.span, rp.span)))
}

///|
fn Parser::parse_line_filter_branch(
  self : Parser,
  op : @ast.LineFilterOp,
  op_span : @ast.Span,
) -> (@ast.PipelineStage, @ast.Span)? {
  if self.peek().kind is Ident("ip") {
    match self.parse_ip_call() {
      Some((pat, ispan)) => {
        let span = @ast.Span::merge(op_span, ispan)
        Some((LineFilterIp(op, pat, span), ispan))
      }
      None => None
    }
  } else {
    match self.expect_string("after line filter operator") {
      Some((pattern, pspan)) => {
        let span = @ast.Span::merge(op_span, pspan)
        Some((LineFilter(op, pattern, span), pspan))
      }
      None => None
    }
  }
}

///|
/// Parse `{...}` followed by zero or more line filter and `| ...` pipeline stages.
fn Parser::parse_log_query(self : Parser) -> @ast.LogQuery? {
  let selector = match self.parse_stream_selector() {
    Some(s) => s
    None => return None
  }
  let stages : Array[@ast.PipelineStage] = []
  let mut end_span = selector.span

  while true {
    match self.peek().kind {
      PipeEq | BangEq | PipeTilde | BangTilde | PipeGt | BangGt => {
        let op_tok = self.advance()
        let op : @ast.LineFilterOp = match op_tok.kind {
          PipeEq => Contains
          BangEq => NotContains
          PipeTilde => Regex
          BangTilde => NotRegex
          PipeGt => Pattern
          _ => NotPattern
        }
        let (first_stage, first_end) = match
          self.parse_line_filter_branch(op, op_tok.span) {
          Some(p) => p
          None => return None
        }
        let mut branch_end = first_end
        if self.peek().kind is Ident("or") {
          let branches : Array[@ast.PipelineStage] = [first_stage]
          while self.peek().kind is Ident("or") {
            let or_tok = self.advance()
            match self.parse_line_filter_branch(op, or_tok.span) {
              Some((st, sp)) => {
                branches.push(st)
                branch_end = sp
              }
              None => return None
            }
          }
          stages.push(
            LineFilterOr(branches, @ast.Span::merge(op_tok.span, branch_end)),
          )
        } else {
          stages.push(first_stage)
        }
        end_span = branch_end
      }
      Pipe => {
        let pipe_tok = self.advance()
        match self.parse_pipe_stage(pipe_tok.span) {
          Some((stage, sspan)) => {
            stages.push(stage)
            end_span = sspan
          }
          None => return None
        }
      }
      _ => break
    }
  }

  Some({ selector, stages, span: @ast.Span::merge(selector.span, end_span), })
}

///|
fn is_stage_terminator(kind : @lexer.TokenKind) -> Bool {
  match kind {
    Eof
    | Pipe
    | PipeEq
    | PipeTilde
    | PipeGt
    | BangEq
    | BangTilde
    | BangGt
    | LBracket
    | RParen => true
    _ => false
  }
}

///|
fn Parser::parse_pipe_stage(
  self : Parser,
  pipe_span : @ast.Span,
) -> (@ast.PipelineStage, @ast.Span)? {
  let tok = self.peek()
  match tok.kind {
    Ident("json") => {
      let _ = self.advance()
      let mappings = self.parse_optional_parser_mappings()
      let end_s = if mappings.is_empty() {
        tok.span
      } else {
        mappings[mappings.length() - 1].span
      }
      let span = @ast.Span::merge(pipe_span, end_s)
      Some((JsonParser(mappings, span), span))
    }
    Ident("logfmt") => {
      let _ = self.advance()
      let mut strict = false
      let mut keep_empty = false
      let mut has_flags = false
      let mut flag_end = tok.span
      while self.peek().kind is Flag(_) {
        let ftok = self.advance()
        match ftok.kind {
          Flag("strict") => {
            strict = true
            has_flags = true
            flag_end = ftok.span
          }
          Flag("keep-empty") => {
            keep_empty = true
            has_flags = true
            flag_end = ftok.span
          }
          Flag(other) => {
            self.add_error(
              "unknown `logfmt` flag `--\{other}` (expected `--strict` or `--keep-empty`)",
              ftok.span,
            )
            return None
          }
          _ => ()
        }
      }
      let mappings = self.parse_optional_parser_mappings()
      let end_s = if mappings.is_empty() {
        flag_end
      } else {
        mappings[mappings.length() - 1].span
      }
      let span = @ast.Span::merge(pipe_span, end_s)
      if has_flags {
        Some((LogfmtFlagsParser(strict, keep_empty, mappings, span), span))
      } else {
        Some((LogfmtParser(mappings, span), span))
      }
    }
    Ident("unpack") => {
      let _ = self.advance()
      let span = @ast.Span::merge(pipe_span, tok.span)
      Some((Unpack(span), span))
    }
    Ident("pattern") => {
      let _ = self.advance()
      let (pat, pspan) = match self.expect_string("after `| pattern`") {
        Some(p) => p
        None => return None
      }
      let span = @ast.Span::merge(pipe_span, pspan)
      Some((PatternParser(pat, span), span))
    }
    Ident("regexp") => {
      let _ = self.advance()
      let (pat, pspan) = match self.expect_string("after `| regexp`") {
        Some(p) => p
        None => return None
      }
      let span = @ast.Span::merge(pipe_span, pspan)
      Some((RegexpParser(pat, span), span))
    }
    Ident("line_format") => {
      let _ = self.advance()
      let (tmpl, tspan) = match self.expect_string("after `| line_format`") {
        Some(p) => p
        None => return None
      }
      let span = @ast.Span::merge(pipe_span, tspan)
      Some((LineFormat(tmpl, span), span))
    }
    Ident("label_format") => {
      let _ = self.advance()
      let mappings : Array[@ast.LabelMapping] = []
      while true {
        let (target, tspan) = match
          self.expect_ident("as target label in `label_format`") {
          Some(p) => p
          None => return None
        }
        if !(self.peek().kind is Eq) {
          self.add_error(
            "expected `=` in `label_format`, found \{self.peek().kind.describe()}",
            self.peek().span,
          )
          return None
        }
        let _ = self.advance()
        let src_tok = self.peek()
        match src_tok.kind {
          Str(s) | RawStr(s) => {
            let _ = self.advance()
            mappings.push({
              target,
              source: s,
              is_template: true,
              span: @ast.Span::merge(tspan, src_tok.span),
            })
          }
          Ident(s) => {
            let _ = self.advance()
            mappings.push({
              target,
              source: s,
              is_template: false,
              span: @ast.Span::merge(tspan, src_tok.span),
            })
          }
          _ => {
            self.add_error(
              "expected template string or label name in `label_format`, found \{src_tok.kind.describe()}",
              src_tok.span,
            )
            return None
          }
        }
        if self.peek().kind is Comma {
          let _ = self.advance()
        } else {
          break
        }
      }
      let end_s = mappings[mappings.length() - 1].span
      let span = @ast.Span::merge(pipe_span, end_s)
      Some((LabelFormat(mappings, span), span))
    }
    Ident("drop") => {
      let _ = self.advance()
      let (items, end_s) = match self.parse_drop_keep_list("after `| drop`") {
        Some(p) => p
        None => return None
      }
      let span = @ast.Span::merge(pipe_span, end_s)
      let mut all_names = true
      let names : Array[String] = []
      for it in items {
        match it {
          Name(n) => names.push(n)
          Matcher(_) => all_names = false
        }
      }
      if all_names {
        Some((Drop(names, span), span))
      } else {
        Some((DropExpr(items, span), span))
      }
    }
    Ident("keep") => {
      let _ = self.advance()
      let (items, end_s) = match self.parse_drop_keep_list("after `| keep`") {
        Some(p) => p
        None => return None
      }
      let span = @ast.Span::merge(pipe_span, end_s)
      let mut all_names = true
      let names : Array[String] = []
      for it in items {
        match it {
          Name(n) => names.push(n)
          Matcher(_) => all_names = false
        }
      }
      if all_names {
        Some((Keep(names, span), span))
      } else {
        Some((KeepExpr(items, span), span))
      }
    }
    Ident("decolorize") => {
      let _ = self.advance()
      let span = @ast.Span::merge(pipe_span, tok.span)
      Some((Decolorize(span), span))
    }
    Ident("unwrap") => {
      let _ = self.advance()
      let first = match self.expect_ident("after `| unwrap`") {
        Some(p) => p
        None => return None
      }
      if self.peek().kind is LParen {
        let conv : @ast.UnwrapConv = match first.0 {
          "duration" => Duration
          "duration_seconds" => DurationSeconds
          "bytes" => Bytes
          other => {
            self.add_error(
              "unknown unwrap conversion function `\{other}` (expected `duration`, `duration_seconds`, or `bytes`)",
              first.1,
            )
            return None
          }
        }
        let _ = self.advance() // `(`
        let (lbl, _) = match self.expect_ident("inside unwrap conversion") {
          Some(p) => p
          None => return None
        }
        if !(self.peek().kind is RParen) {
          self.add_error(
            "expected `)` after unwrap label, found \{self.peek().kind.describe()}",
            self.peek().span,
          )
          return None
        }
        let rp = self.advance()
        let span = @ast.Span::merge(pipe_span, rp.span)
        Some((Unwrap(lbl, conv, span), span))
      } else {
        let span = @ast.Span::merge(pipe_span, first.1)
        Some((Unwrap(first.0, Numeric, span), span))
      }
    }
    _ =>
      // Label filter expression: `| status >= 500 and method != "GET"` or `| (a == "x" or b == "y")`
      match self.parse_label_filter_or() {
        Some((expr, espan)) => {
          let span = @ast.Span::merge(pipe_span, espan)
          Some((LabelFilter(expr, span), span))
        }
        None => None
      }
  }
}

///|
fn Parser::parse_optional_parser_mappings(
  self : Parser,
) -> Array[@ast.LabelMapping] {
  let out : Array[@ast.LabelMapping] = []
  if is_stage_terminator(self.peek().kind) {
    return out
  }
  // Only consume explicit field projections like `| json user_role="user.role", status`
  while true {
    match self.peek().kind {
      Ident(name) => {
        let ntok = self.advance()
        if self.peek().kind is Eq {
          let _ = self.advance()
          match self.expect_string("in field mapping") {
            Some((path, pspan)) =>
              out.push({
                target: name,
                source: path,
                is_template: false,
                span: @ast.Span::merge(ntok.span, pspan),
              })
            None => break
          }
        } else {
          out.push({
            target: name,
            source: name,
            is_template: false,
            span: ntok.span,
          })
        }
        if self.peek().kind is Comma {
          let _ = self.advance()
        } else {
          break
        }
      }
      _ => break
    }
  }
  out
}

///|
fn is_label_cmp_token(kind : @lexer.TokenKind) -> Bool {
  match kind {
    Eq | EqEq | BangEq | EqTilde | BangTilde | Lt | Lte | Gt | Gte => true
    _ => false
  }
}

///|
fn Parser::parse_drop_keep_list(
  self : Parser,
  context : String,
) -> (Array[@ast.LabelDropItem], @ast.Span)? {
  let items : Array[@ast.LabelDropItem] = []
  let mut end_span = self.peek().span
  while true {
    let (name, nspan) = match self.expect_ident(context) {
      Some(p) => p
      None => return None
    }
    if is_label_cmp_token(self.peek().kind) {
      match self.parse_label_filter_rhs(name, nspan) {
        Some((expr, espan)) => {
          items.push(Matcher(expr))
          end_span = espan
        }
        None => return None
      }
    } else {
      items.push(Name(name))
      end_span = nspan
    }
    if self.peek().kind is Comma {
      let _ = self.advance()
    } else {
      break
    }
  }
  Some((items, end_span))
}

///|
fn Parser::parse_label_filter_or(
  self : Parser,
) -> (@ast.LabelFilterExpr, @ast.Span)? {
  let (lhs_init, lspan_init) = match self.parse_label_filter_and() {
    Some(p) => p
    None => return None
  }
  let mut lhs = lhs_init
  let mut span = lspan_init
  while self.peek().kind is Ident("or") {
    let _ = self.advance()
    let (rhs, rspan) = match self.parse_label_filter_and() {
      Some(p) => p
      None => return None
    }
    span = @ast.Span::merge(span, rspan)
    lhs = Or(lhs, rhs, span)
  }
  Some((lhs, span))
}

///|
fn Parser::parse_label_filter_and(
  self : Parser,
) -> (@ast.LabelFilterExpr, @ast.Span)? {
  let (lhs_init, lspan_init) = match self.parse_label_filter_atom() {
    Some(p) => p
    None => return None
  }
  let mut lhs = lhs_init
  let mut span = lspan_init
  while self.peek().kind is Ident("and") || self.peek().kind is Comma {
    let _ = self.advance()
    let (rhs, rspan) = match self.parse_label_filter_atom() {
      Some(p) => p
      None => return None
    }
    span = @ast.Span::merge(span, rspan)
    lhs = And(lhs, rhs, span)
  }
  Some((lhs, span))
}

///|
fn Parser::parse_label_filter_atom(
  self : Parser,
) -> (@ast.LabelFilterExpr, @ast.Span)? {
  if self.peek().kind is LParen {
    let lb = self.advance()
    let (inner, _) = match self.parse_label_filter_or() {
      Some(p) => p
      None => return None
    }
    if !(self.peek().kind is RParen) {
      self.add_error(
        "expected `)` in label filter, found \{self.peek().kind.describe()}",
        self.peek().span,
      )
      return None
    }
    let rb = self.advance()
    return Some((inner, @ast.Span::merge(lb.span, rb.span)))
  }
  let (label, lspan) = match self.expect_ident("as label name in filter") {
    Some(p) => p
    None => return None
  }
  self.parse_label_filter_rhs(label, lspan)
}

///|
fn Parser::parse_label_filter_rhs(
  self : Parser,
  label : String,
  lspan : @ast.Span,
) -> (@ast.LabelFilterExpr, @ast.Span)? {
  let op_tok = self.peek()
  let op : @ast.LabelCmpOp = match op_tok.kind {
    Eq | EqEq => {
      let _ = self.advance()
      Eq
    }
    BangEq => {
      let _ = self.advance()
      Neq
    }
    EqTilde => {
      let _ = self.advance()
      Regex
    }
    BangTilde => {
      let _ = self.advance()
      NotRegex
    }
    Lt => {
      let _ = self.advance()
      Lt
    }
    Lte => {
      let _ = self.advance()
      Lte
    }
    Gt => {
      let _ = self.advance()
      Gt
    }
    Gte => {
      let _ = self.advance()
      Gte
    }
    _ => {
      self.add_error(
        "expected label filter operator (`==`, `!=`, `=~`, `!~`, `<`, `<=`, `>`, `>=`), found \{op_tok.kind.describe()}",
        op_tok.span,
      )
      return None
    }
  }
  let val_tok = self.peek()
  let (fval, vspan) : (@ast.FilterValue, @ast.Span) = match val_tok.kind {
    Ident("ip") =>
      match self.parse_ip_call() {
        Some((pat, ispan)) => (Ip(pat), ispan)
        None => return None
      }
    Str(s) | RawStr(s) => {
      let _ = self.advance()
      (Str(s), val_tok.span)
    }
    Number(n, _) => {
      let _ = self.advance()
      (Number(n), val_tok.span)
    }
    Plus => {
      let p = self.advance()
      match self.peek().kind {
        Number(n, _) => {
          let nt = self.advance()
          (Number(n), @ast.Span::merge(p.span, nt.span))
        }
        Duration(ns, _) => {
          let dt = self.advance()
          (DurationNs(ns), @ast.Span::merge(p.span, dt.span))
        }
        _ => {
          self.add_error(
            "expected number or duration after `+` in label filter",
            self.peek().span,
          )
          return None
        }
      }
    }
    Minus => {
      let m = self.advance()
      match self.peek().kind {
        Number(n, _) => {
          let nt = self.advance()
          (Number(-n), @ast.Span::merge(m.span, nt.span))
        }
        Duration(ns, _) => {
          let dt = self.advance()
          (DurationNs(-ns), @ast.Span::merge(m.span, dt.span))
        }
        _ => {
          self.add_error(
            "expected number or duration after `-` in label filter",
            self.peek().span,
          )
          return None
        }
      }
    }
    Duration(ns, _) => {
      let _ = self.advance()
      (DurationNs(ns), val_tok.span)
    }
    ByteSize(b, _) => {
      let _ = self.advance()
      (Bytes(b), val_tok.span)
    }
    _ => {
      self.add_error(
        "expected filter literal (string, number, duration, byte size, or `ip(...)`), found \{val_tok.kind.describe()}",
        val_tok.span,
      )
      return None
    }
  }
  let span = @ast.Span::merge(lspan, vspan)
  Some((Compare(label, op, fval, span), span))
}

///|
fn Parser::parse_paren_label_list(self : Parser) -> Array[String]? {
  if !(self.peek().kind is LParen) {
    self.add_error(
      "expected `(` for label list, found \{self.peek().kind.describe()}",
      self.peek().span,
    )
    return None
  }
  let _ = self.advance()
  let labels : Array[String] = []
  if !(self.peek().kind is RParen) {
    while true {
      let (lbl, _) = match self.expect_ident("in label list") {
        Some(p) => p
        None => return None
      }
      labels.push(lbl)
      if self.peek().kind is Comma {
        let _ = self.advance()
        if self.peek().kind is RParen {
          break
        }
      } else {
        break
      }
    }
  }
  if !(self.peek().kind is RParen) {
    self.add_error(
      "expected `)` to close label list, found \{self.peek().kind.describe()}",
      self.peek().span,
    )
    return None
  }
  let _ = self.advance()
  Some(labels)
}

///|
fn Parser::parse_optional_vector_matching(
  self : Parser,
) -> (Bool, @ast.VectorMatching?) {
  let mut has_vm = false
  let mut is_on = false
  let mut match_labels : Array[String] = []
  let mut card : @ast.MatchCard = OneToOne

  match self.peek().kind {
    Ident("on") => {
      let _ = self.advance()
      match self.parse_paren_label_list() {
        Some(lbls) => {
          has_vm = true
          is_on = true
          match_labels = lbls
        }
        None => return (false, None)
      }
    }
    Ident("ignoring") => {
      let _ = self.advance()
      match self.parse_paren_label_list() {
        Some(lbls) => {
          has_vm = true
          is_on = false
          match_labels = lbls
        }
        None => return (false, None)
      }
    }
    _ => ()
  }

  match self.peek().kind {
    Ident("group_left") => {
      let _ = self.advance()
      has_vm = true
      let extra = if self.peek().kind is LParen {
        match self.parse_paren_label_list() {
          Some(lbls) => lbls
          None => return (false, None)
        }
      } else {
        []
      }
      card = ManyToOne(extra)
    }
    Ident("group_right") => {
      let _ = self.advance()
      has_vm = true
      let extra = if self.peek().kind is LParen {
        match self.parse_paren_label_list() {
          Some(lbls) => lbls
          None => return (false, None)
        }
      } else {
        []
      }
      card = OneToMany(extra)
    }
    _ => ()
  }

  if has_vm {
    (true, Some({ on: is_on, labels: match_labels, card, }))
  } else {
    (true, None)
  }
}

///|
fn make_bin_expr(
  op : @ast.MetricBinOp,
  bool_mod : Bool,
  vm : @ast.VectorMatching?,
  lhs : @ast.MetricExpr,
  rhs : @ast.MetricExpr,
) -> @ast.MetricExpr {
  let sp = @ast.Span::merge(lhs.span(), rhs.span())
  match vm {
    Some(m) => BinaryMatch(op, bool_mod, m, lhs, rhs, sp)
    None => Binary(op, bool_mod, lhs, rhs, sp)
  }
}

///|
/// Metric expression grammar (precedence: or < and/unless < cmp < +/- < * / % < ^ < unary < primary).
fn Parser::parse_metric_expr(self : Parser) -> @ast.MetricExpr? {
  self.parse_metric_or()
}

///|
fn Parser::parse_metric_or(self : Parser) -> @ast.MetricExpr? {
  let mut lhs = match self.parse_metric_and_unless() {
    Some(e) => e
    None => return None
  }
  while self.peek().kind is Ident("or") {
    let _ = self.advance()
    let (ok, vm) = self.parse_optional_vector_matching()
    if !ok {
      return None
    }
    let rhs = match self.parse_metric_and_unless() {
      Some(r) => r
      None => return None
    }
    lhs = make_bin_expr(Or, false, vm, lhs, rhs)
  }
  Some(lhs)
}

///|
fn Parser::parse_metric_and_unless(self : Parser) -> @ast.MetricExpr? {
  let mut lhs = match self.parse_metric_cmp() {
    Some(e) => e
    None => return None
  }
  while true {
    let op_opt : @ast.MetricBinOp? = match self.peek().kind {
      Ident("and") => Some(And)
      Ident("unless") => Some(Unless)
      _ => None
    }
    match op_opt {
      Some(op) => {
        let _ = self.advance()
        let (ok, vm) = self.parse_optional_vector_matching()
        if !ok {
          return None
        }
        let rhs = match self.parse_metric_cmp() {
          Some(r) => r
          None => return None
        }
        lhs = make_bin_expr(op, false, vm, lhs, rhs)
      }
      None => break
    }
  }
  Some(lhs)
}

///|
fn Parser::parse_metric_cmp(self : Parser) -> @ast.MetricExpr? {
  let mut lhs = match self.parse_metric_add() {
    Some(e) => e
    None => return None
  }
  while true {
    let op_opt : @ast.MetricBinOp? = match self.peek().kind {
      EqEq => Some(Eq)
      BangEq => Some(Neq)
      Lt => Some(Lt)
      Lte => Some(Lte)
      Gt => Some(Gt)
      Gte => Some(Gte)
      _ => None
    }
    match op_opt {
      Some(op) => {
        let _ = self.advance()
        let bool_mod = if self.peek().kind is Ident("bool") {
          let _ = self.advance()
          true
        } else {
          false
        }
        let (ok, vm) = self.parse_optional_vector_matching()
        if !ok {
          return None
        }
        let rhs = match self.parse_metric_add() {
          Some(r) => r
          None => return None
        }
        lhs = make_bin_expr(op, bool_mod, vm, lhs, rhs)
      }
      None => break
    }
  }
  Some(lhs)
}

///|
fn Parser::parse_metric_add(self : Parser) -> @ast.MetricExpr? {
  let mut lhs = match self.parse_metric_mul() {
    Some(e) => e
    None => return None
  }
  while true {
    let op_opt : @ast.MetricBinOp? = match self.peek().kind {
      Plus => Some(Add)
      Minus => Some(Sub)
      _ => None
    }
    match op_opt {
      Some(op) => {
        let _ = self.advance()
        let (ok, vm) = self.parse_optional_vector_matching()
        if !ok {
          return None
        }
        let rhs = match self.parse_metric_mul() {
          Some(r) => r
          None => return None
        }
        lhs = make_bin_expr(op, false, vm, lhs, rhs)
      }
      None => break
    }
  }
  Some(lhs)
}

///|
fn Parser::parse_metric_mul(self : Parser) -> @ast.MetricExpr? {
  let mut lhs = match self.parse_metric_pow() {
    Some(e) => e
    None => return None
  }
  while true {
    let op_opt : @ast.MetricBinOp? = match self.peek().kind {
      Star => Some(Mul)
      Slash => Some(Div)
      Percent => Some(Mod)
      _ => None
    }
    match op_opt {
      Some(op) => {
        let _ = self.advance()
        let (ok, vm) = self.parse_optional_vector_matching()
        if !ok {
          return None
        }
        let rhs = match self.parse_metric_pow() {
          Some(r) => r
          None => return None
        }
        lhs = make_bin_expr(op, false, vm, lhs, rhs)
      }
      None => break
    }
  }
  Some(lhs)
}

///|
fn Parser::parse_metric_pow(self : Parser) -> @ast.MetricExpr? {
  let lhs = match self.parse_metric_unary() {
    Some(e) => e
    None => return None
  }
  if self.peek().kind is Caret {
    let _ = self.advance()
    let (ok, vm) = self.parse_optional_vector_matching()
    if !ok {
      return None
    }
    match self.parse_metric_pow() {
      Some(rhs) => Some(make_bin_expr(Pow, false, vm, lhs, rhs))
      None => None
    }
  } else {
    Some(lhs)
  }
}

///|
fn Parser::parse_metric_unary(self : Parser) -> @ast.MetricExpr? {
  if self.peek().kind is Minus {
    let m = self.advance()
    match self.parse_metric_unary() {
      Some(inner) =>
        Some(UnaryNeg(inner, @ast.Span::merge(m.span, inner.span())))
      None => None
    }
  } else if self.peek().kind is Plus {
    let _ = self.advance()
    self.parse_metric_unary()
  } else {
    self.parse_metric_primary()
  }
}

///|
fn Parser::parse_grouping_clause(self : Parser) -> (@ast.Grouping, @ast.Span)? {
  match self.peek().kind {
    Ident("by") | Ident("without") => {
      let kw = self.advance()
      let is_by = kw.kind is Ident("by")
      if !(self.peek().kind is LParen) {
        self.add_error(
          "expected `(` after grouping clause, found \{self.peek().kind.describe()}",
          self.peek().span,
        )
        return None
      }
      let _ = self.advance()
      let labels : Array[String] = []
      if !(self.peek().kind is RParen) {
        while true {
          let (lbl, _) = match self.expect_ident("in grouping label list") {
            Some(p) => p
            None => return None
          }
          labels.push(lbl)
          if self.peek().kind is Comma {
            let _ = self.advance()
            if self.peek().kind is RParen {
              break
            }
          } else {
            break
          }
        }
      }
      if !(self.peek().kind is RParen) {
        self.add_error(
          "expected `)` to close grouping label list, found \{self.peek().kind.describe()}",
          self.peek().span,
        )
        return None
      }
      let rp = self.advance()
      let grp : @ast.Grouping = if is_by { By(labels) } else { Without(labels) }
      Some((grp, @ast.Span::merge(kw.span, rp.span)))
    }
    _ => None
  }
}

///|
fn parse_unix_sec_to_ns(raw : String) -> Int64? {
  // Parse Unix seconds (integer or decimal like `1700000300` or `1700000300.5`) to exact Int64 nanoseconds
  let chars : Array[Char] = []
  for ch in raw {
    chars.push(ch)
  }
  let n = chars.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  let mut whole : Int64 = 0L
  while i < n && chars[i] >= '0' && chars[i] <= '9' {
    whole = whole * 10L + (chars[i].to_int() - 48).to_int64()
    i = i + 1
  }
  let mut frac_ns : Int64 = 0L
  if i < n && chars[i] == '.' {
    i = i + 1
    let mut scale : Int64 = 100_000_000L
    while i < n && chars[i] >= '0' && chars[i] <= '9' {
      if scale > 0L {
        frac_ns = frac_ns + (chars[i].to_int() - 48).to_int64() * scale
        scale = scale / 10L
      }
      i = i + 1
    }
  }
  if i != n {
    return None
  }
  Some(whole * 1_000_000_000L + frac_ns)
}

///|
fn Parser::parse_offset_and_at(self : Parser) -> (Bool, Int64?, Int64?) {
  let mut offset_ns : Int64? = None
  let mut at_ns : Int64? = None
  for _iter = 0; _iter < 2; _iter = _iter + 1 {
    if self.peek().kind is Ident("offset") && offset_ns is None {
      let _ = self.advance()
      let neg = if self.peek().kind is Minus {
        let _ = self.advance()
        true
      } else {
        false
      }
      match self.peek().kind {
        Duration(ns, _) => {
          let _ = self.advance()
          offset_ns = Some(if neg { -ns } else { ns })
        }
        _ => {
          self.add_error(
            "expected duration literal after `offset`",
            self.peek().span,
          )
          return (false, None, None)
        }
      }
    } else if self.peek().kind is At && at_ns is None {
      let _ = self.advance()
      match self.peek().kind {
        Number(_, raw) => {
          let tok = self.advance()
          match parse_unix_sec_to_ns(raw) {
            Some(ns) => at_ns = Some(ns)
            None => {
              self.add_error("invalid `@` Unix timestamp `\{raw}`", tok.span)
              return (false, None, None)
            }
          }
        }
        _ => {
          self.add_error(
            "expected Unix timestamp in seconds after `@`",
            self.peek().span,
          )
          return (false, None, None)
        }
      }
    } else {
      break
    }
  }
  (true, offset_ns, at_ns)
}

///|
fn Parser::parse_metric_primary(self : Parser) -> @ast.MetricExpr? {
  let tok = self.peek()
  match tok.kind {
    Number(n, _) => {
      let _ = self.advance()
      Some(Number(n, tok.span))
    }
    LParen => {
      let _ = self.advance()
      let inner = match self.parse_metric_expr() {
        Some(e) => e
        None => return None
      }
      if !(self.peek().kind is RParen) {
        self.add_error(
          "expected `)` to close metric expression, found \{self.peek().kind.describe()}",
          self.peek().span,
        )
        return None
      }
      let _ = self.advance()
      Some(inner)
    }
    Ident(name) => {
      // 0. Built-in metric functions: `label_replace`, `vector`, `sort`, `sort_desc`
      if name == "label_replace" {
        let fn_tok = self.advance()
        if !(self.peek().kind is LParen) {
          self.add_error("expected `(` after `label_replace`", self.peek().span)
          return None
        }
        let _ = self.advance()
        let inner = match self.parse_metric_expr() {
          Some(e) => e
          None => return None
        }
        if !(self.peek().kind is Comma) {
          self.add_error(
            "expected `,` after vector in `label_replace`",
            self.peek().span,
          )
          return None
        }
        let _ = self.advance()
        let (dst, _) = match
          self.expect_string("as dst_label in `label_replace`") {
          Some(p) => p
          None => return None
        }
        if !(self.peek().kind is Comma) {
          self.add_error(
            "expected `,` after dst_label in `label_replace`",
            self.peek().span,
          )
          return None
        }
        let _ = self.advance()
        let (repl, _) = match
          self.expect_string("as replacement in `label_replace`") {
          Some(p) => p
          None => return None
        }
        if !(self.peek().kind is Comma) {
          self.add_error(
            "expected `,` after replacement in `label_replace`",
            self.peek().span,
          )
          return None
        }
        let _ = self.advance()
        let (src, _) = match
          self.expect_string("as src_label in `label_replace`") {
          Some(p) => p
          None => return None
        }
        if !(self.peek().kind is Comma) {
          self.add_error(
            "expected `,` after src_label in `label_replace`",
            self.peek().span,
          )
          return None
        }
        let _ = self.advance()
        let (regex, _) = match
          self.expect_string("as regex in `label_replace`") {
          Some(p) => p
          None => return None
        }
        if !(self.peek().kind is RParen) {
          self.add_error(
            "expected `)` to close `label_replace`",
            self.peek().span,
          )
          return None
        }
        let rp = self.advance()
        return Some(
          LabelReplace(
            inner,
            dst,
            repl,
            src,
            regex,
            @ast.Span::merge(fn_tok.span, rp.span),
          ),
        )
      }
      if name == "vector" || name == "sort" || name == "sort_desc" {
        let fn_tok = self.advance()
        if !(self.peek().kind is LParen) {
          self.add_error("expected `(` after `\{name}`", self.peek().span)
          return None
        }
        let _ = self.advance()
        let inner = match self.parse_metric_expr() {
          Some(e) => e
          None => return None
        }
        if !(self.peek().kind is RParen) {
          self.add_error(
            "expected `)` to close `\{name}(...)`",
            self.peek().span,
          )
          return None
        }
        let rp = self.advance()
        let sp = @ast.Span::merge(fn_tok.span, rp.span)
        if name == "vector" {
          return Some(VectorFn(inner, sp))
        } else {
          return Some(Sort(inner, name == "sort_desc", sp))
        }
      }

      // 1. Range aggregation or Subquery: `rate({app="api"} [5m])` or `max_over_time(rate({...}[1m])[5m:1m])`
      match parse_range_agg_op(name) {
        Some(rop) => {
          let fn_tok = self.advance()
          if !(self.peek().kind is LParen) {
            self.add_error(
              "expected `(` after `\{name}`, found \{self.peek().kind.describe()}",
              self.peek().span,
            )
            return None
          }
          let _ = self.advance()
          let mut phi : Double? = None
          if rop is QuantileOverTime {
            match self.peek().kind {
              Number(q, _) => {
                let _ = self.advance()
                phi = Some(q)
              }
              _ => {
                self.add_error(
                  "expected quantile number (0..1) as first argument to `quantile_over_time`",
                  self.peek().span,
                )
                return None
              }
            }
            if !(self.peek().kind is Comma) {
              self.add_error(
                "expected `,` after quantile argument",
                self.peek().span,
              )
              return None
            }
            let _ = self.advance()
          }
          if self.peek().kind is LBrace {
            let log_q = match self.parse_log_query() {
              Some(lq) => lq
              None => return None
            }
            if !(self.peek().kind is LBracket) {
              self.add_error(
                "expected range duration `[5m]` inside `\{name}(...)`, found \{self.peek().kind.describe()}",
                self.peek().span,
              )
              return None
            }
            let _ = self.advance()
            let range_ns = match self.peek().kind {
              Duration(ns, _) => {
                let _ = self.advance()
                ns
              }
              _ => {
                self.add_error(
                  "expected duration literal (e.g. `5m`, `30s`) inside `[...]`, found \{self.peek().kind.describe()}",
                  self.peek().span,
                )
                return None
              }
            }
            if !(self.peek().kind is RBracket) {
              self.add_error(
                "expected `]` after range duration, found \{self.peek().kind.describe()}",
                self.peek().span,
              )
              return None
            }
            let _ = self.advance()
            let (mod_ok, offset_ns, at_ns) = self.parse_offset_and_at()
            if !mod_ok {
              return None
            }
            if !(self.peek().kind is RParen) {
              self.add_error(
                "expected `)` to close `\{name}(...)`, found \{self.peek().kind.describe()}",
                self.peek().span,
              )
              return None
            }
            let rp = self.advance()
            let sp = @ast.Span::merge(fn_tok.span, rp.span)
            match at_ns {
              Some(ts) =>
                return Some(
                  RangeAggAt(rop, phi, log_q, range_ns, offset_ns, ts, sp),
                )
              None =>
                return Some(RangeAgg(rop, phi, log_q, range_ns, offset_ns, sp))
            }
          } else {
            // Subquery: `<range_op>(<metric_expr>[<range>:<step?>] [offset ...] [@ ...])`
            let inner_me = match self.parse_metric_expr() {
              Some(e) => e
              None => return None
            }
            if !(self.peek().kind is LBracket) {
              self.add_error(
                "expected subquery range `[5m:1m]` inside `\{name}(...)`, found \{self.peek().kind.describe()}",
                self.peek().span,
              )
              return None
            }
            let _ = self.advance()
            let range_ns = match self.peek().kind {
              Duration(ns, _) => {
                let _ = self.advance()
                ns
              }
              _ => {
                self.add_error(
                  "expected duration literal in subquery `[range:step]`, found \{self.peek().kind.describe()}",
                  self.peek().span,
                )
                return None
              }
            }
            if !(self.peek().kind is Colon) {
              self.add_error(
                "expected `:` in subquery `[range:step]`, found \{self.peek().kind.describe()}",
                self.peek().span,
              )
              return None
            }
            let _ = self.advance()
            let mut step_ns : Int64? = None
            if self.peek().kind is Duration(_, _) {
              match self.peek().kind {
                Duration(ns, _) => {
                  let _ = self.advance()
                  step_ns = Some(ns)
                }
                _ => ()
              }
            }
            if !(self.peek().kind is RBracket) {
              self.add_error(
                "expected `]` to close subquery range, found \{self.peek().kind.describe()}",
                self.peek().span,
              )
              return None
            }
            let _ = self.advance()
            let (mod_ok, offset_ns, at_ns) = self.parse_offset_and_at()
            if !mod_ok {
              return None
            }
            if !(self.peek().kind is RParen) {
              self.add_error(
                "expected `)` to close `\{name}(...)`, found \{self.peek().kind.describe()}",
                self.peek().span,
              )
              return None
            }
            let rp = self.advance()
            return Some(
              Subquery(
                rop,
                phi,
                inner_me,
                range_ns,
                step_ns,
                offset_ns,
                at_ns,
                @ast.Span::merge(fn_tok.span, rp.span),
              ),
            )
          }
        }
        None => ()
      }

      // 2. Vector aggregation: `sum by (service) (...)` or `sum(...) by (service)` or `topk(5, ...)` or `approx_topk(5, ...)`
      match parse_vector_agg_op(name) {
        Some(vop) => {
          let fn_tok = self.advance()
          let mut grouping : @ast.Grouping = None
          match self.parse_grouping_clause() {
            Some((g, _)) => grouping = g
            None => ()
          }
          if !(self.peek().kind is LParen) {
            self.add_error(
              "expected `(` for vector aggregation `\{name}`, found \{self.peek().kind.describe()}",
              self.peek().span,
            )
            return None
          }
          let _ = self.advance()
          let mut k_param : Int32? = None
          if vop is Topk || vop is Bottomk || vop is ApproxTopk {
            match self.peek().kind {
              Number(n, _) => {
                let _ = self.advance()
                k_param = Some(n.to_int())
              }
              _ => {
                self.add_error(
                  "expected integer `k` as first argument to `\{name}`",
                  self.peek().span,
                )
                return None
              }
            }
            if !(self.peek().kind is Comma) {
              self.add_error(
                "expected `,` after `k` argument",
                self.peek().span,
              )
              return None
            }
            let _ = self.advance()
          }
          let inner = match self.parse_metric_expr() {
            Some(e) => e
            None => return None
          }
          if !(self.peek().kind is RParen) {
            self.add_error(
              "expected `)` to close `\{name}(...)`, found \{self.peek().kind.describe()}",
              self.peek().span,
            )
            return None
          }
          let rp = self.advance()
          let mut end_span = rp.span
          // Also accept trailing grouping: `sum(rate(...)) by (service)`
          if grouping is None {
            match self.parse_grouping_clause() {
              Some((g, gspan)) => {
                grouping = g
                end_span = gspan
              }
              None => ()
            }
          }
          return Some(
            VectorAgg(
              vop,
              k_param,
              grouping,
              inner,
              @ast.Span::merge(fn_tok.span, end_span),
            ),
          )
        }
        None => {
          self.add_error(
            "unknown LogQL function or unexpected identifier `\{name}` (expected a `{...}` stream selector or LogQL metric function)",
            tok.span,
          )
          None
        }
      }
    }
    _ => {
      self.add_error(
        "expected LogQL stream selector `{...}` or metric expression, found \{tok.kind.describe()}",
        tok.span,
      )
      None
    }
  }
}
