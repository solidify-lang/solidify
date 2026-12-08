# 018 - range bounds are expressions evaluated once.
export func main() -> int {
    let start = 10;
    let mut total = 0;
    for i in start..start + 5 {
        total += i;
    }
    # 10+11+12+13+14 = 60
    return total - 18;
}
