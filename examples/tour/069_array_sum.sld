# 069 - sum an array with for.
export func main() -> int {
    let xs = [4, 8, 15, 16, 23, 42];
    let mut total = 0;
    for x in xs {
        total += x;
    }
    # 4+8+15+16+23+42 = 108
    if total == 108 {
        return 42;
    }
    return total;
}
