# Solidify AOT build driver — fully native toolchain.
#
#   forge build   -> native solc compiles the compiler contracts
#   anvil         -> local EVM, eth_call only
#   cast          -> encode build() call, decode Mach-O bytes
#   JSON-RPC      -> eth_call, so large sources never hit the OS argv limit
#   output        -> raw Mach-O bytes written to out/<name>.out (macOS x86-64)
#
# Usage: powershell -File tools/build-aot.ps1 [-Files a.sld,b.sld] [-NoCache]

param(
    [string[]]$Files = @(),
    [switch]$NoCache,
    [string]$StatsOut = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# `powershell -File script.ps1 -Files a.sld,b.sld` binds one string, so split.
$Files = @($Files | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$cacheDir = Join-Path $root '.solidify-cache'
$outDir = Join-Path $root 'out'
$binDir = Join-Path $root 'tools/bin'
New-Item -ItemType Directory -Force -Path $cacheDir, $outDir | Out-Null
if ($StatsOut) { New-Item -ItemType Directory -Force -Path $StatsOut | Out-Null }

$forge = Join-Path $binDir 'forge.exe'
$cast  = Join-Path $binDir 'cast.exe'
$anvil = Join-Path $binDir 'anvil.exe'

function Sha256Hex([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    return -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
}
function BytesToHex([byte[]]$b) { -join ($b | ForEach-Object { $_.ToString('x2') }) }

function HexWord([string]$hex, [int]$byteOffset) {
    # ABI words are 32 bytes, big-endian; every value we decode is a uint32
    # in the low four bytes.
    return [Convert]::ToUInt32($hex.Substring($byteOffset * 2 + 56, 8), 16)
}

# Decode a uint32[] return: offset, length, then 32-byte words.
function DecodeU32Array([string]$raw) {
    $hex = if ($raw.StartsWith('0x')) { $raw.Substring(2) } else { $raw }
    $off = HexWord $hex 0
    $n = HexWord $hex $off
    $out = @()
    for ($i = 0; $i -lt $n; $i++) {
        $out += HexWord $hex ($off + 32 + $i * 32)
    }
    return $out
}

function EthCall([string]$data) {
    $body = @{
        jsonrpc = '2.0'
        id      = 1
        method  = 'eth_call'
        params  = @(@{ to = $addr; data = $data }, 'latest')
    } | ConvertTo-Json -Depth 8 -Compress
    $reply = Invoke-RestMethod -Uri $rpc -Method Post -ContentType 'application/json' -Body $body
    if ($null -ne $reply.error) { throw "eth_call failed: $($reply.error.message)" }
    return $reply.result
}

# Decode the single return value of
#   build(bytes) -> (bytes,uint32,uint32,uint32,string[])
# without putting the encoded result on a command line. A dynamic struct is
# encoded as a top-level offset to its tuple; the tuple's dynamic members are
# offsets relative to the tuple start.
function DecodeBuildResult([string]$raw) {
    $hex = if ($raw.StartsWith('0x')) { $raw.Substring(2) } else { $raw }
    $tuple = HexWord $hex 0

    $bytesOff = HexWord $hex $tuple
    $nodes = HexWord $hex ($tuple + 32)
    $codeBytes = HexWord $hex ($tuple + 64)
    $diagnostics = HexWord $hex ($tuple + 96)
    $errorsOff = HexWord $hex ($tuple + 128)

    $bytesLen = HexWord $hex ($tuple + $bytesOff)
    $machoHex = $hex.Substring(($tuple + $bytesOff + 32) * 2, $bytesLen * 2)

    $nErr = HexWord $hex ($tuple + $errorsOff)
    $errBase = $tuple + $errorsOff + 32
    $errors = @()
    for ($i = 0; $i -lt $nErr; $i++) {
        $rel = HexWord $hex ($errBase + $i * 32)
        $len = HexWord $hex ($errBase + $rel)
        $start = ($errBase + $rel + 32) * 2
        $errHex = $hex.Substring($start, $len * 2)
        $bytes = New-Object byte[] $len
        for ($k = 0; $k -lt $len; $k++) {
            $bytes[$k] = [Convert]::ToByte($errHex.Substring($k * 2, 2), 16)
        }
        $errors += [Text.Encoding]::UTF8.GetString($bytes)
    }

    return [pscustomobject]@{
        machoHex = $machoHex
        nodes = $nodes
        codeBytes = $codeBytes
        diagnostics = $diagnostics
        errors = $errors
    }
}

# ---- compile contracts -------------------------------------------------------

Write-Host "compiling contracts with native solc..."
$sw = [Diagnostics.Stopwatch]::StartNew()
& $forge build 2>&1 | Where-Object { $_ -match 'Compil|Solc|Error|error' } | ForEach-Object { Write-Host "  $_" }
if ($LASTEXITCODE -ne 0) { throw 'forge build failed' }
$buildMs = $sw.ElapsedMilliseconds

# ---- start anvil -------------------------------------------------------------

$port = 8546
$rpc = "http://127.0.0.1:$port"
$pk = '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'

$anvilProc = Start-Process -FilePath $anvil -ArgumentList @('--silent', '--port', "$port", '--disable-code-size-limit', '--disable-block-gas-limit') -PassThru -WindowStyle Hidden

try {
    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        & $cast chain-id --rpc-url $rpc 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Milliseconds 100
    }
    if (-not $ready) { throw 'anvil did not start' }

    # ---- deploy SolidifyAOT --------------------------------------------------

    Write-Host "deploying SolidifyAOT..."
    $deployRaw = & $forge create src/AOT.sol:SolidifyAOT --rpc-url $rpc --private-key $pk --broadcast --json 2>&1 | Out-String
    $deploy = $deployRaw | ConvertFrom-Json
    $addr = $deploy.deployedTo
    if (-not $addr) { throw "deployment failed: $deployRaw" }
    Write-Host "  deployed at $addr"

    # ---- targets -------------------------------------------------------------

    # Cache key includes the compiler itself, so stale outputs cannot hide changes.
    $compilerHash = ''
    $shaC = [Security.Cryptography.SHA256]::Create()
    foreach ($cf in (Get-ChildItem (Join-Path $root 'src') -Filter '*.sol' | Sort-Object Name)) {
        $compilerHash += Sha256Hex ([IO.File]::ReadAllBytes($cf.FullName))
    }

    $targets = if ($Files.Count) { $Files } else { (Get-ChildItem (Join-Path $root 'examples') -Filter '*.sld' | Sort-Object Name).FullName }
    $rows = @()
    foreach ($file in $targets) {
        $full = if ([IO.Path]::IsPathRooted($file)) { $file } else { Join-Path $root $file }
        if (-not (Test-Path $full)) { Write-Host "  missing: $file"; continue }
        $name = [IO.Path]::GetFileNameWithoutExtension($full)
        $expanded = Join-Path $cacheDir "expanded-$name.sld"
        & python (Join-Path $root 'tools/expand_uses.py') $full $expanded
        if ($LASTEXITCODE -ne 0) {
            # Drop stale output so failures cannot hide.
            $stale = Join-Path $outDir "$name.out"
            if (Test-Path $stale) { Remove-Item $stale }
            $rows += [pscustomobject]@{ name=$name; state='import error'; nodes=0; bytes=0; front=0; cc='mach-o' }
            continue
        }
        $src = [IO.File]::ReadAllBytes($expanded)
        $srcHash = Sha256Hex $src
        $out = Join-Path $outDir "$name.out"
        $cacheFile = Join-Path $cacheDir "$name.json"

        if (-not $StatsOut -and -not $NoCache -and (Test-Path $cacheFile) -and (Test-Path $out)) {
            $old = Get-Content $cacheFile -Raw | ConvertFrom-Json
            if ($old.srcHash -eq $srcHash -and $old.compilerHash -eq $compilerHash) {
                $rows += [pscustomobject]@{ name=$name; state='cached'; nodes=$old.nodes; bytes=$old.bytes; front=0; cc='mach-o' }
                continue
            }
        }

        # ---- compile AOT via eth_call ---------------------------------------

        $fsw = [Diagnostics.Stopwatch]::StartNew()
        $dataHex = '0x' + (BytesToHex $src)
        # The source can be larger than the Windows argv limit. Encode from a
        # file, then post the call as JSON instead of a command line.
        $argFile = Join-Path $cacheDir 'calldata-arg.txt'
        [IO.File]::WriteAllText($argFile, $dataHex)

        if ($StatsOut) {
            $calldata = & $cast calldata 'stats(bytes)' --file $argFile
            if ($LASTEXITCODE -ne 0) { throw "calldata encoding failed for $name" }
            $counts = DecodeU32Array (EthCall $calldata)
            $statsFile = Join-Path $StatsOut "$name.stats"
            [IO.File]::WriteAllText($statsFile, ($counts -join ' '))
            $rows += [pscustomobject]@{ name=$name; state='stats'; nodes=$counts.Count; bytes=0; front=$fsw.ElapsedMilliseconds; cc=$statsFile }
            continue
        }

        $calldata = & $cast calldata 'build(bytes)' --file $argFile
        if ($LASTEXITCODE -ne 0) { throw "calldata encoding failed for $name" }
        $d = DecodeBuildResult (EthCall $calldata)
        $frontMs = $fsw.ElapsedMilliseconds

        if ($d.diagnostics -gt 0) {
            # Drop stale output so failures cannot hide.
            if (Test-Path $out) { Remove-Item $out }
            $rows += [pscustomobject]@{ name=$name; state=("diag: " + $d.errors[0]); nodes=0; bytes=0; front=$frontMs; cc='mach-o' }
            continue
        }

        # ---- write Mach-O bytes --------------------------------------------

        $machoHex = $d.machoHex
        $machoBytes = New-Object byte[] ([int]($machoHex.Length / 2))
        for ($i = 0; $i -lt $machoBytes.Length; $i++) {
            $machoBytes[$i] = [Convert]::ToByte($machoHex.Substring($i * 2, 2), 16)
        }
        [IO.File]::WriteAllBytes($out, $machoBytes)

        @{ srcHash=$srcHash; compilerHash=$compilerHash; nodes=[int]$d.nodes; bytes=[int]$d.codeBytes } | ConvertTo-Json | Set-Content $cacheFile
        $rows += [pscustomobject]@{ name=$name; state='built'; nodes=[int]$d.nodes; bytes=[int]$d.codeBytes; front=$frontMs; cc='mach-o' }
    }

    Write-Host ''
    Write-Host "forge build: $buildMs ms"
    Write-Host ('program'.PadRight(15) + 'state'.PadRight(10) + 'nodes'.PadLeft(6) + 'bytes'.PadLeft(7) + 'front'.PadLeft(8) + '   cc')
    foreach ($r in $rows) {
        Write-Host ($r.name.PadRight(15) + $r.state.PadRight(10) + ([string]$r.nodes).PadLeft(6) +
            ([string]$r.bytes).PadLeft(7) + ([string]$r.front).PadLeft(8) + '   ' + $r.cc)
    }
}
finally {
    if ($anvilProc -and -not $anvilProc.HasExited) { Stop-Process -Id $anvilProc.Id -Force }
}
