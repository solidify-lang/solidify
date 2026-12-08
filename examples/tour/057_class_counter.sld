# 057 - call a method repeatedly from a loop.
class Counter {
    n: int;

    func new() -> Counter {
        return Counter { n: 0 };
    }

    func inc(self: *Counter) {
        self.n += 1;
    }

    func get(self: *Counter) -> int {
        return self.n;
    }
}

export func main() -> int {
    let mut c: Counter = Counter.new();
    let mut i = 0;
    while i < 42 {
        c.inc();
        i += 1;
    }
    return c.get();
}
