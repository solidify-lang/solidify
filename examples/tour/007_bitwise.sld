# 007 - bitwise operators on 64-bit words.
export func main() -> int {
    let x = (1 << 5) | 10;   # 32 | 10 = 42
    let y = ~0;              # -1
    if x == 42 and (y & x) == x {
        return x;
    }
    return 0;
}
