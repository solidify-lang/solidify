# 073 - $push returns a new, one-element-longer array.
export func main() -> int {
    let mut xs = [10, 20];
    xs = $push(xs, 12);
    if xs.len == 3 {
        return xs[0] + xs[1] + xs[2];
    }
    return 0;
}
