# 034 - two small helpers.
func min(a: int, b: int) -> int {
    if a < b {
        return a;
    }
    return b;
}

func max(a: int, b: int) -> int {
    if a > b {
        return a;
    }
    return b;
}

export func main() -> int {
    return max(40, 1) + min(2, 42);
}
