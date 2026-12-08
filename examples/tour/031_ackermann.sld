# 031 - nested recursion: Ackermann(2, 3) = 9.
func ack(m: int, n: int) -> int {
    if m == 0 {
        return n + 1;
    }
    if n == 0 {
        return ack(m - 1, 1);
    }
    return ack(m - 1, ack(m, n - 1));
}

export func main() -> int {
    return ack(2, 3) * 4 + 6;
}
