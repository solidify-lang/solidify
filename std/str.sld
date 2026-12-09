export func str_len(s: []const byte) -> int {
    let mut n = 0;
    while $peek8(s + n) != 0 : (n += 1) { }
    return n;
}

export func str_eq(a: []const byte, b: []const byte) -> bool {
    let an = str_len(a);
    if an != str_len(b) { return false; }
    let mut i = 0;
    while i < an : (i += 1) {
        if $peek8(a + i) != $peek8(b + i) { return false; }
    }
    return true;
}

export func starts_with(s: []const byte, prefix: []const byte) -> bool {
    let pn = str_len(prefix);
    if pn > str_len(s) { return false; }
    let mut i = 0;
    while i < pn : (i += 1) {
        if $peek8(s + i) != $peek8(prefix + i) { return false; }
    }
    return true;
}

export func parse_int(s: []const byte) -> int {
    let n = str_len(s);
    let mut i = 0;
    let mut sign = 1;
    if n > 0 and $peek8(s) == 45 {
        sign = -1;
        i = 1;
    }
    let mut value = 0;
    while i < n : (i += 1) {
        let c = $peek8(s + i);
        if c < 48 or c > 57 { return 0; }
        value = value * 10 + (c - 48);
    }
    return value * sign;
}
