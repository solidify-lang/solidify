# `not` is logical negation; `~` stays bitwise.
func is_odd(n: int) -> bool {
    return n % 2 == 1;
}

export func main() -> int {
    let t = true;
    let f = false;
    if not f and not not t and not is_odd(4) and not is_odd(3) == false {
        return 42;
    }
    return 0;
}
