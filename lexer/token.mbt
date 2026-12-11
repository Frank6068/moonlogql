///|
/// Lexical token kinds for Grafana Loki LogQL.
#derive(Eq, Debug)
pub(all) enum TokenKind {
  // Literals & Identifiers
  Ident(String)
  Flag(String) // e.g. --strict, --keep-empty
  Str(String)
  RawStr(String)
  Number(Double, String)
  Duration(Int64, String) // e.g. 5m, 1h30m, 500ms
  ByteSize(Double, String) // e.g. 1KB, 10MB, 256B

  // Operators
  PipeEq // |=
  PipeTilde // |~
  PipeGt // |>
  BangEq // !=
  BangTilde // !~
  BangGt // !>
  EqTilde // =~
  EqEq // ==
  Eq // =
  Lt // <
  Lte // <=
  Gt // >
  Gte // >=
  Pipe // |
  Plus // +
  Minus // -
  Star // *
  Slash // /
  Percent // %
  Caret // ^
  At // @
  Colon // :

  // Delimiters
  LBrace // {
  RBrace // }
  LParen // (
  RParen // )
  LBracket // [
  RBracket // ]
  Comma // ,
  Eof
}

///|
/// Token with 1-based source span.
#derive(Eq, Debug)
pub(all) struct Token {
  kind : TokenKind
  span : @ast.Span
}

///|
/// Human-readable description of a token kind for parser error messages.
pub fn TokenKind::describe(self : TokenKind) -> String {
  match self {
    Ident(s) => "`\{s}`"
    Flag(s) => "`--\{s}`"
    Str(s) => "\"\{s}\""
    RawStr(s) => "`\{s}`"
    Number(_, raw) => "number `\{raw}`"
    Duration(_, raw) => "duration `\{raw}`"
    ByteSize(_, raw) => "byte size `\{raw}`"
    PipeEq => "`|=`"
    PipeTilde => "`|~`"
    PipeGt => "`|>`"
    BangEq => "`!=`"
    BangTilde => "`!~`"
    BangGt => "`!>`"
    EqTilde => "`=~`"
    EqEq => "`==`"
    Eq => "`=`"
    Lt => "`<`"
    Lte => "`<=`"
    Gt => "`>`"
    Gte => "`>=`"
    Pipe => "`|`"
    Plus => "`+`"
    Minus => "`-`"
    Star => "`*`"
    Slash => "`/`"
    Percent => "`%`"
    Caret => "`^`"
    At => "`@`"
    Colon => "`:`"
    LBrace => "`{`"
    RBrace => "`}`"
    LParen => "`(`"
    RParen => "`)`"
    LBracket => "`[`"
    RBracket => "`]`"
    Comma => "`,`"
    Eof => "end of input"
  }
}
