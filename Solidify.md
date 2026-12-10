# Solidify

*A small language for people who want to know what the machine is doing.*

Spec v0.7 — this is the whole language, in one file.

> v0.1 wore somebody else's clothes. This version has its own syntax: `func` instead of `fn`,
> `let mut` instead of `var`, `$`-prefixed intrinsics, `!!` for error unions, and `after`
> instead of `defer`. It also grows class-free OOP: plain data types plus interfaces and
> implementations. Nothing about the memory model got softer.
>
> v0.4 adds hygienic compile-time macros (`macro`, `quote`, `unquote`): libraries can add
> syntax without a compiler change, and expansion still happens before any runtime cost.
>
> v0.5 grows the language outward: source modules (`use`), a standard library written in
> Solidify, checked arithmetic by default, explicit integer casts, top-level `static` globals,
> `do { ... } while`, indexed iteration, and NUL-terminated `$print` / `$println`. The surface
> is still small and the runtime is still the same bump allocator over syscalls.
>
> v0.6 hardens what exists: a checking pass runs on every build (undefined names and calls,
> wrong argument counts, immutable assignment, plain type mismatches), parser and macro
> expansion are depth- and step-bounded so hostile input gets diagnostics instead of stack
> overflows, integer literals saturate instead of overflowing, and the allocator maps at
> least the requested size. It also adds socket intrinsics (`$socket`, `$bind`, `$listen`,
> `$accept`, `$fcntl`, `$select`, `$gettimeofday`) — enough to write `db/server.sld`, a TCP
> key-value store with rate limits and flood caps, in the language itself.
>
> v0.7 fills in the remaining everyday gaps: the full set of compound assignments
> (`&=`, `|=`, `^=`, `<<=`, `>>=`), binary64 floats that actually compute (literals,
> `+ - * /`, comparisons, unary `-`, and casts to/from integers, lowered to SSE), and
> bounds-checked array and slice indexing that traps instead of reading neighboring
> memory. The checker also gained a literal division-by-zero diagnostic.

---

## 1. What this is for

Solidify targets kernels, drivers, emulators, codecs, compilers, and the parts of a game engine
where you care about the exact bytes. It is not a scripting language and it is not trying to be
safe by holding your hand. It is trying to be *legible*: reading the source should tell you
where memory came from, who owns it, what happens on failure, and what an overflow does.

The four rules:

1. **No invisible work.** No GC, no hidden allocations, no implicit conversions, no destructors.
2. **No undefined behavior.** Bad operations trap. If you want wrapping arithmetic, write
   `$add_wrap(a, b)`. The default is a trap, and that default is a language rule, not a flag.
3. **A small core.** There is no `class`, no inheritance, no exceptions, no closures, no operator
   overloading, no borrow checker, and no preprocessor.
4. **The programmer picks.** Allocator, layout, alignment, calling convention, error set, and
   dispatch strategy are all written down in the source.

---

## 2. Lexical structure

```
# line comment

/* block comment, /* nestable */ */
```

Identifiers: `[A-Za-z_][A-Za-z0-9_]*`. Non-ASCII identifiers are rejected; this is a systems
language, not a text processor. Source is UTF-8, strings are bytes.

Literals:

| Kind | Form | Type |
|---|---|---|
| integer | `0`, `42`, `0xff`, `0b1010`, `0o17`, `1_000`, `'A'` | inferred from context |
| float | `1.0`, `3.14e-2`, `0x1.8p+2` | `f32`/`f64` from context |
| string | `"hi\n"` | `[]const byte` |
| boolean | `true`, `false` | `bool` |
| none | `none` | `?T` |

A numeric literal that does not fit its context is a compile error. No silent truncation.

Statement terminator is `;`. Blocks are `{ ... }`.

Keywords (34):

```
func  let   mut   static  type   class  macro  quote  unquote  interface  impl
for   any   if    else    while  loop   match  otherwise  break  continue
return after after_err raise  rescue  export  use   self
enum  as    not   true    false  none
```

The EVM profile (§14) adds no keywords. Persistent state, call context and logs are ordinary
values and library functions over explicit `$` intrinsics, so they stay visible in the source.

### Operators

