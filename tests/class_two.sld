class A {
    n: int;

    func value(self: *A) -> int {
        return self.n + 1;
    }
}

class B {
    n: int;

    func value(self: *B) -> int {
        return self.n * 2;
    }
}

export func main() -> int {
    let a: A = A { n: 3 };
    let b: B = B { n: 19 };
    return a.value() + b.value();
}
