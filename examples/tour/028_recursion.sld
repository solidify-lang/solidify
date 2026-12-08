# 028 - factorial by recursion.
func fact(n: int) -> int {
    if n <= 1 {
        return 1;
    }
    return n * fact(n - 1);
}

export func main() -> int {
    if fact(5) == 120 {
        return 42;
    }
    return fact(5);
}
