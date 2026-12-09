# moonlogql

[![CI](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml/badge.svg)](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
![Targets: wasm | wasm-gc | js | native](https://img.shields.io/badge/targets-wasm%20%7C%20wasm--gc%20%7C%20js%20%7C%20native-brightgreen)

A **pure MoonBit** implementation of the **Grafana Loki LogQL** parser, composable log pipeline extractor, and time-windowed log-to-metric query engine — with zero C FFI, zero external package dependencies, RE2-compatible regular expression translation, and Grafana Loki HTTP API v1 JSON ingestion/serialization.

> **中文简介**：`moonlogql` 是一个纯 MoonBit 实现的 **Grafana Loki LogQL** 日志查询与指标聚合引擎（零外部依赖、零 C FFI，支持 `wasm` / `wasm-gc` / `js` / `native` 四后端）。它完整实现了 LogQL 词法/语法解析、静态校验、多阶段日志流水线（`json` / `logfmt` / `pattern` / `regexp` / `decolorize` / `line_format` / `label_format` / `drop` / `keep` / `unwrap`）、时间窗口日志转指标聚合（`rate` / `count_over_time` / `quantile_over_time` 等）以及 Grafana Loki HTTP API v1 JSON 导入导出。

---

## Runnable End-to-End MVP (`cmd/main`)

Run the included 4-scenario production SRE incident debugging demo right out of the box:

```bash
moon run cmd/main
```

Verified output across `wasm`, `wasm-gc`, `js`, and `native`:

```text
======================================================================
  moonlogql v0.1.0 — Pure MoonBit Grafana Loki LogQL Engine
  Loaded 4 streams / 14 log entries
======================================================================

[Case 1] Log Pipeline: JSON Extraction + Numeric Filter + Line Format
  Query : {env="prod", service="checkout"} |= "payment" | json | status >= 500 | line_format "[{{.status}}] {{.method}} {{.path}} ({{.latency_ms}}ms): {{.msg}}"
  Result:
    {cluster="us-east", env="prod", latency_ms="1200", level="error", method="POST", msg="payment ledger write failed", path="/api/payment", service="checkout", status="500"}
      [1796817860000000000] [500] POST /api/payment (1200ms): payment ledger write failed
    {cluster="us-east", env="prod", latency_ms="310", level="error", method="POST", msg="upstream gateway timeout", path="/api/payment", service="checkout", status="502"}
      [1796817645000000000] [502] POST /api/payment (310ms): upstream gateway timeout
    {cluster="us-east", env="prod", latency_ms="840", level="error", method="POST", msg="payment provider unavailable", path="/api/payment", service="checkout", status="503"}
      [1796817750000000000] [503] POST /api/payment (840ms): payment provider unavailable

[Case 2] Log-to-Metric: 5m Error Rate (logs/sec) Grouped by Service
  Query : sum by (service) (rate({env="prod", service=~"checkout|auth"} |~ "50[0-9]" [5m]))
  Result:
    {service="auth"} => 0.0033333333333333335
    {service="checkout"} => 0.01

[Case 3] Unwrapped Metric Aggregation: P95 Checkout Latency & Avg Auth Duration
  Query : quantile_over_time(0.95, {env="prod", service="checkout"} | json latency_ms | unwrap latency_ms [5m])
  Result:
    {cluster="us-east", env="prod", service="checkout"} => 1110
  Query : avg_over_time({env="prod", service="auth"} | logfmt latency | unwrap duration_seconds(latency) [5m])
  Result:
    {cluster="us-east", env="prod", service="auth"} => 0.09333333333333334

[Case 4] Nginx `| pattern` Error Ratio (%) + Loki HTTP API v1 JSON + Decolorize + Diagnostics
  Query : sum(count_over_time({env="prod", service="nginx"} | pattern "<ip> - <_> [<_>] \"<method> <path> <_>\" <status> <bytes>" | status >= 500 [5m])) / sum(count_over_time({env="prod", service="nginx"} [5m])) * 100
  Result:
    {} => 50
  Loki API JSON:
    {"status":"success","data":{"resultType":"vector","result":[{"metric":{},"value":[1796817900,"50"]}]}}
  Query : {env="prod", service="worker"} | decolorize | logfmt | retries >= 3
  Result:
    {ERROR="true", env="prod", job="retry-42", retries="3", service="worker"}
      [1796817800000000000] ERROR job=retry-42 retries=3
  Query : quantile_over_time(1.5, {env="prod"} [5m])
  Diagnostics:
    [validator] 1:1: `quantile_over_time` requires an `| unwrap <label>` stage
    [validator] 1:1: `quantile_over_time` quantile must be between 0 and 1
```

---

## Library Usage

```moonbit nocheck
let engine = @moonlogql.new_engine()

// Ingest logs via API or directly from Grafana Loki Push/Query JSON
let t0 : Int64 = 1_700_000_000_000_000_000L
let sec : Int64 = 1_000_000_000L
engine.add_stream({ "env": "prod", "service": "orders" }, [
  { ts_ns: t0 + 10L * sec, line: "{\"status\":200,\"latency_ms\":25}" },
  { ts_ns: t0 + 30L * sec, line: "{\"status\":503,\"latency_ms\":840}" },
])

// 1. Validate a query statically (syntax, RE2 regexes, unwrap rules, quantiles)
let errs = @moonlogql.validate("avg_over_time({env=\"prod\"} | json latency_ms | unwrap latency_ms [5m])")
assert_true(errs.is_empty())

// 2. Run an instant LogQL log pipeline or metric query
let out = engine.query(
  "quantile_over_time(0.95, {env=\"prod\", service=\"orders\"} | json latency_ms | unwrap latency_ms [5m])",
  at_ns=t0 + 60L * sec,
)
match out.result {
  Some(res) => println(res.to_loki_json())
  None => for d in out.diagnostics { println(d.format()) }
}

// 3. Run a stepped range query returning a time-series Matrix
let matrix_out = engine.query_range(
  "sum by (service) (rate({env=\"prod\"} |= \"503\" [1m]))",
  t0 + 60L * sec,
  t0 + 180L * sec,
  60L * sec,
)
```

---

## Supported LogQL Feature Surface

| Category | Supported Syntax & Semantics |
| --- | --- |
| **Stream Selectors** | `{k="v", k!="v", k=~"re", k!~"re"}` (full-anchored RE2 matching) |
| **Line Filters** | `\|=` (contains), `!=` (not contains), `\|~` (RE2 regex), `!~` (negated RE2 regex) |
| **Parsers** | `\| json` (auto-flatten + path/index projection `a="x.y[0]"`), `\| logfmt` (quoted escapes + bare flags + projection), `\| pattern "<ip> - <_> ..."` (Loki non-greedy pattern parser), `\| regexp "(?P<name>...)"` (RE2 named captures) |
| **Label Filters** | `==`/`=`, `!=`, `=~`, `!~`, `<`, `<=`, `>`, `>=` with `and`, `or`, `,`, `(...)` over strings, numbers, durations (`250ms`, `1h30m`), and byte sizes (`10KiB`, `2.5MB`) |
| **Formatting & Hygiene** | `\| line_format` (`{{.label}}`, `{{.__line__}}`, `\| upper`/`lower`/`trim`), `\| label_format` (rename & template), `\| drop`, `\| keep`, `\| decolorize` (ANSI CSI stripping), `__error__` propagation (`JSONParserErr`, `LogfmtParserErr`, `unwrap_err`) |
| **Unwrap Conversions** | `\| unwrap field`, `\| unwrap duration(field)`, `\| unwrap duration_seconds(field)`, `\| unwrap bytes(field)` |
| **Range Aggregations** | `count_over_time`, `rate`, `bytes_over_time`, `bytes_rate`, `sum_over_time`, `avg_over_time`, `min_over_time`, `max_over_time`, `quantile_over_time`, `absent_over_time`, plus `offset <duration>` |
| **Vector Aggregations** | `sum`, `avg`, `count`, `min`, `max`, `topk`, `bottomk`, `stdvar`, `stddev` with leading or trailing `by (...)` / `without (...)` |
| **Metric Expressions** | `+`, `-`, `*`, `/`, `%`, `^`, unary `-`, comparisons (`==`, `!=`, `<`, `<=`, `>`, `>=`) with `bool` modifier, scalar/vector matching, and singleton `{}` broadcast for error-ratio queries |
| **Loki API v1 Interop** | `Engine::load_loki_json` (Push API & Query API streams) and `QueryResult::to_loki_json` (`streams`, `vector`, `matrix`, `scalar`) |

---

## Ecosystem Positioning (mooncakes.io)

Before starting `moonlogql`, we audited the `mooncakes.io` registry (4,375 packages as of December 2026) to verify that no Grafana Loki LogQL parser or query engine exists in MoonBit. `moonlogql` complements adjacent observability and log utilities without overlapping them:

| Existing Package | Primary Role | How `moonlogql` Differs / Complements |
| --- | --- | --- |
| `Santa968/moonpromql`, `zhou-wei97/promql` | Prometheus **PromQL** (time-series metrics query language) | `moonlogql` fills the symmetric **Grafana Loki LogQL** half of the Grafana observability stack (log streams + pipeline extraction + log-to-metric conversion). |
| `moonbitstack/moonlog` | Structured logging writer & Loki push sink (**write path**) | `moonlogql` implements the **query / read / analytics engine** consuming Loki-format streams (`load_loki_json`) and evaluating LogQL queries. |
| `Nazmi25689/loglens` | Single-host HTTP access log analyzer with a custom DSL | `moonlogql` implements standard **Grafana Loki LogQL** grammar, arbitrary multi-stream label matching, composable pipelines, `unwrap` metrics, and Loki API JSON output. |
| `haol-05/moonloom`, `bobzhang/jqlog`, `sqhyyy/moonlogfmt-lens` | Custom text-pipeline DSL / JSONL jq filter / logfmt schema linter | None implement standard LogQL syntax, `\| pattern` / `\| regexp` / `\| unwrap` pipelines, or sliding time-window metric aggregations (`rate`, `quantile_over_time`, `query_range`). |

---

## Architecture

```text
moonlogql/
├── ast/         # Spans, diagnostics, LogQuery & MetricExpr AST, LogQL formatters
├── re2/         # RE2 -> MoonBit @string.Regex translator ((?P<name>), \d/\w/\s, (?i), [...])
├── lexer/       # Full LogQL scanner (compound durations, SI/IEC byte sizes, raw backticks)
├── parser/      # Recursive-descent + operator-precedence parser for log & metric queries
├── eval/        # Static validator, pipeline extractors, instant/range query engine, Loki JSON I/O
├── cmd/main/    # 4-scenario runnable SRE incident debugging CLI demo
└── moonlogql.mbt # Root public facade (parse, validate, new_engine, re-exported types)
```

---

## Verification & Multi-Target Testing

```bash
# Static check with warnings denied
moon check --deny-warn

# Format check
moon fmt && git diff --exit-code

# Run all 142 unit & end-to-end tests across wasm, wasm-gc, js, and native (debug & release)
moon test --target all
moon test --target all --release

# Run the end-to-end SRE demo across targets
moon run cmd/main --target wasm
moon run cmd/main --target wasm-gc
moon run cmd/main --target js
moon run cmd/main --target native
```

---

## Clean-Room Specification & License

`moonlogql` is a **100% clean-room, original MoonBit implementation** built solely from Grafana Labs' publicly documented [LogQL language specification](https://grafana.com/docs/loki/latest/query/). No source code was copied or ported from `grafana/loki` (AGPL-3.0). This repository is licensed under the **Apache License 2.0** ([LICENSE](LICENSE)).
