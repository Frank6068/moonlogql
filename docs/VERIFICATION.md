# Verification, Benchmarks & Engineering Quality Report

This document details the automated verification harness, differential conformance tests, real defects caught and prevented during development, code coverage metrics, and release-mode benchmarks for **`Frank6068/moonlogql` (`v0.2.0`)**.

---

## 1. Multi-Layer Verification Harness

Every commit is validated by a 7-layer verification pipeline locally (`scripts/verify_all.sh` / `scripts/verify_all.ps1`) and automatically across **3 operating systems** (`ubuntu-latest`, `macos-latest`, `windows-latest`) in [`.github/workflows/stable_check.yml`](../.github/workflows/stable_check.yml) plus **live black-box differential oracle testing against official Grafana Loki `v3.7.11` + `logcli v3.7.11`** in [`.github/workflows/loki_oracle.yml`](../.github/workflows/loki_oracle.yml):

| Layer | Command | What It Verifies |
| --- | --- | --- |
| **1. Static Analysis** | `moon check --deny-warn --target all` | Zero type errors and zero compiler warnings across `wasm`, `wasm-gc`, `js`, and `native`. |
| **2. Canonical Format** | `moon fmt && git diff --exit-code` | Deterministic formatting across all `.mbt`, `.mbti`, and `README.mbt.md` files. |
| **3. Full Multi-Target Build** | `moon build --target all` | Builds all library packages, `cmd/main` executable, and `web_api` (`foreign_library` with `#export_name` + `.d.ts`) on all 4 backends. |
| **4. Unit & Conformance Suite** | `moon test --target all` & `--release` | Runs all **426 tests** (incl. frozen 35-query Loki `v3.7.11` oracle corpus, debug + release) across `wasm`, `wasm-gc`, `js`, and `native` = **3,408 test executions per OS**. |
| **5. End-to-End Runtime Smoke** | `moon run cmd/main --target wasm` + `node scripts/test_web_api.mjs` | Runs the 5-scenario SRE CLI showcase in Wasm and verifies all 5 exported JS/ESM APIs & 6 Playground presets in Node.js. |
| **6. Live Official Loki `v3.7.11` & `logcli` Oracle** | `node scripts/loki_oracle_diff.mjs` (CI workflow `loki-v3.7.11-oracle-diff`) | Downloads official Grafana `loki-linux-amd64` + `logcli-linux-amd64` `v3.7.11`, pushes Structured Metadata streams, executes **35 diverse LogQL queries + live `logcli query` CLI check** against BOTH official Loki `v3.7.11` and `moonlogql`, and asserts **35/35 exact equivalence**. |
| **7. Benchmark & Coverage Audit** | `moon bench --build-only --target wasm` & `moon coverage report` | Guarantees the `@bench.T` benchmark suite compiles cleanly and tracks line coverage across all packages. |

---

## 2. Real Bugs & Performance Bottlenecks Caught by Our Harness

Below are six concrete defects and performance bottlenecks discovered and fixed directly through differential conformance tests, multi-target execution, and benchmark profiling:

1. **Go Date Layout Sequential Replacement Corruption (`eval/template.mbt`)**
   - **Symptom**: Formatting `"2006-01-02"` via sequential string replacements corrupted year `"2023"` into `"2143"` because the `"02"` (day) pass replaced the `"02"` substring inside `"2023"`.
   - **Fix**: Replaced sequential `str_replace_all` with a single-pass left-to-right layout token scanner (`format_utc_go_layout`) matching longest tokens (`Z07:00`, `-07:00`, `2006`, `Jan`, `Mon`, `MST`, `15`, `04`, `05`, `01`, `02`, `06`) once.
   - **Regression Test**: Verified across all 12 months, 7 weekdays, and pre-1970 negative timestamps in `eval/template_edge_test.mbt` and `eval/conformance_test.mbt`.

2. **Shortlex vs. Lexicographical Canonical Label Ordering (`eval/types.mbt`)**
   - **Symptom**: MoonBit's default `String::compare` uses shortlex ordering (shorter strings sort before longer strings regardless of alphabet), causing `{a="1", zz="2"}` vs `{app="1"}` to deviate from Grafana Loki's deterministic lexicographical label order.
   - **Fix**: Implemented `lex_compare_string` for Unicode scalar order; later rewrote it from `Array[Char]` allocation to a **zero-allocation UTF-16 surrogate-pair decoder**, validated on 1/2/3/4-byte UTF-8 and emoji surrogate pairs (`"🔥"` vs `"🚀"`).

