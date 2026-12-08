# Two adjacent string literals: the linker must NUL-terminate each one, or
# $open reads the next literal as part of the path.
export func main() -> int {
    let a = $open("tests/fixtures/lexer_input.sld", 0, 0);
    let b = $open("tests/fixtures/parser_input.sld", 0, 0);
    if a < 0 or b < 0 {
        return 1;
    }
    $close(a);
    $close(b);
    return 42;
}
