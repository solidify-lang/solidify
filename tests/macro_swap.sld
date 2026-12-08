# Hygiene: the macro's tmp is renamed, so the caller's tmp survives.
macro swap(a, b) => quote {
    let tmp = unquote(a);
    unquote(a) = unquote(b);
    unquote(b) = tmp;
};

export func main() -> int {
    let mut tmp = 1;
    let mut x = 40;
    let mut y = 2;

    swap(x, y);

    if x == 2 and y == 40 and tmp == 1 {
        return 42;
    }
    return 0;
}
