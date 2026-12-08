# 045 - a function that returns a struct.
type Point = {
    x: int,
    y: int,
};

func make_point(x: int, y: int) -> Point {
    return Point { x: x, y: y };
}

export func main() -> int {
    let p: Point = make_point(20, 22);
    return p.x + p.y;
}
