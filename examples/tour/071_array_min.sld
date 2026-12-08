# 071 - find the smallest element.
func min_of(xs: []int) -> int {
    let mut best = xs[0];
    let mut i = 1;
    while i < xs.len {
        if xs[i] < best {
            best = xs[i];
        }
        i += 1;
    }
    return best;
}

export func main() -> int {
    let xs = [9, 6, 11];
    return min_of(xs) + 36;   # 6 + 36
}
