# 036 - absolute value.
func abs(n: int) -> int {
    if n < 0 {
        return -n;
    }
    return n;
}

export func main() -> int {
    if abs(-42) == 42 and abs(7) == 7 {
        return 42;
    }
    return 0;
}
