/**
 * Live Black-Box Differential Oracle Harness:
 * Compares `Frank6068/moonlogql` against official Grafana Loki v3.7.11 (`loki` + `logcli`).
 *
 * Modes:
 *   node scripts/loki_oracle_diff.mjs --local-only
 *     Validates all 35 oracle queries against `moonlogql` without requiring a running Loki server.
 *
 *   LOKI_ADDR=http://127.0.0.1:3100 LOGCLI_BIN=logcli node scripts/loki_oracle_diff.mjs
 *     Pushes the exact dataset (including Loki v3 Structured Metadata) to official Grafana Loki v3.7.11,
 *     executes all 35 queries against BOTH official Loki v3.7.11 (+ logcli v3.7.11 CLI checks)
 *     and `moonlogql`, and asserts 100% semantic equivalence.
 */

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const args = new Set(process.argv.slice(2));
const localOnly = args.has("--local-only");
const lokiAddr = process.env.LOKI_ADDR || "http://127.0.0.1:3100";
const logcliBin = process.env.LOGCLI_BIN || "";
const reportOut = process.env.ORACLE_REPORT_OUT || "";

const modPath = resolve(
  process.cwd(),
  "_build/js/release/build/web_api/web_api.js",
);
const moon = await import(pathToFileURL(modPath).href);

// Anchor timestamps at an exact 60s boundary 5 minutes before now so Loki v3.7.11 accepts them cleanly.
const nowSec = Math.floor(Date.now() / 1000);
const t0Sec = Math.floor((nowSec - 300) / 60) * 60;
const NS = 1_000_000_000n;
const ts = (offsetSec) => (BigInt(t0Sec + offsetSec) * NS).toString();

function buildDataset() {
  return {
    streams: [
      {
        stream: { env: "prod", service: "checkout", app: "api" },
        values: [
          [
            ts(10),
            '{"level":"INFO","status":200,"latency":"20ms","bytes":"1KiB","client_ip":"10.0.1.12","cnt":10,"msg":"order ok"}',
            { trace_id: "tr-901", region: "us-east" },
          ],
          [
            ts(20),
            '{"level":"ERROR","status":503,"latency":"400ms","bytes":"2KiB","client_ip":"10.0.1.45","cnt":25,"msg":"payment timeout"}',
            { trace_id: "tr-902", region: "us-east" },
          ],
          [
            ts(30),
            '{"level":"ERROR","status":500,"latency":"200ms","bytes":"4KiB","client_ip":"10.0.1.88","cnt":5,"msg":"db pool exhausted"}',
            { trace_id: "tr-903", region: "eu-west" },
          ],
          [
            ts(40),
            '{"level":"WARN","status":429,"latency":"80ms","bytes":"512B","client_ip":"198.51.100.7","cnt":15,"msg":"rate limit"}',
            { trace_id: "tr-904", region: "eu-west" },
          ],
          [
            ts(80),
            '{"level":"ERROR","status":502,"latency":"500ms","bytes":"2KiB","client_ip":"10.0.2.19","cnt":30,"msg":"upstream reset"}',
            { trace_id: "tr-905", region: "us-east" },
          ],
          [
            ts(100),
            '{"level":"INFO","status":200,"latency":"40ms","bytes":"1KiB","client_ip":"10.0.2.21","cnt":40,"msg":"order ok"}',
            { trace_id: "tr-906", region: "eu-west" },
          ],
        ],
      },
      {
        stream: { env: "prod", service: "auth", app: "api" },
        values: [
          [
            ts(15),
            '\u001b[32mlevel=INFO\u001b[0m user=alice status=200 latency=10ms msg="token ok"',
            { trace_id: "tr-a01", region: "us-east" },
          ],
          [
            ts(45),
            '\u001b[31mlevel=ERROR\u001b[0m user=bob status=401 latency=50ms msg="bad sig"',
            { trace_id: "tr-a02", region: "eu-west" },
          ],
          [
            ts(90),
            '\u001b[31mlevel=ERROR\u001b[0m user=charlie status=500 latency=250ms msg="oidc timeout"',
            { trace_id: "tr-a03", region: "us-east" },
          ],
        ],
      },
      {
        stream: { env: "prod", job: "nginx", service: "gateway" },
        values: [
          [
            ts(25),
            '10.0.1.12 - - [14/Nov/2023] "POST /v1/checkout HTTP/1.1" 200 1024',
            { region: "us-east" },
          ],
          [
            ts(50),
            '10.0.1.45 - - [14/Nov/2023] "POST /v1/checkout HTTP/1.1" 503 512',
            { region: "us-east" },
          ],
          [
            ts(95),
            '203.0.113.9 - - [14/Nov/2023] "GET /v1/orders HTTP/1.1" 500 768',
            { region: "eu-west" },
          ],
        ],
      },
      {
        stream: { env: "prod", service: "edge-pack" },
        values: [
          [
            ts(35),
            '{"_entry":"10.0.1.9 - bob \\"POST /api/pay HTTP/1.1\\" 503 1842","pod":"edge-01","tenant":"acme"}',
            { trace_id: "tr-p01" },
          ],
        ],
      },
      {
        stream: { env: "staging", service: "checkout", app: "api" },
        values: [
          [
            ts(55),
            '{"level":"ERROR","status":500,"latency":"100ms","bytes":"1KiB","msg":"staging err"}',
            { region: "us-east" },
          ],
        ],
      },
    ],
  };
}

