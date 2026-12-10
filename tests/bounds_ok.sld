export func main() -> int {
    let xs = [10, 20, 30];
    if xs[0] != 10 {
        return 1;
    }
    if xs[2] != 30 {
        return 2;
    }
    xs[1] = 99;
    if xs[1] != 99 {
        return 3;
    }
    let v = xs[1..3];
    if v.len != 2 {
        return 4;
    }
    if v[0] != 99 {
        return 5;
    }
    v[1] = 31;
    if xs[2] != 31 {
        return 6;
    }
    for i, val in xs {
        if i == 2 and val != 31 {
            return 7;
        }
    }
    let w = v[0..1];
    if w[0] != 99 {
        return 8;
    }
    if xs[1..2][0] != 99 {
        return 9;
    }
    return 42;
}
