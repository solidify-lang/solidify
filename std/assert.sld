export func assert_eq(actual: int, expected: int) -> int {
    if actual != expected {
        $print("assert failed\n");
        $exit(1);
    }
    return 0;
}

export macro require(cond) => quote {
    if not (unquote(cond)) {
        $print("assert failed\n");
        $exit(1);
    }
};
