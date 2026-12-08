# 022 - Collatz stopping time for 27.
export func main() -> int {
    let mut n = 27;
    let mut steps = 0;
    while n != 1 {
        if n % 2 == 0 {
            n /= 2;
        } else {
            n = n * 3 + 1;
        }
        steps += 1;
    }
    if steps == 111 {
        return 42;
    }
    return steps;
}
