# 099 - a single-digit RPN calculator: "9 8 - 7 * 6 *" = 42.
func rpn(s: *u8, n: int) -> int {
    let mut stack = [0, 0, 0, 0, 0, 0, 0, 0];
    let mut sp = 0;
    let mut i = 0;

    while i < n {
        let ch = $peek8(s + i);
        if ch == 32 {
            i += 1;
            continue;
        }
        if ch >= 48 and ch <= 57 {
            stack[sp] = ch - 48;
            sp += 1;
        } else {
            let b = stack[sp - 1];
            sp -= 1;
            let a = stack[sp - 1];
            sp -= 1;
            if ch == 43 {
                stack[sp] = a + b;
            } else if ch == 45 {
                stack[sp] = a - b;
            } else {
                stack[sp] = a * b;
            }
            sp += 1;
        }
        i += 1;
    }
    return stack[0];
}

export func main() -> int {
    let v = rpn("9 8 - 7 * 6 *", 13);
    if v == 42 {
        return 42;
    }
    return v;
}
