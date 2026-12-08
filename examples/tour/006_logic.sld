# 006 - boolean logic: and, or, not.
export func main() -> int {
    let t = true;
    let f = false;
    if t and not f and (t or f) {
        return 42;
    }
    return 0;
}
