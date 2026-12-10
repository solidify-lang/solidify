type Pt = {
    x: f64,
    y: f64,
};

export func main() -> int {
    let a = 1.5;
    if a + 2.25 != 3.75 {
        return 1;
    }
    if a * 4.0 != 6.0 {
        return 2;
    }
    if 7.5 / 2.5 != 3.0 {
        return 3;
    }
    if 5.5 - 2.5 != 3.0 {
        return 4;
    }
    if not (a > 1.0) {
        return 5;
    }
    if not (1.0 < a) {
        return 6;
    }
    if a >= 1.5 {
    } else {
        return 7;
    }
    if a <= 1.4 {
        return 8;
    }
    if a != 1.5 {
        return 9;
    }
    let b = -a;
    if b != -1.5 {
        return 10;
    }
    let i = a as int;
    if i != 1 {
        return 11;
    }
    let f = 3 as f64;
    if f != 3.0 {
        return 12;
    }
    if f + 0.5 != 3.5 {
        return 13;
    }
    if 1e2 != 100.0 {
        return 14;
    }
    if 2.5e-1 != 0.25 {
        return 15;
    }
    let p = Pt { x: 1.5, y: 2.5 };
    if p.x + p.y != 4.0 {
        return 16;
    }
    if 0.1 + 0.2 <= 0.29 {
        return 17;
    }
    return 42;
}
