func sub(a: int, b: int) -> int {
    return a - b;
}

func mix(a: int, b: int, c: int) -> int {
    return a * 100 + b * 10 + c;
}

export func main() -> int {
    return mix(0, sub(9, 5), 2);
}
