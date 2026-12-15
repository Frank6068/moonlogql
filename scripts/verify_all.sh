#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "=== [1/7] moon check --deny-warn --target all ==="
moon check --deny-warn --target all

echo "=== [2/7] moon fmt & diff check ==="
moon fmt
git diff --exit-code

echo "=== [3/7] moon build --target all ==="
moon build --target all

echo "=== [4/7] moon test --target all (debug & release) ==="
moon test --target all
moon test --target all --release

echo "=== [5/7] runnable CLI demo (wasm) ==="
moon run cmd/main --target wasm

echo "=== [6/7] JS/ESM foreign_library release build & Node.js smoke test ==="
moon build --target js --release
node scripts/test_web_api.mjs

echo "=== [7/7] verify benchmark suite builds (wasm) ==="
moon bench --build-only --target wasm

echo "=== ALL VERIFICATION GATES PASSED ==="
