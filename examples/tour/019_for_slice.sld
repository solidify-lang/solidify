# 019 - for over every element of an array.
export func main() -> int {
    let xs = [1, 2, 3, 4, 5, 6];
    let mut sum = 0;
    for x in xs {
        sum += x;
    }
    # 21
    return sum * 2;
}
