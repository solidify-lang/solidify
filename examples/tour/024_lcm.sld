# 024 - least common multiple built on gcd.
func gcd(a: int, b: int) -> int {
    while b != 0 {
        let t = b;
        b = a % b;
        a = t;
    }
    return a;
}

func lcm(a: int, b: int) -> int {
    return a / gcd(a, b) * b;
}

export func main() -> int {
    let n = lcm(21, 6);   # 42
    if n == 42 {
        return n;
    }
    return 0;
}
