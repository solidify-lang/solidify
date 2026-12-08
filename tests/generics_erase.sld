# Generic arguments erase to the uniform word layout; names still resolve.

type Pair[T] = {
    a: T,
    b: T,
};

impl Pair {
    func of(a: int, b: int) -> Pair[int] {
        return Pair[int]{ a: a, b: b };
    }

    func sum(self: *Pair[int]) -> int {
        return self.a + self.b;
    }
}

func pick[T](a: T, b: T) -> T {
    return b;
}

export func main() -> int {
    let p = Pair[int].of(20, 22);
    if p.sum() != 42 { return 1; }
    if p.a != 20 or p.b != 22 { return 2; }

    if pick[int](1, 42) != 42 { return 3; }

    let q: Pair[int] = Pair[int]{ a: 7, b: 8 };
    if q.sum() != 15 { return 4; }

    return 42;
}
