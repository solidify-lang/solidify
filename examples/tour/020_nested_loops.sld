# 020 - nested for loops.
export func main() -> int {
    let mut total = 0;
    for i in 1..3 {
        for j in 1..4 {
            total += i * j;
        }
    }
    # (1+2) * (1+2+3) = 18
    return total * 2 + 6;
}