```
+  -  *  /  %          (checked; overflow traps)
== != < <= > >=
and or not
& | ^ ~ << >>
= += -= *= /= %=
->   =>   ..   ?   ?:  !!  !
```

Prefix `!` is error lifting (like `try` elsewhere). `$name(...)` is always an intrinsic, never
a user function.

---

## 3. Types

Primitive: `void bool byte i8 i16 i32 i64 i128 u8 u16 u32 u64 u128 u64 int uint f32 f64 usize isize`

`int`/`uint` are the target word size; `usize`/`isize` are their pointer-width aliases.

Constructors:

| Syntax | Meaning |
|---|---|
| `*T` / `*const T` | pointer, writable / read-only pointee |
| `[N]T` | array of `N`, `N` is compile-time known |
| `[]T` / `[]const T` | slice: pointer plus runtime length |
| `(T, U)` | tuple |
| `?T` | `T` or `none` |
| `T !! E` | error union: value `T`, or an error from set `E` |
| `T!!` | error union with compiler-inferred error set |
| `any I` | interface object: data pointer plus vtable |
| `Name[T]` | generic type application |
| `enum { ... }` | tagged union |

Error sets are named declarations:

```
errors IOError = { NotFound, Denied, BrokenPipe };
```

Error values are `error.NotFound`. They are plain values. There are no exceptions, no stack
unwinding, and no hidden error state.

### Constness

`const` qualifies the pointee, not the binding. Bindings use `let` (immutable) or `let mut`
(mutable). Assigning to a `let` binding is a compile error. Writing through `*const T` is a
compile error. There is no top-level `const` keyword for values; use `static` when you need
compile-time evaluation.

```
let p: *const Point = &origin;   # ok
p.x = 3.0;                       # compile error
```

### Conversions

None are implicit, with four exceptions: a literal that fits, `none` into `?T`, `T` into `?T`,
and widening one error set into a larger one.

- `x as U` — truncating numeric conversion in the bootstrap: narrowing masks or sign-extends,
  widening preserves the value. It never range-checks; write an explicit test when the range
  matters. Casting to or from `f64` converts numerically instead of reinterpreting bits.
- `$bitcast(U, x)` — reinterpret bits; sizes must match.
- `$intcast(x)`, `$floatcast(x)`, `$ptrcast(p)` — documented special cases, all explicit.

---

## 4. OOP: classes, types, interfaces

This is the part people usually get wrong, so it gets its own section.

Solidify separates the three things a class usually glues together, and lets you combine them
explicitly:

| Concern | Solidify construct |
|---|---|
| state | `class` or `type` — a plain record |
| behavior | methods inside a `class`, or `impl` functions written against a type |
| contract | `interface` — a set of signatures |

A `class` is a nominal record with methods. It is Solidify's syntax, not Solidity's: there is
no `contract`, `constructor`, `this`, `storage`, `payable`, `event`, or `emit`.

```solidify
class Counter {
    n: int;

    # class-level function; no implicit allocation and no constructor keyword
    func new() -> Counter {
        return Counter { n: 0 };
    }

    func bump(self: *Counter, by: int) {
        self.n += by;
    }

    func value(self: *Counter) -> int {
        return self.n;
    }
}

let mut c = Counter.new();
c.bump(2);
let n = c.value();
```

- `self` is an ordinary first parameter, written explicitly. Dot syntax is only sugar:
  `c.bump(2)` calls `Counter.bump(c, 2)`.
- Dispatch is static. There is no vtable, no virtual method, and no inheritance; composition is
  a field. `Counter.new()` is an ordinary class-level function, not a special constructor.
- `class` fields are private to the module that declares them; `export` marks a field public.
- `type` stays data-only. Use it when you want bytes with no attached behavior. `impl` still
  attaches behavior to an existing type:

The rest of this section shows the same behavior expressed with `type` + `interface` + `impl`:

```solidify
type Circle = {
    r: f64,
};

interface Shape {
    area(self) -> f64;
    describe(self) -> []const byte;
}

impl Shape for Circle {
    func area(self: *const Circle) -> f64 {
        return 3.141592653589793 * self.r * self.r;
    }

    func describe(self: *const Circle) -> []const byte {
        return "circle";
    }
}
```

Notes on that:

