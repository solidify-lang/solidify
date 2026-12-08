# 055 - methods can mutate fields through *Class.
class Counter {
    n: int;

    func bump(self: *Counter, by: int) {
        self.n += by;
    }

    func value(self: *Counter) -> int {
        return self.n;
    }
}

export func main() -> int {
    let mut c: Counter = Counter { n: 40 };
    c.bump(2);
    return c.value();
}
