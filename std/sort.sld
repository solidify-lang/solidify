export func sort(xs: []int) -> int {
    let n = xs.len;
    let mut i = 0;
    while i < n {
        let mut j = 0;
        while j < n - 1 - i {
            if xs[j] > xs[j + 1] {
                let t = xs[j];
                xs[j] = xs[j + 1];
                xs[j + 1] = t;
            }
            j += 1;
        }
        i += 1;
    }
    return n;
}

export func sum(xs: []int) -> int {
    let mut total = 0;
    for v in xs { total += v; }
    return total;
}