- `type` declares bytes and nothing else. No methods live inside it, no constructor is implied.
  You write `func make_circle(r: f64) -> Circle` when you want a constructor.
- Interface signatures omit `func` and bodies; they end in `;`. Implementations are ordinary
  `func`s. Same name, same signature, checked by the compiler.
- `self` is an ordinary first parameter. There is no hidden `this`, no implicit receiver, and
  no magic lookup order. Dot syntax is sugar for a call whose first argument is the object.
- No inheritance. Composition is a field:

```solidify
type Tinted = {
    inner: any Shape,
    rgb: u32,
};

impl Shape for Tinted {
    func area(self: *const Tinted) -> f64 {
        return self.inner.area();       # explicit delegation
    }
    func describe(self: *const Tinted) -> []const byte {
        return "tinted";
    }
}
```

### Dispatch

Two choices, both visible at the call site:

```
# static: compiler monomorphizes, no vtable
func total[T: Shape](xs: []const T) -> f64 {
    let sum = 0.0;
    for x in xs { sum += x.area(); }
    return sum;
}

# dynamic: one indirection through a generated vtable
func render(s: any Shape) {
    let a = s.area();
}
```

`any Shape` is a fat pointer: data pointer plus a pointer to a compiler-generated vtable. It is
two words. That cost is in the type, so you can see it. There is no automatic boxing; converting
a `Circle` to `any Shape` is written explicitly with `as any Shape`.

### Encapsulation

Fields are module-private by default. Mark a field `export` to expose it. There is no `private`
keyword and no access-level arithmetic.

```solidify
type Counter = {
    n: int,              # private to this module
    export label: []const byte,
};

impl Counter {
    func bump(self: *Counter) { self.n += 1; }
    func value(self: *const Counter) -> int { return self.n; }
}
```

`impl Counter { ... }` with no interface name attaches plain functions to a type. It is a
namespace, not a class body. Nothing is implicitly passed, nothing is implicitly destroyed.

### Enums

```solidify
type Token = enum {
    Eof,
    Ident(text: []const byte),
    Number(value: i64),
};
```

Tags are values, not classes. Payloads are ordinary fields. `match` exhaustively covers them or
requires `otherwise`.

---

## 5. Statements and control flow

```
let x: int = 1;          # immutable
let mut y = 2;           # mutable, type inferred
static TABLE: int = 40;  # module-level global, initialized before main

x = 5;                   # statement, not expression
x += 2;
```

Top-level `static` declarations are evaluated once, in declaration order, inside `_start`
before `main`. They are ordinary global slots; functions read and write them by name. Their
initializers must not depend on the heap allocator.

No chained assignment, no comma operator, no truthiness. Conditions must be `bool`.

```
if n > 0 { ... } else if n < 0 { ... } else { ... }

while cond { ... }
while cond : (i += 1) { ... }        # loop continuation expression

do { i += 1; } while i < 42;         # body first, then the test

for item in slice { ... }
for i in 0..n { ... }
for i, item in slice { ... }         # index first, value second

loop { ... }

match tok {
    Eof => 0,
    Ident(s) => s.len,
    Number(n) => n,
    otherwise => -1,
}
```

Labeled loops: `outer: while ... { break outer value; }`. `break`/`continue` may carry a value
out of a labeled loop; the loop then evaluates to that value.

`after` and `after_err` run on scope exit; `after_err` only on an error path. They run in reverse
order of declaration. This is explicit cleanup at the point of acquisition — there are no
destructors and no RAII.

```
let p = alloc(u8, arena) ?: raise error.OutOfMemory;
after free(p, arena);
```

A discarded expression value is an error unless you write `_ = expr;`. This catches ignored
error unions.

### Failure

```
errors ParseError = { Empty, BadDigit };

func parse(s: []const byte) -> ParseError !! int {
    if s.len == 0 { raise error.Empty; }
    let mut n = 0;
    for c in s {
        if c < '0' or c > '9' { raise error.BadDigit; }
        n = n *% 10 +% (c - '0');
    }
    return n;
}

func main() -> void {
    let n = !parse("42");                    # lift, or return the error
    let m = parse("x") rescue |e| {          # handle locally
        print(e);
        return;
    };
}
```

