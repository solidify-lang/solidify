# 064 - class-level functions need no instance.
class Math {
    func triple(n: int) -> int {
        return n * 3;
    }

    func answer() -> int {
        return 42;
    }
}

export func main() -> int {
    if Math.triple(14) == 42 and Math.answer() == 42 {
        return 42;
    }
    return 0;
}
