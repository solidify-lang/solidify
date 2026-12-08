# 041 - declare a struct and use a struct literal.
type Point = {
    x: int,
    y: int,
};

export func main() -> int {
    let p: Point = Point { x: 20, y: 22 };
    return p.x + p.y;
}
