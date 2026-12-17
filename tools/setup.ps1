# Solidify VM toolchain setup for Windows.
#
# Builds our own C compilers and VMs from vm/ with gcc or clang
# (MinGW-w64 / LLVM-MinGW). Nothing is downloaded by this script: no
# Foundry, no solc, and no Unicorn. MSVC is not supported because the
# register VM uses pthreads.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$cc = $null
foreach ($name in @('gcc', 'clang')) {
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if ($cmd) { $cc = $cmd.Source; break }
}
if (-not $cc) {
    Write-Host 'error: no gcc or clang found on PATH.'
    Write-Host 'Install one of:'
    Write-Host '  winget install -e --id BrechtSanders.WinLibs.POSIX.UCRT'
    Write-Host '  winget install -e --id MartinStorsjo.LLVM-MinGW.UCRT'
    Write-Host 'or use MSYS2 mingw-w64-x86_64-gcc, then re-run this script.'
    exit 1
}
Write-Host "compiler: $cc"

$flags = @('-std=c11', '-O2', '-Wall', '-Wextra', '-s')
& $cc @flags -o vm\turboqs.exe vm\turboqs.c
if ($LASTEXITCODE -ne 0) { exit 1 }
& $cc @flags -o vm\turboqs_vm.exe vm\vm.c
if ($LASTEXITCODE -ne 0) { exit 1 }
& $cc @flags -pthread -o vm\rvm.exe vm\rvm.c
if ($LASTEXITCODE -ne 0) { exit 1 }
& $cc @flags -o vm\pevm.exe vm\pevm.c
if ($LASTEXITCODE -ne 0) { exit 1 }

$out = (& .\vm\rvm.exe examples\hello_std.sld) -join "`n"
if ($out -notmatch 'Hello from std/io') {
    Write-Host "smoke: rvm unexpected output: $out"
    exit 1
}
Write-Host 'smoke: rvm hello_std OK'

& .\vm\turboqs.exe examples\hello_world.sld -o "$env:TEMP\solidify-hello.out"
if ($LASTEXITCODE -ne 0) { exit 1 }
Write-Host 'smoke: turboqs Mach-O output OK'

& .\vm\pevm.exe examples\hello_world.sld -o "$env:TEMP\solidify-hello.exe"
if ($LASTEXITCODE -ne 0) { exit 1 }
Write-Host 'smoke: pevm PE output OK'

Write-Host ''
Write-Host 'Done. Binaries: vm\turboqs.exe vm\turboqs_vm.exe vm\rvm.exe vm\pevm.exe'
Write-Host 'Run a program:            vm\rvm.exe examples\fizzbuzz.sld'
Write-Host 'Compile macOS Mach-O:     vm\turboqs.exe prog.sld -o prog.out'
Write-Host 'Compile Windows PE:       vm\pevm.exe prog.sld -o prog.exe'