`rescue` is lazy. Lifting is only legal in a function whose error set contains the error.
`raise` and `!` are the whole error system.

Optionals use `x?` (trap on `none`) and `x ?: fallback`.

---

## 6. Functions

```
export func add(a: int, b: int) -> int { return a + b; }
func noop() -> void {}
```

Required return type. Parameters are immutable unless written `let mut`. No default arguments,
no variadics, no overloads, no nested functions, no closures. Function values are code pointers
with no captured state.

Generics are square brackets after the name, with optional interface bounds:

```
func max[T](a: T, b: T) -> T { return if a > b a else b; }
func total[T: Shape](xs: []const T) -> f64 { ... }
```

Monomorphized per instantiation. No traits, no specialization rules, no inference beyond what
the argument types give you.

Intrinsics: `$sizeof`, `$alignof`, `$typeinfo`, `$offsetof`, `$compile_error`, `$bitcast`,
`$intcast`, `$add_wrap`, `$mul_wrap`, `$unchecked_index`, `$panic`. All start with `$` so you
can grep for them.

---

## 7. Macros

A macro is a compile-time function from parsed code to parsed code. It adds
syntax without adding a runtime feature:

```solidify
macro unless(cond, body) => quote {
    if not unquote(cond) {
        unquote(body);
    }
};

macro twice(v) => quote (unquote(v) * 2);

unless(done, {
    retry();
});
let answer = twice(21);
```

- Declarations are top-level and visible to the whole file; declaration order
  does not matter.
- `quote { ... }` captures a statement block; `quote (expr)` captures an
  expression. `unquote(name)` is a hole filled with the argument fragment at
  each call site.
- A macro is called like a function, in statement position or in expression
  position. A brace argument is a statement block fragment, so a macro can add
  new control syntax without a compiler change.
- Expansion happens after parsing and before layout and codegen. It is AST
  substitution, not a runtime call: an argument used twice is evaluated twice.
- Hygiene: `let` and `for` bindings introduced by the template are renamed per
  expansion. They cannot capture caller names, and caller fragments cannot be
  captured by the template's locals.
- A macro whose result is a block is a statement macro; using it where an
  expression is required is a compile error. Wrong arity, `unquote` of a name
  that is not a parameter, and recursion past 64 expansions are compile errors.
- There is no token pasting and no textual substitution. Expansion operates on
  the parsed AST, so a template must already be syntactically valid Solidify.
  Macros that expand to top-level declarations are not implemented yet.

---

## 8. Memory

One way to allocate: through an allocator you pass in.

```
let p: ?*T = alloc(T, arena);
let xs: ?[]T = alloc_many(T, n, arena);
free(p, arena);
```

`alloc` returns `none` on failure. There is no global allocator and no `new`. Allocators are
values: `page_allocator`, `arena_allocator`, `heap_allocator`, `fixed_buffer(n)`. The allocator
is a parameter of any function that allocates, so its cost is visible in the signature.

- Locals are stack allocated by default. If a local's address escapes, the compiler errors and
  asks you to allocate explicitly.
- Slices do not own memory and cannot free it. A function that frees takes the allocator too.
- Aliasing is allowed. There is no borrow checker. `*const T` is the only aliasing promise the
  compiler makes.
- No zero-init unless asked: `zero(T)` or `T{}`. Reading uninitialized memory is a compile error
  when tracked and a debug trap otherwise; never a hidden store.
- Alignment comes from the type; `align(n)` can raise it. Misaligned access traps;
  `$unaligned_load` is the explicit escape hatch.
- Threads are library types, not language features. Data races are programmer errors, with a
  detector build available.

---

## 9. Defined behavior

Every edge case has an answer:

| Case | Result |
|---|---|
| signed/unsigned overflow | trap; `$add_wrap` / `$mul_wrap` to opt out |
| divide by zero, `MIN / -1` | trap |
| index out of range | trap; `$unchecked_index` opts out |
| null deref | trap (`none` only lives in `?T`) |
| misaligned load | trap |
| shift count >= width | masked to width - 1, defined |
| float NaN/inf | IEEE-754, no traps |
| use after free | programmer error; debug allocator traps and reports |
| data race | programmer error; detector build available |

A trap is deterministic: diagnostic in debug, then process abort. Freestanding targets install
`solidify_trap_handler`. You cannot catch a trap.