const datasetObj = buildDataset();
const datasetJson = JSON.stringify(datasetObj);
const evalAtNs = ts(120);
const rangeStartNs = ts(0);
const rangeEndNs = ts(120);
const atPinSec = t0Sec + 50;

// 35 comprehensive Loki v3.7.11 LogQL queries spanning the full language specification.
const QUERIES = [
  // --- Log Pipeline Queries ---
  {
    id: "01_selector_and_structured_meta",
    kind: "log",
    query: '{env="prod", service="checkout"} | trace_id = "tr-902"',
  },
  {
    id: "02_line_filter_or_and_not",
    kind: "log",
    query: '{env="prod", service="checkout"} |= "ERROR" or "WARN" != "429"',
  },
  {
    id: "03_line_filter_regex_and_ip",
    kind: "log",
    query: '{env="prod", service="checkout"} |~ "50[0-9]" |= ip("10.0.1.0/24")',
  },
  {
    id: "04_pattern_line_filter",
    kind: "log",
    query: '{job="nginx"} |> `<_> "POST /v1/checkout <_>" 503 <_>`',
  },
  {
    id: "05_pattern_line_filter_negated",
    kind: "log",
    query: '{job="nginx"} !> `<_> "POST <_>" <_>`',
  },
  {
    id: "06_json_numeric_duration_bytes_ip",
    kind: "log",
    query:
      '{env="prod", service="checkout"} | json | status >= 500, latency >= 200ms, bytes >= 2KiB, client_ip = ip("10.0.0.0/8")',
  },
  {
    id: "07_decolorize_and_logfmt",
    kind: "log",
    query:
      '{env="prod", service="auth"} | decolorize | logfmt | status >= 400 | keep service, user, status',
  },
  {
    id: "08_pattern_parser_and_drop",
    kind: "log",
    query:
      '{job="nginx"} | pattern `<ip> - <_> [<_>] "<method> <path> <_>" <status> <bytes>` | status >= 500 | drop job, env',
  },
  {
    id: "09_regexp_named_capture",
    kind: "log",
    query:
      '{env="prod", service="auth"} | decolorize | regexp `user=(?P<u_name>\\w+) status=(?P<code>\\d+)` | code == 500 | keep service, u_name, code',
  },
  {
    id: "10_unpack_and_template_control_flow",
    kind: "log",
    query:
      '{env="prod", service="edge-pack"} | trace_id = "tr-p01" | unpack | pattern `<ip> - <user> "<method> <path> <_>" <status> <bytes>` | line_format `[{{ if ge (int .status) 500 }}CRIT{{ else }}OK{{ end }}] {{ .tenant | upper }} {{ .pod }} {{ .method }} {{ .path }}`',
  },
  {
    id: "11_template_functions_strings_math_encoding",
    kind: "log",
    query:
      '{env="prod", service="checkout"} |= "tr-902" or "payment timeout" | json | line_format `{{ printf "%s:%d" (upper .service) (add (int .status) 1) }}|{{ b64enc "ok" }}|{{ substr 0 7 .msg }}`',
  },
  {
    id: "12_label_format_rename_and_delete",
    kind: "log",
    query:
      '{env="staging", service="checkout"} | label_format svc=service, app="" | keep env, svc, app',
  },
  {
    id: "13_drop_keep_conditional_matcher",
    kind: "log",
    query:
      '{env="prod", service="checkout"} | json | drop trace_id, region, status=~"2..|4.." | keep service, status',
  },
  {
    id: "14_logfmt_strict_and_keep_empty",
    kind: "log",
    query: '{env="prod", service="auth"} | decolorize | logfmt --strict --keep-empty | status == 200 | keep service, user, status',
  },
  // --- Instant Metric Queries ---
  {
    id: "15_count_over_time_by_region_structured_meta",
    kind: "metric",
    query: 'sum by (region) (count_over_time({env="prod"} |= "ERROR" [5m]))',
  },
  {
    id: "16_rate_by_service",
    kind: "metric",
    query: 'sum by (service) (rate({env="prod"} |= "ERROR" [2m]))',
  },
  {
    id: "17_bytes_over_time",
    kind: "metric",
    query: 'sum by (service) (bytes_over_time({env="prod", service="gateway"} [5m]))',
  },
  {
    id: "18_bytes_rate",
    kind: "metric",
    query: 'sum by (service) (bytes_rate({env="prod", service="gateway"} [2m]))',
  },
  {
    id: "19_unwrap_sum_over_time_duration_seconds",
    kind: "metric",
    query:
      'sum_over_time({env="prod", service="checkout"} | json | keep service, latency | unwrap duration_seconds(latency) [5m])',
  },
  {
    id: "20_unwrap_avg_over_time_bytes",
    kind: "metric",
    query:
      'avg_over_time({env="prod", service="checkout"} | json | keep service, bytes | unwrap bytes(bytes) [5m])',
  },
  {
    id: "21_unwrap_min_and_max_over_time",
    kind: "metric",
    query:
      'max_over_time({env="prod", service="checkout"} | json | keep service, status | unwrap status [5m]) - min_over_time({env="prod", service="checkout"} | json | keep service, status | unwrap status [5m])',
  },
  {
    id: "22_unwrap_first_over_time",
    kind: "metric",
    query:
      'first_over_time({env="prod", service="checkout"} | json | keep service, status | unwrap status [5m])',
  },
  {
    id: "23_unwrap_last_over_time",
    kind: "metric",
    query:
      'last_over_time({env="prod", service="checkout"} | json | keep service, status | unwrap status [5m])',
  },
  {
    id: "24_unwrap_stddev_over_time",
    kind: "metric",
    query:
      'stddev_over_time({env="prod", service="checkout"} | json | keep service, status | unwrap status [5m])',
  },
  {
    id: "25_unwrap_stdvar_over_time",
    kind: "metric",
    query:
      'stdvar_over_time({env="prod", service="checkout"} | json | keep service, status | unwrap status [5m])',
  },
  {
    id: "26_unwrap_quantile_over_time_p95",
    kind: "metric",
    query:
      'quantile_over_time(0.95, {env="prod", service="checkout"} | json | keep service, latency | unwrap duration_seconds(latency) [5m])',
  },
  {
    id: "27_unwrap_rate_counter_with_reset",
    kind: "metric",
    query:
      'rate_counter({env="prod", service="checkout"} | json | keep service, cnt | unwrap cnt [2m])',
  },
  {
    id: "28_absent_over_time_empty",
    kind: "metric",
    query: 'absent_over_time({env="prod", service="nonexistent"} [5m])',
  },
  {
    id: "29_offset_positive",
    kind: "metric",
    query:
      'sum by (service) (count_over_time({env="prod", service="checkout"} [1m] offset 1m))',
  },
  {
    id: "30_offset_negative",
    kind: "metric",
    query:
      'sum by (service) (count_over_time({env="prod", service="checkout"} [1m] offset -1m))',
    evalAtNs: ts(50),
  },
  {
    id: "31_set_ops_unless_and_sort_desc",
    kind: "metric",
    query:
      'sort_desc(sum by (service) (count_over_time({env="prod"} [5m])) unless sum by (service) (count_over_time({env="staging"} [5m])))',
  },
  {
    id: "32_vector_agg_topk_and_bottomk_without",
    kind: "metric",
    query:
      'topk(1, sum without (app, env, region, trace_id, job) (count_over_time({env="prod"} [5m]))) or bottomk(1, sum without (app, env, region, trace_id, job) (count_over_time({env="prod"} [5m])))',
  },
  {
    id: "33_vector_matching_on_group_left",
    kind: "metric",
    query:
      'sum by (service, region) (count_over_time({env="prod", service="checkout"} [5m])) / on (service) group_left () sum by (service) (count_over_time({env="prod", service="checkout"} [5m]))',
  },
  {
    id: "34_set_ops_unless_or_vector0_bool_label_replace",
    kind: "metric",
    query:
      'label_replace((sum by (service) (count_over_time({env="prod", service="checkout"} |= "ERROR" [5m])) > bool 2) or vector(0), "tier", "core-$1", "service", "(.*)")',
  },
  // --- Range Matrix Query ---
  {
    id: "35_query_range_matrix",
    kind: "matrix",
    query: 'sum by (service) (count_over_time({env="prod"} |= "ERROR" [1m]))',
    startNs: ts(60),
    endNs: ts(120),
    stepSec: 30,
  },
];

