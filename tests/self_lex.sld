# A lexer written in Solidify. It is the first piece of the self-hosted
# compiler: same input as the bootstrap front end, tokens counted natively.

type Token = {
    kind: int,
    start: int,
    len: int,
};

type Source = {
    data: *u8,
    len: int,
};

func is_digit(c: int) -> bool {
    return c >= 48 and c <= 57;
}

func is_alpha(c: int) -> bool {
    if c >= 65 and c <= 90 {
        return true;
    }
    if c >= 97 and c <= 122 {
        return true;
    }
    if c == 95 {
        return true;
    }
    return false;
}

func is_space(c: int) -> bool {
    return c == 32 or c == 9 or c == 10 or c == 13;
}

func is_ident(c: int) -> bool {
    return is_alpha(c) or is_digit(c);
}

func symbol_len(src: *u8, i: int, n: int) -> int {
    if i + 1 >= n {
        return 1;
    }
    let a = $peek8(src + i);
    let b = $peek8(src + i + 1);
    if a == 45 and b == 62 {
        return 2;
    }
    if a == 46 and b == 46 {
        return 2;
    }
    if b != 61 {
        return 1;
    }
    if a == 61 or a == 33 or a == 60 or a == 62 {
        return 2;
    }
    if a == 43 or a == 45 or a == 42 or a == 47 or a == 37 {
        return 2;
    }
    return 1;
}

func lex(src: *u8, n: int) -> int {
    let mut toks = [];
    let mut i = 0;

    while i < n {
        let c = $peek8(src + i);
        if is_space(c) {
            i += 1;
            continue;
        }
        if c == 35 {
            while i < n and $peek8(src + i) != 10 {
                i += 1;
            }
            continue;
        }
        if is_alpha(c) {
            let start = i;
            while i < n and is_ident($peek8(src + i)) {
                i += 1;
            }
            toks = $push(toks, Token { kind: 1, start: start, len: i - start });
            continue;
        }
        if is_digit(c) {
            let start = i;
            while i < n and is_digit($peek8(src + i)) {
                i += 1;
            }
            toks = $push(toks, Token { kind: 2, start: start, len: i - start });
            continue;
        }
        if c == 34 {
            let start = i;
            i += 1;
            while i < n and $peek8(src + i) != 34 {
                i += 1;
            }
            if i < n {
                i += 1;
            }
            toks = $push(toks, Token { kind: 3, start: start, len: i - start });
            continue;
        }
        let sl = symbol_len(src, i, n);
        toks = $push(toks, Token { kind: 4, start: i, len: sl });
        i += sl;
    }

    return toks.len;
}

func load(path: *u8) -> Source {
    let buf = $alloc(65536);
    let fd = $open(path, 0, 0);
    if fd < 0 {
        return Source { data: buf, len: -1 };
    }
    let n = $read(fd, buf, 65536);
    $close(fd);
    return Source { data: buf, len: n };
}

export func main() -> int {
    let src = load("tests/fixtures/lexer_input.sld");
    if src.len < 0 {
        return 1;
    }
    let n = lex(src.data, src.len);
    if n == 20 {
        return 42;
    }
    return n;
}
