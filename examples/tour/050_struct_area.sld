# 050 - struct passed by value (the pointer word) to a function.
type Rect = {
    w: int,
    h: int,
};

func area(r: Rect) -> int {
    return r.w * r.h;
}

export func main() -> int {
    let r: Rect = Rect { w: 6, h: 7 };
    if area(r) == 42 {
        return 42;
    }
    return 0;
}
