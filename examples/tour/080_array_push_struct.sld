# 080 - $push struct pointers into an initially empty array.
type Point = {
    x: int,
    y: int,
};

export func main() -> int {
    let mut points = [];
    points = $push(points, Point { x: 20, y: 1 });
    points = $push(points, Point { x: 0, y: 21 });

    let mut total = 0;
    for p in points {
        total += p.x + p.y;
    }
    return total;
}
