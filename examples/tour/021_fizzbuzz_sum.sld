# 021 - FizzBuzz condition without printing.
export func main() -> int {
    let mut total = 0;
    for i in 1..16 {
        if i % 3 == 0 or i % 5 == 0 {
            total += i;
        }
    }
    # 3+5+6+9+10+12+15 = 60
    return total - 18;
}
