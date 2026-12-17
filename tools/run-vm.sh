#!/bin/sh
# Build the C register VM and run a Solidify program through it.
# Usage: sh tools/run-vm.sh [file.sld]
set -e
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="$ROOT/vm/rvm"
if command -v gcc >/dev/null 2>&1; then CC=gcc; else CC=cc; fi
"$CC" -std=c11 -O2 -pthread -o "$BIN" "$ROOT/vm/rvm.c"
FILE=${1:-"$ROOT/examples/hello_std.sld"}
"$BIN" "$FILE"
