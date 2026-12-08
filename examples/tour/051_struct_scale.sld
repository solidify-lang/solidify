# 051 - scale a rectangle through a pointer parameter.
type Rect = {
    w: int,
    h: int,
};

func scale(r: *Rect, k: int) {
    r.w *= k;
    r.h *= k;
}

export func main() -> int {
    let mut r: Rect = Rect { w: 10, h: 11 };
    scale(r, 2);
    return r.w + r.h;   # 20 + 22
}
