# Changelog

All notable changes to `Frank6068/moonlogql` are documented in this file.

## [0.2.0] — 2026-12-15

### Added
- **Pre-Compiled Query Execution Plans (`PreparedQuery`)**:
  - New `eval/plan.mbt` and root facade `@moonlogql.prepare`, `Engine::exec`, `Engine::exec_range`, and `PreparedQuery::is_metric`.
  - Compiles RE2 regular expressions, IPv4/IPv6 CIDR/range matchers, `| pattern` specs, and Loki Go-templates **once per query** instead of re-compiling per log line or range step.
- **Browser JS/ESM Foreign Library & Interactive Playground**:
  - New `web_api/` (`pkgtype(kind: "foreign_library")` with `#export_name` and auto-generated TypeScript `.d.ts` declarations) exporting `version`, `demo_dataset`, `validate_query`, `run_query`, and `run_query_range`.
  - New zero-backend interactive Grafana-Loki-styled Playground in `web/index.html` with 6 SRE/Loki v3.7.11 presets, live validation, editable Loki Push JSON with Structured Metadata, Pretty & Loki API JSON views, and execution timing.
  - Automated Node.js ESM smoke test (`scripts/test_web_api.mjs`) and local verification harness (`scripts/verify_all.sh`, `scripts/verify_all.ps1`).
- **Live Official Grafana Loki `v3.7.11` & `logcli v3.7.11` Differential Oracle**:
  - Added automated live black-box differential oracle harness (`scripts/loki_oracle_diff.mjs`, `scripts/loki_oracle_config.yaml`, `.github/workflows/loki_oracle.yml`) comparing `moonlogql` directly against official Grafana `loki-linux-amd64` + `logcli-linux-amd64` `v3.7.11` binaries (**35/35 queries matched + live `logcli query` CLI check PASS**).
  - Froze the exact 35-query live-verified corpus into offline 4-target MoonBit regression tests (`eval/logcli_oracle_test.mbt`), bringing total test count to **426 tests** across `wasm`, `wasm-gc`, `js`, and `native`.
  - Added one-click GitHub Pages Playground deployment workflow (`.github/workflows/pages.yml`).
- **Official `@bench.T` Benchmark Suite & Conformance Matrix**:
  - Added 9 release benchmarks in `eval/bench_test.mbt` covering parsing, log pipelines, pattern/IP/template extraction, binary-search range quantiles, 20-step matrices, subqueries, and hot alerting rules.
  - Expanded test suite from 305 to **426 tests** across all 4 targets (`wasm`, `wasm-gc`, `js`, `native`), pushing library line coverage to **94.2%** (**93.5%** overall).
  - Added `docs/VERIFICATION.md` documenting the 7-layer verification harness, real bugs caught, live Loki `v3.7.11` oracle verification, coverage, and verified Native & Wasm benchmarks.
- **Loki `v3.7.11` Syntax & Semantics**:
  - Added unary `+` support in metric expressions (`+42`, `+count_over_time(...)`) and label filter literals (`+100ms`, `-50ms`).
  - Enabled negative `offset` durations (`offset -5m`) in range aggregations and subqueries.
  - Added `%x` / `%X` hexadecimal verbs to Go-template `printf`.

### Performance
- Replaced $O(N)$ linear entry scans per time window with $O(\log N + K)$ binary-search slicing (`lower_bound_gt` / `lower_bound_ge`) and $O(\text{streams})$ `Engine::max_ts_ns`.
- Rewrote `lex_compare_string` as a zero-allocation UTF-16 Unicode scalar decoder.
- Added leading `LineFilter` fast-path in `eval_compiled_pipeline_entry` to skip label-map cloning and structured metadata merging on rejected log lines.
- Verified **1.85× to 4.49× speedups** in `moon bench --release --target native` and **2.55× speedup** on hot alerting rules in Wasm via `PreparedQuery::exec`.

### Fixed
- Fixed unwrapped `count_over_time(... | unwrap label [5m])` so failed-unwrap entries are excluded instead of producing non-zero `__error__="unwrap_err"` counts.
- Fixed `| label_format foo=""` to remove `foo` immediately from active entry labels for downstream pipeline stages.
- Fixed `eval_printf` hexadecimal `%x` / `%X` formatting.
- Upgraded `.github/workflows/stable_check.yml` to explicitly verify `moon check --deny-warn --target all`, `moon fmt`, `moon build --target all`, debug & release tests across all 4 targets, Wasm CLI demo, JS/ESM Node.js smoke test, and Wasm benchmark builds across Linux, macOS, and Windows.

## [0.1.0] — 2026-12-10

### Added
- Initial clean-room pure MoonBit implementation of Grafana Loki `v3.7.11` LogQL across `ast`, `re2`, `lexer`, `parser`, `eval`, `cmd/main`, and root `moonlogql` facade.
- Full stream selectors, Loki v3 Structured Metadata, all 5 parsers (`json`, `logfmt --strict --keep-empty`, `pattern`, `regexp`, `unpack`), IPv4/IPv6 `ip()` matching, 55+ Go-template functions, all 15 range/unwrap aggregations, all 10 vector aggregations, vector matching (`on`/`ignoring`/`group_left`/`group_right`), subqueries, `@` modifier, and Loki HTTP API v1 JSON serialization.
- 305 unit and conformance tests passing across `wasm`, `wasm-gc`, `js`, and `native`.
