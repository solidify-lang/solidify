# 072 - count the even elements.
func count_even(xs: []int) -> int {
    let mut count = 0;
    for x in xs {
        if x % 2 == 0 {
            count += 1;
        }
    }
    return count;
}

export func main() -> int {
    let xs = [1, 2, 3, 4, 5, 6, 7, 8];
    return count_even(xs) * 10 + 2;   # 4 * 10 + 2
}
