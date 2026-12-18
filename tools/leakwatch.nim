import std/[os, osproc, strutils, sequtils, sets, algorithm]

const
  helpText = """leakwatch - memory-safety gate for the Solidify C toolchain
usage: leakwatch selftest
       leakwatch check [--cc NAME] [--src DIR] [--bin DIR] [--suite NAME]
                       [--baseline FILE] [--dump-baseline] [--ubsan-only]
                       [--engines stack|reg|both] [programs...]
       leakwatch parse FILE
"""
  turboqsSuite = @[
    "arith.sld", "testsimple.sld", "fizz.sld", "fib.sld", "fact.sld",
    "hello2.sld", "iftest.sld", "mod.sld", "bench.sld", "stdtest.sld",
    "dyn.sld", "sorttest.sld", "manyargs.sld", "opt.sld", "lcg.sld",
    "sieve.sld", "systems.sld", "extmain.sld"]
  solidifySuite = @[
    "examples/hello_world.sld", "examples/hello_std.sld", "examples/fizzbuzz.sld",
    "examples/hello.sld", "examples/systems.sld", "examples/extmain.sld",
    "tour/001_hello.sld", "tour/023_gcd.sld", "tour/029_fib.sld",
    "tour/041_struct_basic.sld", "tour/053_class_basic.sld",
    "tour/066_array_literal.sld", "tour/076_array_bubble.sld",
    "tour/095_matrix.sld"]
  canaryUaf = """
#include <stdlib.h>
int main(void) { int *p = malloc(4 * sizeof(int)); free(p); p[0] = 1; return p[0]; }
"""
  canaryLeak = """
#include <stdlib.h>
int main(void) { int *p = malloc(64 * sizeof(int)); p[0] = 1; return 0; }
"""
  canaryOvf = """
#include <stdint.h>
int main(void) { volatile int64_t x = INT64_MAX; x += 1; return (int)(x & 1); }
"""

type
  Engine = object
    name: string
    bin: string
  Finding = object
    kind: string
    site: string
    detail: string
    program: string
    engine: string

proc die(msg: string) =
  stderr.writeLine("leakwatch: " & msg)
  quit(2)

proc sh(cmd: string): tuple[txt: string, code: int] =
  let (o, c) = execCmdEx(cmd, options = {poUsePath, poStdErrToStdOut})
  (txt: o, code: c)

proc clip(s: string, n: int): string =
  if s.len > n: s[0 ..< n] else: s

proc which(cc: string): string =
  for cand in [cc, "gcc", "cc", "clang"]:
    let (o, c) = sh("command -v " & cand & " >/dev/null 2>&1 && echo yes")
    if c == 0 and o.strip() == "yes": return cand
  die("no C compiler found (tried " & cc & ", gcc, cc, clang)")

proc canary(dir, name, src, cc, flags, expect: string): bool =
  let cfile = dir / name & ".c"
  writeFile(cfile, src)
  let built = sh(cc & " -std=c11 -g -O1 " & flags & " -o " & dir / name & " " & cfile)
  if built.code != 0:
    echo "  canary " & name & ": build failed"
    return false
  putEnv("ASAN_OPTIONS", "detect_leaks=1")
  putEnv("UBSAN_OPTIONS", "print_stacktrace=1")
  let ran = sh(dir / name)
  if ran.txt.contains(expect):
    echo "  canary " & name & ": ok"
    return true
  let outLines = ran.txt.strip().splitLines()
  let firstLine = if outLines.len > 0: outLines[0] else: "<none>"
  echo "  canary " & name & ": NOT DETECTED (output: " & clip(firstLine, 100) & ")"
  false

proc selftest(cc: string): tuple[asan, lsan, ubsan: bool] =
  let dir = getTempDir() / "leakwatch-selftest"
  createDir(dir)
  echo "sanitizer selftest (compiler: " & cc & ")"
  let asanOk = canary(dir, "canary_uaf", canaryUaf, cc,
                      "-fsanitize=address", "AddressSanitizer")
  var lsanOk = false
  if asanOk:
    lsanOk = canary(dir, "canary_leak", canaryLeak, cc,
                    "-fsanitize=address", "LeakSanitizer")
  let ubsanOk = canary(dir, "canary_ovf", canaryOvf, cc,
                       "-fsanitize=undefined -fno-sanitize-recover=undefined",
                       "runtime error")
  echo "ASAN=" & (if asanOk: "ok" else: "broken") &
       " LSAN=" & (if lsanOk: "ok" else: "broken") &
       " UBSAN=" & (if ubsanOk: "ok" else: "broken")
  (asanOk, lsanOk, ubsanOk)

