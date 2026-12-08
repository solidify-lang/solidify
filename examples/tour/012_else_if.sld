# 012 - else-if chains.
func grade(score: int) -> int {
    if score >= 90 {
        return 4;
    } else if score >= 80 {
        return 3;
    } else if score >= 70 {
        return 2;
    }
    return 1;
}

export func main() -> int {
    if grade(83) == 3 and grade(95) == 4 and grade(10) == 1 {
        return 42;
    }
    return 0;
}
