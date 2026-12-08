# Front-end diff test: same fixture, same 45-slot construct histogram.
# 1. Solidity front end produces the reference counts.
# 2. The committed snapshot must match them.
# 3. The native parser must produce the same counts (it checks on run).
param([switch]$SkipBuild)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $root

$statsDir = Join-Path $root '.solidify-cache/parser-stats'
$fixture = 'tests/fixtures/parser_input.sld'
$expected = Join-Path $root 'tests/fixtures/parser_stats.txt'

if (-not $SkipBuild) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File tools/build-aot.ps1 `
        -NoCache -Files $fixture -StatsOut $statsDir
    if ($LASTEXITCODE -ne 0) { throw 'bootstrap stats failed' }
}

$generated = Join-Path $statsDir 'parser_input.stats'
$want = (Get-Content $expected -Raw).Trim() -replace '\s+', ' '
$got = (Get-Content $generated -Raw).Trim() -replace '\s+', ' '
if ($want -ne $got) {
    Write-Host "stats mismatch"
    Write-Host "  fixture: $want"
    Write-Host "  bootstrap: $got"
    exit 1
}
Write-Host "bootstrap stats match the committed snapshot"

if (-not $SkipBuild) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File tools/build-aot.ps1 `
        -NoCache -Files tests/self_parse.sld
    if ($LASTEXITCODE -ne 0) { throw 'native parser build failed' }
}

& python tools/run-macho.py out/self_parse.out --expect 42
if ($LASTEXITCODE -ne 0) {
    Write-Host 'native parser counts differ from the bootstrap snapshot'
    exit 1
}
Write-Host 'native parser matches the Solidity front end'
