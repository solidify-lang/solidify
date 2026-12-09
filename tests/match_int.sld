func classify(n: int) -> int {
    let mut out = 0;
    match n {
        0 => { out = 10; },
        1 => { out = 20; },
        2 => { out = 42; },
        otherwise => { out = -1; },
    }
    return out;
}

export func main() -> int {
    return classify(2);
}
