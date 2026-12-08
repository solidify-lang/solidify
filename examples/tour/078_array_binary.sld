# 078 - binary search a sorted array.
func bsearch(xs: []int, target: int) -> int {
    let mut lo = 0;
    let mut hi = xs.len - 1;
    while lo <= hi {
        let mid = (lo + hi) / 2;
        if xs[mid] == target {
            return mid;
        }
        if xs[mid] < target {
            lo = mid + 1;
        } else {
            hi = mid - 1;
        }
    }
    return -1;
}

export func main() -> int {
    let xs = [10, 20, 30, 42, 50, 60];
    let idx = bsearch(xs, 42);
    if idx == 3 {
        return 42;
    }
    return idx;
}
