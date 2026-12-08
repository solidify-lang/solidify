# Hygiene must reach template locals used inside call arguments.
macro plus42(v) => quote (unquote(v) + 42);

macro calc(x) => quote {
    let tmp = unquote(x);
    let out = plus42(tmp);
    unquote(x) = out;
};

export func main() -> int {
    let mut v = 0;
    calc(v);
    return v;
}
