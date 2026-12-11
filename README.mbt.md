# moonlogql

[![CI](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml/badge.svg)](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
![Spec: Grafana Loki v3.7.11 LogQL](https://img.shields.io/badge/LogQL%20Spec-Loki%20v3.7.11-orange)
![Tests: 305 passing (4 targets)](https://img.shields.io/badge/tests-305%20passing%20(4%20targets)-brightgreen)
![Targets: wasm | wasm-gc | js | native](https://img.shields.io/badge/targets-wasm%20%7C%20wasm--gc%20%7C%20js%20%7C%20native-blue)

A **pure MoonBit** implementation of the **Grafana Loki `v3.7` (`v3.7.11`) LogQL** parser, static validator, composable log pipeline extractor, full Go-template formatting engine, IPv4/IPv6 CIDR matcher, and time-windowed log-to-metric query engine — with zero C FFI, zero external package dependencies, RE2-compatible regular expression translation, and Grafana Loki HTTP API v1 JSON ingestion/serialization.

> **中文简介**：`moonlogql` 是一个对标 **Grafana Loki `v3.7`（`v3.7.11`）官方 LogQL 语言规范** 的纯 MoonBit 日志查询与指标聚合引擎（零外部依赖、零 C FFI，支持 `wasm` / `wasm-gc` / `js` / `native` 四后端）。已完整实现 Loki `v3.7.11` LogQL 全部标准查询语言语义：流选择器与结构化元数据、行过滤（含 `|>`/`!>`、`ip()`、`or`）、全部 5 类解析器（`json`/`logfmt --strict --keep-empty`/`pattern`/`regexp`/`unpack`）、匹配器版 `drop`/`keep`、完整 55+ 模板函数引擎（`if`/`else`/`with`/管道/Base64/JSON/`printf`/UTC 日期）、全部 15 种范围/解包聚合（含 `rate_counter`/`first_over_time`/`last_over_time`/`stddev_over_time`/`@`/子查询 `[range:step]`）、10 种向量聚合、向量标签匹配（`on`/`ignoring`/`group_left`/`group_right`）、集合运算（`and`/`or`/`unless`）、内建函数（`label_replace`/`vector`/`sort`/`sort_desc`）以及 Loki HTTP API v1 JSON 编解码，**305 个单元与规范一致性测试四端全绿**。

---

## Runnable End-to-End Demo (`cmd/main`)

Run the included 5-scenario production SRE incident debugging & Loki `v3.7.11` showcase right out of the box:

```bash
moon run cmd/main
```

Verified output across `wasm`, `wasm-gc`, `js`, and `native`:

```text
======================================================================
  moonlogql v0.1.0 — Pure MoonBit Grafana Loki v3.7.11 LogQL Engine
  Loaded 5 streams / 15 log entries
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

[Case 5] Loki v3.7.11: Structured Metadata + `unpack` + `ip()` + Template `if`/`date` + Subquery + `label_replace`
  Query : {env="prod", service="edge-pack"} | trace_id == "tr-88a1" | unpack | pattern `<ip> - <user> "<method> <path> <_>" <status> <bytes>` | ip == ip("10.0.1.0/24") | line_format `{{ __timestamp__ | date "2006-01-02 15:04:05" }} [{{ if ge (int .status) 500 }}CRIT{{ else }}OK{{ end }}] {{ .tenant | upper }} {{ .pod }} {{ .method }} {{ .path }}`
  Result:
    {bytes="1842", env="prod", ip="10.0.1.9", method="POST", path="/api/payment", pod="edge-01", service="edge-pack", status="503", tenant="acme", trace_id="tr-88a1", user="bob"}
      [1796817850000000000] 2026-12-09 12:04:10 [CRIT] ACME edge-01 POST /api/payment
  Query : label_replace(max_over_time(count_over_time({env="prod", service="checkout"} |= "error" [1m])[5m:1m]), "tier", "$1-critical", "service", "(.*)")
  Result:
    {cluster="us-east", env="prod", service="checkout", tier="checkout-critical"} => 1
```

---

## Library Usage

```moonbit nocheck
let engine = @moonlogql.new_engine()

// Ingest logs via API (with optional Loki v3 Structured Metadata) or Loki Push/Query JSON
let t0 : Int64 = 1_700_000_000_000_000_000L
let sec : Int64 = 1_000_000_000L
engine.add_entry_with_metadata(
  { "env": "prod", "service": "orders" },
  t0 + 10L * sec,
  "{\"status\":503,\"latency_ms\":840,\"ip\":\"10.0.1.5\"}",
  { "trace_id": "tr-001", "tenant": "acme" },
)

// 1. Validate any LogQL v3.7.11 query statically (syntax, RE2 regexes, ip(), unwrap, subqueries)
let errs = @moonlogql.validate(
  "max_over_time(rate({env=\"prod\"} |= ip(\"10.0.1.0/24\") [1m])[5m:1m])",
)
assert_true(errs.is_empty())

// 2. Run an instant LogQL pipeline or metric query
let out = engine.query(
  "{env=\"prod\"} | trace_id == \"tr-001\" | json | line_format `{{ __timestamp__ | date \"2006-01-02\" }} [{{ .tenant | upper }}] {{ printf \"%d (%dms)\" (int .status) (int .latency_ms) }}`",
  at_ns=t0 + 60L * sec,
)
match out.result {
  Some(res) => println(res.to_loki_json())
  None => for d in out.diagnostics { println(d.format()) }
}

// 3. Run a stepped range query returning a time-series Matrix
let matrix_out = engine.query_range(
  "sum by (service) (rate({env=\"prod\"} |= \"503\" [1m])) or vector(0)",
  t0 + 60L * sec,
  t0 + 180L * sec,
  60L * sec,
)
```

---

## Grafana Loki `v3.7.11` LogQL Compatibility Matrix

Target specification: **Grafana Loki `v3.7` (`v3.7.11`) LogQL Query Language & Template Functions Specification** (`https://grafana.com/docs/loki/latest/query/`, `https://github.com/grafana/loki/releases/tag/v3.7.11`).

**Architectural boundary (non-goals)**: Only distributed Loki server/cluster infrastructure (object storage, TSDB chunk persistence, Bloom filter index storage, Ingester/Querier networking, gRPC) is outside scope. All standard pure LogQL `v3.7.11` query language and evaluation semantics are implemented and tested:

| Spec Category | Status | Implemented Syntax & Semantics (`Loki v3.7.11`) |
| --- | :---: | --- |
| **Stream Selectors & Structured Metadata** | ✅ | `{k="v", !=, =~, !~}` (full-anchored RE2), Loki v3 **Structured Metadata** (`add_entry_with_metadata` & 3-tuple Loki Push/Query JSON) |
| **Line Filters** | ✅ | `\|=`, `!=`, `\|~`, `!~`, Loki v3 pattern line filters (`\|>`, `!>`), `ip("IP / CIDR / range")` (IPv4 & IPv6), and `or` disjunctions |
| **Parsers (All 5 Standard)** | ✅ | `\| json` (auto-flatten + dot/index projection), `\| logfmt` (with `--strict` & `--keep-empty`), `\| pattern`, `\| regexp` (RE2 `(?P<name>)`), `\| unpack` (`_entry` extraction) |
| **Label Filters & Hygiene** | ✅ | `==`/`=`, `!=`, `=~`, `!~`, `<`, `<=`, `>`, `>=`, `ip()`, `and`/`or`/`,`/`()`, string/number/duration/bytes/IP, `\| drop` & `\| keep` (label names & matchers), `\| decolorize`, `__error__` & `__error_details__` |
| **Template Engine (`line_format` / `label_format`)** | ✅ | Full Loki `v3.7` `template_functions` engine: `{{- -}}` trim, pipe chains `\|`, `$var := ...`, `if`/`else if`/`else`/`end`, `with`/`else`/`end`, `__line__`, `__timestamp__`, `now`, comparisons (`eq`/`ne`/`lt`/`le`/`gt`/`ge`/`and`/`or`/`not`/`contains`/`hasPrefix`/`hasSuffix`/`regexMatch`), string/formatting (`upper`/`toupper`/`lower`/`tolower`/`title`/`trim`/`trimSpace`/`trimAll`/`trimPrefix`/`trimSuffix`/`replace`/`substr`/`trunc`/`repeat`/`indent`/`nindent`/`alignLeft`/`alignRight`/`split`/`splitList`/`join`/`cat`/`quote`/`squote`/`len`/`printf`/`regexReplaceAll`/`regexReplaceAllLiteral`), encoding/JSON (`b64enc`/`b64dec`/`urlencode`/`urldecode`/`fromJson`/`toJson`/`index`), conversions/math (`default`/`coalesce`/`int`/`float`/`toString`/`bytes`/`duration`/`duration_seconds`/`add`/`sub`/`mul`/`div`/`mod`/`addf`/`subf`/`mulf`/`divf`/`round`/`floor`/`ceil`/`min`/`max`), UTC date/time (`unixEpoch`/`unixEpochMillis`/`unixEpochNanos`/`unixToTime`/`date`/`toDate`/`toDateInZone`) |
| **Range Aggregations & Unwrap** | ✅ | All 15 functions: `count_over_time`, `rate` (log & unwrapped), `rate_counter` (reset-aware), `bytes_over_time`, `bytes_rate`, `sum_over_time`, `avg_over_time`, `min_over_time`, `max_over_time`, `first_over_time`, `last_over_time`, `stddev_over_time`, `stdvar_over_time`, `quantile_over_time`, `absent_over_time`; `unwrap` (`duration`/`duration_seconds`/`bytes`); `offset`, `@ <timestamp>`, and subqueries (`[range:step]` / `[range:]`) |
| **Vector Aggregations & Functions** | ✅ | All 10 vector aggs (`sum`, `avg`, `count`, `min`, `max`, `topk`, `bottomk`, `approx_topk`, `stdvar`, `stddev` with leading/trailing `by`/`without`) + `label_replace`, `vector`, `sort`, `sort_desc` |
| **Binary Ops & Vector Matching** | ✅ | `+`, `-`, `*`, `/`, `%`, `^`, unary `-`, comparisons + `bool`, logical set ops (`and`, `or`, `unless`), `on(...)` / `ignoring(...)`, `group_left(...)` / `group_right(...)` |
| **Loki API v1 & Conformance** | ✅ | `load_loki_json` (Push/Query streams + v3 structured metadata), `to_loki_json` (`streams`/`vector`/`matrix`/`scalar`), **305 unit & Loki `v3.7.11` conformance tests** across 4 targets |

---

## Ecosystem Positioning (`mooncakes.io`)

Audited against all **4,381 packages** in the `mooncakes.io` registry (as of December 10, 2026): no Grafana Loki LogQL parser or query engine exists in MoonBit. `moonlogql` complements adjacent packages without overlap:

| Existing Package | Primary Role | How `moonlogql` Differs / Complements |
| --- | --- | --- |
| `Santa968/moonpromql`, `zhou-wei97/promql` | Prometheus **PromQL** (metrics query language) | `moonlogql` fills the symmetric **Grafana Loki LogQL** half of the cloud-native observability stack. |
| `moonbitstack/moonlog` | Structured logging writer & Loki push sink (**write path**) | `moonlogql` implements the **query / read / analytics engine** consuming Loki-format streams (`load_loki_json`). |
| `Nazmi25689/loglens`, `qqq66668/groklite` | Single-host HTTP log analyzer (custom DSL) / Grok regex extractor | `moonlogql` implements standard **Grafana Loki v3.7.11 LogQL** grammar, multi-stream pipelines, template engine, `unwrap` metrics, and Loki API JSON output. |
| `haol-05/moonloom`, `bobzhang/jqlog`, `sqhyyy/moonlogfmt-lens` | Custom text-pipeline DSL / JSONL jq filter / logfmt schema linter | None implement standard LogQL syntax, composable pipelines, or sliding time-window metric aggregations (`rate`, `quantile_over_time`, subqueries, `query_range`). |

---

## Architecture

```text
moonlogql/
├── ast/               # Spans, diagnostics, LogQuery & MetricExpr AST, LogQL formatters
├── re2/               # RE2 -> MoonBit @string.Regex translator, expand_match, replace_all
├── lexer/             # LogQL v3.7 scanner (compound durations, bytes, flags, |>, !>, :, @)
├── parser/            # Recursive-descent + precedence parser (pipelines, subqueries, matching)
├── eval/
│   ├── types.mbt      # Canonical labels, QueryResult, Loki HTTP API v1 JSON serializer
│   ├── ip.mbt         # Pure MoonBit IPv4/IPv6 single/CIDR/range matcher & line scanner
│   ├── template.mbt   # Full Grafana Loki v3.7.11 Go-template AST & 55+ template functions
│   ├── parsers.mbt    # json, logfmt (--strict/--keep-empty), pattern, unpack, decolorize
│   └── eval.mbt       # Static validator, pipeline & metric engine, subqueries, vector matching
├── cmd/main/          # 5-scenario runnable SRE & Loki v3.7.11 showcase CLI
├── conformance_test.mbt # Dedicated Grafana Loki v3.7.11 end-to-end conformance test suite
└── moonlogql.mbt      # Root public facade (parse, validate, new_engine, re-exported types)
```

---

## Verification & Multi-Target Testing

```bash
# Static check with warnings denied across all targets
moon check --deny-warn --target all

# Format check
moon fmt && git diff --exit-code

# Run all 305 unit & Loki v3.7.11 conformance tests across wasm, wasm-gc, js, and native (debug & release)
moon test --target all
moon test --target all --release

# Run the end-to-end 5-scenario CLI showcase across targets
moon run cmd/main --target wasm
moon run cmd/main --target wasm-gc
moon run cmd/main --target js
moon run cmd/main --target native
```

---

## Clean-Room Specification & License

`moonlogql` is a **100% clean-room, original MoonBit implementation** built solely from Grafana Labs' publicly documented [Grafana Loki v3.7.11 LogQL specification](https://grafana.com/docs/loki/latest/query/). No source code was copied or ported from `grafana/loki` (AGPL-3.0). This repository is licensed under the **Apache License 2.0** ([LICENSE](LICENSE)).
