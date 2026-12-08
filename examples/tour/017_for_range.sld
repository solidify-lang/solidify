# 017 - for over a half-open range.
export func main() -> int {
    let mut total = 0;
    for i in 0..7 {
        total += i;
    }
    # 0+1+2+3+4+5+6 = 21
    return total * 2;
}
