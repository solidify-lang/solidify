export func main() -> int {
    let mut xs = [10, 20];
    xs = $push(xs, 12);
    return xs[0] + xs[1] + xs[2];
}
