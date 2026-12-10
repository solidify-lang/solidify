# The Solidify language

This guide describes the language you can actually run today. For the longer
story — why it's built this way, and where it's headed — see
[Solidify.md](../Solidify.md).

The short version: every scalar is one 64-bit word, you allocate memory
yourself, and the compiler is written from scratch. Programs can now be
split across files with `use`, and a small standard library ships alongside
the compiler.

Solidify is still growing, so things that parse but don't work yet live in
[Limits](#limits), not in the main text.

## Contents

1. [Lexical structure](#lexical-structure)
2. [Values and layout](#values-and-layout)
3. [Declarations](#declarations)
4. [Functions and dispatch](#functions-and-dispatch)
5. [Control flow](#control-flow)
6. [Match](#match)
7. [Operators and casts](#operators-and-casts)
8. [Errors and cleanup](#errors-and-cleanup)
9. [Macros](#macros)
10. [Modules](#modules)
11. [Standard library](#standard-library)
12. [Intrinsics](#intrinsics)
13. [Memory](#memory)
14. [ABI and output](#abi-and-output)
15. [Limits](#limits)

---

## Lexical structure

```solidify
# a line comment

/* a block comment
   /* nested */
*/

let decimal = 42;
let hex = 0x2A;
let binary = 0b101010;
let octal = 0o52;
let grouped = 1_000_000;
let ch = 'A';
let text = "escapes: \n \t \r \\ \" \0";
let yes = true;
let nothing = none;
```

Identifiers are `[A-Za-z_][A-Za-z0-9_]*`. Source is UTF-8, but identifiers stay
ASCII; strings are byte strings.

Operators are longest-match:

```
+  -  *  /  %          ==  !=  <  <=  >  >=
and  or  not           &  |  ^  ~  <<  >>
=  +=  -=  *=  /=  %=  ..  ?  ?:  !  !!  as  =>  ->  &  *
```

The language is statement-oriented: statements end with `;`, blocks use
`{ ... }`, and comments use `#` or nested `/* ... */`.

---

## Values and layout

Everything in the bootstrap is one 8-byte word unless it is a pointer to an
aggregate. That single rule explains most of the layout:

| Value | Runtime shape |
|---|---|
| integer, `bool`, `byte`, enum tag | one word |
| pointer | one word |
| array | pointer to `[len, elem0, elem1, ...]` |
| slice | pointer to `[~len, root, start]` |
| struct / class | pointer to one word per field |
| enum with payload | pointer to `[tag, payload0, ...]` |
| string literal | raw NUL-terminated bytes |

```solidify
type Point = {
    x: int,
    y: int,
};

type Token = enum {
    Eof,
    Number(value: int),
};

class Counter {
    n: int;

    func bump(self: *Counter) -> int {
        self.n += 1;
        return self.n;
    }
}
```

Structs are data-only. Classes are nominal records with methods. Enums are
tagged records: tag ids are assigned in declaration order, and the first
payload word follows the tag.

Type spellings recognized by the parser:

```
int  uint  usize  isize  i8 i16 i32 i64 i128  u8 u16 u32 u64 u128
f32  f64  bool  byte  void  str
*T   *const T
[]T  []const T
[N]T
?T
T !! E
any Interface
Name[Arg]
```

Not every spelling is lowered yet; see [Limits](#limits).

### Arrays and slice views

An array is length-prefixed. A slice is a view with a negated length marker, a
root pointer, and a start index:

```solidify
let xs = [10, 20, 30, 40];
let view = xs[1..3];       # [~2, xs, 1]

view[1] = 99;              # xs[2] is now 99
if view.len == 2 { ... }   # reads through the view
```

Nested views flatten to the root. Writes always reach the original array.
`$push(view, value)` returns a fresh normal array with one more element.
Indexing and slicing are bounds-checked: an out-of-range index or slice bound
traps instead of reading neighboring memory. (Raw pointers from `$alloc`
carry no length, so indexing those stays unchecked, as before.)

---

## Declarations

```solidify
let answer = 42;                 # immutable local
let mut counter = 0;             # mutable local
static start: int = 40;          # module-level global

type Name = { first: byte, last: byte };
type Maybe = enum { Nothing, Just(value: int) };
type Pair[T] = { a: T, b: T };

errors IOError = { NotFound, Denied, BrokenPipe };

interface Shape {
    area(self) -> int;
}

impl Shape for Square {
    func area(self: *Square) -> int { return self.side * self.side; }
}

impl Counter {
    func new() -> Counter { return Counter { n: 0 }; }
    func bump(self: *Counter) -> int { return self.n + 1; }
}
```

`static` declarations are evaluated once, in declaration order, before `main`.
They are ordinary global slots; functions read and write them by name. Keep
their initializers simple: they run inside `_start` before the allocator is
available, so allocating in a static initializer is not supported.

`impl Type { ... }` attaches functions to a type. `impl Interface for Type`
provides an interface implementation. Both lower to static symbols named
`Owner.method`; there are no vtables.

---

## Functions and dispatch

```solidify
export func add(a: int, b: int) -> int {
    return a + b;
}

func noop() -> void { }

func fib(n: int) -> int {
    if n < 2 { return n; }
    return fib(n - 1) + fib(n - 2);
}
```

Parameters are ordinary words. `self` is just the first parameter. Calls push
arguments right-to-left; the callee reads parameter `i` at `[rbp + 16 + 8*i]`
and returns in `rax`.

Methods are called with dot sugar:

```solidify
let c = Counter.new();
c.bump();                 # becomes Counter.bump(c)
```

Dispatch is static. `c.bump()` resolves to `Counter.bump`; there is no runtime
method lookup and no inheritance.

### Generics

Generic arguments are erased at codegen. Since every field and element is one
word, one layout and one implementation serve every instantiation:

```solidify
type Pair[T] = { a: T, b: T };

impl Pair {
    func sum(self: *Pair[int]) -> int {
        return self.a + self.b;
    }
}

func pick[T](a: T, b: T) -> T { return b; }

let p = Pair[int] { a: 20, b: 22 };
let n = p.sum();
```

`Type[Arg].method` and `f[Arg](...)` resolve to the base `Type.method` and `f`
symbols. Code that depends on `T`'s own methods or size is not available yet.

---

## Control flow

```solidify
if n > 0 {
    ...
} else if n < 0 {
    ...
} else {
    ...
}

while cond { ... }
while cond : (i += 1) { ... }        # explicit continuation step

do { ... } while cond;               # body runs before the first test

for i in 0..n { ... }                # half-open range
for item in xs { ... }               # array or slice view
for i, item in xs { ... }            # index first, value second

loop {
    if done { break; }
}

for i in 0..100 {
    if i == 42 { break; }
    if i % 2 == 0 { continue; }
}
```

`for i, item in xs` binds `i` to the index and `item` to the value. Over a
range, both names bind to the current value.

`break` and `continue` run the cleanups of the scopes they leave. They are
statements; loops themselves do not produce values.

---

## Match

`match` compares enum tags, integer literals, or booleans. The subject is
evaluated once.

```solidify
match token {
    Eof => { return 0; },
    Number(n) => { return n; },
    otherwise => { return -1; },
}
```

```solidify
let mut label = 0;
match code {
    0 => { label = 10; },
    1 => { label = 20; },
    2 => { label = 42; },
    otherwise => { label = -1; },
}
```

Enum arms may bind the first payload word with `Name(binding)`. Integer and
boolean arms compare the subject word directly. `otherwise` is the fallback and
must come last by convention.

---

## Operators and casts

Arithmetic is checked by default. `+`, `-`, `*`, `/` and `%` trap on overflow or
division by zero instead of silently wrapping.

```solidify
let sum = a + b;             # traps if it overflows
let wrapped = $add_wrap(a, b);   # explicit wrapping add
let wrapped2 = $sub_wrap(a, b);
let wrapped3 = $mul_wrap(a, b);
```

Integer casts are explicit and truncating:

```solidify
let small = 300 as u8;       # 44
let wide = -1 as u32;        # 0xffff_ffff
let bit = value as bool;     # 0 -> false, nonzero -> true
```

`as` accepts `u8`, `u16`, `u32`, `i8`, `i16`, `i32`, `bool`, and the
full-width names. Narrowing masks or sign-extends; it never checks range.

Other operators:

```solidify
a == b and c != d
flags & mask
flags | bit
flags ^ toggle
~flags
value << 3
value >> 3
ptr.field
arr[i]
arr[1..4]
&x
*p
```

`not` is logical negation; `~` is bitwise complement. Conditions are ordinary
words: zero is false, nonzero is true.

---

## Errors and cleanup

Errors are values stored in one global word, `__err`. There are no exceptions
and no hidden unwinding.

```solidify
errors ParseError = { Empty, BadDigit, Overflow };

func first(s: []const byte) -> int !! ParseError {
    if s.len == 0 { raise error.Empty; }
    return s[0];
}

export func main() -> int {
    let value = first(data) rescue |e| {
        return 1;
    };
    return value;
}
```

`raise` stores a code, runs cleanups, and returns. Call sites check `__err`; a
nonzero code unwinds the caller. `rescue |e| { ... }` clears and binds the code,
then runs the handler. `!call()` is the propagation form.

Cleanups are explicit and reverse-ordered:

```solidify
after free(buffer);            # every scope exit
after_err log_failure();       # error paths only
```

Both run on fallthrough, `return`, `break`, `continue`, and error paths, in
reverse declaration order.

---

## Macros

Macros are hygienic AST templates, expanded after parsing and before layout:

```solidify
macro unless(cond, body) => quote {
    if not (unquote(cond)) { unquote(body); }
};

macro twice(v) => quote (unquote(v) * 2);

export func main() -> int {
    let mut n = 0;
    unless(n == 1, { n += 1; });
    return twice(21);
}
```

Template-introduced bindings are renamed so they cannot capture call-site
names. Macros can expand to statements or expressions, take block arguments,
call other macros, and appear inside methods. Top-level declaration expansion is
not implemented yet.

---

## Modules

One file is one module. `use "path";` includes another source file. The
bootstrap compiler runs as a pure EVM function and cannot read the filesystem,
so the build driver expands imports before compiling:

```solidify
use "std/io";
use "std/math";
use "std/assert";

export func main() -> int {
    print("gcd = ");
    print_int(gcd(84, 36));
    println("");
    return 42;
}
```

Resolution rules:

- `std/...` resolves against the compiler repository's `std/` directory.
- Other paths resolve relative to the importing file.
- `.sld` is added when the path has no suffix.
- A file is included once per program; import cycles are an error.
- `export` is documentation today. The compiler does not enforce visibility.

The expander lives in `tools/expand_uses.py` and is called by
`tools/build-aot.ps1` before the source is sent to the compiler.

---

## Standard library

The standard library is ordinary Solidify source. Import only what you use.

### `std/io`

| Function | Effect |
|---|---|
| `print(s)` | write a NUL-terminated string, return byte count |
| `println(s)` | `print` plus a newline |
| `print_int(n)` | write a signed decimal integer |
| `eprint(s)` / `eprintln(s)` | the same, on stderr |
| `write_file(path, data, n)` | create/truncate `path`, write `n` bytes |
| `read_file(path, buf, cap)` | read up to `cap` bytes into `buf` |

```solidify
use "std/io";
println("hello");
print_int(42);
```

### `std/str`

| Function | Effect |
|---|---|
| `str_len(s)` | length up to the NUL byte |
| `str_eq(a, b)` | byte equality |
| `starts_with(s, prefix)` | prefix test |
| `parse_int(s)` | signed decimal parser, `0` on bad input |

### `std/math`

`abs`, `min`, `max`, `clamp`, `gcd`, `pow`, `is_prime`.

### `std/sort`

`sort(xs)` is an in-place insertion sort over `[]int`; `sum(xs)` totals an
integer slice.

### `std/mem`

`mem_zero(ptr, n)`, `mem_copy(dst, src, n)`, `words_copy(dst, src, count)`.

### `std/buf`

A growable byte buffer for building binary output (the native linker uses
it): `buf_new(cap)`, `buf_put8`, `buf_put32`, `buf_put64`, `buf_put_bytes`,
`buf_put_cstr`, `buf_put_zeros`, and `buf_patch32` / `buf_patch64` to rewrite
bytes already written. Words are stored little-endian.

### `std/assert`

`assert_eq(actual, expected)` and the `require(cond)` macro. A failed
requirement prints `assert failed` and exits with status 1.

```solidify
use "std/assert";
use "std/math";

export func main() -> int {
    require(gcd(42, 30) == 6);
    return 42;
}
```

---

## Intrinsics

Intrinsics start with `$` and are the only direct window onto the machine.

| Intrinsic | Effect |
|---|---|
| `$alloc(n)` | bump-allocate `n` bytes; returns a pointer |
| `$push(array, value)` | copy with one more word; returns a normal array |
| `$len(array)` | length of an array or slice view |
| `$peek8(p)` | read one byte |
| `$poke8(p, b)` | write one byte |
| `$peek32(p)` / `$poke32(p, v)` | read/write a 32-bit word; loads zero-extend |
| `$peek64(p)` / `$poke64(p, v)` | read/write a full 64-bit word |
| `$copy(dst, src, n)` | `rep movsb` |
| `$print(s)` | write a NUL-terminated string, return byte count |
| `$println(s)` | `$print` plus newline |
| `$read(fd, buf, n)` | `read(2)` |
| `$write(fd, buf, n)` | `write(2)` |
| `$open(path, flags, mode)` | `open(2)` |
| `$close(fd)` | `close(2)` |
| `$exit(status)` | `exit(2)` |
| `$socket(domain, type, proto)` | `socket(2)` |
| `$bind(fd, addr, len)` | `bind(2)` |
| `$listen(fd, backlog)` | `listen(2)` |
| `$accept(fd, addr, len)` | `accept(2)` |
| `$fcntl(fd, cmd, arg)` | `fcntl(2)` |
| `$select(nfds, readfds, 0, tv)` | `select(2)` — used by the DB server |
| `$gettimeofday(tv, 0)` | `gettimeofday(2)` — fills `{sec, usec}` |
| `$add_wrap(a, b)` | wrapping add |
| `$sub_wrap(a, b)` | wrapping subtract |
| `$mul_wrap(a, b)` | wrapping multiply |

String literals are raw NUL-terminated bytes. `$write` needs an explicit count;
`$print` scans for the terminator.

---

## Memory

There is no garbage collector and no hidden allocation. `$alloc` is a bump
allocator over anonymous `mmap`:

- `mmap` chunks of at least 1 MiB (larger on request), 16-byte aligned;
- memory is never freed;
- arrays store their length in the first word;
- slice views share the root array;
- structs and classes are pointer-backed records with one word per field.

```solidify
let buf = $alloc(64);
$poke8(buf, 65);             # 'A'
$write(1, buf, 1);
```

`after` is how resources are released. Ownership is a design decision, not a
runtime feature.

---

## ABI and output

The compiler emits a Mach-O 64-bit x86-64 executable for macOS:

- 32-byte `mach_header_64`, six load commands;
- one `__TEXT` segment with `__text` and `__data`;
- `LC_MAIN` points at a small `_start` stub;
- `_start` initializes `static` globals, calls `main`, and exits with its value;
- calls are `rel32`; data references are RIP-relative;
- strings and global slots live in `__data`.

The calling convention is deliberately small:

```
arguments   pushed right-to-left, caller drops 8 * n bytes
parameter i [rbp + 16 + 8*i]
local j     [rbp - 8*(j+1)]
return      rax
```

There is no libc. `$read`, `$write`, `$open`, `$close` and `$exit` are macOS
syscalls.

---

## Limits

These are the honest edges of the bootstrap:

- Floats are binary64 values stored as one word. `+`, `-`, `*`, `/`, comparisons, unary `-`,
  and casts to/from integers are lowered to SSE; a mixed int/float operation converts the
  integer side. Hex float literals (`0x1.8p+2`) are not converted (they read as `0.0`), and
  the standard library has no float formatting yet.
- `?T`, tuples, `any Interface`, and some type spellings are parsed but not
  fully lowered.
- Optionals use `0` as `none`, so `Some(0)` is not representable.
- Generics are erased, not monomorphized per instantiation.
- The compiler checks your program before it assembles it. It catches
  undefined names and calls, wrong argument counts, assignment to an
  immutable `let`, `break` outside a loop, and plain type mismatches — a
  string where an `int` belongs, that sort of thing. There is still no
  borrow checker, no closures, no inheritance, no operator overloading, and
  no destructor pass.
- Modules are textual includes; there are no namespaces and no visibility
  enforcement.
- `via_ir` stays off: the bootstrap must fit in the non-IR solc backend and the
  test emulator's 5,000,000-instruction cap.

The compiler, tests, standard library and examples all live in one repository.
If a feature is not in this guide and not covered by a test, treat it as
experimental.

---

## Learning path

1. Read `examples/hello_world.sld` for the smallest executable.
2. Read `tests/` for one focused program per feature.
3. Read `examples/library_tour.sld` for modules and the standard library.
4. Read `src/Parser.sol`, `src/Checker.sol` and `src/Asm.sol` for the implementation.
5. Read `docs/how-it-works.md` for the full pipeline.