---

## 10. Modules and ABI

One file is one module. `use "path";` includes another source file. The bootstrap compiler
runs as a pure EVM function and cannot read the filesystem, so the build driver expands
imports before compilation.

```
use "std/io";
use "std/math";

export type Point = { x: int, y: int };
```

Resolution rules in the bootstrap:

- `std/...` resolves against the compiler repository's `std/` directory.
- Other paths resolve relative to the importing file.
- `.sld` is appended when the path has no suffix.
- A file is included once per program; cycles are a build error.
- `export` is documentation today; visibility is not enforced.
- Modules share one namespace, so top-level names must be unique across the import graph.

`extern func` and `extern type` declare C ABI entities. `callconv(c)` selects the convention
explicitly. There is no header translation step; foreign declarations are written in Solidify.

---

## 11. Toolchain

`solidify build | run | test | fmt | check | doc`, driven by `solid.toml`:

```toml
name = "shapes"
root = "src/main.sld"
mode = "Debug"        # Debug | Safe | Fast | Small
target = "native"     # native (now) | evm (phase 2, see §14)
```

The `src/` directory in this repository is the bootstrap compiler, written in Solidity: lexer,
AST arena, recursive-descent parser, x86-64 assembler, and Mach-O linker. It is a real
implementation of the spec, not a mockup.

The compiler runs as a `pure` contract and is called via `eth_call`; the returned bytes are a
Mach-O 64-bit x86-64 executable (`out/<name>.out`). There is no C or zig step and no VM at run
time. `solc` compiles the compiler, `forge` runs its tests, `anvil` serves `eth_call`, and
`cast` moves the bytes. Source hashes cache every stage.

### 11.1 Bootstrap ABI (native, x86-64)

The bootstrap is deliberately simple and documented so a self-hosted compiler can reproduce it
byte for byte.

- **Word** 64-bit. Scalars occupy one word. A struct or class value is a pointer to a block of
  8-byte fields. An array or slice value is a pointer to `{len: usize, elems...}`, one 8-byte
  word per element. The bootstrap profile never copies an aggregate implicitly.
- **Heap** `$alloc(n)` bumps a pointer inside `mmap` chunks of at least 1 MiB (larger when `n` needs it) and returns a 16-byte aligned
  pointer; there is no `free`.
- **Entry** `_start` is a 16-byte stub: `xor ebp,ebp; call main; mov edi,eax; mov eax,0x2000001;
  syscall`. `main` returns `int`, which becomes the process status.
- **Calls** the caller evaluates arguments right-to-left and pushes them, then executes
  `call rel32`. The callee prologue is `push rbp; mov rbp,rsp; sub rsp,frame`. Parameter *i*
  lives at `[rbp + 16 + 8*i]`; local *j* at `[rbp - 8*(j+1)]`. The return value is in `rax`;
  the epilogue is `leave; ret`; the caller drops arguments with `add rsp, 8*n`.
- **Failure** a global `__err` word starts at zero. `raise e` stores the error code and returns
  after running `after`/`after_err` cleanups. Every call site checks `__err`; a nonzero word
  unwinds the current function the same way. `rescue |e| ...` clears and binds the pending code.
  `after` runs on normal scope exit, `return`, `break`, `continue` and error paths; `after_err`
  only on error paths. Cleanup bodies run in reverse registration order.
- **Enums** a value is a heap record `[tag, payload0, payload1, ...]`. Tag ids are declaration
  order; `match` compares word 0 and binds word 1. Unknown tags never match; `otherwise` is the
  fallback arm.
- **Slices** a normal array is `[len, elems...]`; a view is `[~len, root, start]`, where the
  negative length word tags it. Nested views flatten to one `(root, start)` pair, so indexing,
  `.len`, `for` and `$push` see the same storage. Writes through a view reach the root array.
- **Generics** type and function arguments are erased: every element and field is one 8-byte
  word, so `Pair[int]` and `Pair[T]` share one layout and one implementation. `Type[Arg].method`
  and `f[Arg](...)` resolve to the base `Type.method` / `f` symbols at compile time.
