# 096 - the fifth Catalan number: C(10,5) / 6 = 42.
func fact(n: int) -> int {
    if n <= 1 {
        return 1;
    }
    return n * fact(n - 1);
}

func choose(n: int, k: int) -> int {
    return fact(n) / (fact(k) * fact(n - k));
}

export func main() -> int {
    return choose(10, 5) / 6;   # 252 / 6
}
