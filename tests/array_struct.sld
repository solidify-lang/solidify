type P = {
    x: int,
    y: int,
};

export func main() -> int {
    let ps = [P { x: 10, y: 11 }, P { x: 20, y: 1 }];
    return ps[0].x + ps[0].y + ps[1].x + ps[1].y;
}
