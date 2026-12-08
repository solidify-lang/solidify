# 098 - a tiny token counter over a string literal.
func is_digit(c: int) -> bool {
    return c >= 48 and c <= 57;
}

func is_alpha(c: int) -> bool {
    if c >= 65 and c <= 90 {
        return true;
    }
    if c >= 97 and c <= 122 {
        return true;
    }
    return c == 95;
}

func is_ident(c: int) -> bool {
    return is_alpha(c) or is_digit(c);
}

func is_space(c: int) -> bool {
    return c == 32 or c == 9 or c == 10 or c == 13;
}

func tokens(s: *u8, n: int) -> int {
    let mut i = 0;
    let mut count = 0;
    while i < n {
        let c = $peek8(s + i);
        if is_space(c) {
            i += 1;
            continue;
        }
        count += 1;
        if is_alpha(c) {
            while i < n {
                if not is_ident($peek8(s + i)) {
                    break;
                }
                i += 1;
            }
            continue;
        }
        if is_digit(c) {
            while i < n {
                if not is_digit($peek8(s + i)) {
                    break;
                }
                i += 1;
            }
            continue;
        }
        i += 1;
    }
    return count;
}

export func main() -> int {
    # a, +, b, 42
    let n = tokens("a+b 42", 6);
    return n * 10 + 2;
}
