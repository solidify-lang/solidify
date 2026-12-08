# The Solidify language

This is the practical syntax guide. The full specification, including design rationale and the bootstrap ABI, is [Solidify.md](../Solidify.md).

Solidify is deliberately small: no GC, no hidden allocation, no implicit conversions, no inheritance, no exceptions. Every value is a word unless it is an aggregate pointer.

## Lexical structure

```solidify
# comment
let x = 42;          # decimal
let hex = 0x2A;
let bin = 0b101010;
let oct = 0o52;
let ch = 'A';
let s = "text\n";    # escapes: \n \t \r \\ \" \0
```

Operators are longest-match:

```
+  -  *  /  %          ==  !=  <  <=  >  >=
and  or  not           &  |  ^  <<  >>
=  +=  -=  *=  /=  %=  &=  |=  ^=  <<=  >>=
..  ?  ?:  !  !!  as  =>  ->  &
```

## Types

| Syntax | Meaning |
|---|---|
| `int` | signed word (64-bit in the bootstrap) |
| `u8`, `u32`, `u64`, `usize` | sized integers; layout is still one word |
| `f64` | float (parsed; SSE lowering not implemented yet) |
| `bool` | 0 / 1 |
| `byte` | one byte |
| `void` | no value |
| `*T`, `*const T` | pointer |
| `[]T`, `[]const T` | slice (pointer plus runtime length) |
| `[N]T` | fixed array |
| `?T` | optional |
| `T !! E` | error union with error set `E` |
| `any Interface` | interface value (static dispatch in the bootstrap) |
| `Name[Arg]` | generic type application |

Structs are data-only:

```solidify
type Point = {
    x: int,
    y: int,
};
```

Enums are tagged records. Tag ids follow declaration order; payloads are words:

```solidify
type Token = enum {
    Eof,
    Ident(text: []const byte),
    Number(value: int),
};
```

## Declarations

```solidify
export func add(a: int, b: int) -> int {
    return a + b;
}

func no_return() { }

let answer = 42;              # immutable local
let mut counter = 0;          # mutable local
static TABLE = build();       # parsed; compile-time evaluation pending

errors ParseError = { Empty, BadDigit, Overflow };

interface Shape {
    area(self) -> int;
}

impl Shape for Circle {
    func area(self: *Circle) -> int { return 3 * self.r * self.r; }
}

impl Counter {
    func new() -> Counter { return Counter { n: 0 }; }
    func bump(self: *Counter) { self.n += 1; }
}
```

`impl Type { ... }` attaches functions to a type without inheritance. `impl Interface for Type { ... }` provides an interface implementation. Dispatch is static: `value.method()` becomes a call to `Type.method` with the receiver as the first word.

Classes are nominal records with methods; `self` is an explicit first parameter:

```solidify
class Counter {
    n: int;

    func bump(self: *Counter) -> int {
        self.n += 1;
        return self.n;
    }
}
```

## Statements and control flow

```solidify
if n > 0 {
    ...
} else if n < 0 {
    ...
} else {
    ...
}

while cond { ... }
while cond : (i += 1) { ... }     # continuation step

for i in 0..n { ... }             # range
for item in slice { ... }         # slice or view

loop {
    if done { break; }
}

match tok {
    Eof => 0,
    Ident(s) => s.len,
    Number(n) => n,
    otherwise => -1,
}

after free(buffer);               # normal scope exit
after_err log_failure();          # error paths only
raise error.OutOfMemory;
let value = parse(s) rescue |e| { return 1; };
```

`after` / `after_err` run in reverse declaration order on block fallthrough, `return`, `break`, `continue` and error paths. `rescue |e| ...` catches a pending error code.

## Expressions

```solidify
a + b * c
a == b and c != d
flags & mask
value as u8
ptr.field
arr[i]
arr[1..4]              # slice view: shares storage
opt?                   # trap on none
opt ?: fallback
&x
*p
```

`not` is logical negation, `~` is bitwise complement. `and` / `or` are eager and expect 0/1.

## Slices and views

An array value points to `{len, elems...}`. A slice view points to `{~len, root, start}`:

```solidify
let xs = [10, 20, 30, 40];
let s = xs[1..4];       # len 3, shares xs
s[0] = 99;              # xs[1] is now 99
let t = s[1..3];        # nested views flatten
for v in t { ... }
```

`xs.len`, `$len(xs)`, indexing, `for` and `$push` all understand views. `$push` on a view returns a fresh normal array with one more element.

## Generics

Generic arguments are erased at codegen. All fields and elements are one word, so one layout and one implementation serve every instantiation:

```solidify
type Pair[T] = { a: T, b: T };

impl Pair {
    func of(a: int, b: int) -> Pair[int] {
        return Pair[int] { a: a, b: b };
    }

    func sum(self: *Pair[int]) -> int {
        return self.a + self.b;
    }
}

func pick[T](a: T, b: T) -> T { return b; }

let p = Pair[int].of(20, 22);
let n = pick[int](1, 42);
```

`Type[Arg].method` and `f[Arg](...)` resolve to the base `Type.method` and `f` symbols. There is no static specialization: code that depends on `T`'s own methods or size is not available yet.

## Macros

Macros are hygienic AST templates, expanded after parsing and before layout/codegen:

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

Template-introduced bindings are renamed to avoid capturing call-site names. Macros can expand to statements or expressions, take block arguments, call other macros, and appear inside class methods. Top-level declaration expansion is not implemented yet.

## Intrinsics

| Intrinsic | Effect |
|---|---|
| `$alloc(n)` | bump-allocate `n` bytes, return a pointer |
| `$push(array, value)` | return a copy with one more word |
| `$len(array)` | length of an array or view |
| `$peek8(p)` / `$poke8(p, b)` | read/write one byte |
| `$copy(dst, src, n)` | `rep movsb` |
| `$read(fd, buf, n)` | `read(2)` |
| `$write(fd, buf, n)` | `write(2)` |
| `$open(path, flags, mode)` | `open(2)` |
| `$close(fd)` | `close(2)` |
| `$exit(status)` | `exit(2)` |

Strings are raw NUL-terminated bytes in the bootstrap, so pass an explicit byte count to `$write`.

## Error model

Errors are values, not exceptions:

```solidify
errors ParseError = { Empty, BadDigit };

func first(s: []const byte) -> int !! ParseError {
    if s.len == 0 { raise error.Empty; }
    return s[0];
}

export func main() -> int {
    let b = first(data) rescue |e| {
        return 1;
    };
    return b;
}
```

`raise` stores a code in the global `__err` word and returns after running cleanups. Every call site checks `__err`; a nonzero code unwinds the caller. `rescue` clears and binds the code, then runs its handler.

## Complete example

```solidify
# Sum the positive values of a slice view.

export func main() -> int {
    let xs = [10, -20, 30, -40, 50];
    let middle = xs[1..4];

    let mut total = 0;
    for v in middle {
        if v > 0 { total += v; }
    }

    if total == 30 { return 42; }
    return total;
}
```
