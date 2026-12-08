# A statement macro: unless expands to an if around the caller's block.
macro unless(cond, body) => quote {
    if not unquote(cond) {
        unquote(body);
    }
};

export func main() -> int {
    let x = 0;
    unless(x != 0, {
        return 42;
    });
    return 1;
}
