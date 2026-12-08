# 065 - composition: a class field holding another class instance.
class Point {
    x: int;
    y: int;

    func new(x: int, y: int) -> Point {
        return Point { x: x, y: y };
    }
}

class Line {
    a: Point;
    b: Point;

    func new(ax: int, ay: int, bx: int, by: int) -> Line {
        return Line {
            a: Point.new(ax, ay),
            b: Point.new(bx, by),
        };
    }

    func total(self: *Line) -> int {
        return self.a.x + self.a.y + self.b.x + self.b.y;
    }
}

export func main() -> int {
    let l: Line = Line.new(10, 11, 10, 11);
    return l.total();   # 42
}
