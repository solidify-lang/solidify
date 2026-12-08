# 054 - methods take ordinary arguments after self.
class Box {
    v: int;

    func add(self: *Box, n: int) -> int {
        return self.v + n;
    }
}

export func main() -> int {
    let b: Box = Box { v: 40 };
    return b.add(2);
}
