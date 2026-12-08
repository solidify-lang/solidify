# Macros expand inside class methods too.
macro plus42(v) => quote (unquote(v) + 42);

class Box {
    n: int;

    func value(self: *Box) -> int {
        return plus42(self.n - 42);
    }
}

export func main() -> int {
    let b: Box = Box { n: 42 };
    return b.value();
}
