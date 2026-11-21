// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// lens.nc - Functional lenses for NoodleCore
// Ported from lens.py 2026-03-11

// Lens struct - getter and setter pair
type Lens = struct {
    get: function,
    set: function
}

// Create a lens for a property by name
pub fn prop(name: string) -> Lens {
    let getter = fn(obj: any) -> any {
        if is_dict(obj) {
            return obj[name]
        }
        return obj[name]
    }
    
    let setter = fn(obj: any, value: any) -> any {
        if is_dict(obj) {
            let new_obj = obj.copy()
            new_obj[name] = value
            return new_obj
        }
        // For structs, create copy with updated field
        return obj.with_field(name, value)
    }
    
    return Lens {
        get: getter,
        set: setter
    }
}

// Create a lens for list index
pub fn index(idx: int) -> Lens {
    let getter = fn(obj: list) -> any {
        return obj[idx]
    }
    
    let setter = fn(obj: list, value: any) -> list {
        let result = obj.copy()
        result[idx] = value
        return result
    }
    
    return Lens {
        get: getter,
        set: setter
    }
}

// Get value focused by lens
pub fn get(l: Lens, obj: any) -> any {
    return l.get(obj)
}

// Set value focused by lens
pub fn set(l: Lens, obj: any, value: any) -> any {
    return l.set(obj, value)
}

// Modify value focused by lens
pub fn modify(l: Lens, obj: any, f: function) -> any {
    let current = l.get(obj)
    let new_value = f(current)
    return l.set(obj, new_value)
}

// Compose two lenses for nested access
pub fn compose(l1: Lens, l2: Lens) -> Lens {
    let getter = fn(obj: any) -> any {
        let inner = l1.get(obj)
        return l2.get(inner)
    }
    
    let setter = fn(obj: any, value: any) -> any {
        let inner = l1.get(obj)
        let new_inner = l2.set(inner, value)
        return l1.set(obj, new_inner)
    }
    
    return Lens {
        get: getter,
        set: setter
    }
}

// Chain multiple lenses
pub fn chain(lenses: list) -> Lens {
    if lenses.length() == 0 {
        return noop()
    }
    
    let result = lenses[0]
    for i in range(1, lenses.length()) {
        result = compose(result, lenses[i])
    }
    return result
}

// No-op lens (identity)
pub fn noop() -> Lens {
    return Lens {
        get: fn(x: any) -> any { return x },
        set: fn(_: any, x: any) -> any { return x }
    }
}

// Test function
pub fn test() -> int {
    // Test prop lens
    let person = {"name": "Alice", "age": 30}
    let name_lens = prop("name")
    
    let name = get(name_lens, person)
    assert(name == "Alice", "lens.get failed")
    
    let updated = set(name_lens, person, "Bob")
    assert(updated["name"] == "Bob", "lens.set failed")
    assert(person["name"] == "Alice", "lens immutability failed")
    
    // Test index lens
    let arr = [10, 20, 30]
    let idx_lens = index(1)
    
    let val = get(idx_lens, arr)
    assert(val == 20, "lens.index get failed")
    
    // Test compose
    let nested = {"address": {"city": "Amsterdam"}}
    let address_lens = prop("address")
    let city_lens = prop("city")
    let composed = compose(address_lens, city_lens)
    
    let city = get(composed, nested)
    assert(city == "Amsterdam", "lens.compose failed")
    
    print("[OK] lens.nc tests passed")
    return 8
}
