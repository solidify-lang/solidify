# Parser fixture: declarations, classes, interfaces, impls, enums, errors,
# loops, match, rescue, and expressions. `-StatsOut` only parses it.

type Box = {
    v: int,
    next: *Box,
};

type Msg = enum {
    Ping,
    Move(dx: int),
    Quit(code: int),
};

type Handle = Box;

errors Net = {
    Timeout,
    Broken,
};

interface Shape {
    area(self) -> int;
    tag(self) -> int;
}

impl Shape for Box {
    func area(self: *Box) -> int {
        return self.v;
    }

    func tag(self: *Box) -> int {
        return 1;
    }
}

impl Box {
    func bump(self: *Box, by: int) {
        self.v += by;
    }
}

class Counter {
    n: int;

    func new() -> Counter {
        return Counter { n: 0 };
    }

    func bump(self: *Counter, by: int) {
        self.n += by;
    }
}

func add(a: int, b: int) -> int {
    return a + b;
}

func sum(xs: []int) -> int {
    let mut total = 0;
    let mut i = 0;
    while i < xs.len : (i += 1) {
        total += xs[i];
    }
    return total;
}

func loops(xs: []int, n: int) -> int {
    let mut total = 0;
    for i in 0..n {
        total += i;
    }
    for x in xs {
        total += x;
    }
    let mut k = 0;
    loop {
        k += 1;
        if k == 2 {
            continue outer;
        }
        if k > 3 {
            break 0;
        }
    }
    return total + k;
}

func typed(x: int!! Net) -> int {
    return x;
}

func classify(m: Msg) -> int {
    match m {
        Ping => 0,
        Move(dx) => dx,
        Quit(code) => {
            return code;
        },
    }
    return 1;
}

func fallible(x: int) -> int {
    let r = probe(x) rescue |e| {
        return -1;
    };
    let v = r ?: 0;
    let u = maybe?;
    let w = !x;
    return v + u + w;
}

macro unless(cond, body) => quote {
    if not unquote(cond) {
        unquote(body);
    }
};

export func main() -> int {
    let a = add(20, 22);
    let xs = [a, 0];
    let mut b = Box { v: 42, next: none };
    if xs[0] == a and sum(xs) == 42 {
        b.v += 0;
        after settle(1);
        after_err settle(2);
        raise 1;
        return b.v;
    } else {
        return 1;
    }
}
