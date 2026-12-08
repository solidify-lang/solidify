# 004 - every compound assignment operator.
export func main() -> int {
    let mut x = 50;
    x -= 8;      # 42
    x *= 2;      # 84
    x /= 2;      # 42
    x %= 43;     # 42
    if x == 42 {
        return x;
    }
    return 0;
}
