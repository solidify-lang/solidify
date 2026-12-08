# Static impl dispatch: methods declared in `impl` blocks become Owner.method
# symbols, and dot calls pass the receiver as the first argument.
type Point = {
    x: int,
    y: int,
};

interface Shape {
    area(self) -> int;
}

impl Point {
    func sum(self: *Point) -> int {
        return self.x + self.y;
    }
}

impl Shape for Point {
    func area(self: *Point) -> int {
        return self.x;
    }
}

func total(p: *Point) -> int {
    return p.sum();
}

func area_of(p: *Point) -> int {
    return p.area();
}

export func main() -> int {
    let p = Point { x: 20, y: 22 };
    if total(p) != 42 {
        return 1;
    }
    if area_of(p) != 20 {
        return 2;
    }
    return 42;
}
