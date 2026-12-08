# A macro body that introduces `tmp` must not capture a caller argument
# named `tmp`. Oxygen comes from the template, arguments come from the caller.
macro swap(a, b) => quote {
    let tmp = unquote(a);
    unquote(a) = unquote(b);
    unquote(b) = tmp;
};

export func main() -> int {
    let mut tmp = 1;
    let mut y = 41;

    swap(tmp, y);

    if tmp == 41 and y == 1 {
        return 42;
    }
    return 0;
}
