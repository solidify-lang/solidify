# Fast native compile with our own C toolchain (no Foundry/solc/Unicorn):
# Solidify source -> macOS Mach-O (default) or Windows PE (-Pe).
#
# Usage: powershell -NoProfile -File tools/build-native.ps1 [-Pe] file.sld [-o output]
param(
    [switch]$Pe,
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$File,
    [string]$Out = ''
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not [System.IO.Path]::IsPathRooted($File)) { $File = Join-Path $root $File }
$name = [System.IO.Path]::GetFileNameWithoutExtension($File)
New-Item -ItemType Directory -Force -Path (Join-Path $root 'out') | Out-Null

if ($Pe) {
    $tool = Join-Path $root 'vm\pevm.exe'
    if (-not $Out) { $Out = Join-Path $root "out\$name.exe" }
} else {
    $tool = Join-Path $root 'vm\turboqs.exe'
    if (-not $Out) { $Out = Join-Path $root "out\$name.out" }
}
if (-not (Test-Path $tool)) {
    & (Join-Path $root 'tools\setup.ps1')
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
& $tool $File -o $Out
if ($LASTEXITCODE -ne 0) { exit 1 }
$sw.Stop()
Write-Host ("compiled in {0} ms -> {1}" -f $sw.ElapsedMilliseconds, $Out)
