# 063 - two classes can have methods with the same name.
class A {
    n: int;

    func value(self: *A) -> int {
        return self.n + 2;
    }
}

class B {
    n: int;

    func value(self: *B) -> int {
        return self.n * 2;
    }
}

export func main() -> int {
    let a: A = A { n: 40 };
    let b: B = B { n: 1 };
    return a.value() + b.value() - 2;   # 42 + 2 - 2
}