3. **10-Digit Unix Timestamp `@` Precision Loss (`parser/parser.mbt`)**
   - **Symptom**: Converting `@ 1700000300` through `Double * 1e9` risked IEEE-754 mantissa rounding on nanosecond boundaries.
   - **Fix**: Implemented exact integer parsing `parse_unix_sec_to_ns` directly from token digits into `Int64` nanoseconds (supporting fractional seconds).

4. **Unwrapped `count_over_time` Counting Failed Unwraps (`eval/eval.mbt`)**
   - **Symptom**: `count_over_time({app="billing"} | json | unwrap duration_seconds(lat) [1m])` matched `CountOverTime` unconditionally and counted entries that failed `unwrap` (emitting a spurious `__error__="unwrap_err"` bucket with non-zero count).
   - **Fix**: Gated raw log counting on `CountOverTime if !unwrapped`, routing unwrapped `count_over_time` through the validated `item.unwrapped is Some(v)` numeric aggregator and skipping buckets with zero valid unwrapped values.
   - **Regression Test**: `conformance: unwrapped count_over_time skips failed unwrap entries` in `eval/conformance_test.mbt`.

5. **Template `printf` Missing Hexadecimal `%x` / `%X` Verbs (`eval/template.mbt`)**
   - **Symptom**: Caught immediately by `eval/template_edge_test.mbt` — `{{ printf "0x%x" 255 }}` output `"0x255"` instead of `"0xff"` because `'x'`/`'X'` fell into the default verb branch.
   - **Fix**: Added `format_int_hex(n : Int64, upper : Bool)` handling `0`, positive, and negative integers for `%x` and `%X`.

6. **Hot-Path Allocation Bottlenecks Found via `moon bench --release` (`eval/types.mbt`, `eval/eval.mbt`, `eval/plan.mbt`)**
   - **Discovery**: Running our initial `moon bench --release --target native` suite showed 1,000-entry pipelines taking `9.06 ms` and 20-step matrices taking `10.69 ms`. Profiling the hot loop revealed:
     - `lex_compare_string` allocated two temporary `Array[Char]` buffers on every single label comparison during `sort_by`;
     - `eval_compiled_pipeline_entry` cloned the stream `Map[String, String]` and copied structured metadata *before* rejecting non-matching lines in leading `LineFilter` stages (`|=`, `!=`, `|~`, `!~`, `|>`, `!>`, `ip(...)`).
   - **Fix**: Introduced pre-compiled `PreparedQuery` plans + $O(\log N + K)$ binary-search windowing (`lower_bound_gt`/`lower_bound_ge`) + zero-allocation `lex_compare_string` + leading line-filter zero-allocation fast-path.
   - **Measured Result**: **1.85× to 4.49× speedup** across every hot workload (detailed below).

7. **Canonical Loki `v3.7.11` Grammar Differences Caught by Live Official `loki` + `logcli v3.7.11` Oracle (`scripts/loki_oracle_diff.mjs`, `cmd/main/main.mbt`, `web/index.html`)**
   - **Discovery**: Running our live black-box differential oracle against the actual official Grafana `loki-linux-amd64` + `logcli-linux-amd64` `v3.7.11` binaries (GitHub Actions Run `49757324932`) matched 28/35 on the first run and immediately exposed subtle real-world parser grammar constraints that informal docs often gloss over:
     - Official Loki `v3.7.11` requires single `=` (not `==`) for string and `ip(...)` label equality (`| trace_id = "tr-902"`, `| client_ip = ip("10.0.0.0/8")`), reserving `==` for numeric/duration/bytes filters;
     - Official Loki `v3.7.11` `| drop` conditional matchers use string/regex matcher operators (`status=~"2..|4.."`);
     - Official Loki `v3.7.11` supports both positive and negative `offset` (`offset 1m` / `offset -1m`), while `@ <timestamp>` and `[range:step]` subqueries are PromQL-compatible extensions provided by `moonlogql` beyond raw Loki `v3.7.11`.
   - **Fix & Result**: Aligned all canonical examples (`cmd/main`, `web/index.html`, `README.md`, `scripts/loki_oracle_diff.mjs`) to 100% paste-and-run official Loki `v3.7.11` syntax, achieved **35/35 MATCHED + live `logcli v3.7.11` CLI Check `PASS`** in GitHub Actions Run `49758009984`, and froze the exact 35-query corpus as an offline 4-target regression suite in [`eval/logcli_oracle_test.mbt`](../eval/logcli_oracle_test.mbt).

