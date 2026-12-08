export func main() -> int {
    let mut i = 1;
    let mut sum = 0;
    while i <= 6 : (i += 1) {
        sum += i;
    }
    return sum * 2;
}
