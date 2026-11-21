// Test method chain parsing
// Expected: obj.field.method() should produce valid NIR

struct Point {
    x: i64
    y: i64
}

struct Container {
    point: Point
}

fn get_value(self: Container): i64 {
    return self.point.x
}

fn main(): i64 {
    let c = Container { point: Point { x: 42, y: 0 } }
    let result = c.point.get_value()
    return result
}
