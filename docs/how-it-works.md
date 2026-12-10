# How Solidify works

Solidify is a complete, from-scratch toolchain: lexer, parser, macro expander,
x86-64 assembler and Mach-O linker. There is no LLVM, no GCC, no external
assembler and no system linker in the build path. The bootstrap compiler is
written in Solidity and runs inside the EVM; the output is a native macOS
executable.

```
source.sld
   │
   ▼
Lexer.tokenize        tokens
   │
   ▼
Parser.parse          AST arena + diagnostics
   │
   ▼
Macro.expand          hygienic expansion
   │
   ▼
Asm.assemble          x86-64 code, fixups, strings, globals
   │
   ▼
Link.link             Mach-O 64 executable bytes
   │
   ▼
out/<name>.out
```

`src/AOT.sol` is the entry point. `build(bytes) -> Result` runs the pipeline and
returns the executable bytes plus counters and diagnostics. `tools/build-aot.ps1`
deploys the contract to a local anvil chain and calls it with `eth_call`.

## Front end

`src/Lexer.sol` turns bytes into tokens. Operators are longest-match (`<<=` before
`<<` before `<`), comments nest, and literals cover decimal/hex/binary/octal
integers, floats, chars and strings with escapes.

`src/Parser.sol` is a recursive-descent parser over a flat arena. Every AST node
is a fixed slot:

```solidity
struct Node {
    NodeKind kind;
    string text;     // identifier or literal spelling
    uint32 a, b, c, d;
    uint32[] kids;   // children in source order
}
```

`a`–`d` are kind-specific: for a `FuncDecl`, `b` is the body and `c` the type
parameters; for a `Call`, `a` is the callee and `b` a list of arguments. The
parser returns `(Arena, string[] problems)`. If there are problems, `build`
returns diagnostics instead of code.

The 45 canonical construct slots used by `stats(bytes)` are duplicated in
`tests/self_parse.sld`, which parses its own source in Solidify. `tools/parser-diff.ps1`
builds both front ends and compares the histograms.

## Native translator

`native/codegen.sld` and `native/macho.sld` are the assembler and linker
written in Solidify. `tests/self_translate.sld` drives them: it parses the
subset in `examples/hello_world.sld` (`$write` statements and `return`),
emits x86-64, links a Mach-O, and writes `out/self_hello.out`.
`tools/translator-diff.ps1` checks that file is byte-identical to the
bootstrap's `out/hello_world.out`. Full-AST codegen is the remaining step.

The backend is built for large inputs: labels live in a hash table that
doubles as it grows, strings/fixups/branches live in amortized word vectors
(`std/buf`), and the linker is a single pass that can stream its output to a
file (`macho_write_file`) instead of holding a second copy of the image.
Emission uses prebuilt templates (one copy plus pokes per statement) and
packed single-word fixups, which keeps per-statement work to a handful of
instructions. `tests/self_stress.sld` emits 120,000 statements and 2,000 functions through
this path; `tools/stress-translate.ps1` runs it with a raised emulator cap
(the default 5,000,000-instruction cap still applies to the regular suite).
Memory grows linearly with code size; every structure is amortized O(1) per
item, which is what makes multi-million-line inputs tractable.

## Macros

`src/Macro.sol` expands `macro name(args) => quote { ... };` after parsing and
before layout. `unquote(x)` marks a hole. Expansion is hygienic: bindings
introduced by a template are renamed so they cannot capture call-site names.
Macros can take block arguments, expand to statements or expressions, call other
macros, and appear inside methods.

## Assembler

`src/Asm.sol` walks the program and emits:

- a `_start` stub: `call main`, then the macOS `exit` syscall with `main`'s value;
- a bump allocator: `mmap` chunks of at least 1 MiB (larger when a single allocation needs more), 16-byte alignment;
- every free function as `name`;
- every `impl`/class method as `Owner.method` (static dispatch, no vtables).

The emitter keeps an `EmitState` with the code buffer, fixup sites, string
literals, global variable slots and the current function's local slot count.
Calls are emitted before all symbols are known, so call sites are recorded by
symbol hash and patched at the end.

### Calling convention

Arguments are pushed right-to-left; the caller drops `8 * n` bytes after the
call. The callee reads parameter `i` at `[rbp + 16 + 8*i]`. Locals live at
`[rbp - 8*(slot+1)]`. The return value is in `rax`.

The prologue is:

```
push rbp
mov  rbp, rsp
sub  rsp, <frame>
```

`<frame>` is not known until the body has been emitted, because expression
blocks (rescue handlers, match arms, loop bodies) can introduce locals. The
emitter patches the `sub rsp, imm32` immediate at the end of the function from
the actual slot count. This fixed an entire class of under-sized frames.

## Data layout

Every scalar, field, array element and enum payload is one 8-byte word.

