# 016 - continue skips the rest of the loop body.
export func main() -> int {
    let mut total = 0;
    for i in 1..11 {
        if i % 3 == 0 {
            continue;
        }
        total += i;
    }
    # 1+2+4+5+7+8+10 = 37
    return total + 5;
}
