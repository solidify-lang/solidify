# 049 - return a struct built from two arguments.
type Point = {
    x: int,
    y: int,
};

func midpoint(a: Point, b: Point) -> Point {
    return Point { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 };
}

export func main() -> int {
    let a: Point = Point { x: 0, y: 0 };
    let b: Point = Point { x: 84, y: 84 };
    let m: Point = midpoint(a, b);
    return m.x;   # 42
}
