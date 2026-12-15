$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  Write-Host "=== [1/7] moon check --deny-warn --target all ==="
  moon check --deny-warn --target all
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "=== [2/7] moon fmt & diff check ==="
  moon fmt
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  git diff --exit-code
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "=== [3/7] moon build --target all ==="
  moon build --target all
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "=== [4/7] moon test --target all (debug & release) ==="
  moon test --target all
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  moon test --target all --release
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "=== [5/7] runnable CLI demo (wasm) ==="
  moon run cmd/main --target wasm
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "=== [6/7] JS/ESM foreign_library release build & Node.js smoke test ==="
  moon build --target js --release
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  node scripts/test_web_api.mjs
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "=== [7/7] verify benchmark suite builds (wasm) ==="
  moon bench --build-only --target wasm
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "=== ALL VERIFICATION GATES PASSED ==="
} finally {
  Pop-Location
}
