use "fixtures/module_math";

export func main() -> int {
    let value = module_add(20, 22);
    if value == 42 { return 42; }
    return value;
}
