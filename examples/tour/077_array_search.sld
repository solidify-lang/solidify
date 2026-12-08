# 077 - linear search returns an index or -1.
func find(xs: []int, target: int) -> int {
    let mut i = 0;
    while i < xs.len {
        if xs[i] == target {
            return i;
        }
        i += 1;
    }
    return -1;
}

export func main() -> int {
    let xs = [7, 11, 42, 3];
    let idx = find(xs, 42);
    if idx == 2 {
        return 42;
    }
    return idx;
}
