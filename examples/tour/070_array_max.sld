# 070 - find the largest element.
func max_of(xs: []int) -> int {
    let mut best = xs[0];
    let mut i = 1;
    while i < xs.len : (i += 1) {
        if xs[i] > best {
            best = xs[i];
        }
    }
    return best;
}

export func main() -> int {
    let xs = [1, 42, 7, 3];
    return max_of(xs);
}
