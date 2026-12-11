///|
/// Result of tokenizing a LogQL query string.
#derive(Eq, Debug)
pub(all) struct LexResult {
  tokens : Array[Token]
  diagnostics : Array[@ast.Diagnostic]
}

///|
priv struct Scanner {
  chars : Array[Char]
  mut pos : Int32
  mut line : Int32
  mut col : Int32
  diagnostics : Array[@ast.Diagnostic]
}

///|
fn Scanner::new(src : String) -> Scanner {
  let chars : Array[Char] = []
  for ch in src {
    chars.push(ch)
  }
  { chars, pos: 0, line: 1, col: 1, diagnostics: [], }
}

///|
fn Scanner::is_eof(self : Scanner) -> Bool {
  self.pos >= self.chars.length()
}

///|
fn Scanner::peek(self : Scanner) -> Char? {
  if self.pos < self.chars.length() {
    Some(self.chars[self.pos])
  } else {
    None
  }
}

///|
fn Scanner::peek_next(self : Scanner) -> Char? {
  if self.pos + 1 < self.chars.length() {
    Some(self.chars[self.pos + 1])
  } else {
    None
  }
}

///|
fn Scanner::advance(self : Scanner) -> Char? {
  if self.pos >= self.chars.length() {
    return None
  }
  let ch = self.chars[self.pos]
  self.pos = self.pos + 1
  if ch == '\n' {
    self.line = self.line + 1
    self.col = 1
  } else {
    self.col = self.col + 1
  }
  Some(ch)
}

///|
fn Scanner::add_error(
  self : Scanner,
  message : String,
  sl : Int32,
  sc : Int32,
  el : Int32,
  ec : Int32,
) -> Unit {
  self.diagnostics.push({
    phase: "lexer",
    message,
    span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
  })
}

///|
fn is_ident_start(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_'
}

///|
fn is_ident_continue(ch : Char) -> Bool {
  is_ident_start(ch) || (ch >= '0' && ch <= '9')
}

///|
fn is_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
/// Parse a LogQL duration string (supports compound units like `1h30m`, `5m`, `500ms`, `2d`, `1w`).
pub fn parse_duration_ns(raw : String) -> Int64? {
  let chars : Array[Char] = []
  for ch in raw {
    chars.push(ch)
  }
  let n = chars.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  let mut total_ns : Int64 = 0L
  while i < n {
    let num_start = i
    let mut has_dot = false
    while i < n && (is_digit(chars[i]) || (chars[i] == '.' && !has_dot)) {
      if chars[i] == '.' {
        has_dot = true
      }
      i = i + 1
    }
    if i == num_start {
      return None
    }
    let num_buf = StringBuilder()
    for j = num_start; j < i; j = j + 1 {
      num_buf.write_char(chars[j])
    }
    let val = @string.parse_double(num_buf.to_string()) catch {
      _ => return None
    }
    let unit_start = i
    while i < n && is_alpha(chars[i]) {
      i = i + 1
    }
    if i == unit_start {
      return None
    }
    let unit_buf = StringBuilder()
    for j = unit_start; j < i; j = j + 1 {
      unit_buf.write_char(chars[j])
    }
    let mult : Double = match unit_buf.to_string() {
      "ns" => 1.0
      "us" => 1_000.0
      "ms" => 1_000_000.0
      "s" => 1_000_000_000.0
      "m" => 60_000_000_000.0
      "h" => 3_600_000_000_000.0
      "d" => 86_400_000_000_000.0
      "w" => 604_800_000_000_000.0
      "y" => 31_536_000_000_000_000.0
      _ => return None
    }
    total_ns = total_ns + (val * mult).to_int64()
  }
  Some(total_ns)
}

