# 015 - loop runs until break fires.
export func main() -> int {
    let mut i = 0;
    loop {
        i += 1;
        if i == 42 {
            break;
        }
    }
    return i;
}
