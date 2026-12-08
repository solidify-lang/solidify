# 068 - .len reads the length word.
export func main() -> int {
    let xs = [1, 2, 3, 4, 5, 6, 7];
    if xs.len == 7 {
        return 42;
    }
    return xs.len;
}
