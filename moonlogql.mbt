///|
pub using @ast {
  type Span,
  type Diagnostic,
  type Query,
  type LogQuery,
  type MetricExpr,
}

///|
pub using @parser {type ParseResult}

///|
pub using @eval {
  type Engine,
  type PreparedQuery,
  type LogEntry,
  type LogStream,
  type StreamResult,
  type MetricSample,
  type MatrixSeries,
  type QueryResult,
  type EvalOutput,
}

///|
/// Return the semantic version of `Frank6068/moonlogql`.
pub fn version() -> String {
  "0.2.0"
}

///|
/// Create a new empty LogQL query engine.
pub fn new_engine() -> Engine {
  Engine::new()
}

///|
/// Parse a LogQL query string into a typed AST plus any lexical/syntax diagnostics.
pub fn parse(source : String) -> ParseResult {
  @parser.parse(source)
}

///|
/// Parse and statically validate a LogQL query (checks syntax, RE2 regexes,
/// range durations, quantile bounds, and `| unwrap` rules) without executing it.
pub fn validate(source : String) -> Array[Diagnostic] {
  let pr = @parser.parse(source)
  if !pr.is_ok() {
    return pr.diagnostics
  }
  @eval.validate_query(pr.query.unwrap())
}

///|
/// Parse, statically validate, and pre-compile a LogQL query into a reusable `PreparedQuery`.
/// Regexes, IP CIDR matchers, patterns, and Loki Go-templates are compiled once and reused across executions.
pub fn prepare(source : String) -> Result[PreparedQuery, Array[Diagnostic]] {
  @eval.prepare_query(source)
}

///|
/// Format a canonical sorted label pair list as `{app="api", env="prod"}`.
pub fn format_labels(pairs : Array[(String, String)]) -> String {
  @eval.format_label_set(pairs)
}
