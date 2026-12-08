# 035 - clamp a value into a range.
func clamp(n: int, lo: int, hi: int) -> int {
    if n < lo {
        return lo;
    }
    if n > hi {
        return hi;
    }
    return n;
}

export func main() -> int {
    return clamp(100, 0, 42);
}
