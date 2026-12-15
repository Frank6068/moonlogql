#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "[moonlogql] Building JS/ESM release bundle for web_api..."
moon build --target js --release

cp -f "_build/js/release/build/web_api/web_api.js" "web/moonlogql_engine.mjs"
echo "[moonlogql] Copied ESM bundle to web/moonlogql_engine.mjs"

echo "[moonlogql] Running Node.js ESM smoke test..."
node scripts/test_web_api.mjs

echo "[moonlogql] Ready! Serve the repo root or web/ folder, e.g.:"
echo "  python3 -m http.server 8080"
echo "  Open http://localhost:8080/web/"
