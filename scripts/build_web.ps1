$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  Write-Host "[moonlogql] Building JS/ESM release bundle for web_api..."
  moon build --target js --release
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  $src = Join-Path $root "_build\js\release\build\web_api\web_api.js"
  $dst = Join-Path $root "web\moonlogql_engine.mjs"
  Copy-Item -Force $src $dst
  Write-Host "[moonlogql] Copied ESM bundle to $dst"

  Write-Host "[moonlogql] Running Node.js ESM smoke test..."
  node (Join-Path $root "scripts\test_web_api.mjs")
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Write-Host "[moonlogql] Ready! Serve the repo root or web/ folder, e.g.:"
  Write-Host "  python -m http.server 8080"
  Write-Host "  Open http://localhost:8080/web/"
} finally {
  Pop-Location
}
