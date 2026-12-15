import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { resolve } from "node:path";

const modPath = resolve(
  process.cwd(),
  "_build/js/release/build/web_api/web_api.js",
);
const api = await import(pathToFileURL(modPath).href);

// 1. version()
const ver = api.version();
assert.ok(typeof ver === "string" && ver.length > 0, "version must be non-empty");

// 2. demo_dataset()
const dataset = api.demo_dataset();
const parsedDataset = JSON.parse(dataset);
assert.equal(parsedDataset.streams.length, 3, "demo dataset must have 3 streams");

// 3. validate_query()
const vOk = JSON.parse(
  api.validate_query('sum by (service) (rate({env="prod"} |= "ERROR" [5m]))'),
);
assert.equal(vOk.ok, true);
assert.equal(vOk.is_metric, true);
assert.equal(vOk.diagnostics.length, 0);

const vErr = JSON.parse(
  api.validate_query('quantile_over_time(1.5, {env="prod"} | unwrap x [5m])'),
);
assert.equal(vErr.ok, false);
assert.ok(vErr.diagnostics.length > 0);

// 4. run_query() - Log pipeline with Structured Metadata + IP CIDR + template
const logRes = JSON.parse(
  api.run_query(
    dataset,
    '{env="prod", service="checkout"} |= "ERROR" | json | client_ip == ip("10.0.0.0/8") | line_format "[{{.trace_id}}] {{.status}} {{.msg}}"',
    "",
  ),
);
assert.equal(logRes.ok, true);
assert.equal(logRes.result_type, "streams");
assert.equal(logRes.streams_loaded, 3);
assert.equal(logRes.entries_loaded, 12);
assert.ok(logRes.pretty.includes("tr-902"));
assert.equal(logRes.loki.status, "success");

// 5. run_query() - Metric vector grouped by Loki v3 Structured Metadata `region`
const vecRes = JSON.parse(
  api.run_query(
    dataset,
    'sum by (region) (count_over_time({env="prod"} |= "ERROR" [5m]))',
    "1700000120000000000",
  ),
);
assert.equal(vecRes.ok, true);
assert.equal(vecRes.result_type, "vector");
assert.equal(vecRes.loki.data.resultType, "vector");
assert.equal(vecRes.loki.data.result.length, 2);

// 6. run_query_range() - Rolling 1m error count matrix
const matRes = JSON.parse(
  api.run_query_range(
    dataset,
    'sum by (service) (count_over_time({env="prod"} |= "ERROR" [1m]))',
    "1700000060000000000",
    "1700000120000000000",
    "30000000000",
  ),
);
assert.equal(matRes.ok, true);
assert.equal(matRes.result_type, "matrix");
assert.equal(matRes.loki.data.resultType, "matrix");
assert.ok(matRes.loki.data.result.length >= 2);

// 7. Verify all remaining Playground presets (P95 unwrap, ANSI decolorize+logfmt, Nginx pattern+topk)
const p95Res = JSON.parse(
  api.run_query(
    dataset,
    'quantile_over_time(0.95, {env="prod", service="checkout"} | json | keep service, latency | unwrap duration_seconds(latency) [5m])',
    "1700000120000000000",
  ),
);
assert.equal(p95Res.ok, true);
assert.equal(p95Res.result_type, "vector");
assert.equal(p95Res.loki.data.result.length, 1);

const authRes = JSON.parse(
  api.run_query(
    dataset,
    '{env="prod", service="auth"} | decolorize | logfmt | status >= 400 | line_format "{{.user | upper}} -> {{.status}} {{.msg}}"',
    "1700000120000000000",
  ),
);
assert.equal(authRes.ok, true);
assert.equal(authRes.result_type, "streams");
assert.ok(authRes.pretty.includes("BOB -> 401"));
assert.ok(authRes.pretty.includes("CHARLIE -> 500"));

const nginxRes = JSON.parse(
  api.run_query(
    dataset,
    'topk(2, sum by (path, status) (count_over_time({job="nginx"} | pattern `<ip> - <_> [<_>] "<method> <path> <_>" <status> <bytes>` | status >= 500 [5m])))',
    "1700000120000000000",
  ),
);
assert.equal(nginxRes.ok, true);
assert.equal(nginxRes.result_type, "vector");
assert.equal(nginxRes.loki.data.result.length, 2);

console.log(
  `[web_api ESM smoke test] PASS (version=${ver}, streams=${logRes.streams_loaded}, entries=${logRes.entries_loaded}, presets=6/6)`,
);