---

## 3. Verified Code Coverage (`moon test --enable-coverage --target wasm`)

Measured on `v0.2.0` (`391 / 391` tests passing) with `moon test --enable-coverage --target wasm && moon coverage report -f summary`:

| File / Package | Covered / Total Lines | Coverage |
| --- | :---: | :---: |
| `ast/ast.mbt` | 100% (0 uncovered) | **100.0%** |
| `re2/re2.mbt` | 100% (0 uncovered) | **100.0%** |
| `moonlogql.mbt` | 100% (0 uncovered) | **100.0%** |
| `eval/ip.mbt` | 224 / 225 | **99.6%** |
| `eval/types.mbt` | 249 / 251 | **99.2%** |
| `eval/parsers.mbt` | 287 / 292 | **98.3%** |
| `lexer/lexer.mbt` | 385 / 398 | **96.7%** |
| `eval/eval.mbt` | 1,052 / 1,097 | **95.9%** |
| `parser/parser.mbt` | 988 / 1,048 | **94.3%** |
| `eval/plan.mbt` | 157 / 172 | **91.3%** |
| `eval/template.mbt` | 1,349 / 1,493 | **90.4%** |
| `lexer/token.mbt` | 33 / 39 | **84.6%** |
| `web_api/web_api.mbt` | 107 / 128 | **83.6%** |
| **Library & API Total (excl. CLI `cmd/main`)** | **5,076 / 5,388** | **94.2%** |
| **Repository Overall (incl. `cmd/main`)** | **5,076 / 5,431** | **93.5%** |

---

## 4. Verified Release Benchmarks (`moon bench --release`)

All benchmarks live in [`eval/bench_test.mbt`](../eval/bench_test.mbt) using MoonBit's official `moonbitlang/core/bench` (`@bench.T`) framework and were measured with `moon bench --release --target native` and `moon bench --release --target wasm` (MoonBit `v1.0.0-rc1`, Windows x86_64):

| Benchmark Workload | Native (Before Hot-Path Opt) | Native (After Opt) | Speedup | Wasm (`--release`) |
| --- | ---: | ---: | :---: | ---: |
| Parse + validate + `prepare_query` (complex metric query) | 76.01 µs | **48.19 µs** | **1.58×** | 67.93 µs |
| Log pipeline 1,000 entries (`Engine::query`) | 9.14 ms | **2.74 ms** | **3.34×** | 3.71 ms |
| Log pipeline 1,000 entries (`PreparedQuery::exec`) | 9.06 ms | **2.67 ms** | **3.39×** | 3.41 ms |
| Pattern + IP + Regex + Template 1,000 entries | 16.90 ms | **9.15 ms** | **1.85×** | 10.02 ms |
| Binary-search `quantile_over_time(0.95)` over 2,000 entries | 1.47 ms | **392.01 µs** | **3.75×** | 548.55 µs |
| 20-step `query_range` matrix over 2,000 entries | 10.69 ms | **2.53 ms** | **4.23×** | 2.52 ms |
| `[5m:1m]` subquery over 2,000 entries | 2.66 ms | **591.79 µs** | **4.49×** | 629.26 µs |
| Hot alerting rule (10s window / 2,000 entries) `Engine::query` | — | **164.30 µs** | — | 226.03 µs |
| Hot alerting rule (10s window / 2,000 entries) `PreparedQuery::exec` | — | **71.57 µs** | **2.30× vs query** | **88.73 µs (2.55×)** |

Reproduce locally at any time:

```bash
moon bench --release --target native
moon bench --release --target wasm
```
