export func main() -> int {
    let mut i = 0;
    let mut sum = 0;
    while i < 10 : (i += 1) {
        if i % 2 == 0 {
            continue;
        }
        sum += i;
    }
    return sum + 17;
}
