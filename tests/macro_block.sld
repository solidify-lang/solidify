# A block argument may contain several statements and be used twice.
macro twice(body) => quote {
    unquote(body);
    unquote(body);
};

export func main() -> int {
    let mut n = 0;
    twice({
        n += 21;
        n += 0;
    });
    return n;   # 42
}