function canonicalLabelObj(obj) {
  const out = {};
  for (const k of Object.keys(obj || {}).sort()) {
    // Ignore Loki internal auto-discovered metadata labels if any slip through
    if (k === "detected_level" || k === "service_name") continue;
    if (obj[k] !== "") out[k] = String(obj[k]);
  }
  return out;
}

function labelKey(obj) {
  return JSON.stringify(canonicalLabelObj(obj));
}

function normalizeLokiResult(lokiEnvelope) {
  assert.equal(lokiEnvelope.status, "success", `non-success: ${JSON.stringify(lokiEnvelope)}`);
  const { resultType, result } = lokiEnvelope.data;
  if (resultType === "streams") {
    // Flatten all (canonical_labels, ts_ns, line) entries so stream grouping differences (e.g. order) normalize cleanly.
    const rows = [];
    for (const s of result) {
      const lbl = canonicalLabelObj(s.stream);
      const lkey = JSON.stringify(lbl);
      for (const pair of s.values) {
        rows.push({ labels: lbl, lkey, ts: String(pair[0]), line: String(pair[1]) });
      }
    }
    rows.sort((a, b) =>
      a.ts !== b.ts
        ? a.ts.localeCompare(b.ts)
        : a.lkey !== b.lkey
          ? a.lkey.localeCompare(b.lkey)
          : a.line.localeCompare(b.line),
    );
    return { resultType, rows };
  }
  if (resultType === "vector") {
    const rows = result.map((s) => ({
      labels: canonicalLabelObj(s.metric),
      lkey: labelKey(s.metric),
      value: Number(s.value[1]),
    }));
    rows.sort((a, b) => a.lkey.localeCompare(b.lkey));
    return { resultType, rows };
  }
  if (resultType === "matrix") {
    const rows = result.map((s) => ({
      labels: canonicalLabelObj(s.metric),
      lkey: labelKey(s.metric),
      values: s.values.map(([t, v]) => [Math.round(Number(t)), Number(v)]),
    }));
    rows.sort((a, b) => a.lkey.localeCompare(b.lkey));
    return { resultType, rows };
  }
  if (resultType === "scalar") {
    return { resultType, value: Number(result[1]) };
  }
  throw new Error(`unexpected resultType: ${resultType}`);
}

