# 014 - while with a continuation step: (i += 1).
export func main() -> int {
    let mut i = 1;
    let mut total = 0;
    while i <= 9 : (i += 1) {
        total += i;
    }
    if total == 45 {
        return total - 3;
    }
    return 0;
}
