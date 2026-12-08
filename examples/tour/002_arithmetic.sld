# 002 - integer arithmetic and precedence.
export func main() -> int {
    let a = 2 + 3 * 4;       # 14
    let b = (2 + 3) * 4;     # 20
    let c = 100 / 5 - 6;     # 14
    if a + b + c == 48 {
        return 42;
    }
    return a + b + c;
}
