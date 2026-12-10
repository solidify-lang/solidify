# Examples

Every program here is self-checking: `main` returns 42 when its assertions hold,
or a small diagnostic value when one fails. The build produces a real Mach-O
x86-64 executable, and the compiler checks the program first — undefined names,
bad calls, and type mismatches are reported before anything runs.
`tools/run-macho.py` runs the output under emulation on non-macOS hosts.

## Showcase programs

| File | What it shows |
|---|---|
| [`hello_world.sld`](../examples/hello_world.sld) | the smallest runnable program: `$write` and an exit status |
| [`hello.sld`](../examples/hello.sld) | the intended `std/io` hello: `println` and a clean exit |
| [`hello_std.sld`](../examples/hello_std.sld) | importing `std/io` and printing a line |
| [`library_tour.sld`](../examples/library_tour.sld) | modules, `sort`, `sum`, `gcd`, string helpers and `require` |
| [`fizzbuzz.sld`](../examples/fizzbuzz.sld) | loops, branches and a helper function |
| [`shapes.sld`](../examples/shapes.sld) | interfaces, `impl` blocks and static dispatch |
| [`enums.sld`](../examples/enums.sld) | tagged enums, payloads and `match` |
| [`errors.sld`](../examples/errors.sld) | error sets, `raise`, `rescue`, `after` |
| [`macros.sld`](../examples/macros.sld) | hygienic `quote` / `unquote` macros |
| [`arena.sld`](../examples/arena.sld) | a bump arena built on arrays, structs and classes |

`hello.sld` is the intended `std/io` spelling and now builds and prints through
the real standard library. `library_tour.sld` is the broader tour: it imports
five modules, sorts an array, checks invariants and prints the result.

## The 100-program tour

`examples/tour/` contains 100 numbered programs, each focused on one feature.
The full annotated table is in [`examples/tour/README.md`](../examples/tour/README.md).

| Range | Theme |
|---|---|
| 001–010 | lexical basics: arithmetic, variables, operators, chars, strings |
| 011–025 | control flow: `if`, `while`, `loop`, `for`, ranges, `break`, `continue` |
| 026–040 | functions and recursion, from factorials to Ackermann |
| 041–052 | structs: literals, nested fields, pointers, arrays of structs |
| 053–065 | classes and methods, including composition and class-level functions |
| 066–080 | arrays: indexing, `.len`, `$push`, searching, sorting |
| 081–092 | pointers, `$alloc`, `$peek8`/`$poke8`, `$copy`, files and stdout |
| 093–100 | algorithms and capstone programs: sieve, RPN, tokenizer, ledger |

## Running one

From the compiler repository:

```powershell
powershell -NoProfile -File tools/build-aot.ps1 -NoCache -Files examples/tour/001_hello.sld
python tools/run-macho.py out/001_hello.out --expect 42
```

On macOS the output is directly executable:

```sh
./out/001_hello.out
echo $?   # 42
```

## Running everything

```powershell
powershell -NoProfile -File tools/test-aot.ps1 -NoCache
powershell -NoProfile -File tools/test-tour.ps1
```
