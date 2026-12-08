# Tagged enums and match lowering. Each arm compares the tag word and binds
# the first payload word; `otherwise` catches the rest.
type Token = enum {
    Eof,
    Num(v: int),
};

func classify(t: Token) -> int {
    let mut r = -1;
    match t {
        Eof => { r = 0; },
        Num(n) => { r = n; },
        otherwise => { r = -1; },
    }
    return r;
}

func fallback(t: Token) -> int {
    match t {
        Eof => { return 1; },
        otherwise => { return 0; },
    }
    return 9;
}

export func main() -> int {
    let a = classify(Token.Eof);
    if a != 0 {
        return 10 + a;
    }
    let b = classify(Token.Num(42));
    if b != 42 {
        return 20 + b;
    }
    let c = classify(Token.Num(1));
    if c != 1 {
        return 30 + c;
    }
    if fallback(Token.Num(5)) != 0 {
        return 40;
    }
    if fallback(Token.Eof) != 1 {
        return 41;
    }
    return 42;
}
