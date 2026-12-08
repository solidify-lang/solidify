# Solidify AOT build driver — native tools only.
#
#   forge build  -> native solc compiles the compiler contracts
#   anvil        -> local EVM, eth_call only (no gas, no transactions)
#   cast         -> encode the call, decode the compiler Result
#   zig cc       -> C -> native executable, ahead of time
#
# Usage:  powershell -File tools/aot.ps1 [-Bench] [-NoCache] [-Files a.sld,b.sld]

param(
    [string[]]$Files = @(),
    [switch]$Bench,
    [switch]$NoCache
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$cacheDir = Join-Path $root '.solidify-cache'
$outDir = Join-Path $root 'out'
New-Item -ItemType Directory -Force -Path $cacheDir, $outDir | Out-Null

function Resolve-Tool([string]$name) {
    $local = Join-Path $root "tools/bin/$name.exe"
    if (Test-Path $local) { return $local }
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $foundry = Join-Path $env:LOCALAPPDATA "Temp/opencode/foundry/bin/$name.exe"
    if (Test-Path $foundry) { return $foundry }
    throw "missing tool: $name (install Foundry and Zig)"
}

$forge = Resolve-Tool 'forge'
$cast  = Resolve-Tool 'cast'
$anvil = Resolve-Tool 'anvil'
$zig   = Resolve-Tool 'zig'

function Sha256Hex([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    return -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
}
function BytesToHex([byte[]]$b) { -join ($b | ForEach-Object { $_.ToString('x2') }) }
function HexToBytes([string]$h) {
    if ($h.StartsWith('0x')) { $h = $h.Substring(2) }
    $out = New-Object byte[] ([int]($h.Length / 2))
    for ($i = 0; $i -lt $out.Length; $i++) {
        $out[$i] = [Convert]::ToByte($h.Substring($i * 2, 2), 16)
    }
    return $out
}
function CEscape([string]$s) {
    return ($s -replace '\\', '\\\\' -replace '"', '\"' -replace "`n", '\n' -replace "`r", '\r' -replace "`t", '\t')
}

# ---- bytecode decoding ---------------------------------------------------------

function Decode-Ops([byte[]]$code) {
    $ops = New-Object 'System.Collections.Generic.List[object]'
    $p = 0
    while ($p -lt $code.Length) {
        $at = $p
        $op = [int]$code[$p]; $p++
        $arg = $null
        if ($op -in @(2, 22, 23, 24, 29)) {
            $arg = [int]$code[$p] + 256 * [int]$code[$p+1] + 65536 * [int]$code[$p+2] + 16777216 * [int]$code[$p+3]
            $p += 4
        } elseif ($op -in @(3, 6, 7, 27)) {
            $len = [int]$code[$p] + 256 * [int]$code[$p+1] + 65536 * [int]$code[$p+2] + 16777216 * [int]$code[$p+3]
            $p += 4
            $arg = [Text.Encoding]::UTF8.GetString($code, $p, $len)
            $p += $len
        } elseif ($op -eq 4) {
            $arg = [int]$code[$p]; $p++
        }
        $ops.Add([pscustomobject]@{ at = $at; op = $op; arg = $arg })
    }
    return $ops
}

$runtime = @'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

typedef enum { K_INT, K_STR, K_BOOL, K_NONE, K_REC } K;
typedef struct { K k; int64_t i; const char *s; } V;

static V st[4096];
static int sp = 0;
#define PUSH(v) (st[sp++] = (v))
#define POP()  (st[--sp])

static V vi(int64_t x) { V v = {K_INT, x, 0}; return v; }
static V vs(const char *s) { V v = {K_STR, 0, s}; return v; }
static V vb(int x) { V v = {K_BOOL, x, 0}; return v; }
static V vn(void) { V v = {K_NONE, 0, 0}; return v; }
static V vr(void) { V v = {K_REC, 0, 0}; return v; }
static int truth(V v) {
  return v.k == K_BOOL ? v.i != 0 : v.k == K_INT ? v.i != 0 :
         v.k == K_STR && v.s && *v.s;
}

static struct { const char *n; V v; } gv[512];
static int ngv = 0;
static V getv(const char *n) {
  for (int i = 0; i < ngv; i++) if (!strcmp(gv[i].n, n)) return gv[i].v;
  return vn();
}
static void setv(const char *n, V v) {
  for (int i = 0; i < ngv; i++) if (!strcmp(gv[i].n, n)) { gv[i].v = v; return; }
  if (ngv < 512) { gv[ngv].n = n; gv[ngv++].v = v; }
}

#define BIN(op) do { V b_ = POP(), a_ = POP(); PUSH(vi(a_.i op b_.i)); } while (0)
#define CMP(op) do { V b_ = POP(), a_ = POP(); PUSH(vb(a_.i op b_.i)); } while (0)

'@

function Emit-C($d) {
    $code  = HexToBytes $d[4]
    $ops   = Decode-Ops $code
    $fns   = @($d[5])
    $addrs = @($d[6]) | ForEach-Object { [int]$_ }
    $args  = @($d[7]) | ForEach-Object { [int]$_ }
    $prms  = @($d[8])
    $starts = @($d[9]) | ForEach-Object { [int]$_ }

    $used = @{}
    $syms = @()
    foreach ($name in $fns) {
        $sym = 'sf_' + ($name -replace '[^A-Za-z0-9_]', '_')
        $n = 1
        while ($used.ContainsKey($sym)) { $sym = 'sf_' + ($name -replace '[^A-Za-z0-9_]', '_') + "_$n"; $n++ }
        $used[$sym] = $true
        $syms += $sym
    }

    $halt = $null
    foreach ($o in $ops) { if ($o.op -eq 26) { $halt = $o.at; break } }
    $sorted = @($addrs | Sort-Object)
    $addrToSym = @{}
    for ($i = 0; $i -lt $fns.Count; $i++) { $addrToSym[[int]$addrs[$i]] = $syms[$i] }

    $sb = [Text.StringBuilder]::new()
    [void]$sb.Append($runtime)

    for ($i = 0; $i -lt $fns.Count; $i++) {
        $start = [int]$addrs[$i]
        $end = if ($i + 1 -lt $sorted.Count) { [int]$sorted[$i+1] } else { if ($halt -ne $null) { [int]$halt } else { $code.Length } }
        $body = @($ops | Where-Object { $_.at -ge $start -and $_.at -lt $end })
        $targets = @{}
        foreach ($o in $body) {
            if ($o.op -in @(22, 23, 24) -and $o.arg -ge $start -and $o.arg -lt $end) { $targets[[int]$o.arg] = $true }
        }

        [void]$sb.AppendLine("static V $($syms[$i])(void) {")
        $argc = [int]$args[$i]
        $pstart = [int]$starts[$i]
        for ($k = $argc - 1; $k -ge 0; $k--) {
            [void]$sb.AppendLine(('  setv("{0}", POP());' -f (CEscape $prms[$pstart+$k])))
        }
        foreach ($o in $body) {
            if ($targets.ContainsKey([int]$o.at)) { [void]$sb.AppendLine("L$($o.at): ;") }
            $a = $o.arg
            switch ([int]$o.op) {
                0  { break }                                                     # Nop
                1  { [void]$sb.AppendLine('  (void)POP();'); break }
                2  { [void]$sb.AppendLine("  PUSH(vi($a));"); break }
                3  { [void]$sb.AppendLine(('  PUSH(vs("{0}"));' -f (CEscape $a))); break }
                4  { [void]$sb.AppendLine("  PUSH(vb($([int]($a -ne 0))));"); break }
                5  { [void]$sb.AppendLine('  PUSH(vn());'); break }
                6  { [void]$sb.AppendLine(('  PUSH(getv("{0}"));' -f (CEscape $a))); break }
                7  { [void]$sb.AppendLine(('  setv("{0}", POP());' -f (CEscape $a))); break }
                8  { [void]$sb.AppendLine('  BIN(+);'); break }
                9  { [void]$sb.AppendLine('  BIN(-);'); break }
                10 { [void]$sb.AppendLine('  BIN(*);'); break }
                11 { [void]$sb.AppendLine('  BIN(/);'); break }
                12 { [void]$sb.AppendLine('  BIN(%);'); break }
                13 { [void]$sb.AppendLine('  { V a_ = POP(); PUSH(vi(-a_.i)); }'); break }
                14 { [void]$sb.AppendLine('  { V a_ = POP(); PUSH(vb(!truth(a_))); }'); break }
                15 { break }                                                     # Deref
                16 { [void]$sb.AppendLine('  CMP(==);'); break }
                17 { [void]$sb.AppendLine('  CMP(!=);'); break }
                18 { [void]$sb.AppendLine('  CMP(<);'); break }
                19 { [void]$sb.AppendLine('  CMP(<=);'); break }
                20 { [void]$sb.AppendLine('  CMP(>);'); break }
                21 { [void]$sb.AppendLine('  CMP(>=);'); break }
                22 { [void]$sb.AppendLine("  goto L$a;"); break }
                23 { [void]$sb.AppendLine("  if (!truth(POP())) goto L$a;"); break }
                24 {
                    $t = $addrToSym[[int]$a]
                    if ($t) { [void]$sb.AppendLine("  $t();") } else { [void]$sb.AppendLine('  PUSH(vn());') }
                    break
                }
                25 { [void]$sb.AppendLine('  return st[sp - 1];'); break }
                26 { break }
                27 { [void]$sb.AppendLine('  { (void)POP(); (void)POP(); PUSH(vs("")); }'); break }
                28 { [void]$sb.AppendLine('  { V i_ = POP(), a_ = POP(); PUSH(vi(0)); (void)i_; (void)a_; }'); break }
                29 { [void]$sb.AppendLine("  { for (int z_ = 0; z_ < $a; z_++) (void)POP(); PUSH(vr()); }"); break }
                32 { [void]$sb.AppendLine('  PUSH(vn());'); break }             # unresolved external call
                default { [void]$sb.AppendLine('  fprintf(stderr, "solidify trap\n"); exit(1);'); break }
            }
        }
        [void]$sb.AppendLine('  return st[sp - 1];')
        [void]$sb.AppendLine('}')
        [void]$sb.AppendLine()
    }

    $mainSym = $null
    for ($i = 0; $i -lt $fns.Count; $i++) { if ($fns[$i] -eq 'main') { $mainSym = $syms[$i] } }
    [void]$sb.AppendLine('int main(void) {')
    if ($mainSym) { [void]$sb.AppendLine("  $mainSym();") }
    [void]$sb.AppendLine('  V r_ = sp > 0 ? POP() : vn();')
    [void]$sb.AppendLine('  return r_.k == K_INT ? (int)r_.i : 0;')
    [void]$sb.AppendLine('}')
    return $sb.ToString()
}

# ---- build ---------------------------------------------------------------------

$sw = [Diagnostics.Stopwatch]::StartNew()
$ms = New-Object IO.MemoryStream
Get-ChildItem (Join-Path $root 'src') -Filter '*.sol' | Sort-Object Name | ForEach-Object {
    $b = [IO.File]::ReadAllBytes($_.FullName)
    $ms.Write($b, 0, $b.Length)
}
$contractHash = Sha256Hex $ms.ToArray()
$ms.Dispose()
$hashFile = Join-Path $cacheDir 'contracts.hash'
$skipBuild = -not $NoCache -and (Test-Path $hashFile) -and
             ((Get-Content $hashFile -Raw).Trim() -eq $contractHash)
if ($skipBuild) {
    Write-Host 'contracts: cached (skipped forge build)'
    $buildMs = 0
} else {
    Write-Host 'building compiler contracts with native solc...'
    & $forge build 2>&1 | Where-Object { $_ -match 'Compil|Solc|Error|error' } | ForEach-Object { Write-Host "  $_" }
    if ($LASTEXITCODE -ne 0) { throw 'forge build failed' }
    $contractHash | Set-Content $hashFile
    $buildMs = $sw.ElapsedMilliseconds
}

$port = 8546
$rpc = "http://127.0.0.1:$port"
$pk = '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'
$anvilProc = Start-Process -FilePath $anvil -ArgumentList @('--silent', '--port', "$port", '--disable-code-size-limit') -PassThru -WindowStyle Hidden

try {
    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        & $cast chain-id --rpc-url $rpc 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Milliseconds 100
    }
    if (-not $ready) { throw 'anvil did not start' }

    $deployRaw = & $forge create src/Compiler.sol:SolidifyCompiler --rpc-url $rpc --private-key $pk --broadcast --json 2>&1 | Out-String
    $deploy = $deployRaw | ConvertFrom-Json
    $addr = $deploy.deployedTo
    if (-not $addr) { throw "deployment failed: $deployRaw" }

    $sig = 'compileAot(bytes)((uint32,uint32,uint32,string[],bytes,string[],uint32[],uint32[],string[],uint32[]))'

    $targets = if ($Files.Count) { $Files } else { (Get-ChildItem (Join-Path $root 'examples') -Filter '*.sld' | Sort-Object Name).FullName }
    $rows = @()
    foreach ($file in $targets) {
        $full = if ([IO.Path]::IsPathRooted($file)) { $file } else { Join-Path $root $file }
        if (-not (Test-Path $full)) { Write-Host "  missing: $file"; continue }
        $name = [IO.Path]::GetFileNameWithoutExtension($full)
        $src = [IO.File]::ReadAllBytes($full)
        $srcHash = Sha256Hex $src
        $exe = Join-Path $outDir "$name.exe"
        $cacheFile = Join-Path $cacheDir "$name.json"

        if (-not $NoCache -and (Test-Path $cacheFile) -and (Test-Path $exe)) {
            $old = Get-Content $cacheFile -Raw | ConvertFrom-Json
            if ($old.srcHash -eq $srcHash) {
                $rows += [pscustomobject]@{ name=$name; state='cached'; nodes=$old.nodes; bytes=$old.bytes; front=0; native=0; cc=$old.cc }
                continue
            }
        }

        $fsw = [Diagnostics.Stopwatch]::StartNew()
        $dataHex = '0x' + (BytesToHex $src)
        $calldata = & $cast calldata 'compileAot(bytes)' $dataHex
        $resultHex = & $cast call $addr $calldata --rpc-url $rpc
        if ($LASTEXITCODE -ne 0) { throw "cast call failed for $name" }
        $decoded = & $cast decode-abi --json $sig $resultHex 2>&1 | Out-String
        $j = $decoded | ConvertFrom-Json
        if (-not $j.success) { throw "decode failed for $name : $decoded" }
        $d = $j.data[0]
        $frontMs = $fsw.ElapsedMilliseconds

        if (@($d[3]).Count -gt 0) {
            $rows += [pscustomobject]@{ name=$name; state=("diag: " + $d[3][0]); nodes=0; bytes=0; front=$frontMs; native=0; cc='-' }
            continue
        }

        $cSource = Emit-C $d
        $cFile = Join-Path $cacheDir "$name.c"
        [IO.File]::WriteAllText($cFile, $cSource)

        $nsw = [Diagnostics.Stopwatch]::StartNew()
        & $zig cc -O1 -o $exe $cFile 2>&1 | ForEach-Object { Write-Host "  cc: $_" }
        if ($LASTEXITCODE -ne 0) { throw "native compile failed for $name" }
        $nativeMs = $nsw.ElapsedMilliseconds

        @{ srcHash=$srcHash; nodes=[int]$d[1]; bytes=[int]$d[2]; cc='zig cc' } |
            ConvertTo-Json | Set-Content $cacheFile
        $rows += [pscustomobject]@{ name=$name; state='built'; nodes=[int]$d[1]; bytes=[int]$d[2]; front=$frontMs; native=$nativeMs; cc='zig cc' }
    }

    Write-Host ''
    Write-Host "forge build: $buildMs ms"
    Write-Host ('program'.PadRight(15) + 'state'.PadRight(10) + 'nodes'.PadLeft(6) + 'bytes'.PadLeft(7) + 'front'.PadLeft(8) + 'native'.PadLeft(8) + '   cc')
    foreach ($r in $rows) {
        Write-Host ('{0,-15}{1,-10}{2,6}{3,7}{4,8}{5,8}   {6}' -f
            $r.name, $r.state, $r.nodes, $r.bytes, $r.front, $r.native, $r.cc)
    }

    if ($Bench -and $targets.Count -gt 0) {
        $full = if ([IO.Path]::IsPathRooted($targets[0])) { $targets[0] } else { Join-Path $root $targets[0] }
        $hex = '0x' + (BytesToHex ([IO.File]::ReadAllBytes($full)))
        $cd = & $cast calldata 'compileAot(bytes)' $hex
        $samples = @()
        for ($i = 0; $i -lt 5; $i++) {
            $b = [Diagnostics.Stopwatch]::StartNew()
            & $cast call $addr $cd --rpc-url $rpc | Out-Null
            $samples += $b.ElapsedMilliseconds
        }
        $avg = [math]::Round((($samples | Measure-Object -Average).Average), 1)
        Write-Host ''
        Write-Host "front-end eth_call avg over 5 runs: $avg ms  [$($samples -join ', ')]"
    }
}
finally {
    if ($anvilProc -and -not $anvilProc.HasExited) { Stop-Process -Id $anvilProc.Id -Force }
}
