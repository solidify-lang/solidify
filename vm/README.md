# Solidify VM backend

This directory adopts the turboQS C virtual machines as an alternative
execution backend for Solidify. Programs run directly from source through
our own lexer, parser, bytecode compiler, and interpreter — no PowerShell,
no Foundry, and no EVM are involved.

## Build and run

```sh
cc -O2 -pthread -o vm/rvm vm/rvm.c
./vm/rvm examples/hello_std.sld
./vm/rvm examples/fizzbuzz.sld
```

or through the helper script:

```sh
sh tools/run-vm.sh examples/hello_world.sld
```

Two engines share the parser in `vm.c`:

- `vm.c` — the original stack VM (`turboqs_vm`).
- `rvm.c` — the register VM: 32/256 virtual registers, three-address
  instructions, immediate operands, fused compare-and-branch, and an
  optional thread pool for large recursive calls.

## Standard library

`use "std/io"`, `use "std/str"`, `use "std/math"`, and `use "std/assert"`
are expanded from `stdlib_data.h`, generated from the `std/` sources in
this repository. Intrinsics supported by the VM include `$write`, `$print`,
`$println`, `$peek8/$poke8`, `$peek32/$poke32`, `$peek64/$poke64`, `$alloc`,
`$copy`, `$len`, `$exit`, and the wrapping arithmetic intrinsics.

## Supported subset

Functions and recursion, `let` (including `mut`), assignments and compound
assignments, `if`/`else if`/`else`, stepped `while`, `do ... while`, `for`
over ranges, `break`/`continue`, arithmetic and comparison operators
(including word operators `and`/`or`), string literals, and the intrinsics
listed above.

Now supported in both C VMs: dynamic arrays with literals, indexing,
slicing, `.len`, indexed assignment (`xs[i] = v`, `xs[i] += v`), string
indexing and concatenation, `for` over ranges and arrays (including
`for i, v in xs`), assignments and compound assignments, stepped
`while`, `do ... while`, `break`/`continue`, and calls with up to 12
arguments in the register VM. The standard library modules `std/io`,
`std/str`, `std/math`, `std/sort`, `std/mem`, and `std/assert` work,
including sorting a dynamic array in place.

Now supported by both C VMs: type declarations with fields, classes
with methods, `impl` blocks for static dispatch, enums with tagged
payloads and exhaustive `match`, pointer dereference and address-of
(`&var`, `&arr[i]`, `&rec.field`), and static globals with an
initializer pass. See `examples/systems.sld` for a program that
exercises all of them; both engines produce identical output.

The full 100-program tour (`examples/tour/`) runs byte-identical on
both engines: `not`/`and`/`or`, `~` complement, character (`'A'`,
`'\n'`, `'\x41'`) and hexadecimal (`0x601`) literals, `loop` with
`break`/`continue`, `$push` (returns a new one-element-longer array),
type-name constructors and static class methods (`Pair.new(20, 22)`,
`Math.triple(14)`), functions returning structs/enums (the register VM
preserves value kinds across calls, including through its task pool),
forward and mutually recursive functions, nested struct field writes
(`o.inner.v += 2`), and external modules.

## Native compiler (`solid.c`)

`solid` is a cc-style native compiler sharing this front end: it lowers
the AST straight to static AArch64 ELF machine code (no libc, raw
syscalls) and runs on Android/Linux arm64. 111 tour/example programs
match both VMs byte-for-byte on stdout and exit code: control flow,
functions and recursion, strings, structs and classes (literals, fields,
methods, `*T` pointer receivers), arrays (literals, bounds-checked
indexing, `lo..hi` slices, for-each, `$push`), pointers (`&`/`*`),
file I/O, `std/io`, `std/str`, `std/math`. The entry stub mmaps its own
arena and stack, so binaries depend on nothing from the loader.
Static globals, enums/`match` and the x86-64 Mach-O/PE/ELF backends
are next.

Output binaries are extremely lightweight: hello-world compiles to a
9 KB static ELF with no libc and raw syscalls. On Android the measured
RSS (~2.8 MB under the Termux shell, ~1.0 MB clean) is entirely the
platform's — Android routes every native executable through
`linker64`, and the shell `LD_PRELOAD`s ~1.8 MB of its own machinery
into every dynamic process. Interpreter-less ~100 KB-class binaries
come with the x86-64 static backends on desktop.

```sh
gcc -std=c11 -O2 -o solid vm/solid.c
./solid examples/fizzbuzz.sld -o fizzbuzz && ./fizzbuzz
```

## Static type checker

Both engines now run a type checker (`checkProgram` in `vm.c`, shared
by `rvm.c`) after parsing and before execution. Annotated code is
checked strictly: `let` initializers, return values, call arguments
(including method receivers and enum payloads), struct-literal fields,
and assignments must agree with the declared type. Unknown fields,
undefined values, unknown `match` variants, and mixed-type comparisons
are rejected with `file:line:col: type error: ...` on stderr and a
nonzero exit status, so neither VM will run an ill-typed program.

Checking is deliberately lenient where Solidify's model is dynamic:
unannotated values are wildcards, `str` and `[]byte` (and byte
pointers) interoperate, pointers support integer arithmetic, the
literal `0` assigns to any pointer, records auto-reference to
`*Record` parameters, class methods are resolved with or without an
explicit `self`, and `$`-prefixed intrinsic calls are unchecked.

## External modules

