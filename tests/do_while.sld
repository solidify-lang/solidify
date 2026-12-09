export func main() -> int {
    let mut n = 0;
    do {
        n += 1;
    } while n < 42;
    if n == 42 { return 42; }
    return n;
}
