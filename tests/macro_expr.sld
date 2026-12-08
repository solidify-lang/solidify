# Expression macros return quoted expressions.
macro twice(v) => quote (unquote(v) * 2);
macro add(a, b) => quote (unquote(a) + unquote(b));

export func main() -> int {
    let x = twice(20);
    return add(x, 2);
}
