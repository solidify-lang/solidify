# Macros are compile-time functions from quoted code to code. They run before
# type layout and codegen, so they add syntax without adding runtime cost.
macro unless(cond, body) => quote {
    if not unquote(cond) {
        unquote(body);
    }
};

macro twice(v) => quote (unquote(v) * 2);

# Hygiene: the generated tmp is renamed per expansion, so it cannot capture
# the caller's tmp.
macro swap(a, b) => quote {
    let tmp = unquote(a);
    unquote(a) = unquote(b);
    unquote(b) = tmp;
};

export func main() -> int {
    let mut a = 20;
    let mut b = 22;
    swap(a, b);

    let answer = twice(21);
    unless(answer == 42, {
        return 1;
    });

    if a + b == 42 {
        return 0;
    }
    return 2;
}
