# A macro can introduce loops and local bindings without capturing caller names.
macro repeat(n, body) => quote {
    let mut i = 0;
    while i < unquote(n) : (i += 1) {
        unquote(body);
    }
};

export func main() -> int {
    let mut i = 0;
    repeat(3, {
        i += 1;
    });
    if i == 3 {
        return 42;
    }
    return i;
}
