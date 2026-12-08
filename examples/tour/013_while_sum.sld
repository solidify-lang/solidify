# 013 - while loop with an explicit counter.
export func main() -> int {
    let mut i = 1;
    let mut sum = 0;
    while i <= 10 {
        sum += i;
        i += 1;
    }
    if sum == 55 {
        return sum - 13;
    }
    return 0;
}
