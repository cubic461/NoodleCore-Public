"""Systematic gap analysis: what Python features does NC NOT support?"""

# Each test function targets one Python feature.
# If @accelerate compiles it natively, the feature WORKS.
# If it falls back to Python or crashes, it's a GAP.

# === 1. DATA STRUCTURES ===
def test_list_append():
    items = []
    for i in range(10):
        items.append(i)
    return len(items)

def test_list_index():
    items = [1, 2, 3, 4, 5]
    return items[2]

def test_list_slice():
    items = [1, 2, 3, 4, 5]
    return items[1:3]

def test_dict_create():
    d = {}
    d["a"] = 1
    d["b"] = 2
    return d["a"] + d["b"]

def test_dict_literal():
    d = {"x": 10, "y": 20}
    return d["x"]

def test_set_create():
    s = set()
    s.add(1)
    s.add(2)
    s.add(1)
    return len(s)

def test_tuple_unpack():
    a, b = 10, 20
    return a + b

def test_nested_list():
    matrix = [[0]*3 for _ in range(3)]
    matrix[0][0] = 1
    return matrix[0][0]

# === 2. STRINGS ===
def test_string_format():
    name = "world"
    return f"Hello {name}"

def test_string_join():
    parts = ["a", "b", "c"]
    return "-".join(parts)

def test_string_split():
    s = "a,b,c"
    return s.split(",")

def test_string_strip():
    s = "  hello  "
    return s.strip()

def test_string_replace():
    s = "hello world"
    return s.replace("world", "NC")

def test_string_multiplication():
    return "ab" * 5

def test_string_upper():
    return "hello".upper()

def test_chr_ord():
    return chr(65) + str(ord('A'))

# === 3. CONTROL FLOW ===
def test_list_comprehension():
    return [x*x for x in range(10)]

def test_dict_comprehension():
    return {x: x*2 for x in range(5)}

def test_ternary():
    x = 10
    return "big" if x > 5 else "small"

def test_multiple_return():
    def helper():
        return 1, 2
    a, b = helper()
    return a + b

def test_while_with_break():
    i = 0
    while True:
        if i > 5:
            break
        i += 1
    return i

def test_try_except():
    try:
        x = 1 / 0
        return 0
    except:
        return -1

def test_nested_function():
    def inner(x):
        return x * 2
    return inner(5)

# === 4. NUMBERS & MATH ===
def test_float_arithmetic():
    x = 3.14
    y = 2.0
    return x * y

def test_integer_division():
    return 17 // 5

def test_modulo():
    return 17 % 5

def test_power():
    return 2 ** 10

def test_abs():
    return abs(-42)

def test_min_max():
    return min(3, 7) + max(3, 7)

def test_round():
    return round(3.14159, 2)

def test_bitwise():
    return (0xFF & 0x0F) | (1 << 4)

# === 5. FUNCTIONS & LAMBDAS ===
def test_lambda():
    f = lambda x: x * 2
    return f(5)

def test_default_args():
    def helper(a, b=10):
        return a + b
    return helper(5)

def test_kwargs():
    def helper(a, b=10, **kwargs):
        return a + b
    return helper(5, b=20)

def test_recursive():
    def fib(n):
        if n <= 1:
            return n
        return fib(n-1) + fib(n-2)
    return fib(10)

# === 6. FILE I/O ===
def test_file_read():
    with open("/tmp/test_nc_gap.txt", "w") as f:
        f.write("hello")
    with open("/tmp/test_nc_gap.txt", "r") as f:
        return f.read()

def test_file_write():
    with open("/tmp/test_nc.txt", "w") as f:
        f.write("hello")
    return 0

# === 7. CLASSES ===
class Point:
    def __init__(self, x, y):
        self.x = x
        self.y = y
    def distance(self):
        return self.x + self.y

def test_class():
    p = Point(3, 4)
    return p.distance()

# === 8. GENERATORS ===
def test_generator():
    def gen():
        for i in range(5):
            yield i
    return sum(gen())

# === 9. TYPE HINTS ===
def test_type_hints(x: int, y: int) -> int:
    return x + y

# === 10. ASSERTIONS ===
def test_assert():
    x = 42
    assert x == 42
    return x


if __name__ == '__main__':
    tests = [
        # Data structures
        ("list_append", test_list_append),
        ("list_index", test_list_index),
        ("list_slice", test_list_slice),
        ("dict_create", test_dict_create),
        ("dict_literal", test_dict_literal),
        ("set_create", test_set_create),
        ("tuple_unpack", test_tuple_unpack),
        ("nested_list", test_nested_list),
        # Strings
        ("string_format", test_string_format),
        ("string_join", test_string_join),
        ("string_split", test_string_split),
        ("string_strip", test_string_strip),
        ("string_replace", test_string_replace),
        ("string_multiplication", test_string_multiplication),
        ("string_upper", test_string_upper),
        ("chr_ord", test_chr_ord),
        # Control flow
        ("list_comprehension", test_list_comprehension),
        ("dict_comprehension", test_dict_comprehension),
        ("ternary", test_ternary),
        ("multiple_return", test_multiple_return),
        ("while_break", test_while_with_break),
        ("try_except", test_try_except),
        ("nested_function", test_nested_function),
        # Numbers
        ("float_arithmetic", test_float_arithmetic),
        ("integer_division", test_integer_division),
        ("modulo", test_modulo),
        ("power", test_power),
        ("abs_min_max", test_min_max),
        ("round", test_round),
        ("bitwise", test_bitwise),
        # Functions
        ("lambda", test_lambda),
        ("default_args", test_default_args),
        ("kwargs", test_kwargs),
        ("recursive", test_recursive),
        # File I/O
        ("file_read", test_file_read),
        ("file_write", test_file_write),
        # Classes
        ("class", test_class),
        # Generators
        ("generator", test_generator),
        # Type hints
        ("type_hints", lambda: test_type_hints(3, 4)),
        # Assert
        ("assert", test_assert),
    ]

    print(f"{'Feature':<25s} {'Result':<10s}")
    print("-" * 45)
    for name, func in tests:
        try:
            result = func()
            print(f"{name:<25s} OK   {result}")
        except Exception as e:
            print(f"{name:<25s} ERR  {e}")