function compareNormalized(id, oracleNorm, moonNorm) {
  if (oracleNorm.resultType !== moonNorm.resultType) {
    return `resultType mismatch: loki=${oracleNorm.resultType}, moonlogql=${moonNorm.resultType}`;
  }
  if (oracleNorm.resultType === "streams") {
    if (oracleNorm.rows.length !== moonNorm.rows.length) {
      return `entry count mismatch: loki=${oracleNorm.rows.length}, moonlogql=${moonNorm.rows.length}`;
    }
    for (let i = 0; i < oracleNorm.rows.length; i++) {
      const a = oracleNorm.rows[i];
      const b = moonNorm.rows[i];
      if (a.ts !== b.ts || a.line !== b.line || a.lkey !== b.lkey) {
        return `row[${i}] mismatch:\n  loki     : ts=${a.ts} labels=${a.lkey} line=${JSON.stringify(a.line)}\n  moonlogql: ts=${b.ts} labels=${b.lkey} line=${JSON.stringify(b.line)}`;
      }
    }
    return null;
  }
  if (oracleNorm.resultType === "vector") {
    if (oracleNorm.rows.length !== moonNorm.rows.length) {
      return `sample count mismatch: loki=${oracleNorm.rows.length}, moonlogql=${moonNorm.rows.length}`;
    }
    for (let i = 0; i < oracleNorm.rows.length; i++) {
      const a = oracleNorm.rows[i];
      const b = moonNorm.rows[i];
      if (a.lkey !== b.lkey || Math.abs(a.value - b.value) > 1e-6) {
        return `sample[${i}] mismatch:\n  loki     : labels=${a.lkey} value=${a.value}\n  moonlogql: labels=${b.lkey} value=${b.value}`;
      }
    }
    return null;
  }
  if (oracleNorm.resultType === "matrix") {
    if (oracleNorm.rows.length !== moonNorm.rows.length) {
      return `series count mismatch: loki=${oracleNorm.rows.length}, moonlogql=${moonNorm.rows.length}`;
    }
    for (let i = 0; i < oracleNorm.rows.length; i++) {
      const a = oracleNorm.rows[i];
      const b = moonNorm.rows[i];
      if (a.lkey !== b.lkey || a.values.length !== b.values.length) {
        return `series[${i}] mismatch:\n  loki     : ${JSON.stringify(a)}\n  moonlogql: ${JSON.stringify(b)}`;
      }
      for (let j = 0; j < a.values.length; j++) {
        if (
          a.values[j][0] !== b.values[j][0] ||
          Math.abs(a.values[j][1] - b.values[j][1]) > 1e-6
        ) {
          return `series[${i}].values[${j}] mismatch: loki=${JSON.stringify(a.values[j])}, moonlogql=${JSON.stringify(b.values[j])}`;
        }
      }
    }
    return null;
  }
  if (Math.abs(oracleNorm.value - moonNorm.value) > 1e-6) {
    return `scalar mismatch: loki=${oracleNorm.value}, moonlogql=${moonNorm.value}`;
  }
  return null;
}

