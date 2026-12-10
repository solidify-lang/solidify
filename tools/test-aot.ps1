# Build every programs in tests/ and execute the Mach-O output in the
# x86-64 emulator. This is the regression suite for the native backend.
param(
    [switch]$NoCache,
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $root

$expect = @{
    params      = 42
    locals      = 42
    recursion   = 42
    nested      = 42
    while       = 42
    compound    = 42
    loop        = 42
    continue    = 42
    for         = 42
    for_control = 42
    struct      = 42
    struct_fields = 42
    struct_ptr  = 42
    struct_nested = 42
    array       = 42
    array_for   = 42
    array_push  = 42
    array_struct = 42
    array_mut   = 42
    peek        = 42
    file        = 42
    io          = 0
    class_basic = 42
    class_mut   = 42
    class_new   = 42
    class_two   = 42
    self_lex    = 42
    self_parse  = 42
    string_nul  = 42
    'not'       = 42
    macro_unless  = 42
    macro_expr    = 42
    macro_swap    = 42
    macro_repeat  = 42
    macro_nested  = 42
    macro_forward = 42
    macro_class   = 42
    macro_block   = 42
    macro_control = 42
    macro_capture = 42
    macro_hygiene_args = 42
    enum_match    = 42
    impl_dispatch = 42
    error_cleanup = 42
    slice_view    = 42
    generics_erase = 42
    do_while      = 42
    static_global = 42
    for_indexed   = 42
    print         = 42
    casts_wrap    = 42
    modules       = 42
    stdlib        = 42
    match_int     = 42
    buf           = 42
    word_mem      = 42
    self_translate = 42
    kv            = 42
    float         = 42
    bounds_ok     = 42
}

$files = Get-ChildItem (Join-Path $root 'tests') -Filter '*.sld' | Sort-Object Name

# Built but not run here: needs a raised instruction cap. See stress-translate.ps1.
$skipRun = @{ self_stress = $true }

if (-not $SkipBuild) {
    $list = ($files | ForEach-Object { "tests/$($_.Name)" }) -join ','
    $buildArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', (Join-Path $root 'tools/build-aot.ps1'),
        '-Files', $list
    )
    if ($NoCache) { $buildArgs += '-NoCache' }
    & powershell @buildArgs
    if ($LASTEXITCODE -ne 0) { throw 'AOT build failed' }
}

$fail = 0
foreach ($f in $files) {
    $name = [IO.Path]::GetFileNameWithoutExtension($f.Name)
    if ($skipRun.ContainsKey($name)) {
        continue
    }
    $pyArgs = @((Join-Path $root 'tools/run-macho.py'), (Join-Path $root "out/$name.out"))
    if ($expect.ContainsKey($name)) {
        $pyArgs += @('--expect', [string]$expect[$name])
    }
    & python @pyArgs
    if ($LASTEXITCODE -ne 0) { $fail++ }
}

if ($fail -gt 0) {
    Write-Host "$fail AOT test(s) failed"
    exit 1
}
Write-Host 'all AOT tests passed'
