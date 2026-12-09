# Native translator diff: bootstrap vs Solidify-written translator.
param([switch]$SkipBuild)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $root

if (-not $SkipBuild) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File tools/build-aot.ps1 `
        -NoCache -Files examples/hello_world.sld
    if ($LASTEXITCODE -ne 0) { throw 'bootstrap build failed' }
    & powershell -NoProfile -ExecutionPolicy Bypass -File tools/build-aot.ps1 `
        -NoCache -Files tests/self_translate.sld
    if ($LASTEXITCODE -ne 0) { throw 'native translator build failed' }
}

& python tools/run-macho.py out/self_translate.out --expect 42
if ($LASTEXITCODE -ne 0) { throw 'native translator checks failed' }

$a = [IO.File]::ReadAllBytes('out/hello_world.out')
$b = [IO.File]::ReadAllBytes('out/self_hello.out')
if ($a.Length -ne $b.Length) {
    Write-Host "size mismatch: bootstrap $($a.Length) native $($b.Length)"
    exit 1
}
for ($i = 0; $i -lt $a.Length; $i++) {
    if ($a[$i] -ne $b[$i]) {
        Write-Host "byte mismatch at $i`: bootstrap $($a[$i]) native $($b[$i])"
        exit 1
    }
}
Write-Host "native translator output byte-identical to bootstrap ($($a.Length) bytes)"
