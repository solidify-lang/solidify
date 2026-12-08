# Slice views share storage; nested slices flatten and writes propagate.

export func main() -> int {
    let xs = [10, 20, 30, 40, 50];
    let s = xs[1..4];
    if s.len != 3 { return 1; }
    if s[0] != 20 or s[2] != 40 { return 2; }

    s[1] = 99;
    if xs[2] != 99 { return 3; }

    let t = s[1..3];
    if t.len != 2 { return 4; }
    if t[0] != 99 or t[1] != 40 { return 5; }

    let mut total = 0;
    for v in s {
        total += v;
    }
    if total != 20 + 99 + 40 { return 6; }

    if $len(s) != 3 { return 7; }

    let p = $push(s, 7);
    if p.len != 4 { return 8; }
    if p[0] != 20 or p[2] != 40 or p[3] != 7 { return 9; }
    if xs.len != 5 { return 10; }

    return 42;
}
