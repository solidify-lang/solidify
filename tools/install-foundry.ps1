# Downloads the native toolchain into tools/bin/.
# No npm, no solc-js, no JS EVM.
#
#   forge + cast + anvil : Foundry release zip for win32-amd64
#   solc 0.8.24          : binaries.soliditylang.org, bundled for offline forge builds
#
# Zig is not downloaded — install it separately (winget install zig.zig).

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$bin = Join-Path $root 'tools/bin'
New-Item -ItemType Directory -Force -Path $bin | Out-Null

# Pin Foundry for reproducible CI runs. v1.11.0's anvil fails the
# build-aot eth_call with MemoryOOG on inputs that v1.10.1 handles, so
# track a known-good tag by default. Set SOLIDIFY_FOUNDRY_TAG to opt
# into a different release (or 'latest' for the old floating behavior).
$foundryTag = if ($env:SOLIDIFY_FOUNDRY_TAG) { $env:SOLIDIFY_FOUNDRY_TAG } else { 'v1.10.1' }
if ($foundryTag -eq 'latest') {
    $api = Invoke-RestMethod -Uri 'https://api.github.com/repos/foundry-rs/foundry/releases/latest' -TimeoutSec 60
} else {
    $api = Invoke-RestMethod -Uri "https://api.github.com/repos/foundry-rs/foundry/releases/tags/$foundryTag" -TimeoutSec 60
}
$zipAsset = $api.assets | Where-Object { $_.name -match 'win32_amd64\.zip$' } | Select-Object -First 1
if (-not $zipAsset) { throw "no win32_amd64 Foundry asset in release $foundryTag" }

$zip = Join-Path $bin 'foundry.zip'
Write-Host "downloading $($zipAsset.name) ..."
Invoke-WebRequest -Uri $zipAsset.browser_download_url -OutFile $zip -UseBasicParsing -TimeoutSec 900
$stage = Join-Path $bin '_stage'
Expand-Archive -Path $zip -DestinationPath $stage -Force
foreach ($name in @('forge.exe', 'cast.exe', 'anvil.exe')) {
    $src = Get-ChildItem $stage -Filter $name -Recurse | Select-Object -First 1
    if (-not $src) { throw "missing $name in Foundry archive" }
    Move-Item $src.FullName (Join-Path $bin $name) -Force
}
Remove-Item -Recurse -Force $stage, $zip

$list = Invoke-RestMethod -Uri 'https://binaries.soliditylang.org/windows-amd64/list.json' -TimeoutSec 60
$build = $list.builds | Where-Object { $_.version -eq '0.8.24' } | Select-Object -First 1
if (-not $build) { throw 'solc 0.8.24 not in the release list' }
Write-Host "downloading $($build.path) ..."
Invoke-WebRequest -Uri "https://binaries.soliditylang.org/windows-amd64/$($build.path)" `
    -OutFile (Join-Path $bin 'solc.exe') -UseBasicParsing -TimeoutSec 300

& (Join-Path $bin 'solc.exe') --version
& (Join-Path $bin 'forge.exe') --version | Select-Object -First 1
Write-Host 'native toolchain ready in tools/bin'