Besides the embedded `std/` modules, `use` accepts file paths resolved
against the entry file's directory (or absolute). Modules may use other
modules and are deduplicated by resolved path; see
`examples/extmain.sld`, `examples/extlib.sld`, and `examples/extsub.sld`.

## Performance and memory

Both engines are lean by construction: AST nodes are ~270 bytes with
growable child lists (no fixed per-node arrays), variable access in the
stack VM compiles to direct frame-slot indexing, the register VM reuses
dead registers per statement (functions of 5000+ statements compile),
and the type checker allocates its scope tables on demand. The stack VM
also runs a superinstruction pass after codegen — fused
compare-and-branch, loop-iterator steps, compound assigns, and constant
stores — making tight `while`/`for` loops up to 2.5x faster and, on
loop-centric code, faster than the register VM (5M-iteration
accumulator: 4.76 s -> 1.93 s vs the register VM's 2.80 s; outputs
byte-identical across the whole corpus). The runtime is lazy: the value
stack starts at 12 KB and doubles on demand (not 1.57 MB up front), and
the register VM's worker pool spawns on the first parallel-eligible
call (not at startup). A hello-world run peaks at ~3.3 MB RSS including
libc; the VM binaries are 93 KB (stack) and 139 KB (register),
stripped. In the toolchain repository, `BENCH.md` and `make bench`
carry current measurements and a small `membench` RSS/time harness.

Known limits: the register VM encodes operands in 8 bits, so a function
cannot hold more than 255 simultaneously live registers (no spilling);
the stack VM allows 512 locals per frame.

Not yet supported by the C VM parsers: generics, macros, and modules
beyond `std/`; file I/O intrinsics (`$open`/`$read` are stubs
returning -1). For those programs use the native compiler pipeline
(`tools/build-aot.ps1`) or the browser interpreter, which implement
the full language.

## Parallel execution

`rvm` can run large recursive calls on multiple cores:

```sh
./vm/rvm examples/fizzbuzz.sld
RVM_THREADS=1 ./vm/rvm bench.sld   # force sequential
RVM_PAR_MIN=24 ./vm/rvm bench.sld  # spawn threshold
```

Frames are thread-local and the task queue is lock-free. On
affinity-restricted devices (for example four efficiency cores) the gain
is neutral; on unrestricted multicore hardware it scales with cores.

## One-command setup

macOS/Linux: `sh tools/setup.sh` builds all four binaries in `vm/`
(`turboqs`, `turboqs_vm`, `rvm`, `pevm`) with gcc/clang and runs smoke
tests. Windows: `powershell -NoProfile -File tools/setup.ps1` does the
same with MinGW gcc/clang. Neither script downloads anything.

## Footprint

All four tools together are about 167 KB on disk (stripped), allocate
their buffers sized to the input instead of multi-megabyte statics
(under 1 MB BSS each, except `pevm` at about 3 MB for its output
buffers), build in a few seconds, and need no downloads. Peak resident
memory while compiling or running a program is at the platform
runtime floor, far below a typical Rust toolchain installation.

## Fast native compile

`tools/build-native.sh prog.sld` compiles to `out/<name>.out` (macOS
Mach-O) and `tools/build-native.sh --pe prog.sld` to `out/<name>.exe`
(Windows PE), building the needed tool first if missing. On Windows use
`tools/build-native.ps1` (add `-Pe` for PE output). Measured on the
development device, a hello-world program compiles end-to-end in
about 20 ms (process-startup dominated), and the whole four-tool
toolchain is 167 KB built from source with nothing downloaded.

## Optimizer

The shared C front end folds constant expressions and applies algebraic
identities at the AST level before either VM compiles the program. The
register backend additionally uses immediate operands (including
commutative left-literal forms like `48 + digit`), strength reduction
(multiplication/shift by constants), fused compare-and-branch, fused
adjusted-argument calls, and fused return operations.

## Versus C

Interleaved benchmarks on the development device (minimum wall time,
identical results): fib(27) — C 8.4 ms, register VM 22.4 ms, stack VM
40.8 ms; 2M-iteration LCG — C 9.2 ms, register VM 65.2 ms, stack VM
138.4 ms; sieve x200 — C 6.2 ms, register VM 21.2 ms, stack VM 28.7 ms.
(These stack-VM numbers predate the superinstruction pass; since then
recursion is ~5% faster and tight loops up to 2.5x faster.)
Native C is faster because it has no instruction dispatch; the VMs
trade that for portability, a 167 KB total toolchain footprint, and
about 20 ms end-to-end compile latency.

## Vim / Neovim support

A full editor plugin lives in `contrib/vim/`:

- `ftdetect` — `.sld` files are detected as `sld` (overriding Scheme).
- `syntax` — keywords, types, intrinsics (`$write`, `$peek8`, ...),
  function definitions and calls, capitalized type names, decimal/hex/
  binary/octal integers, floats, strings/chars with escapes, nested
  block comments, and operators.
- `ftplugin` — `#` comments, 4-space indent, and `:compiler sld`.
- `compiler` — `:make` compiles the current file with
  `tools/build-native.sh` to a Mach-O binary next to it; diagnostics
  carry `file:line:col` and land in the quickfix list (`:copen`).

Install with vim-plug:

```vim
Plug 'solidify-lang/solidify', {'rtp': 'contrib/vim'}
```

or manually with `set rtp+=~/solidify/contrib/vim` before
`filetype plugin on` and `syntax on`. The same files work in Neovim.
