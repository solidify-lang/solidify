# 093 - insertion sort an array in place.
func sort(xs: []int) {
    let n = xs.len;
    let mut i = 1;
    while i < n {
        let key = xs[i];
        let mut j = i - 1;
        while j >= 0 {
            if xs[j] <= key {
                break;
            }
            xs[j + 1] = xs[j];
            j -= 1;
        }
        xs[j + 1] = key;
        i += 1;
    }
}

export func main() -> int {
    let mut xs = [5, 4, 3, 2, 1];
    sort(xs);
    if xs[0] == 1 and xs[1] == 2 and xs[2] == 3 and xs[3] == 4 and xs[4] == 5 {
        return 42;
    }
    return 0;
}
