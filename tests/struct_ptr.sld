type Box = {
    v: int,
};

func bump(b: *Box) -> int {
    b.v += 2;
    return b.v;
}

export func main() -> int {
    let mut b: Box = Box { v: 40 };
    return bump(b);
}
