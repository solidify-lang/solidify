# 095 - 2x2 matrix determinant with a struct.
type Mat = {
    a: int,
    b: int,
    c: int,
    d: int,
};

func det(m: Mat) -> int {
    return m.a * m.d - m.b * m.c;
}

export func main() -> int {
    let m: Mat = Mat { a: 10, b: 4, c: 2, d: 5 };
    return det(m);   # 50 - 8
}
