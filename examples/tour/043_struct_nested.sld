# 043 - nested struct values and nested field writes.
type Inner = {
    v: int,
};

type Outer = {
    inner: Inner,
    tag: int,
};

export func main() -> int {
    let mut o: Outer = Outer { inner: Inner { v: 40 }, tag: 0 };
    o.inner.v += 2;
    return o.inner.v + o.tag;
}
