export func main() -> int {
    let xs = [10, 20, 30, 40];
    let mut sum = 0;
    for i, v in xs {
        sum += i * 100 + v;
    }
    if sum == 700 { return 42; }
    return sum;
}
