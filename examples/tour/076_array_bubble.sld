# 076 - bubble sort an array in place.
func sort(xs: []int) {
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
}

export func main() -> int {
    let mut xs = [5, 1, 4, 2, 3];
    sort(xs);
    if xs[0] == 1 and xs[1] == 2 and xs[2] == 3 and xs[3] == 4 and xs[4] == 5 {
        return 42;
    }
    return 0;
}
