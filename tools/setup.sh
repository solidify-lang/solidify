#!/bin/sh
# Solidify VM toolchain setup for macOS and Linux.
#
# Builds our own C compilers and VMs from vm/. Nothing is downloaded:
# no Foundry, no solc, and no Unicorn. You only need a C compiler
# (Xcode Command Line Tools on macOS, gcc/clang on Linux) and make,
# with a direct-compile fallback when make is missing.
set -e
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT/vm"

OS=$(uname -s)
ARCH=$(uname -m)
echo "Solidify VM setup: $OS $ARCH"

CCBIN=${CC:-}
if [ -z "$CCBIN" ]; then
  if command -v gcc >/dev/null 2>&1; then CCBIN=gcc;
  elif command -v clang >/dev/null 2>&1; then CCBIN=clang;
  elif command -v cc >/dev/null 2>&1; then CCBIN=cc;
  fi
fi
if [ -z "$CCBIN" ]; then
  case "$OS" in
    Darwin)
      echo "error: no C compiler found. Install the Xcode Command Line Tools:"
      echo "  xcode-select --install"
      ;;
    *)
      echo "error: no C compiler found. Install one first, for example:"
      echo "  Debian/Ubuntu: sudo apt install gcc make"
      echo "  Fedora/RHEL:   sudo dnf install gcc make"
      echo "  Arch:          sudo pacman -S gcc make"
      ;;
  esac
  exit 1
fi
echo "compiler: $CCBIN"

CFLAGS="-std=c11 -O2 -Wall -Wextra -s"
if command -v make >/dev/null 2>&1; then
  JOBS=2
  if command -v nproc >/dev/null 2>&1; then JOBS=$(nproc);
  elif command -v sysctl >/dev/null 2>&1; then JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 2); fi
  make CC="$CCBIN" CFLAGS="$CFLAGS" clean
  make -j"$JOBS" CC="$CCBIN" CFLAGS="$CFLAGS"
else
  echo "make not found, compiling directly"
  "$CCBIN" $CFLAGS -o turboqs turboqs.c
  "$CCBIN" $CFLAGS -o turboqs_vm vm.c
  "$CCBIN" $CFLAGS -pthread -o rvm rvm.c
  "$CCBIN" $CFLAGS -o pevm pevm.c
fi

TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT

OUT=$(./rvm "$ROOT/examples/hello_std.sld")
case "$OUT" in
  *"Hello from std/io"*) echo "smoke: rvm hello_std OK" ;;
  *) echo "smoke: rvm unexpected output: $OUT"; exit 1 ;;
esac

./turboqs "$ROOT/examples/hello_world.sld" -o "$TMPD/hello_world.out" >/dev/null
if [ ! -s "$TMPD/hello_world.out" ]; then echo "smoke: turboqs produced no Mach-O"; exit 1; fi
echo "smoke: turboqs Mach-O output OK"

./pevm "$ROOT/examples/hello_world.sld" -o "$TMPD/hello_world.exe" >/dev/null
if [ ! -s "$TMPD/hello_world.exe" ]; then echo "smoke: pevm produced no PE"; exit 1; fi
echo "smoke: pevm PE output OK"

echo ""
echo "Done. Binaries: vm/turboqs vm/turboqs_vm vm/rvm vm/pevm"
echo "Run a program:            vm/rvm examples/fizzbuzz.sld"
echo "Compile macOS Mach-O:     vm/turboqs prog.sld -o prog.out   (runs on Intel Macs, and on Apple Silicon via Rosetta 2)"
echo "Compile Windows PE:       vm/pevm prog.sld -o prog.exe"
