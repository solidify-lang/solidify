# 003 - bindings, mutation, and copying a value.
export func main() -> int {
    let mut n = 40;
    n += 1;
    n += 1;
    let copy = n;
    if copy == 42 {
        return n;
    }
    return 0;
}
