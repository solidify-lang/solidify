# Macros can expand to calls to other macros.
macro when(cond, body) => quote {
    if unquote(cond) {
        unquote(body);
    }
};

macro unless(cond, body) => quote {
    when(not unquote(cond), unquote(body));
};

export func main() -> int {
    unless(1 == 0, {
        return 42;
    });
    return 1;
}
