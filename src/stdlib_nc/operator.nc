// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// operator.nc - Standard operators as functions for Noodle
// Python's operator module equivalent

// Comparison operators
pub fn lt(a, b) {
    return a < b;
}

pub fn le(a, b) {
    return a <= b;
}

pub fn gt(a, b) {
    return a > b;
}

pub fn ge(a, b) {
    return a >= b;
}

pub fn eq(a, b) {
    return a == b;
}

pub fn ne(a, b) {
    return a != b;
}

// Logical operators
pub fn not_(a) {
    return !a;
}

pub fn truth(obj) {
    return !!obj;
}

pub fn is_(a, b) {
    return a is b;
}

pub fn is_not(a, b) {
    return a is not b;
}

// Mathematical operators
pub fn add(a, b) {
    return a + b;
}

pub fn sub(a, b) {
    return a - b;
}

pub fn mul(a, b) {
    return a * b;
}

pub fn truediv(a, b) {
    return a / b;
}

pub fn floordiv(a, b) {
    return a // b;
}

pub fn mod(a, b) {
    return a % b;
}

pub fn neg(a) {
    return -a;
}

pub fn pos(a) {
    return +a;
}

pub fn abs(a) {
    return a < 0 ? -a : a;
}

pub fn inv(a) {
    return ~a;
}

pub fn lshift(a, b) {
    return a << b;
}

pub fn rshift(a, b) {
    return a >> b;
}

pub fn and_(a, b) {
    return a & b;
}

pub fn or_(a, b) {
    return a | b;
}

pub fn xor(a, b) {
    return a ^ b;
}

pub fn pow(a, b) {
    return a ** b;
}

// In-place operators (mutating versions)
pub fn iadd(a, b) {
    return a + b;
}

pub fn isub(a, b) {
    return a - b;
}

pub fn imul(a, b) {
    return a * b;
}

pub fn itruediv(a, b) {
    return a / b;
}

pub fn ifloordiv(a, b) {
    return a // b;
}

pub fn imod(a, b) {
    return a % b;
}

pub fn ipow(a, b) {
    return a ** b;
}

pub fn ilshift(a, b) {
    return a << b;
}

pub fn irshift(a, b) {
    return a >> b;
}

pub fn iand(a, b) {
    return a & b;
}

pub fn ior(a, b) {
    return a | b;
}

pub fn ixor(a, b) {
    return a ^ b;
}

// Sequence operators
pub fn concat(a, b) {
    return a + b;
}

pub fn contains(a, b) {
    return b in a;
}

pub fn countOf(a, b) {
    let count = 0;
    for (item in a) {
        if (item == b) {
            count = count + 1;
        }
    }
    return count;
}

pub fn indexOf(a, b) {
    let idx = 0;
    for (item in a) {
        if (item == b) {
            return idx;
        }
        idx = idx + 1;
    }
    return -1;
}

// Item and attribute access
pub fn getitem(obj, key) {
    return obj[key];
}

pub fn setitem(obj, key, value) {
    obj[key] = value;
}

pub fn delitem(obj, key) {
    delete obj[key];
}

pub fn attrgetter(name) {
    return fn(obj) {
        return obj[name];
    };
}

pub fn itemgetter(item) {
    return fn(obj) {
        return obj[item];
    };
}

pub fn methodcaller(name, *args) {
    return fn(obj) {
        return obj[name](*args);
    };
}

// Higher-order functions
pub fn call(obj, *args) {
    return obj(*args);
}

pub fn call_with_kwargs(obj, args, kwargs) {
    return obj(*args, **kwargs);
}

// Comparison helpers
pub fn lt_by(key_func, a, b) {
    return key_func(a) < key_func(b);
}

pub fn le_by(key_func, a, b) {
    return key_func(a) <= key_func(b);
}

pub fn gt_by(key_func, a, b) {
    return key_func(a) > key_func(b);
}

pub fn ge_by(key_func, a, b) {
    return key_func(a) >= key_func(b);
}

pub fn eq_by(key_func, a, b) {
    return key_func(a) == key_func(b);
}

// Length operations
pub fn length_hint(obj, default = 0) {
    // NC: geen dunder-dispatch (`obj.__len__`); string/array-lengte via len().
    let n = len(obj);
    if (n > 0) {
        return n;
    }
    return default;
}

// Type checking operators
pub fn is_number(obj) {
    return typeof(obj) == "number";
}

pub fn is_string(obj) {
    return typeof(obj) == "string";
}

pub fn is_bool(obj) {
    return typeof(obj) == "boolean";
}

pub fn is_null(obj) {
    return obj == null;
}

pub fn is_array(obj) {
    // NC: array-herkenning via runtime-headercheck (zelfde regel als array_length)
    return __nc_is_array(obj) > 0;
}

pub fn is_object(obj) {
    return typeof(obj) == "object" && obj != null && __nc_is_array(obj) == 0;
}

pub fn is_function(obj) {
    return typeof(obj) == "function";
}

pub fn is_callable(obj) {
    return typeof(obj) == "function";
}

// Utility functions
pub fn identity(obj) {
    return obj;
}

pub fn const(value) {
    return fn() {
        return value;
    };
}

pub fn flip(func) {
    return fn(a, b) {
        return func(b, a);
    };
}

pub fn compose(f, g) {
    return fn(x) {
        return f(g(x));
    };
}

pub fn pipe(f, g) {
    return fn(x) {
        return g(f(x));
    };
}

// Common functional patterns
pub fn curry(func, arity) {
    let curried = fn(*args) {
        if (len(args) >= arity) {
            return func(*args);
        }
        return fn(*more_args) {
            return curried(*args, *more_args);
        };
    };
    return curried;
}

pub fn partial(func, *fixed_args) {
    return fn(*args) {
        return func(*fixed_args, *args);
    };
}

// Math helpers
pub fn clamp(value, min_val, max_val) {
    if (value < min_val) return min_val;
    if (value > max_val) return max_val;
    return value;
}

pub fn between(value, min_val, max_val) {
    return min_val <= value && value <= max_val;
}

pub fn sign(value) {
    if (value > 0) return 1;
    if (value < 0) return -1;
    return 0;
}

pub fn max(*args) {
    let result = args[0];
    for (let i = 1; i < len(args); i = i + 1) {
        if (args[i] > result) {
            result = args[i];
        }
    }
    return result;
}

pub fn min(*args) {
    let result = args[0];
    for (let i = 1; i < len(args); i = i + 1) {
        if (args[i] < result) {
            result = args[i];
        }
    }
    return result;
}
