# 044 - pass a struct pointer and mutate the object.
type Box = {
    v: int,
};

func bump(b: *Box, by: int) {
    b.v += by;
}

export func main() -> int {
    let mut b: Box = Box { v: 40 };
    bump(b, 2);
    if b.v == 42 {
        return 42;
    }
    return 0;
}
