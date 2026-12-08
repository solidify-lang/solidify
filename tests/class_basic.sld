class Point {
    x: int;
    y: int;

    func sum(self: *Point) -> int {
        return self.x + self.y;
    }
}

export func main() -> int {
    let p: Point = Point { x: 20, y: 22 };
    return p.sum();
}
