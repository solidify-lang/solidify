# 008 - character literals are integer byte values.
export func main() -> int {
    let a = 'A';             # 65
    let s = 'S';             # 83
    let d = s - a;           # 18
    let n = d * 2 + 6;       # 42
    if n == 42 and a == 65 {
        return n;
    }
    return 0;
}
