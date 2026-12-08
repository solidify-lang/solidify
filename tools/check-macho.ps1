param([string[]]$Files = @())
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $Files.Count) { $Files = (Get-ChildItem (Join-Path $root 'out') -Filter '*.out' | Sort-Object Name).FullName }
$fail = 0
foreach ($f in $Files) {
    $full = if ([IO.Path]::IsPathRooted($f)) { $f } else { Join-Path $root $f }
    $b = [IO.File]::ReadAllBytes($full)
    $name = [IO.Path]::GetFileName($full)
    $u32 = { param($o) [BitConverter]::ToUInt32($b, $o) }
    $u64 = { param($o) [BitConverter]::ToUInt64($b, $o) }
    $magic = & $u32 0
    $cpu = & $u32 4
    $filetype = & $u32 12
    $ncmds = & $u32 16
    $sizeofcmds = & $u32 20
    $ok = $true
    $notes = @()
    if ($magic -ne [Convert]::ToUInt32('feedfacf', 16)) { $ok = $false; $notes += "bad magic 0x{0:x8}" -f $magic }
    if ($cpu -ne 0x01000007) { $ok = $false; $notes += "bad cputype" }
    if ($filetype -ne 2) { $ok = $false; $notes += "not MH_EXECUTE" }
    if (32 + $sizeofcmds -gt $b.Length) { $ok = $false; $notes += "cmds overflow file" }

    $off = 32
    $entry = -1
    $sections = @()
    for ($i = 0; $i -lt $ncmds; $i++) {
        if ($off + 8 -gt $b.Length) { $ok = $false; $notes += "cmd $i out of range"; break }
        $cmd = & $u32 $off
        $cmdsize = & $u32 ($off + 4)
        if ($cmdsize -lt 8 -or $off + $cmdsize -gt $b.Length) { $ok = $false; $notes += "cmd $i bad size $cmdsize"; break }
        switch ($cmd) {
            0x19 {
                $vmaddr = & $u64 ($off + 24)
                $vmsize = & $u64 ($off + 32)
                $fileoff = & $u64 ($off + 40)
                $filesize = & $u64 ($off + 48)
                $nsects = & $u32 ($off + 64)
                $segname = -join ([Text.Encoding]::ASCII.GetString($b, $off + 8, 16).TrimEnd([char]0))
                $sectOff = $off + 72
                for ($s = 0; $s -lt $nsects; $s++) {
                    $sn = -join ([Text.Encoding]::ASCII.GetString($b, $sectOff, 16).TrimEnd([char]0))
                    $sg = -join ([Text.Encoding]::ASCII.GetString($b, $sectOff + 16, 16).TrimEnd([char]0))
                    $saddr = & $u64 ($sectOff + 32)
                    $ssize = & $u64 ($sectOff + 40)
                    $soff = & $u32 ($sectOff + 48)
                    $flags = & $u32 ($sectOff + 64)
                    $sections += [pscustomobject]@{ seg=$sg; sect=$sn; addr=$saddr; size=$ssize; off=$soff; flags=$flags }
                    if ($soff + $ssize -gt $b.Length) { $ok = $false; $notes += "$sn exceeds file" }
                    $sectOff += 80
                }
                if ($fileoff + $filesize -gt $b.Length) { $ok = $false; $notes += "segment $segname exceeds file" }
                if ($segname -ne '__TEXT') { $notes += "segment name '$segname'" }
            }
            0x28 {
                $entry = & $u64 ($off + 8)
                if ($entry -ge $b.Length) { $ok = $false; $notes += "entry $entry beyond EOF" }
            }
            0x0f {
                $strOff = & $u32 ($off + 8)
                $path = -join ([Text.Encoding]::ASCII.GetString($b, $off + $strOff, [Math]::Min(32, $cmdsize - $strOff)).Split([char]0)[0])
                if ($path -ne '/usr/lib/dyld') { $ok = $false; $notes += "dylinker '$path'" }
            }
            0x32 { }
            0x2 { }
            0xb { }
            default { $notes += ("cmd 0x{0:x} size {1}" -f $cmd, $cmdsize) }
        }
        $off += $cmdsize
    }
    if ($off -ne 32 + $sizeofcmds) { $ok = $false; $notes += "cmds end $off != $((32 + $sizeofcmds))" }
    if ($entry -lt 0) { $ok = $false; $notes += "no LC_MAIN" }
    $state = if ($ok) { 'OK' } else { 'FAIL' }
    if (-not $ok) { $fail++ }
    Write-Host ("{0,-12} {1,-5} size={2,-5} ncmds={3} entry=0x{4:x} {5}" -f $name, $state, $b.Length, $ncmds, $entry, ($notes -join '; '))
    foreach ($s in $sections) {
        Write-Host ("  {0,-8} {1,-8} addr=0x{2:x} size={3} off={4} flags=0x{5:x8}" -f $s.seg, $s.sect, $s.addr, $s.size, $s.off, $s.flags)
    }
}
if ($fail -gt 0) { exit 1 }
