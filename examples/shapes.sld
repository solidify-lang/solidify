# No classes anywhere in this file.
# Data is a type, a contract is an interface, behaviour lives in impl.

use "std/io";

type Circle = { r: f64 };
type Rect = { w: f64, h: f64 };

interface Shape {
    area(self) -> f64;
    name(self) -> []const byte;
}

impl Shape for Circle {
    func area(self: *const Circle) -> f64 {
        return 3.141592653589793 * self.r * self.r;
    }
    func name(self: *const Circle) -> []const byte {
        return "circle";
    }
}

impl Shape for Rect {
    func area(self: *const Rect) -> f64 {
        return self.w * self.h;
    }
    func name(self: *const Rect) -> []const byte {
        return "rectangle";
    }
}

# Monomorphized: zero indirect calls, no vtable.
func total[T: Shape](xs: []const T) -> f64 {
    let mut acc = 0.0;
    for x in xs { acc += x.area(); }
    return acc;
}

# Composition, not inheritance. The delegate is a field you can see.
type Tinted = {
    inner: any Shape,
    rgb: u32,
};

impl Shape for Tinted {
    func area(self: *const Tinted) -> f64 {
        return self.inner.area();
    }
    func name(self: *const Tinted) -> []const byte {
        return "tinted";
    }
}

export func main() -> int {
    let circles = [Circle{ r: 1.0 }, Circle{ r: 2.0 }];
    let sum = total(circles);
    return 0;
}