proc normalize(msg: string): string =
  const hexd = "0123456789abcdefABCDEF"
  var r = ""
  var i = 0
  while i < msg.len:
    let c = msg[i]
    if c == '0' and i + 1 < msg.len and msg[i + 1] == 'x':
      i += 2
      while i < msg.len and msg[i] in hexd: inc i
      r.add("0xN")
    elif c in {'0'..'9'}:
      while i < msg.len and msg[i] in {'0'..'9'}: inc i
      r.add("N")
    else:
      r.add(c)
      inc i
  clip(r.strip(), 90)

proc frameFunc(line: string): string =
  let ix = line.find(" in ")
  if ix < 0: return "-"
  var j = ix + 4
  while j < line.len and line[j] notin {' ', '\t', '/'}: inc j
  if j == ix + 4: return "-"
  line[ix + 4 ..< j]

proc parseReport(output, program, engine: string): seq[Finding] =
  result = @[]
  var inDirect = false
  for line in output.splitLines():
    if line.contains("ERROR: AddressSanitizer:"):
      inDirect = false
      var site = "-"
      let ix = line.find("ERROR: AddressSanitizer: ")
      if ix >= 0:
        var d = line[ix + 25 .. ^1]
        for stopper in [" on address", " at pc", " is", " on unknown"]:
          let k = d.find(stopper)
          if k >= 0: d = d[0 ..< k]
        site = normalize(d)
      result.add(Finding(kind: "asan", site: site, detail: clip(line.strip(), 200),
                         program: program, engine: engine))
    elif line.contains("LeakSanitizer: detected memory leaks"):
      inDirect = false
    elif line.contains("Direct leak of"):
      inDirect = true
    elif line.contains("Indirect leak of"):
      inDirect = false
    elif line.contains("runtime error:"):
      var site = "undefined behavior"
      let ix = line.find("runtime error: ")
      if ix >= 0: site = normalize(line[ix + 15 .. ^1])
      result.add(Finding(kind: "ubsan", site: site, detail: clip(line.strip(), 200),
                         program: program, engine: engine))
    elif inDirect and line.contains("#0 0x"):
      let fn = frameFunc(line)
      if fn != "-":
        result.add(Finding(kind: "lsan", site: fn, detail: clip(line.strip(), 200),
                           program: program, engine: engine))
      else:
        inDirect = false

proc loadBaseline(path: string): HashSet[string] =
  result = initHashSet[string]()
  if fileExists(path):
    for line in readFile(path).splitLines():
      let s = line.strip()
      if s.len == 0 or s[0] == '#': continue
      result.incl(s.splitWhitespace()[0])
  else:
    echo "note: baseline " & path & " not found - treating as empty"

proc buildEngine(cc, srcDir, binDir, flags, name, source: string): Engine =
  let outBin = binDir / name
  echo "building " & name & " (" & source & ", " & flags & ")"
  let built = sh(cc & " -std=c11 -g -O1 " & flags & " -o " & outBin & " " & srcDir / source)
  if built.code != 0:
    die("failed to build " & name & ":\n" & built.txt)
  Engine(name: name, bin: outBin)

