#!/bin/sh
set -e
cd "$(dirname "$0")/.."
if nim c --hints:off --outdir:tools -o:tools/leakwatch tools/leakwatch.nim; then
  echo "leakwatch built with nim"
  exit 0
fi
cache="$HOME/.cache/nim/leakwatch_d"
if [ ! -d "$cache" ]; then
  echo "nim failed and no nimcache found" >&2
  exit 1
fi
gcc -w -fno-strict-aliasing -pthread -I"${PREFIX:-/data/data/com.termux/files/usr}/lib/nim/lib" -Itools \
  -o tools/leakwatch "$cache"/*.c -lm -ldl -lpthread
echo "leakwatch built via gcc fallback (nim C step unavailable on this host)"