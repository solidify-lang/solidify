export func main() -> int {
    let a = 300 as u8;
    let b = 70000 as u16;
    if a != 44 { return a; }
    if b != 4464 { return b; }

    let c = $add_wrap(1 << 62, 1 << 62);
    if c >= 0 { return 3; }
    return 42;
}
