# 052 - compute a dot product with two structs.
type Vec = {
    x: int,
    y: int,
};

func dot(a: Vec, b: Vec) -> int {
    return a.x * b.x + a.y * b.y;
}

export func main() -> int {
    let a: Vec = Vec { x: 1, y: 2 };
    let b: Vec = Vec { x: 3, y: 4 };
    # 1*3 + 2*4 = 11
    return dot(a, b) * 4 - 2;
}
