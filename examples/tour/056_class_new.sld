# 056 - class-level functions, the Solidify spelling of a constructor.
class Pair {
    a: int;
    b: int;

    func new(a: int, b: int) -> Pair {
        return Pair { a: a, b: b };
    }

    func total(self: *Pair) -> int {
        return self.a + self.b;
    }
}

export func main() -> int {
    let p: Pair = Pair.new(20, 22);
    return p.total();
}
