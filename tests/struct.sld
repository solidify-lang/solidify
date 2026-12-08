type Pair = {
    a: int,
    b: int,
};

export func main() -> int {
    let p: Pair = Pair { a: 20, b: 10 };
    let q = Pair { a: 6, b: 6 };
    return p.a + p.b + q.a + q.b;
}
