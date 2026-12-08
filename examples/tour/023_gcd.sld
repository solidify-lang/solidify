# 023 - Euclid's algorithm.
func gcd(a: int, b: int) -> int {
    while b != 0 {
        let t = b;
        b = a % b;
        a = t;
    }
    return a;
}

export func main() -> int {
    return gcd(1071, 462) * 2;   # 21 * 2
}
