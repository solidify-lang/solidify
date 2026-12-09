export func abs(x: int) -> int {
    if x < 0 { return -x; }
    return x;
}

export func min(a: int, b: int) -> int {
    if a < b { return a; }
    return b;
}

export func max(a: int, b: int) -> int {
    if a > b { return a; }
    return b;
}

export func clamp(x: int, lo: int, hi: int) -> int {
    if x < lo { return lo; }
    if x > hi { return hi; }
    return x;
}

export func gcd(a: int, b: int) -> int {
    let mut x = abs(a);
    let mut y = abs(b);
    while y != 0 {
        let t = y;
        y = x % y;
        x = t;
    }
    return x;
}

export func pow(base: int, exp: int) -> int {
    let mut b = base;
    let mut e = exp;
    let mut out = 1;
    while e > 0 {
        if e % 2 == 1 { out *= b; }
        b *= b;
        e /= 2;
    }
    return out;
}

export func is_prime(n: int) -> bool {
    if n < 2 { return false; }
    let mut d = 2;
    while d * d <= n {
        if n % d == 0 { return false; }
        d += 1;
    }
    return true;
}