function runMoon(q) {
  let raw;
  if (q.kind === "log") {
    raw = moon.run_query_range(
      datasetJson,
      q.query,
      rangeStartNs,
      rangeEndNs,
      "1000000000",
    );
  } else if (q.kind === "metric") {
    raw = moon.run_query(datasetJson, q.query, q.evalAtNs || evalAtNs);
  } else {
    raw = moon.run_query_range(
      datasetJson,
      q.query,
      q.startNs,
      q.endNs,
      (BigInt(q.stepSec) * NS).toString(),
    );
  }
  const parsed = JSON.parse(raw);
  assert.equal(
    parsed.ok,
    true,
    `moonlogql failed on ${q.id}: ${JSON.stringify(parsed)}`,
  );
  return parsed.loki;
}

async function waitForLokiReady() {
  for (let i = 0; i < 60; i++) {
    try {
      const res = await fetch(`${lokiAddr}/ready`);
      if (res.ok) return;
    } catch {
      // retry
    }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error(`Loki at ${lokiAddr} did not become ready in time`);
}

async function pushToLoki() {
  const res = await fetch(`${lokiAddr}/loki/api/v1/push`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: datasetJson,
  });
  if (!res.ok) {
    throw new Error(`Loki push failed (${res.status}): ${await res.text()}`);
  }
  // Poll until all 14 pushed log lines are visible in Loki
  for (let i = 0; i < 30; i++) {
    const qUrl = `${lokiAddr}/loki/api/v1/query?query=${encodeURIComponent('sum(count_over_time({env=~".+"} [10m]))')}&time=${evalAtNs}`;
    const qr = await fetch(qUrl);
    if (qr.ok) {
      const body = await qr.json();
      const val = Number(body?.data?.result?.[0]?.value?.[1] ?? 0);
      if (val >= 14) return;
    }
    await new Promise((r) => setTimeout(r, 300));
  }
  throw new Error("Timed out waiting for all 14 pushed log entries in Loki");
}

async function runLokiOracle(q) {
  let url;
  if (q.kind === "log") {
    url = `${lokiAddr}/loki/api/v1/query_range?query=${encodeURIComponent(q.query)}&start=${rangeStartNs}&end=${rangeEndNs}&limit=1000&direction=forward`;
  } else if (q.kind === "metric") {
    url = `${lokiAddr}/loki/api/v1/query?query=${encodeURIComponent(q.query)}&time=${q.evalAtNs || evalAtNs}`;
  } else {
    url = `${lokiAddr}/loki/api/v1/query_range?query=${encodeURIComponent(q.query)}&start=${q.startNs}&end=${q.endNs}&step=${q.stepSec}s`;
  }
  const res = await fetch(url);
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`Loki HTTP ${res.status} on ${q.id}: ${text}`);
  }
  return JSON.parse(text);
}

