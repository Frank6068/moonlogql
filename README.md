# moonlogql

[![CI](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml/badge.svg)](https://github.com/Frank6068/moonlogql/actions/workflows/stable_check.yml)
[![Loki v3.7.11 Live Oracle](https://github.com/Frank6068/moonlogql/actions/workflows/loki_oracle.yml/badge.svg)](https://github.com/Frank6068/moonlogql/actions/workflows/loki_oracle.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
![Spec: Grafana Loki v3.7.11 LogQL](https://img.shields.io/badge/LogQL%20Spec-Loki%20v3.7.11-orange)
![Tests: 426 passing (4 targets)](https://img.shields.io/badge/tests-426%20passing%20(4%20targets)-brightgreen)
![Coverage: 94.2% library / 93.5% overall](https://img.shields.io/badge/coverage-94.2%25%20lib%20%7C%2093.5%25%20total-brightgreen)
![Targets: wasm | wasm-gc | js | native](https://img.shields.io/badge/targets-wasm%20%7C%20wasm--gc%20%7C%20js%20%7C%20native-blue)

A **pure MoonBit** implementation of the **Grafana Loki `v3.7` (`v3.7.11`) LogQL** parser, static validator, pre-compiled `PreparedQuery` execution planner, composable log pipeline extractor, full Go-template formatting engine, IPv4/IPv6 CIDR matcher, time-windowed log-to-metric query engine, and zero-backend browser JS/ESM Playground — with zero C FFI, zero external package dependencies, RE2-compatible regular expression translation, and Grafana Loki HTTP API v1 JSON ingestion/serialization.

> **中文简介**：`moonlogql` 是一个对标 **Grafana Loki `v3.7`（`v3.7.11`）官方 LogQL 语言规范** 的纯 MoonBit 日志查询与指标聚合引擎（零外部依赖、零 C FFI，支持 `wasm` / `wasm-gc` / `js` / `native` 四后端）。已完整实现 Loki `v3.7.11` LogQL 全部标准查询语言语义：流选择器与结构化元数据、行过滤（含 `|>`/`!>`、`ip()`、`or`）、全部 5 类解析器（`json`/`logfmt --strict --keep-empty`/`pattern`/`regexp`/`unpack`）、匹配器版 `drop`/`keep`、完整 55+ 模板函数引擎（`if`/`else`/`with`/管道/Base64/JSON/`printf`/UTC 日期）、全部 15 种范围/解包聚合（含 `rate_counter`/`first_over_time`/`last_over_time`/`stddev_over_time`/`offset`/`@`/子查询 `[range:step]`）、10 种向量聚合、向量标签匹配（`on`/`ignoring`/`group_left`/`group_right`）、集合运算（`and`/`or`/`unless`）、内建函数（`label_replace`/`vector`/`sort`/`sort_desc`）、预编译查询计划 `PreparedQuery` + $O(\log N + K)$ 二分时间窗口切片、Loki HTTP API v1 JSON 编解码，以及纯前端浏览器交互式 LogQL Playground（`web_api/` + `web/index.html`）。已在 GitHub Actions 上直接与**官方 Grafana Loki `v3.7.11` + `logcli v3.7.11` 二进制实测对拍 35/35 全量一致**，**426 个单元与规范一致性测试四端全绿，库代码行覆盖率 94.2%（总覆盖率 93.5%）**。

---

## Runnable End-to-End Demo (`cmd/main`)

Run the included 5-scenario production SRE incident debugging & Loki `v3.7.11` showcase right out of the box:

```bash
moon run cmd/main
```

Verified output across `wasm`, `wasm-gc`, `js`, and `native`:

```text
======================================================================
  moonlogql v0.2.0 — Pure MoonBit Grafana Loki v3.7.11 LogQL Engine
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
  Query : {env="prod", service="edge-pack"} | trace_id = "tr-88a1" | unpack | pattern `<ip> - <user> "<method> <path> <_>" <status> <bytes>` | ip = ip("10.0.1.0/24") | line_format `{{ __timestamp__ | date "2006-01-02 15:04:05" }} [{{ if ge (int .status) 500 }}CRIT{{ else }}OK{{ end }}] {{ .tenant | upper }} {{ .pod }} {{ .method }} {{ .path }}`
  Result:
    {bytes="1842", env="prod", ip="10.0.1.9", method="POST", path="/api/payment", pod="edge-01", service="edge-pack", status="503", tenant="acme", trace_id="tr-88a1", user="bob"}
      [1796817850000000000] 2026-12-09 12:04:10 [CRIT] ACME edge-01 POST /api/payment
  Query : label_replace(max_over_time(count_over_time({env="prod", service="checkout"} |= "error" [1m])[5m:1m]), "tier", "$1-critical", "service", "(.*)")
  Result:
    {cluster="us-east", env="prod", service="checkout", tier="checkout-critical"} => 1
```

---

## Interactive Browser LogQL Playground (`web/` + `web_api/`)

`web_api/` compiles the pure-MoonBit engine as a `foreign_library` (`#export_name`) to a zero-dependency ES Module with auto-generated TypeScript declarations (`web_api.d.ts`), powering a completely client-side Grafana-Loki-styled LogQL Playground (`web/index.html`) with 6 SRE presets, live query validation, editable Loki Push JSON with Structured Metadata, Pretty & Loki API JSON views, and sub-millisecond timing:

```bash
# 1. Compile MoonBit JS/ESM release bundle and run the automated 6-preset Node.js smoke test
moon build --target js --release
node scripts/test_web_api.mjs

# 2. Serve locally and open http://localhost:8080/web/
python3 -m http.server 8080
```

(You can also run `./scripts/build_web.sh` or `powershell -ExecutionPolicy Bypass -File scripts\build_web.ps1` to copy a standalone bundle into `web/moonlogql_engine.mjs`, or deploy to GitHub Pages in one click via the included [`.github/workflows/pages.yml`](.github/workflows/pages.yml) workflow.)

---

## Library Usage (Instant, Range & Pre-Compiled `PreparedQuery`)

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

// 2. Pre-compile hot alerting/dashboard queries once (compiles RE2, IP CIDRs, patterns & templates once)
let alert_rule = @moonlogql.prepare(
  "sum by (service) (rate({env=\"prod\"} |= \"503\" [1m])) or vector(0)",
).unwrap()
let instant_out = engine.exec(alert_rule, at_ns=t0 + 60L * sec)
let matrix_out = engine.exec_range(
  alert_rule,
  t0 + 60L * sec,
  t0 + 180L * sec,
  60L * sec,
)

// 3. Or run ad-hoc one-shot queries directly
let out = engine.query(
  "{env=\"prod\"} | trace_id = \"tr-001\" | json | line_format `{{ __timestamp__ | date \"2006-01-02\" }} [{{ .tenant | upper }}] {{ printf \"%d (%dms)\" (int .status) (int .latency_ms) }}`",
  at_ns=t0 + 60L * sec,
)
match out.result {
  Some(res) => println(res.to_loki_json())
  None => for d in out.diagnostics { println(d.format()) }
}
```

---

## Performance Benchmarks (`moon bench --release`)

Measured via MoonBit's official `@bench.T` harness ([`eval/bench_test.mbt`](eval/bench_test.mbt)) on MoonBit `v1.0.0-rc1` (`moon bench --release --target native` & `--target wasm`). Full before/after optimization analysis and bug audit are documented in **[docs/VERIFICATION.md](docs/VERIFICATION.md)** and **[CHANGELOG.md](CHANGELOG.md)**:

| Benchmark Workload | Native (`--release`) | Wasm (`--release`) | Hot-Path Opt Speedup |
| --- | ---: | ---: | :---: |
| Parse + validate + `prepare_query` (complex metric query) | **48.19 µs** | 67.93 µs | 1.58× |
| Log pipeline 1,000 entries (`PreparedQuery::exec`) | **2.67 ms** | 3.41 ms | 3.39× |
| Pattern + IP + Regex + Template 1,000 entries | **9.15 ms** | 10.02 ms | 1.85× |
| Binary-search `quantile_over_time(0.95)` over 2,000 entries | **392.01 µs** | 548.55 µs | 3.75× |
| 20-step `query_range` matrix over 2,000 entries | **2.53 ms** | 2.52 ms | 4.23× |
| `[5m:1m]` subquery over 2,000 entries | **591.79 µs** | 629.26 µs | 4.49× |
| Hot alerting rule (10s window / 2,000 entries) `PreparedQuery::exec` vs `Engine::query` | **71.57 µs** vs 164.30 µs | **88.73 µs** vs 226.03 µs | **2.30×–2.55×** |

---

## Grafana Loki `v3.7.11` LogQL Compatibility Matrix

Target specification: **Grafana Loki `v3.7` (`v3.7.11`) LogQL Query Language & Template Functions Specification** (`https://grafana.com/docs/loki/latest/query/`, `https://github.com/grafana/loki/releases/tag/v3.7.11`).

**Architectural boundary (non-goals)**: Only distributed Loki server/cluster infrastructure (object storage, TSDB chunk persistence, Bloom filter index storage, Ingester/Querier networking, gRPC) is outside scope. All standard pure LogQL `v3.7.11` query language and evaluation semantics are implemented and tested:

| Spec Category | Status | Implemented Syntax & Semantics (`Loki v3.7.11`) |
| --- | :---: | --- |
| **Stream Selectors & Structured Metadata** | ✅ | `{k="v", !=, =~, !~}` (full-anchored RE2), Loki v3 **Structured Metadata** (`add_entry_with_metadata` & 3-tuple Loki Push/Query JSON) |
| **Line Filters** | ✅ | `\|=`, `!=`, `\|~`, `!~`, Loki v3 pattern line filters (`\|>`, `!>`), `ip("IP / CIDR / range")` (IPv4 & IPv6), and `or` disjunctions |
| **Parsers (All 5 Standard)** | ✅ | `\| json` (auto-flatten + dot/index projection), `\| logfmt` (with `--strict` & `--keep-empty`), `\| pattern`, `\| regexp` (RE2 `(?P<name>)`), `\| unpack` (`_entry` extraction) |
| **Label Filters & Hygiene** | ✅ | `==`/`=`, `!=`, `=~`, `!~`, `<`, `<=`, `>`, `>=`, `ip()`, `and`/`or`/`,`/`()`, string/number/duration/bytes/IP (with unary `+`/`-`), `\| drop` & `\| keep` (label names & matchers), `\| decolorize`, `__error__` & `__error_details__` |
| **Template Engine (`line_format` / `label_format`)** | ✅ | Full Loki `v3.7` `template_functions` engine: `{{- -}}` trim, pipe chains `\|`, `$var := ...`, `if`/`else if`/`else`/`end`, `with`/`else`/`end`, `__line__`, `__timestamp__`, `now`, comparisons (`eq`/`ne`/`lt`/`le`/`gt`/`ge`/`and`/`or`/`not`/`contains`/`hasPrefix`/`hasSuffix`/`regexMatch`), string/formatting (`upper`/`toupper`/`lower`/`tolower`/`title`/`trim`/`trimSpace`/`trimAll`/`trimPrefix`/`trimSuffix`/`replace`/`substr`/`trunc`/`repeat`/`indent`/`nindent`/`alignLeft`/`alignRight`/`split`/`splitList`/`join`/`cat`/`quote`/`squote`/`len`/`printf` incl. `%x`/`%X`/`regexReplaceAll`/`regexReplaceAllLiteral`), encoding/JSON (`b64enc`/`b64dec`/`urlencode`/`urldecode`/`fromJson`/`toJson`/`index`), conversions/math (`default`/`coalesce`/`int`/`float`/`toString`/`bytes`/`duration`/`duration_seconds`/`add`/`sub`/`mul`/`div`/`mod`/`addf`/`subf`/`mulf`/`divf`/`round`/`floor`/`ceil`/`min`/`max`), UTC date/time (`unixEpoch`/`unixEpochMillis`/`unixEpochNanos`/`unixToTime`/`date`/`toDate`/`toDateInZone`) |
| **Range Aggregations & Unwrap** | ✅ | All 15 functions: `count_over_time` (log & unwrapped), `rate` (log & unwrapped), `rate_counter` (reset-aware), `bytes_over_time`, `bytes_rate`, `sum_over_time`, `avg_over_time`, `min_over_time`, `max_over_time`, `first_over_time`, `last_over_time`, `stddev_over_time`, `stdvar_over_time`, `quantile_over_time`, `absent_over_time`; `unwrap` (`duration`/`duration_seconds`/`bytes`); positive & negative `offset`, `@ <timestamp>`, and subqueries (`[range:step]` / `[range:]`) |
| **Vector Aggregations & Functions** | ✅ | All 10 vector aggs (`sum`, `avg`, `count`, `min`, `max`, `topk`, `bottomk`, `approx_topk`, `stdvar`, `stddev` with leading/trailing `by`/`without`) + `label_replace`, `vector`, `sort`, `sort_desc` |
| **Binary Ops & Vector Matching** | ✅ | `+`, `-`, `*`, `/`, `%`, `^`, unary `+`/`-`, comparisons + `bool`, logical set ops (`and`, `or`, `unless`), `on(...)` / `ignoring(...)`, `group_left(...)` / `group_right(...)` |
| **Execution Engine & Conformance** | ✅ | Pre-compiled `PreparedQuery` plans, $O(\log N + K)$ binary-search windowing, `load_loki_json` / `to_loki_json`, **35/35 live differential oracle match vs. official Grafana Loki `v3.7.11` & `logcli v3.7.11`**, **426 unit & conformance tests** across 4 targets (**94.2% library coverage**) |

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
│   ├── types.mbt      # Zero-alloc canonical label ordering, QueryResult, Loki API v1 JSON
│   ├── ip.mbt         # Pure MoonBit IPv4/IPv6 single/CIDR/range matcher & line scanner
│   ├── template.mbt   # Pre-compiled Grafana Loki v3.7.11 Go-template AST & 55+ functions
│   ├── parsers.mbt    # Pre-compiled pattern, json, logfmt (--strict/--keep-empty), unpack, decolorize
│   ├── plan.mbt       # Pre-compiled PreparedQuery IR & O(log N) binary-search helpers
│   ├── eval.mbt       # Static validator, fast-path pipeline & metric engine, subqueries
│   ├── bench_test.mbt # Official @bench.T release benchmark suite (9 workloads)
│   ├── logcli_oracle_test.mbt # Frozen 35-query live-verified Loki v3.7.11 & logcli oracle suite
│   └── *_test.mbt     # Unit, differential oracle & Loki v3.7.11 conformance matrix suites
├── web_api/           # Pure-MoonBit foreign_library (#export_name) JS/ESM + .d.ts API
├── web/index.html     # Zero-backend interactive Grafana-Loki-styled LogQL Playground
├── cmd/main/          # 5-scenario runnable SRE & Loki v3.7.11 showcase CLI
├── docs/VERIFICATION.md # Harness report, real bugs caught, coverage & verified benchmarks
├── scripts/           # loki_oracle_diff.mjs, verify_all.{sh,ps1}, build_web.{sh,ps1}, test_web_api.mjs
└── moonlogql.mbt      # Root public facade (parse, validate, prepare, new_engine, re-exported types)
```

---

## Verification & Multi-Target Testing

Run the entire 7-gate verification harness with one command (`./scripts/verify_all.sh` on Linux/macOS or `powershell -ExecutionPolicy Bypass -File scripts\verify_all.ps1` on Windows), or step by step:

```bash
# Static check with warnings denied across all targets
moon check --deny-warn --target all

# Format check
moon fmt && git diff --exit-code

# Build all targets (library + CLI + foreign_library)
moon build --target all

# Run all 426 unit, Loki v3.7.11 oracle & conformance tests across wasm, wasm-gc, js, and native (debug & release)
moon test --target all
moon test --target all --release

# Run the end-to-end 5-scenario CLI showcase, JS/ESM Playground smoke test, and 35-query oracle suite
moon run cmd/main --target wasm
moon build --target js --release && node scripts/test_web_api.mjs
node scripts/loki_oracle_diff.mjs --local-only

# Run release benchmarks
moon bench --release --target native
moon bench --release --target wasm
```

See **[docs/VERIFICATION.md](docs/VERIFICATION.md)** for full coverage breakdown, real bugs caught, and benchmark methodology.

---

## Clean-Room Specification & License

`moonlogql` is a **100% clean-room, original MoonBit implementation** built solely from Grafana Labs' publicly documented [Grafana Loki v3.7.11 LogQL specification](https://grafana.com/docs/loki/latest/query/). No source code was copied or ported from `grafana/loki` (AGPL-3.0). This repository is licensed under the **Apache License 2.0** ([LICENSE](LICENSE)).
