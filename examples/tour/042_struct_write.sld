# 042 - write struct fields after construction.
type Point = {
    x: int,
    y: int,
};

export func main() -> int {
    let mut p: Point = Point { x: 0, y: 0 };
    p.x = 40;
    p.y = 2;
    if p.x + p.y == 42 {
        return 42;
    }
    return 0;
}
