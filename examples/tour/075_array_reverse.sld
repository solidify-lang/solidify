# 075 - reverse an array in place.
func reverse(xs: []int) {
    let mut i = 0;
    let mut j = xs.len - 1;
    while i < j {
        let t = xs[i];
        xs[i] = xs[j];
        xs[j] = t;
        i += 1;
        j -= 1;
    }
}

export func main() -> int {
    let mut xs = [1, 2, 3, 4, 5, 6];
    reverse(xs);
    if xs[0] == 6 and xs[5] == 1 {
        return 42;
    }
    return 0;
}
