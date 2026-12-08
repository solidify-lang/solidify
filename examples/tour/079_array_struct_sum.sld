# 079 - sum fields across an array of structs.
type Pair = {
    a: int,
    b: int,
};

export func main() -> int {
    let ps = [
        Pair { a: 20, b: 1 },
        Pair { a: 0, b: 21 },
    ];
    let mut total = 0;
    for p in ps {
        total += p.a + p.b;
    }
    return total;
}
