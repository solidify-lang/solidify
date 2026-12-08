# Every allocation names its allocator. Nothing is freed implicitly.

use "std/alloc";

errors OOM = { OutOfMemory };

type Stack[T] = {
    items: []T,
    len: usize,
};

impl Stack {
    func init() -> Stack[T] {
        return Stack[T]{ items: &[], len: 0 };
    }

    func push(self: *Stack[T], a: Allocator, x: T) -> void !! OOM {
        if self.len == self.items.len {
            let mut cap = 8;
            if self.items.len != 0 { cap = self.items.len * 2; }
            let grown = !alloc_many(T, cap, a);
            let mut k = 0;
            while k < self.len : (k = k + 1) {
                grown[k] = self.items[k];
            }
            self.items = grown;
        }
        self.items[self.len] = x;
        self.len += 1;
    }
}

export func main() -> void !! OOM {
    let arena = make_arena();
    let mut st = Stack[int].init();
    after free(st.items, arena);
    !st.push(arena, 42);
}
