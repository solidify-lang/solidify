# 067 - assign into an array element.
export func main() -> int {
    let mut xs = [0, 0, 0];
    xs[0] = 20;
    xs[1] = 22;
    xs[2] = 0;
    return xs[0] + xs[1] + xs[2];
}