///|
/// Parse a LogQL byte-size literal (e.g. `512B`, `10KB`, `10KiB`, `2.5MB`, `1GiB`).
pub fn parse_byte_size(raw : String) -> Double? {
  let chars : Array[Char] = []
  for ch in raw {
    chars.push(ch)
  }
  let n = chars.length()
  let mut i = 0
  let mut has_dot = false
  while i < n && (is_digit(chars[i]) || (chars[i] == '.' && !has_dot)) {
    if chars[i] == '.' {
      has_dot = true
    }
    i = i + 1
  }
  if i == 0 || i == n {
    return None
  }
  let num_buf = StringBuilder()
  for j = 0; j < i; j = j + 1 {
    num_buf.write_char(chars[j])
  }
  let val = @string.parse_double(num_buf.to_string()) catch { _ => return None }
  let unit_buf = StringBuilder()
  for j = i; j < n; j = j + 1 {
    unit_buf.write_char(chars[j])
  }
  let mult : Double = match unit_buf.to_string().to_lower() {
    "b" => 1.0
    "kb" => 1_000.0
    "kib" => 1_024.0
    "mb" => 1_000_000.0
    "mib" => 1_048_576.0
    "gb" => 1_000_000_000.0
    "gib" => 1_073_741_824.0
    "tb" => 1_000_000_000_000.0
    "tib" => 1_099_511_627_776.0
    _ => return None
  }
  Some(val * mult)
}

///|
fn Scanner::skip_ws_and_comments(self : Scanner) -> Unit {
  while !self.is_eof() {
    match self.peek() {
      Some(' ') | Some('\t') | Some('\r') | Some('\n') => {
        let _ = self.advance()
      }
      Some('#') =>
        while !self.is_eof() {
          match self.peek() {
            Some('\n') => break
            _ => {
              let _ = self.advance()
            }
          }
        }
      _ => break
    }
  }
}

///|
fn Scanner::scan_ident(self : Scanner) -> Token {
  let sl = self.line
  let sc = self.col
  let mut el = sl
  let mut ec = sc
  let buf = StringBuilder()
  while !self.is_eof() {
    match self.peek() {
      Some(ch) if is_ident_continue(ch) => {
        el = self.line
        ec = self.col
        let _ = self.advance()
        buf.write_char(ch)
      }
      _ => break
    }
  }
  {
    kind: Ident(buf.to_string()),
    span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
  }
}

///|
fn Scanner::scan_number_or_unit(self : Scanner) -> Token {
  let sl = self.line
  let sc = self.col
  let mut el = sl
  let mut ec = sc
  let buf = StringBuilder()

  while !self.is_eof() {
    match self.peek() {
      Some(ch) if is_digit(ch) => {
        el = self.line
        ec = self.col
        let _ = self.advance()
        buf.write_char(ch)
      }
      _ => break
    }
  }
  match self.peek() {
    Some('.') =>
      match self.peek_next() {
        Some(d) if is_digit(d) => {
          el = self.line
          ec = self.col
          let _ = self.advance()
          buf.write_char('.')
          while !self.is_eof() {
            match self.peek() {
              Some(ch) if is_digit(ch) => {
                el = self.line
                ec = self.col
                let _ = self.advance()
                buf.write_char(ch)
              }
              _ => break
            }
          }
        }
        _ => ()
      }
    _ => ()
  }

  // Check if followed by duration/byte-size suffix (or scientific exponent like `1e5`)
  match self.peek() {
    Some(ch) if is_alpha(ch) => {
      // Scientific notation check: `e` / `E` followed by `+`, `-`, or digit
      if (ch == 'e' || ch == 'E') &&
        (match self.peek_next() {
          Some('+') | Some('-') => true
          Some(d) if is_digit(d) => true
          _ => false
        }) {
        el = self.line
        ec = self.col
        buf.write_char(self.advance().unwrap())
        match self.peek() {
          Some('+') | Some('-') => {
            el = self.line
            ec = self.col
            buf.write_char(self.advance().unwrap())
          }
          _ => ()
        }
        while !self.is_eof() {
          match self.peek() {
            Some(d) if is_digit(d) => {
              el = self.line
              ec = self.col
              buf.write_char(self.advance().unwrap())
            }
            _ => break
          }
        }
        let raw = buf.to_string()
        let num = @string.parse_double(raw) catch {
          _ => {
            self.add_error("invalid scientific number `\{raw}`", sl, sc, el, ec)
            0.0
          }
        }
        return {
          kind: Number(num, raw),
          span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
        }
      }

      // Consume alphanumeric compound unit suffix (e.g. `1h30m`, `500ms`, `10MB`)
      while !self.is_eof() {
        match self.peek() {
          Some(c) if is_alpha(c) || is_digit(c) => {
            el = self.line
            ec = self.col
            buf.write_char(self.advance().unwrap())
          }
          _ => break
        }
      }
      let raw = buf.to_string()
      match parse_duration_ns(raw) {
        Some(ns) =>
          return {
            kind: Duration(ns, raw),
            span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
          }
        None => ()
      }
      match parse_byte_size(raw) {
        Some(bytes) =>
          return {
            kind: ByteSize(bytes, raw),
            span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
          }
        None => ()
      }
      self.add_error(
        "invalid duration or byte-size literal `\{raw}`",
        sl,
        sc,
        el,
        ec,
      )
      return {
        kind: Number(0.0, raw),
        span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
      }
    }
    _ => ()
  }

  let raw = buf.to_string()
  let num = @string.parse_double(raw) catch {
    _ => {
      self.add_error("invalid number literal `\{raw}`", sl, sc, el, ec)
      0.0
    }
  }
  {
    kind: Number(num, raw),
    span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
  }
}

