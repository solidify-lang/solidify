type Box = {
    v: int,
};

export func main() -> int {
    let mut x = 12;
    x &= 10;
    if x != 8 {
        return 1;
    }
    x |= 3;
    if x != 11 {
        return 2;
    }
    x ^= 5;
    if x != 14 {
        return 3;
    }
    x <<= 2;
    if x != 56 {
        return 4;
    }
    x >>= 3;
    if x != 7 {
        return 5;
    }
    x %= 4;
    if x != 3 {
        return 6;
    }
    x *= 14;
    if x != 42 {
        return 7;
    }
    x /= 2;
    x -= 13;
    x += 34;
    if x != 42 {
        return 8;
    }
    let b = Box { v: 12 };
    b.v &= 10;
    if b.v != 8 {
        return 9;
    }
    b.v |= 3;
    b.v ^= 2;
    if b.v != 9 {
        return 10;
    }
    let xs = [12, 20];
    xs[0] <<= 1;
    if xs[0] != 24 {
        return 11;
    }
    xs[1] >>= 2;
    if xs[1] != 5 {
        return 12;
    }
    return 42;
}
