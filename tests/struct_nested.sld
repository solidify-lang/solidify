type Inner = {
    x: int,
    y: int,
};

type Outer = {
    inner: Inner,
    tag: int,
};

export func main() -> int {
    let o: Outer = Outer {
        inner: Inner { x: 10, y: 11 },
        tag: 21,
    };
    return o.inner.x + o.inner.y + o.tag;
}