///|
fn Scanner::scan_string(self : Scanner) -> Token {
  let sl = self.line
  let sc = self.col
  let _ = self.advance() // `"`
  let mut el = sl
  let mut ec = sc
  let mut closed = false
  let buf = StringBuilder()

  while !self.is_eof() {
    match self.peek() {
      Some('"') => {
        el = self.line
        ec = self.col
        let _ = self.advance()
        closed = true
        break
      }
      Some('\n') => break
      Some('\\') => {
        let esc_l = self.line
        let esc_c = self.col
        let _ = self.advance()
        match self.peek() {
          Some('"') => {
            let _ = self.advance()
            buf.write_char('"')
          }
          Some('\\') => {
            let _ = self.advance()
            buf.write_char('\\')
          }
          Some('n') => {
            let _ = self.advance()
            buf.write_char('\n')
          }
          Some('r') => {
            let _ = self.advance()
            buf.write_char('\r')
          }
          Some('t') => {
            let _ = self.advance()
            buf.write_char('\t')
          }
          Some(other) => {
            // Preserve regex escapes like `\d`, `\w`, `\.` inside quoted LogQL regexes!
            let _ = self.advance()
            buf.write_char('\\')
            buf.write_char(other)
          }
          None => {
            self.add_error(
              "unterminated escape",
              esc_l,
              esc_c,
              self.line,
              self.col,
            )
            break
          }
        }
      }
      Some(ch) => {
        el = self.line
        ec = self.col
        let _ = self.advance()
        buf.write_char(ch)
      }
      None => break
    }
  }
  if !closed {
    self.add_error("unterminated string literal", sl, sc, self.line, self.col)
  }
  {
    kind: Str(buf.to_string()),
    span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
  }
}

///|
fn Scanner::scan_raw_string(self : Scanner) -> Token {
  let sl = self.line
  let sc = self.col
  let _ = self.advance() // `` ` ``
  let mut el = sl
  let mut ec = sc
  let mut closed = false
  let buf = StringBuilder()

  while !self.is_eof() {
    match self.peek() {
      Some('`') => {
        el = self.line
        ec = self.col
        let _ = self.advance()
        closed = true
        break
      }
      Some(ch) => {
        el = self.line
        ec = self.col
        let _ = self.advance()
        buf.write_char(ch)
      }
      None => break
    }
  }
  if !closed {
    self.add_error(
      "unterminated raw string literal",
      sl,
      sc,
      self.line,
      self.col,
    )
  }
  {
    kind: RawStr(buf.to_string()),
    span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
  }
}

