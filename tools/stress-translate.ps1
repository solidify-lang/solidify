# Stress: native assembler + linker on a 120k-line program.
param([switch]$SkipBuild)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $root

if (-not $SkipBuild) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File tools/build-aot.ps1 `
        -NoCache -Files tests/self_stress.sld
    if ($LASTEXITCODE -ne 0) { throw 'stress build failed' }
}

# Default emulator cap is 5M for the regular suite. This run opts out.
& python tools/run-macho.py out/self_stress.out --expect 42 --max-instr 500000000
if ($LASTEXITCODE -ne 0) { throw 'stress run failed' }

python -c "
import struct, sys
b = open('out/stress_program.out', 'rb').read()
ok = b[:4] == bytes.fromhex('cffaedfe') and len(b) > 3000000
if not ok:
    sys.exit('bad stress output')
print(f'stress program: {len(b)} bytes')
"
if ($LASTEXITCODE -ne 0) { throw 'stress output check failed' }
Write-Host 'stress ok'
