# Build and run the 100-program Solidify example tour.
#
# Every program is self-checking: it returns 42 when its assertions hold.
#
# Usage: powershell -File tools/test-tour.ps1 [-SkipBuild]

param(
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $root

$files = Get-ChildItem (Join-Path $root 'examples/tour') -Filter '*.sld' | Sort-Object Name
if ($files.Count -ne 100) {
    throw "expected 100 tour programs, found $($files.Count)"
}

if (-not $SkipBuild) {
    $list = ($files | ForEach-Object { "examples/tour/$($_.Name)" }) -join ','
    & powershell -NoProfile -ExecutionPolicy Bypass `
        -File (Join-Path $root 'tools/build-aot.ps1') -Files $list -NoCache
    if ($LASTEXITCODE -ne 0) {
        throw 'AOT build failed'
    }
}

$fail = 0
foreach ($f in $files) {
    $name = [IO.Path]::GetFileNameWithoutExtension($f.Name)
    & python (Join-Path $root 'tools/run-macho.py') (Join-Path $root "out/$name.out") --expect 42
    if ($LASTEXITCODE -ne 0) {
        $fail++
    }
}

if ($fail -gt 0) {
    Write-Host "$fail tour example(s) failed"
    exit 1
}
Write-Host "all 100 tour examples passed"
