# moonlogql

[![CI](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml/badge.svg)](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
![Spec: Grafana Loki v3.7.11 LogQL](https://img.shields.io/badge/LogQL%20Spec-Loki%20v3.7.11-orange)
![Targets: wasm | wasm-gc | js | native](https://img.shields.io/badge/targets-wasm%20%7C%20wasm--gc%20%7C%20js%20%7C%20native-brightgreen)

A **pure MoonBit** implementation of the **Grafana Loki `v3.7` (`v3.7.11`) LogQL** parser, composable log pipeline extractor, and time-windowed log-to-metric query engine — with zero C FFI, zero external package dependencies, RE2-compatible regular expression translation, and Grafana Loki HTTP API v1 JSON ingestion/serialization.

> **中文简介**：`moonlogql` 是一个对标 **Grafana Loki `v3.7`（`v3.7.11`）官方 LogQL 语言规范** 的纯 MoonBit 日志查询与指标聚合引擎（零外部依赖、零 C FFI，支持 `wasm` / `wasm-gc` / `js` / `native` 四后端）。当前注册版 MVP（`v0.1.0`）已打通核心词法/语法解析、静态校验、11 种日志流水线阶段、10 种范围聚合、9 种向量聚合及 Loki HTTP API v1 JSON 编解码；最终结项版本将完整交付 Loki `v3.7.11` LogQL 全部标准查询语义（详见下方兼容矩阵）。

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

## Specification Alignment: Grafana Loki `v3.7.11` Compatibility Matrix

Target specification: **Grafana Loki `v3.7` (`v3.7.11`) LogQL Query Language Specification** (`https://grafana.com/docs/loki/latest/query/`).

`moonlogql` commits to **100% complete coverage of standard LogQL v3.7 query language and evaluation semantics** in its final delivery, while scoping out only distributed server/storage infrastructure (object storage, TSDB chunk persistence, Bloom filters, Ingester/Querier networking, gRPC).

| Spec Category | Implemented in Current MVP (`v0.1.0`) | Final Complete Delivery Scope (`Loki v3.7.11`) |
| --- | --- | --- |
| **Stream Selectors & Metadata** | `{k="v", k!="v", k=~"re", k!~"re"}` (full-anchored RE2) | + Loki v3 **Structured Metadata** ingestion & pipeline filtering |
| **Line Filters** | `\|=` (contains), `!=`, `\|~` (RE2), `!~` | + Loki v3 pattern line filters (`\|>`, `!>`), `ip("CIDR / IP / range")` (IPv4/IPv6), and `or` disjunctions |
| **Parsers** | `\| json` (auto-flatten + dot/index projection), `\| logfmt`, `\| pattern`, `\| regexp` | + `\| unpack` (`_entry` extraction), `\| logfmt --strict --keep-empty`, full quoted path expressions |
| **Label Filters & Hygiene** | `==`/`=`, `!=`, `=~`, `!~`, `<`, `<=`, `>`, `>=`, `and`/`or`/`,`/`()`, string/number/duration/bytes, `\| drop`, `\| keep`, `\| decolorize`, `__error__` | + `ip()` label filters, matcher-form `\| drop` / `\| keep` (e.g. `drop k=~"..."`), `__error_details__` |
| **Formatting & Template Engine (`line_format` / `label_format`)** | `{{.label}}`, `{{.__line__}}`, `upper`/`lower`/`trim`, label rename & template | **Complete Loki `v3.7` `template_functions` engine**: pipe chains `\|`, `if`/`else`/`else if`/`end`, boolean/comparison ops (`eq`/`ne`/`lt`/`le`/`gt`/`ge`/`and`/`or`/`not`/`contains`/`hasPrefix`/`hasSuffix`), `__timestamp__`, string/encoding/conversion (`toupper`/`tolower`/`trimSpace`/`trimPrefix`/`trimSuffix`/`replace`/`substr`/`trunc`/`printf`/`indent`/`repeat`/`alignLeft`/`alignRight`/`b64enc`/`b64dec`/`fromJson`/`regexReplaceAll`/`regexReplaceAllLiteral`/`default`/`int`/`float`/`bytes`/`duration`/`duration_seconds`), date/time (`date`/`unixEpoch`/`unixToTime`/`toDate`/`toDateInZone`/`now`) |
| **Range Aggregations & Unwrap** | `count_over_time`, `rate` (log), `bytes_over_time`, `bytes_rate`, `sum_over_time`, `avg_over_time`, `min_over_time`, `max_over_time`, `quantile_over_time`, `absent_over_time`, `offset`, `unwrap` (`duration`/`duration_seconds`/`bytes`) | + unwrapped `rate`, `rate_counter`, `first_over_time`, `last_over_time`, `stddev_over_time`, `stdvar_over_time`, `@ <timestamp>` modifier, and subqueries (`[range:step]`) |
| **Vector Aggregations & Functions** | `sum`, `avg`, `count`, `min`, `max`, `topk`, `bottomk`, `stdvar`, `stddev` with leading/trailing `by`/`without` | + `approx_topk`, `label_replace`, `vector`, `sort`, `sort_desc` |
| **Binary Ops & Vector Matching** | `+`, `-`, `*`, `/`, `%`, `^`, unary `-`, comparisons + `bool`, 1:1 matching & `{}` broadcast | + `on(...)` / `ignoring(...)`, `group_left(...)` / `group_right(...)`, and logical set ops `and` / `or` / `unless` |
| **Loki API v1 & Conformance** | `load_loki_json` (Push/Query streams), `to_loki_json` (`streams`/`vector`/`matrix`/`scalar`), 142 tests across 4 targets | + Structured Metadata JSON round-trip + differential conformance test suite validated against Grafana Loki `v3.7.11` |

---

## Ecosystem Positioning (`mooncakes.io`)

Audited against all **4,381 packages** in the `mooncakes.io` registry (as of December 10, 2026): no Grafana Loki LogQL parser or query engine exists in MoonBit. `moonlogql` complements adjacent packages without overlap:

| Existing Package | Primary Role | How `moonlogql` Differs / Complements |
| --- | --- | --- |
| `Santa968/moonpromql`, `zhou-wei97/promql` | Prometheus **PromQL** (metrics query language) | `moonlogql` fills the symmetric **Grafana Loki LogQL** half of the cloud-native observability stack. |
| `moonbitstack/moonlog` | Structured logging writer & Loki push sink (**write path**) | `moonlogql` implements the **query / read / analytics engine** consuming Loki-format streams (`load_loki_json`). |
| `Nazmi25689/loglens`, `qqq66668/groklite` | Single-host HTTP log analyzer (custom DSL) / Grok regex extractor | `moonlogql` implements standard **Grafana Loki v3.7 LogQL** grammar, multi-stream pipelines, `unwrap` metrics, and Loki API JSON output. |
| `haol-05/moonloom`, `bobzhang/jqlog`, `sqhyyy/moonlogfmt-lens` | Custom text-pipeline DSL / JSONL jq filter / logfmt schema linter | None implement standard LogQL syntax, composable pipelines, or sliding time-window metric aggregations (`rate`, `quantile_over_time`, `query_range`). |

---

## Architecture

```text
moonlogql/
├── ast/          # Spans, diagnostics, LogQuery & MetricExpr AST, LogQL formatters
├── re2/          # RE2 -> MoonBit @string.Regex translator ((?P<name>), \d/\w/\s, (?i), [...])
├── lexer/        # LogQL scanner (compound durations, SI/IEC byte sizes, raw backticks)
├── parser/       # Recursive-descent + operator-precedence parser for log & metric queries
├── eval/         # Static validator, pipeline extractors, instant/range query engine, Loki JSON I/O
├── cmd/main/     # 4-scenario runnable SRE incident debugging CLI demo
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

`moonlogql` is a **100% clean-room, original MoonBit implementation** built solely from Grafana Labs' publicly documented [Grafana Loki v3.7 LogQL specification](https://grafana.com/docs/loki/latest/query/). No source code was copied or ported from `grafana/loki` (AGPL-3.0). This repository is licensed under the **Apache License 2.0** ([LICENSE](LICENSE)).
