# 027 - six parameters, pushed right to left.
func sum6(a: int, b: int, c: int, d: int, e: int, f: int) -> int {
    return a + b + c + d + e + f;
}

export func main() -> int {
    let s = sum6(1, 2, 3, 4, 5, 6);   # 21
    return s * 2;
}