- **Sections** `__TEXT` contains `__text` (code) and `__data` (string literals, then one 8-byte
  slot per program variable, including the heap cursor, limit and `__err`). The heap itself is
  anonymous `mmap`, so it never inflates the executable. `LC_MAIN` points at `_start`; references
  are patched as RIP-relative `rel32`.

Syscalls use the macOS x86-64 BSD class (`0x2000000 + number`):

| Call | Number | Arguments |
|---|---|---|
| `exit` | `0x2000001` | `edi` = status |
| `read` | `0x2000003` | `edi` fd, `rsi` buf, `rdx` len |
| `write` | `0x2000004` | `edi` fd, `rsi` buf, `rdx` len |
| `open` | `0x2000005` | `rdi` path, `esi` flags, `edx` mode |
| `close` | `0x2000006` | `edi` fd |
| `mmap` | `0x20000C5` | `rdi` addr, `rsi` len, `rdx` prot, `r10` flags |
| `munmap` | `0x2000049` | `rdi` addr, `rsi` len |

The assembler lowers these intrinsics directly:

| Intrinsic | Effect |
|---|---|
| `$alloc(n)` | bump-allocate `n` bytes, return `*u8` |
| `$push(array, value)` | allocate a copy with one more word, return the new array |
| `$len(array)` | load the length word |
| `$peek8(p)` / `$poke8(p, b)` | read/write one byte through a raw pointer |
| `$peek32(p)` / `$poke32(p, v)` | read/write a 32-bit word (zero-extended on load) |
| `$peek64(p)` / `$poke64(p, v)` | read/write a full 64-bit word |
| `$copy(dst, src, n)` | `rep movsb` |
| `$read`, `$write`, `$open`, `$close`, `$exit` | the syscalls above |
| `$socket`, `$bind`, `$listen`, `$accept`, `$fcntl` | TCP server setup (`db/server.sld` runs on these) |
| `$select(nfds, readfds, 0, tv)` | readiness loop for the DB server |
| `$gettimeofday(tv, 0)` | fills `{sec, usec}`; drives rate limiting |
| `$print(s)` / `$println(s)` | write a NUL-terminated string; `$println` adds a newline |
| `$add_wrap(a, b)` / `$sub_wrap(a, b)` / `$mul_wrap(a, b)` | explicit wrapping arithmetic |

### 11.2 Bootstrap runtime surface

The self-hosted compiler needs file input, output and memory. The standard library ships as
ordinary Solidify modules over the intrinsics:

| Module | Surface |
|---|---|
| `std/io` | `print(s)`, `println(s)`, `print_int(n)`, `eprint(s)`, `eprintln(s)`, `write_file(path, data, n)`, `read_file(path, buf, cap)` |
| `std/str` | `str_len`, `str_eq`, `starts_with`, `parse_int` |
| `std/math` | `abs`, `min`, `max`, `clamp`, `gcd`, `pow`, `is_prime` |
| `std/mem` | `mem_zero(ptr, n)`, `mem_copy(dst, src, n)`, `words_copy(dst, src, count)` |
| `std/sort` | `sort(xs)`, `sum(xs)` |
| `std/assert` | `assert_eq(actual, expected)`, the `require(cond)` macro |
| `std/buf` | growable byte buffer: `buf_new`, `buf_put8/32/64`, `buf_put_bytes`, `buf_put_cstr`, `buf_put_zeros`, `buf_patch32/64` |

The modules are imported explicitly with `use`. Nothing is linked in unless it is used. No
implicit allocation is introduced.

### 11.3 Self-hosting roadmap

