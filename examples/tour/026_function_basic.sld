# 026 - a function with a return value.
func square(n: int) -> int {
    return n * n;
}

export func main() -> int {
    if square(6) == 36 and square(-2) == 4 {
        return 42;
    }
    return 0;
}
