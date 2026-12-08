# 040 - a number is a palindrome if it equals its reverse.
func reverse(n: int) -> int {
    let mut x = n;
    let mut out = 0;
    while x > 0 {
        out = out * 10 + x % 10;
        x /= 10;
    }
    return out;
}

func is_pal(n: int) -> bool {
    return n == reverse(n);
}

export func main() -> int {
    if is_pal(12321) and not is_pal(1234) {
        return 42;
    }
    return 0;
}
