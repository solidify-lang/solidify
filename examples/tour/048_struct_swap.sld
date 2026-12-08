# 048 - swap two fields with a temporary.
type Pair = {
    a: int,
    b: int,
};

export func main() -> int {
    let mut p: Pair = Pair { a: 1, b: 41 };
    let t = p.a;
    p.a = p.b;
    p.b = t;
    if p.a == 41 and p.b == 1 {
        return 42;
    }
    return 0;
}