| Value | Representation |
|---|---|
| array | heap pointer to `[len, elem0, elem1, ...]` |
| slice view | heap pointer to `[~len, root, start]` |
| struct/class | heap pointer to one word per field |
| enum | heap pointer to `[tag, payload0, ...]` |
| string literal | raw NUL-terminated bytes in `__data` |
| pointer | a word |

A negative first word tags a slice view. Nested views are flattened at creation
so `[~len, root, start]` always points at a normal array. Indexing, index stores,
compound assignment, `.len`, `$len`, `for ... in` and `$push` all normalize views.
Writes through a view reach the root array.

Globals, the heap cursor/limit and `__err` are 8-byte slots in `__data`. The heap
is anonymous `mmap`, so it never increases the executable's file size.

## Error model

`raise error.Code` stores a code in the global `__err` word, runs `after` /
`after_err` cleanups in reverse order, and returns. Every call site checks
`__err`; a nonzero value unwinds the caller after running its cleanups. `rescue
|e| { ... }` clears `__err` and binds the code. `after` runs on every exit;
`after_err` only on error paths. `?:` and `?` use the same mechanism.

## Linker

`src/Link.sol` writes a Mach-O 64-bit x86-64 executable:

- 32-byte `mach_header_64` with `MH_EXECUTE`;
- six load commands: `LC_SEGMENT_64`, `LC_MAIN`, `LC_LOAD_DYLINKER`,
  `LC_BUILD_VERSION`, `LC_SYMTAB`, `LC_DYSYMTAB`;
- one `__TEXT` segment mapping the whole file, with `__text` (code) and
  `__data` (string table followed by global slots) sections;
- `LC_MAIN` points at the `_start` stub.

All references are RIP-relative `rel32`. String fixups target an index into the
string table; variable fixups are tagged with `0xC0000000` and carry the slot
index. The linker computes final virtual addresses and patches each site. The
symbol table commands are present but empty: nothing is dynamically resolved.

`tools/check-macho.ps1` parses the header and sections back and checks sizes,
offsets, entry point and section flags.

## Build driver

`tools/build-aot.ps1`:

1. `tools/expand_uses.py` resolves `use "path";` recursively and writes one
   expanded source file per program;
2. `forge build` compiles the Solidity compiler with solc 0.8.24 (`via_ir = false`);
3. starts `anvil` on port 8546;
4. `forge create src/AOT.sol:SolidifyAOT` deploys it;
5. `cast calldata` encodes `build(bytes)` from the expanded file, avoiding the
   Windows command-line limit;
6. posts the calldata to `eth_call` over JSON-RPC;
7. decodes `(bytes macho, uint32 nodes, uint32 codeBytes, uint32 diagnostics,
   string[] errors)` and writes `out/<name>.out`.

`eth_call` is enough because the compiler is a pure/view function: no
transaction, no gas, no state. Expanded-source hashes cache each program. Use
`-NoCache` after changing the compiler, because the cache does not hash the
compiler.

## Testing

| Command | What it checks |
|---|---|
| `forge test` | 29 unit tests: lexer, parser, macros, checker, Mach-O, AOT pipeline |
| `tools/test-aot.ps1` | builds every `tests/*.sld`, runs it, expects exit 42 (`self_stress` is built but run only by the stress tool) |
| `tools/test-db.py` | TCP database: correctness, throughput, flood limit, oversize rejection |
| `tools/test-tour.ps1` | all 100 `examples/tour` programs return 42 |
| `tools/parser-diff.ps1` | native parser histogram matches the bootstrap |
| `tools/translator-diff.ps1` | native (`.sld`) translator output byte-identical to the bootstrap |
| `tools/stress-translate.ps1` | native assembler + linker on a 120k-line program (raised cap) |
| `tools/check-macho.ps1` | Mach-O header, load commands and sections |

`tools/run-macho.py` is a test-only x86-64 emulator (Unicorn). It maps the image
at `0x100000000`, starts at `LC_MAIN`, implements the macOS `mmap`, `read`,
`write`, `open`, `close` and `exit` syscalls, and caps execution at 5,000,000
instructions. It lets the full suite run on Windows and Linux; the produced
`.out` files still run natively on macOS.

## Limits

- Every build runs a checking pass (`src/Checker.sol`) after macro
  expansion. It reports undefined names and calls, wrong argument counts,
  assignment to immutable bindings, loop jumps outside loops, unknown
  match tags and fields, and literal type mismatches — with line numbers,
  before any code is emitted. It is deliberately conservative: when it
  cannot be sure, it stays quiet rather than guessing.
- solc's non-IR backend has a 16-slot stack limit. `via_ir` is deliberately
  forbidden (it needs far more RAM), so large emitters are split into small
  helper functions.
- `f64` arithmetic (`+ - * /`, comparisons, casts) lowers to SSE. Hex float literals
  read as `0.0`, and there is no float formatting in the standard library yet.
- String literals are raw NUL-terminated bytes; there is no length header yet.
- The native backend targets macOS x86-64. The EVM profile is a later phase.
