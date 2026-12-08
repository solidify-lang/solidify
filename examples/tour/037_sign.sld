# 037 - three-way sign function.
func sign(n: int) -> int {
    if n < 0 {
        return -1;
    }
    if n > 0 {
        return 1;
    }
    return 0;
}

export func main() -> int {
    let s = sign(-5) + sign(0) + sign(9);   # 0
    if s == 0 and sign(9) == 1 {
        return 42;
    }
    return 0;
}
