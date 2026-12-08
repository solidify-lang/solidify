# Macros may be declared after the function that uses them.
export func main() -> int {
    return double(21);
}

macro double(x) => quote (unquote(x) * 2);