proc check(ccIn, srcDir, binDir, baselinePath, suiteName: string,
           ubsanOnly: bool, enginesWanted: string,
           dumpBaseline: bool, progs: seq[string]) =
  let cc = which(ccIn)
  let st = selftest(cc)
  var flags = ""
  let useAsan = st.asan and not ubsanOnly
  let useUbsan = st.ubsan
  if not useAsan and not useUbsan:
    die("no usable sanitizer runtime on this host; run `leakwatch check` in CI (ubuntu)")
  if useAsan: flags &= " -fsanitize=address,undefined -fno-sanitize-recover=undefined"
  elif useUbsan:
    echo "warning: ASan/LSan unavailable here - running UBSan-only (leak gating needs CI)"
    flags &= " -fsanitize=undefined -fno-sanitize-recover=undefined"
  createDir(binDir)
  var engines: seq[Engine] = @[]
  if enginesWanted in ["stack", "both"]:
    engines.add(buildEngine(cc, srcDir, binDir, flags, "lw_stack", "vm.c"))
  if enginesWanted in ["reg", "both"]:
    engines.add(buildEngine(cc, srcDir, binDir, flags & " -pthread", "lw_reg", "rvm.c"))
  if engines.len == 0:
    engines.add(buildEngine(cc, srcDir, binDir, flags, "lw_stack", "vm.c"))

  var programs: seq[string] = progs
  if programs.len == 0:
    if suiteName == "solidify":
      programs = solidifySuite
    else:
      programs = turboqsSuite
      if dirExists("typecheck"):
        for kind, path in walkDir("typecheck"):
          if path.endsWith(".sld"): programs.add(path)
  programs = programs.filterIt(fileExists(it))
  if programs.len == 0:
    die("no programs to run (looked in " & getCurrentDir() & ")")

  putEnv("ASAN_OPTIONS", "detect_leaks=1:halt_on_error=0")
  putEnv("UBSAN_OPTIONS", "print_stacktrace=1")
  putEnv("LSAN_OPTIONS", "")

  var all: seq[Finding] = @[]
  for eng in engines:
    for p in programs:
      let ran = sh("./" & eng.bin & " " & p)
      let fs = parseReport(ran.txt, p, eng.name)
      all.add(fs)
      let tag = if fs.len == 0: "ok" else: $fs.len & " finding(s)"
      echo "  " & eng.name & "  " & p & "  exit=" & $ran.code & "  " & tag
      for f in fs:
        echo "      [" & f.kind & "] " & f.site & "  (" & clip(f.detail, 110) & ")"

  var bugs: seq[Finding] = @[]
  var leaks: seq[Finding] = @[]
  for f in all:
    if f.kind == "lsan": leaks.add(f)
    else: bugs.add(f)
  let baseline = loadBaseline(baselinePath)
  var newSites = initHashSet[string]()
  for f in leaks:
    if not baseline.contains(f.site): newSites.incl(f.site)

  if dumpBaseline:
    var sites = initHashSet[string]()
    for f in leaks: sites.incl(f.site)
    var lines: seq[string] = @[]
    for s in sites.toSeq.sorted(): lines.add(s)
    writeFile(baselinePath, lines.join("\n") & "\n")
    echo "wrote baseline with " & $sites.len & " site(s) to " & baselinePath
    quit(0)

  echo ""
  echo "== leakwatch report =="
  echo "engines: " & engines.mapIt(it.name).join(", ") &
       "   programs: " & $programs.len &
       "   asan=" & (if useAsan: "yes" else: "no") &
       "   ubsan=" & (if useUbsan: "yes" else: "no")
  echo "bugs/UB: " & $bugs.len & "   leak findings: " & $leaks.len &
       "   new leak sites: " & $newSites.len
  if bugs.len > 0:
    echo "FAIL - sanitizer bugs present:"
    for b in bugs:
      echo "  [" & b.engine & "/" & b.program & "] " & b.kind & ": " & b.site
    quit(1)
  if newSites.len > 0:
    echo "FAIL - leak sites not in baseline:"
    for s in newSites.toSeq.sorted():
      let n = leaks.filterIt(it.site == s).len
      echo "  " & s & " (" & $n & " report(s))"
    echo "if these are intentional process-lifetime allocations, add them to " &
         baselinePath & " (or run with --dump-baseline)"
    quit(1)
  echo "PASS - no bugs; leak sites all known"

proc main() =
  let a = commandLineParams()
  if a.len == 0 or a[0] in ["-h", "--help", "help"]:
    stdout.write(helpText)
    quit(0)
  case a[0]
  of "selftest":
    let cc = which(if a.len > 1: a[1] else: "gcc")
    discard selftest(cc)
  of "parse":
    if a.len < 2: die("parse needs a log file")
    let fs = parseReport(readFile(a[1]), a[1], "-")
    for f in fs: echo "[" & f.kind & "] " & f.site & "  " & clip(f.detail, 110)
    echo "parsed " & $fs.len & " finding(s)"
  of "check":
    var cc = getEnv("CC", "gcc")
    var srcDir = "."
    var binDir = "build-lw"
    var baselinePath = "lsan-baseline.txt"
    var suiteName = "turboqs"
    var ubsanOnly = false
    var enginesWanted = "both"
    var dumpBaseline = false
    var progs: seq[string] = @[]
    var i = 1
    while i < a.len:
      case a[i]
      of "--cc": inc i; cc = a[i]
      of "--src": inc i; srcDir = a[i]
      of "--bin": inc i; binDir = a[i]
      of "--baseline": inc i; baselinePath = a[i]
      of "--suite": inc i; suiteName = a[i]
      of "--engines": inc i; enginesWanted = a[i]
      of "--dump-baseline": dumpBaseline = true
      of "--ubsan-only": ubsanOnly = true
      else: progs.add(a[i])
      inc i
    check(cc, srcDir, binDir, baselinePath, suiteName, ubsanOnly,
          enginesWanted, dumpBaseline, progs)
  else:
    stderr.write(helpText)
    die("unknown mode '" & a[0] & "'")

main()