| Phase | Deliverable | Status |
|---|---|---|
| 0 | Solidity front end + x86-64 assembler + Mach-O linker; the examples build | done |
| 1 | functions with parameters, locals, recursion, calls, loops, compound assignment | done |
| 1 | structs, classes/methods, arrays, `for`/`break`/`continue`, pointers, field/index assignment | done |
| 1 | hygienic `quote`/`unquote` macros with block arguments | done |
| 1 | tagged enums/`match`, error unions/`raise`/`rescue`, `after`/`after_err` cleanups | done: `tests/enum_match.sld`, `tests/error_cleanup.sld` |
| 1 | `impl` dispatch emitted as static `Owner.method` symbols | done: `tests/impl_dispatch.sld` |
| 1 | slice views `xs[a..b]` sharing storage, nested flattening, view-aware `for`/`$push` | done: `tests/slice_view.sld` |
| 1 | generic type/function arguments erased to the uniform word layout | done: `tests/generics_erase.sld` |
| 1 | checked `+ - * / %` with overflow and divide-by-zero traps; explicit `$*_wrap` escapes | done: `tests/casts_wrap.sld` |
| 1 | integer `as` casts, `do while`, indexed `for`, top-level `static` | done: `tests/casts_wrap.sld`, `tests/do_while.sld`, `tests/for_indexed.sld`, `tests/static_global.sld` |
| 1 | `use` imports expanded by the driver, include-once, cycle detection | done: `tools/expand_uses.py`, `tests/modules.sld` |
| 1 | standard library: `std/io`, `std/str`, `std/math`, `std/mem`, `std/sort`, `std/assert`, `std/buf` | done: `tests/stdlib.sld`, `tests/buf.sld` |
| 1 | checking pass in the build: undefined names/calls, arity, immutable assignment, loop jumps, tag/field names, literal type mismatches | done: `src/Checker.sol`, forge tests in `src/AOT.t.sol` |
| 2 | lexer written in `.sld`, diff-tested against the Solidity front end | done: `tests/self_lex.sld` |
| 2 | parser written in `.sld` | prototype: `tests/self_parse.sld` covers types, classes, interfaces, impls, enums, errors, functions, loops, macros, match and expressions; construct histogram diffed by `tools/parser-diff.ps1` |
| 3 | assembler + linker written in `.sld` (`native/macho.sld`, `native/codegen.sld`), byte-identical `.out` for the subset translator | done for `examples/hello_world.sld`: `tests/self_translate.sld`, diffed by `tools/translator-diff.ps1`. Scalable by construction: hashed labels, amortized word vectors, single-pass linker with streaming file output (`macho_write_file`); `tests/self_stress.sld` (120k statements, 2000 functions) runs via `tools/stress-translate.ps1`. Full-AST codegen pending |
| 4 | remove `.sol` from the build; keep `solc` only for the release bootstrap | planned |

The test suite for phase 1 is `tools/test-aot.ps1`: it builds every program in `tests/`, runs
the resulting Mach-O under an x86-64 emulator, and checks the process status. Phase 2 keeps
`tools/parser-diff.ps1` green: it compares the native parser's construct counts with the
Solidity front end on `tests/fixtures/parser_input.sld`.

---

## 12. Worked examples

### Hello

```solidify
use "std/io";

export func main() -> int {
    println("Hello, Solidify!");
    return 0;
}
```

### Geometry, class-free

```solidify
use "std/io";

type Circle = { r: f64 };
type Rect = { w: f64, h: f64 };

interface Shape {
    area(self) -> f64;
}

impl Shape for Circle {
    func area(self: *const Circle) -> f64 {
        return 3.141592653589793 * self.r * self.r;
    }
}

impl Shape for Rect {
    func area(self: *const Rect) -> f64 {
        return self.w * self.h;
    }
}

func sum[T: Shape](xs: []const T) -> f64 {
    let mut acc = 0.0;
    for x in xs { acc += x.area(); }
    return acc;
}

export func main() -> int {
    let circles = [Circle{ r: 1.0 }, Circle{ r: 2.0 }];
    let total = sum(circles);
    return 0;
}
```

### Arena-backed stack

```solidify
use "std/alloc";
use "std/mem";

type Stack[T] = {
    items: []T,
    len: usize,
};

impl Stack {
    func init(a: Allocator) -> Stack[T] {
        return Stack[T]{ items: &[], len: 0 };
    }

    func push(self: *Stack[T], a: Allocator, x: T) -> void !! OOM {
        if self.len == self.items.len {
            let cap = if self.items.len == 0 8 else self.items.len *% 2;
            self.items = (!alloc_many(T, cap, a))[0..self.len];
        }
        self.items[self.len] = x;
        self.len += 1;
    }
}
```

### Parsing with errors

