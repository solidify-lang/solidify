# 032 - fast exponentiation by squaring.
func power(base: int, exp: int) -> int {
    let mut b = base;
    let mut e = exp;
    let mut result = 1;
    while e > 0 {
        if e % 2 == 1 {
            result *= b;
        }
        b *= b;
        e /= 2;
    }
    return result;
}

export func main() -> int {
    return power(2, 5) + 10;   # 32 + 10
}
