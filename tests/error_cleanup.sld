# `raise`, `rescue`, and cleanup ordering for `after` / `after_err`.

func inc(p: *int) {
    $poke8(p, $peek8(p) + 1);
}

func value(p: *int) -> int {
    after inc(p);
    return 5;
}

func fallthrough(p: *int) -> int {
    after inc(p);
    let x = 3;
}

func boom(p: *int) -> int {
    after inc(p);
    after_err inc(p);
    raise error.Boom;
    return 9;
}

func chain(p: *int) -> int {
    after inc(p);
    after_err inc(p);
    return boom(p);
}

func inner(p: *int) -> int {
    raise error.Inner;
    return 0;
}

func nested(p: *int) -> int {
    let a = inner(p) rescue |e1| {
        if e1 == 0 { return 50; }
        let b = inner(p) rescue |e2| 9;
        if e1 == 0 { return 51; }
        if b != 9 { return 52; }
        return 53;
    };
    return a;
}

func loop_after(p: *int) -> int {
    let mut i = 0;
    loop {
        after inc(p);
        i += 1;
        if i == 2 { break; }
    }
    return i;
}

func loop_continue(p: *int) -> int {
    let mut i = 0;
    let mut total = 0;
    while i < 3 : (i += 1) {
        after inc(p);
        if i == 0 { continue; }
        total += 1;
    }
    return total;
}

export func main() -> int {
    let cell = $alloc(8);
    $poke8(cell, 0);

    if value(cell) != 5 { return 1; }
    if $peek8(cell) != 1 { return 2; }

    if fallthrough(cell) != 0 { return 3; }
    if $peek8(cell) != 2 { return 4; }

    if loop_after(cell) != 2 { return 5; }
    if $peek8(cell) != 4 { return 6; }

    if loop_continue(cell) != 2 { return 7; }
    if $peek8(cell) != 7 { return 8; }

    if nested(cell) != 53 { return 9; }

    let f = none ?: 42;
    if f != 42 { return 10; }

    let caught = chain(cell) rescue |e| {
        if e == 0 { return 30; }
        if $peek8(cell) != 11 { return 31; }
        return 42;
    };
    return 20 + caught;
}
