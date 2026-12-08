export func main() -> int {
    let mut total = 0;
    for i in 0..10 {
        if i == 3 {
            continue;
        }
        if i == 7 {
            break;
        }
        total += i;
    }
    return total + 24;
}
