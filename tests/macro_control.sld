# Repeat with a nested macro in its body: the loop counter must be hygienic
# in the condition, the step, and the body.
macro when(cond, body) => quote {
    if unquote(cond) {
        unquote(body);
    }
};

macro unless(cond, body) => quote {
    when(not unquote(cond), unquote(body));
};

macro repeat(n, body) => quote {
    let mut i = 0;
    while i < unquote(n) : (i += 1) {
        unquote(body);
    }
};

export func main() -> int {
    let mut hits = 0;
    repeat(3, {
        unless(hits >= 3, {
            hits += 1;
        });
    });

    when(hits == 3, {
        return 42;
    });
    return hits;
}
