# Solidify

[![ci](https://github.com/solidify-lang/solidify/actions/workflows/ci.yml/badge.svg)](https://github.com/solidify-lang/solidify/actions/workflows/ci.yml)

**A systems language with an explicit memory model, compiled from scratch to native x86-64 Mach-O.**

**[Website](https://solidify-lang.github.io) · [Specification](Solidify.md) · [Examples](examples/)**

Solidify is an experiment in building a complete language toolchain without borrowing a backend: its own lexer, parser, macro expander, x86-64 assembler and Mach-O linker. The bootstrap compiler is written in Solidity and runs off-chain; the long-term goal is a self-hosted compiler written in Solidify itself. It now includes source modules and a standard library written in Solidify.

```solidify
export func main() -> int {
    $write(1, "Hello, world!\n", 14);
    return 0;
}
```

## Why another language?

Solidify is built around a few uncompromising rules:

- **No invisible work.** No GC, no hidden allocations, no implicit conversions, no destructors.
- **Explicit cleanup.** `after` and `after_err` say exactly what runs on scope exit.
- **Word-sized data.** Scalars, fields, array elements and enum payloads are 8-byte words.
- **Static dispatch.** `impl` blocks compile to `Owner.method` symbols; there are no vtables.
- **Code as data.** Hygienic `macro ... => quote ...` expands before layout and codegen.
- **Batteries as source.** `std/io`, `std/str`, `std/math`, `std/mem`, `std/sort` and `std/assert` are ordinary Solidify files compiled by the same backend.
- **One obvious lowering.** Every construct maps to a small, documented x86-64 sequence.

## Quick start

### macOS, Linux, and Windows — our own toolchain (nothing to download)

The C compilers and VMs in `vm/` build with a single command per platform. No Foundry, no solc, and no Unicorn are involved: the VMs execute Solidify source directly (including `std/` modules), `vm/turboqs` emits macOS Mach-O binaries, and `vm/pevm` emits Windows PE binaries.

macOS and Linux (needs a C compiler: Xcode Command Line Tools on macOS, gcc/clang on Linux):

```sh
sh tools/setup.sh
vm/rvm examples/hello_std.sld
vm/rvm examples/fizzbuzz.sld
vm/turboqs examples/hello_world.sld -o hello_world.out   # Mach-O: runs on Intel Macs, and on Apple Silicon via Rosetta 2
vm/pevm examples/hello_world.sld -o hello_world.exe      # Windows PE32+ x86-64
```

Windows (needs gcc or clang from MinGW-w64 / LLVM-MinGW on PATH):

```powershell
powershell -NoProfile -File tools/setup.ps1
vm\rvm.exe examples\hello_std.sld
vm\pevm.exe examples\hello_world.sld -o hello_world.exe
```

The VM backend covers the language subset documented in `vm/README.md`. For the full language — arrays, structs, enums, macros, and every tour program — use the native pipeline below.

### Windows — full EVM pipeline

Prerequisites: Windows PowerShell, Python 3 with `unicorn` (`pip install unicorn`), and the native toolchain. One command downloads Foundry and solc 0.8.24 into `tools/bin/`:

```powershell
powershell -NoProfile -File tools/install-foundry.ps1
tools/bin/forge.exe test
powershell -NoProfile -File tools/build-aot.ps1 -Files examples/hello_world.sld
python tools/run-macho.py out/hello_world.out
```

Output:

```
Hello, world!
hello_world.out    exit=0
```

The produced `out/hello_world.out` is a real Mach-O 64-bit x86-64 executable for macOS.

## A taste of the language

```solidify
type Token = enum {
    Eof,
    Number(value: int),
};

func classify(t: Token) -> int {
    match t {
        Eof => { return 0; },
        Number(n) => { return n; },
        otherwise => { return -1; },
    }
}
```

```solidify
type Point = { x: int, y: int };

impl Point {
    func sum(self: *Point) -> int {
        return self.x + self.y;
    }
}

export func main() -> int {
    let p = Point { x: 20, y: 22 };
    return p.sum();          # static dispatch: Point.sum
}
```

```solidify
func parse(s: []const byte) -> int !! ParseError {
    if s.len == 0 { raise error.Empty; }
    return s[0];
}

export func main() -> int {
    let b = parse(bytes) rescue |e| {
        return 1;
    };
    return b;
}
```

```solidify
macro unless(cond, body) => quote {
    if not (unquote(cond)) { unquote(body); }
};
```

Slices are real views:

```solidify
let xs = [10, 20, 30, 40];
let view = xs[1..3];   # [~len, root, start]
view[1] = 99;          # writes through to xs[2]
```

Modules and the standard library are ordinary Solidify source:

```solidify
use "std/io";
use "std/math";
use "std/sort";

export func main() -> int {
    let mut xs = [9, 2, 7, 1];
    sort(xs);
    print_int(gcd(xs[3], 12));
    println("");
    return 42;
}
```

## How it works

```
source.sld
   │
   ▼
Lexer ──► Parser ──► AST arena ──► Macro expander
                                      │
                                      ▼
                              x86-64 assembler
                                      │
                                      ▼
                                Mach-O linker
                                      │
                                      ▼
                                  out/*.out
```

The bootstrap compiler is a Solidity contract (`SolidifyAOT`) called off-chain through `eth_call`. It returns code bytes, a string/data table, fixups and diagnostics; the local build script writes and executes the Mach-O. `use` imports are expanded by `tools/expand_uses.py` before compilation, since the EVM compiler cannot read files.

Read the full architecture in [docs/how-it-works.md](docs/how-it-works.md).

## Documentation

| Document | Contents |
|---|---|
| [Solidify.md](Solidify.md) | Complete language specification and design rationale |
| [docs/language.md](docs/language.md) | Practical syntax tour: types, control flow, errors, slices, generics, macros, modules, standard library |
| [docs/how-it-works.md](docs/how-it-works.md) | Compiler pipeline, ABI, assembler, Mach-O layout, testing |
| [docs/examples.md](docs/examples.md) | Catalog of the showcase and tour programs |

## Repository layout

```
src/        Solidity bootstrap: Lexer, Parser, Ast, Macro, Asm, Link, MachO, AOT
std/        standard library in Solidify: io, str, math, mem, sort, assert, buf
native/     assembler, linker and subset translator written in Solidify
tools/      build, test, emulator and parser-diff scripts
tests/      self-checking programs (exit 42 = success) and fixtures
examples/   9 showcase programs + examples/tour/ with 100 numbered programs
Solidify.md language specification
```

## Status

Implemented natively:

- functions, locals, recursion, calls, loops, `break`/`continue`
- structs, classes, methods, static `impl` dispatch, interfaces
- arrays, slices, real slice views, `$push` growth
- tagged enums, `match`, payload binding, `otherwise`
- `raise` / `rescue`, `after` / `after_err` cleanups, `?:` and `?`
- generics by type-argument erasure over the uniform word layout
- hygienic compile-time macros with block arguments
- `use` source modules, expanded by the driver with cycle detection
- standard library: `std/io`, `std/str`, `std/math`, `std/mem`, `std/sort`, `std/assert`, `std/buf`
- word intrinsics `$peek32/$poke32/$peek64/$poke64` for binary formats
- a Solidify-written translator (`native/`) whose Mach-O output is byte-identical to the bootstrap for the subset it covers
- `static` globals, `do while`, indexed `for`, integer/boolean `match`
- checked `+ - * / %`, explicit `as` casts, `$print` / `$println`, `$*_wrap`
- a checking pass on every build: undefined names/calls, arity, immutable assignment, plain type mismatches
- binary64 floats: literals, arithmetic, comparisons, integer casts
- bounds-checked array and slice indexing (traps instead of reading neighboring memory)
- a TCP key-value database in `db/` with rate limits, size caps, and flood protections
- Mach-O 64-bit x86-64 output with `LC_MAIN`

Not there yet: per-instantiation generics, full-AST native codegen, and the EVM profile. See [Solidify.md §11.3](Solidify.md#113-self-hosting-roadmap).

## Examples

- [examples/hello_world.sld](examples/hello_world.sld) — smallest runnable program
- [examples/hello.sld](examples/hello.sld) — `std/io` hello with `println`
- [examples/library_tour.sld](examples/library_tour.sld) — modules, sort, math, strings, `require`
- [examples/enums.sld](examples/enums.sld) — tagged unions and `match`
- [examples/errors.sld](examples/errors.sld) — error sets, `raise`, `rescue`
- [examples/shapes.sld](examples/shapes.sld) — interfaces and `impl`
- [examples/macros.sld](examples/macros.sld) — hygienic macros
- [examples/tour/](examples/tour/) — 100 self-checking programs, one feature each

Every tour program returns 42 when its checks pass.
