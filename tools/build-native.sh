#!/bin/sh
# Fast native compile with our own C toolchain (no Foundry/solc/Unicorn):
# Solidify source -> macOS Mach-O (default) or Windows PE (--pe).
#
# Usage: sh tools/build-native.sh [--pe] file.sld [-o output]
# Default output: out/<name>.out (or out/<name>.exe with --pe).
set -e
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

pe=0
src=""
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --pe) pe=1; shift ;;
    -o) out=$2; shift 2 ;;
    *) src=$1; shift ;;
  esac
done
if [ -z "$src" ]; then
  echo "usage: sh tools/build-native.sh [--pe] file.sld [-o output]" >&2
  exit 1
fi
case "$src" in
  /*) ;;
  *) src="$ROOT/$src" ;;
esac
base=${src##*/}
base=${base%.sld}
mkdir -p "$ROOT/out"

if [ "$pe" = 1 ]; then
  tool="$ROOT/vm/pevm"
  [ -n "$out" ] || out="$ROOT/out/$base.exe"
  if [ ! -x "$tool" ]; then make -C "$ROOT/vm" pevm; fi
else
  tool="$ROOT/vm/turboqs"
  [ -n "$out" ] || out="$ROOT/out/$base.out"
  if [ ! -x "$tool" ]; then make -C "$ROOT/vm" turboqs; fi
fi

t0=$(date +%s%N 2>/dev/null || echo 0)
"$tool" "$src" -o "$out"
t1=$(date +%s%N 2>/dev/null || echo 0)
case "$t0$t1" in
  *N*) ;;
  *)
    if [ "$t1" -gt "$t0" ] 2>/dev/null; then
      echo "compiled in $(( (t1 - t0) / 1000000 )) ms -> $out"
    fi
    ;;
esac
