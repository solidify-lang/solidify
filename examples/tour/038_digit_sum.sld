# 038 - sum the decimal digits of a number.
func digit_sum(n: int) -> int {
    let mut x = n;
    let mut total = 0;
    while x > 0 {
        total += x % 10;
        x /= 10;
    }
    return total;
}

export func main() -> int {
    return digit_sum(9999) + 6;   # 36 + 6
}