// --- Execute ---
if (localOnly) {
  for (const q of QUERIES) {
    const moonLoki = runMoon(q);
    const norm = normalizeLokiResult(moonLoki);
    console.log(
      `[LOCAL OK] ${q.id} (${norm.resultType}, items=${norm.rows ? norm.rows.length : 1})`,
    );
  }
  console.log(`\n[moonlogql local-only check] ALL ${QUERIES.length}/${QUERIES.length} oracle queries executed cleanly.`);
  process.exit(0);
}

function emitAnnotation(level, title, msg) {
  const safe = String(msg).replace(/\r?\n/g, " | ").slice(0, 800);
  console.log(`::${level} title=${title}::${safe}`);
}

try {
  await waitForLokiReady();
  await pushToLoki();
} catch (err) {
  emitAnnotation("error", "Loki Setup/Push Failed", err.message || String(err));
  throw err;
}

let logcliVersion = "not-invoked";
let logcliOk = true;
if (logcliBin) {
  try {
    logcliVersion = execFileSync(logcliBin, ["--version"], { encoding: "utf8" }).trim();
    console.log(`Official logcli version:\n${logcliVersion}\n`);
    const fromIso = new Date(t0Sec * 1000).toISOString();
    const toIso = new Date((t0Sec + 120) * 1000).toISOString();
    const cliOut = execFileSync(
      logcliBin,
      [
        "query",
        `--addr=${lokiAddr}`,
        `--from=${fromIso}`,
        `--to=${toIso}`,
        "--forward",
        "-o",
        "raw",
        "--quiet",
        '{env="prod", service="edge-pack"} | trace_id = "tr-p01" | unpack | pattern `<ip> - <user> "<method> <path> <_>" <status> <bytes>` | line_format `[{{ if ge (int .status) 500 }}CRIT{{ else }}OK{{ end }}] {{ .tenant | upper }} {{ .pod }} {{ .method }} {{ .path }}`',
      ],
      { encoding: "utf8" },
    ).trim();
    console.log(`[logcli CLI live output]: ${cliOut}`);
    assert.equal(cliOut, "[CRIT] ACME edge-01 POST /api/pay");
    emitAnnotation("notice", "logcli v3.7.11 CLI Check", `PASS: ${cliOut}`);
  } catch (err) {
    logcliOk = false;
    emitAnnotation("error", "logcli CLI Check Failed", err.stderr || err.message || String(err));
  }
}

const failures = [];
const summary = [];

for (const q of QUERIES) {
  try {
    const moonLoki = runMoon(q);
    const oracleLoki = await runLokiOracle(q);
    const moonNorm = normalizeLokiResult(moonLoki);
    const oracleNorm = normalizeLokiResult(oracleLoki);
    const diff = compareNormalized(q.id, oracleNorm, moonNorm);
    summary.push({
      id: q.id,
      kind: q.kind,
      query: q.query,
      resultType: oracleNorm.resultType,
      items: oracleNorm.rows ? oracleNorm.rows.length : 1,
      matched: diff === null,
      diff,
    });
    if (diff) {
      console.error(`[FAIL] ${q.id}\n  query: ${q.query}\n  ${diff}`);
      failures.push({ id: q.id, query: q.query, diff });
    } else {
      console.log(
        `[MATCH] ${q.id} (${oracleNorm.resultType}, items=${oracleNorm.rows ? oracleNorm.rows.length : 1})`,
      );
    }
  } catch (err) {
    const msg = err.message || String(err);
    console.error(`[ERR] ${q.id}: ${msg}`);
    failures.push({ id: q.id, query: q.query, diff: msg });
    summary.push({
      id: q.id,
      kind: q.kind,
      query: q.query,
      resultType: "error",
      items: 0,
      matched: false,
      diff: msg,
    });
  }
}

if (reportOut) {
  writeFileSync(
    reportOut,
    JSON.stringify(
      {
        moonlogql_version: moon.version(),
        logcli_version: logcliVersion,
        total: QUERIES.length,
        matched: QUERIES.length - failures.length,
        failed: failures.length,
        cases: summary,
      },
      null,
      2,
    ),
  );
}

const headline = `Grafana Loki v3.7.11 Differential Oracle: ${QUERIES.length - failures.length}/${QUERIES.length} MATCHED`;
console.log(`\n=== ${headline} ===`);
emitAnnotation(failures.length === 0 && logcliOk ? "notice" : "error", "Oracle Summary", headline);
for (const f of failures.slice(0, 8)) {
  emitAnnotation("error", `Diff ${f.id}`, f.diff);
}
if (failures.length > 0 || !logcliOk) {
  process.exit(1);
}
