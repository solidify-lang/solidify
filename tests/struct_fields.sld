type Pair = {
    a: int,
    b: int,
};

export func main() -> int {
    let mut p: Pair = Pair { a: 38, b: 2 };
    p.a += 2;
    p.b = p.b * 2;
    return p.a + p.b - 2;
}