///|
/// Tokenize a LogQL query into tokens ending with `Eof` plus any lexical diagnostics.
pub fn tokenize(source : String) -> LexResult {
  let s = Scanner::new(source)
  let tokens : Array[Token] = []

  while true {
    s.skip_ws_and_comments()
    if s.is_eof() {
      tokens.push({
        kind: Eof,
        span: {
          start_line: s.line,
          start_col: s.col,
          end_line: s.line,
          end_col: s.col,
        },
      })
      break
    }

    let sl = s.line
    let sc = s.col
    match s.peek() {
      Some(ch) if is_ident_start(ch) => tokens.push(s.scan_ident())
      Some(ch) if is_digit(ch) => tokens.push(s.scan_number_or_unit())
      Some('"') => tokens.push(s.scan_string())
      Some('`') => tokens.push(s.scan_raw_string())
      Some('|') => {
        let _ = s.advance()
        match s.peek() {
          Some('=') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: PipeEq,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          Some('~') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: PipeTilde,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          Some('>') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: PipeGt,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          _ =>
            tokens.push({
              kind: Pipe,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: sc,
              },
            })
        }
      }
      Some('!') => {
        let _ = s.advance()
        match s.peek() {
          Some('=') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: BangEq,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          Some('~') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: BangTilde,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          Some('>') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: BangGt,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          _ =>
            s.add_error(
              "unexpected `!` (expected `!=`, `!~`, or `!>`)", sl, sc, sl, sc,
            )
        }
      }
      Some('=') => {
        let _ = s.advance()
        match s.peek() {
          Some('=') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: EqEq,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          Some('~') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: EqTilde,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          _ =>
            tokens.push({
              kind: Eq,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: sc,
              },
            })
        }
      }
      Some('<') => {
        let _ = s.advance()
        match s.peek() {
          Some('=') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: Lte,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          _ =>
            tokens.push({
              kind: Lt,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: sc,
              },
            })
        }
      }
      Some('>') => {
        let _ = s.advance()
        match s.peek() {
          Some('=') => {
            let ec = s.col
            let _ = s.advance()
            tokens.push({
              kind: Gte,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: ec,
              },
            })
          }
          _ =>
            tokens.push({
              kind: Gt,
              span: {
                start_line: sl,
                start_col: sc,
                end_line: sl,
                end_col: sc,
              },
            })
        }
      }
      Some('+') => {
        let _ = s.advance()
        tokens.push({
          kind: Plus,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('-') => {
        let is_flag = s.pos + 2 < s.chars.length() &&
          s.chars[s.pos + 1] == '-' &&
          is_alpha(s.chars[s.pos + 2])
        if is_flag {
          let _ = s.advance()
          let _ = s.advance()
          let mut el = sl
          let mut ec = sc + 1
          let fbuf = StringBuilder()
          while !s.is_eof() {
            match s.peek() {
              Some(c) if is_ident_continue(c) || c == '-' => {
                el = s.line
                ec = s.col
                let _ = s.advance()
                fbuf.write_char(c)
              }
              _ => break
            }
          }
          tokens.push({
            kind: Flag(fbuf.to_string()),
            span: { start_line: sl, start_col: sc, end_line: el, end_col: ec, },
          })
        } else {
          let _ = s.advance()
          tokens.push({
            kind: Minus,
            span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
          })
        }
      }
      Some('*') => {
        let _ = s.advance()
        tokens.push({
          kind: Star,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('/') => {
        let _ = s.advance()
        tokens.push({
          kind: Slash,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('%') => {
        let _ = s.advance()
        tokens.push({
          kind: Percent,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('^') => {
        let _ = s.advance()
        tokens.push({
          kind: Caret,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('{') => {
        let _ = s.advance()
        tokens.push({
          kind: LBrace,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('}') => {
        let _ = s.advance()
        tokens.push({
          kind: RBrace,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('(') => {
        let _ = s.advance()
        tokens.push({
          kind: LParen,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some(')') => {
        let _ = s.advance()
        tokens.push({
          kind: RParen,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('[') => {
        let _ = s.advance()
        tokens.push({
          kind: LBracket,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some(']') => {
        let _ = s.advance()
        tokens.push({
          kind: RBracket,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some(',') => {
        let _ = s.advance()
        tokens.push({
          kind: Comma,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some(':') => {
        let _ = s.advance()
        tokens.push({
          kind: Colon,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some('@') => {
        let _ = s.advance()
        tokens.push({
          kind: At,
          span: { start_line: sl, start_col: sc, end_line: sl, end_col: sc, },
        })
      }
      Some(other) => {
        let _ = s.advance()
        s.add_error("unexpected character `\{other}`", sl, sc, sl, sc)
      }
      None => break
    }
  }
  { tokens, diagnostics: s.diagnostics, }
}
