# 039 - reverse the decimal digits.
func reverse(n: int) -> int {
    let mut x = n;
    let mut out = 0;
    while x > 0 {
        out = out * 10 + x % 10;
        x /= 10;
    }
    return out;
}

export func main() -> int {
    if reverse(1234) == 4321 and reverse(4200) == 24 {
        return 42;
    }
    return 0;
}
