export func main() -> int {
    let mut i = 0;
    loop {
        i += 1;
        if i > 6 {
            break;
        }
        if i == 3 {
            continue;
        }
    }
    return i * 6;
}
