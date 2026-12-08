# 033 - a helper with a loop.
func sum_to(n: int) -> int {
    let mut total = 0;
    for i in 0..n + 1 {
        total += i;
    }
    return total;
}

export func main() -> int {
    return sum_to(9) - 3;   # 45 - 3
}
