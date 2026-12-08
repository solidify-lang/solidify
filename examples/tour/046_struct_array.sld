# 046 - an array of struct values.
type Point = {
    x: int,
    y: int,
};

export func main() -> int {
    let points = [
        Point { x: 1, y: 2 },
        Point { x: 3, y: 4 },
        Point { x: 5, y: 6 },
        Point { x: 7, y: 8 },
    ];
    let mut total = 0;
    for p in points {
        total += p.x + p.y;
    }
    # 3 + 7 + 11 + 15 = 36
    return total + 6;
}
