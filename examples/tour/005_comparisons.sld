# 005 - comparison operators produce booleans.
export func main() -> int {
    let a = 40;
    let b = 2;
    let ok = a < 41 and b >= 2 and a != b and a + b == 42;
    if ok {
        return 42;
    }
    return 0;
}
