export func main() -> int {
    let mut xs = [1, 2, 3];
    xs[1] = 37;
    xs[2] += 1;
    return xs[0] + xs[1] + xs[2];
}
