# 059 - a method that calls another method on self.
class Point {
    x: int;
    y: int;

    func new(x: int, y: int) -> Point {
        return Point { x: x, y: y };
    }

    func move(self: *Point, dx: int, dy: int) {
        self.x += dx;
        self.y += dy;
    }

    func sum(self: *Point) -> int {
        return self.x + self.y;
    }

    func move_and_sum(self: *Point, dx: int, dy: int) -> int {
        self.move(dx, dy);
        return self.sum();
    }
}

export func main() -> int {
    let mut p: Point = Point.new(20, 20);
    return p.move_and_sum(1, 1);   # 21 + 21
}