```solidify
errors ParseError = { Empty, BadDigit, Overflow };

func parse_byte(s: []const byte) -> ParseError !! u8 {
    if s.len == 0 { raise error.Empty; }
    let mut n: u32 = 0;
    for c in s {
        if c < '0' or c > '9' { raise error.BadDigit; }
        n = n *% 10 +% (c - '0');
        if n > 255 { raise error.Overflow; }
    }
    return n as u8;
}
```

---

## 13. Things deliberately left out

| Not here | Why |
|---|---|
| GC | invisible work and unpredictable pauses |
| destructors / RAII | hidden work at scope exit; `after` says it out loud |
| borrow checker | complex; `const` plus explicit allocators is enough for this language's scope |
| classical inheritance / vtables | composition is a field; dispatch is static; see §4 |
| exceptions | error unions are values with visible signatures |
| closures | captures hide allocation; pass an explicit context pointer |
| operator overloading | an operator must have one meaning everywhere |
| textual macros | expansion is on the parsed AST; no token pasting or spelling-based capture |
| async/await | a hidden state machine does not belong in a minimal core |
| runtime reflection | `$typeinfo` is compile-time only |

---

## 14. EVM profile (phase 2)

The second target is the EVM, so Solidify can replace Solidity for on-chain code without
importing Solidity's object model **or its surface syntax**. This section is a design
commitment, not yet implemented.

There is no `contract` block, no `storage`/`event`/`emit`/`payable` keywords, and no implicit
`msg` object. Those are Solidity's spellings. A deployment is just a module of ordinary
declarations:

- state is reached through explicit `$sload` / `$sstore` intrinsics over a slot number;
- the call context is an ordinary `type` passed as a parameter;
- logs are `$log` intrinsics, with typed wrappers written as normal functions;
- exported `func`s form the ABI dispatch table; there is no constructor syntax;
- no inheritance, no `this`, no virtual methods;
- no floating point and no dynamic allocation in this profile.

```solidify
use "std/evm";

type Call = {
    sender: Address,
    value: u256,
};

static BALANCES = 0;     # compile-time slot root, not a runtime global
static TRANSFER = 1;     # log topic

func balance_of(who: Address) -> u256 {
    return $sload(slot_of(BALANCES, who));
}

export func transfer(call: Call, to: Address, value: u256) -> bool {
    let from = call.sender;
    let have = $sload(slot_of(BALANCES, from));
    if have < value { raise error.Insufficient; }
    $sstore(slot_of(BALANCES, from), have - value);
    let theirs = $sload(slot_of(BALANCES, to));
    $sstore(slot_of(BALANCES, to), theirs + value);
    $log(TRANSFER, from, to, value);
    return true;
}
```

`slot_of` is an ordinary function in `std/evm`, not a language rule:
`slot_of(root, key) = keccak256(key . root)`. Value checks are ordinary code, e.g.
`if call.value < price { raise error.Underpaid; }`; there is no `payable` modifier.

| Construct | Meaning |
|---|---|
| `static NAME = expr` | compile-time value, used for slot roots and topics |
| `$sload(slot)` / `$sstore(slot, value)` | one storage word |
| `slot_of(root, key)` | library function over the `$keccak` intrinsic |
| `$log(topic, words...)` | append a log; typed wrappers live in `std/evm` |
| `Call`, `Block` (plain `type`s) | explicit context parameters |
| `export func` | enters the ABI dispatch table |
| `raise error.X` | compiles to `revert` with a typed selector |
| `Address`, `u256`, `i256` | EVM word types; `int` is an alias for `i256` |

ABI and codegen:

- The front end is shared with the native profile.
- `EvmBackend` emits runtime bytecode: selector dispatch, calldata decoding, storage
  load/store, logs, `revert`, and return-data encoding.
- `evm build` emits both creation code and runtime code; the creation code deploys the runtime.
- Storage layout is deterministic and documented, and it is chosen by the source: roots are
  the `static` values passed to `slot_of`, not declaration order.
- Error unions become `revert(selector)`; `rescue` becomes a branch on the low-level call
  result for external calls, and an explicit check for internal ones.
- There is no allocator and no `free`: memory is the EVM's linear memory, used only for ABI
  encoding and temporary aggregates.

The native profile stays the default. The EVM profile is selected with `target = "evm"` and
adds no keywords; it adds the intrinsics listed above.

---

The test is simple: if a feature makes the machine do something the source does not say, it
does not go in.
