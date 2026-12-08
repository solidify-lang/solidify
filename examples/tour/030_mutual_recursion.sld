# 030 - mutually recursive functions.
func is_even(n: int) -> bool {
    if n == 0 {
        return true;
    }
    return is_odd(n - 1);
}

func is_odd(n: int) -> bool {
    if n == 0 {
        return false;
    }
    return is_even(n - 1);
}

export func main() -> int {
    if is_even(42) and is_odd(7) and not is_even(9) {
        return 42;
    }
    return 0;
}
