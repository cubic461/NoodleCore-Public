// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// copy.nc - shallow and deep copy utilities for NoodleCore
// Ported from copy.py 2026-03-11
// NOO-3455: de vorige versie was JavaScript (typeof, new Date/RegExp/Map/Set,
// dynamische objecten) en had nul definities in de NC-stdlib. Nu herschreven op
// het NC-typecontract: getypte arrays ([int]/[float]/[str]) en de
// collections.nc List/Dict-handles. De lengte van een alloc-array is geen
// runtime-eigenschap (NOO-1468), dus elke array-functie neemt n expliciet mee.

use "collections.nc"

// Een getypte array kopieren: element voor element (waarden zijn niet-gedeeld).
// Voor int/float is dit tegelijk shallow EN deep copy (elementen zijn waarden).
pub fn copy_ints(arr: [int], n: int) -> [int] {
    let out: [int] = alloc(n)
    let i: int = 0
    while i < n {
        out[i] = arr[i]
        i = i + 1
    }
    return out
}

pub fn copy_floats(arr: [float], n: int) -> [float] {
    let out: [float] = alloc(n)
    let i: int = 0
    while i < n {
        out[i] = arr[i]
        i = i + 1
    }
    return out
}

// Strings zijn onveranderlijk in NC: de array wordt gekopieerd, de stringwaarden
// worden gedeeld (een deep copy van bytes is niet nodig en heeft geen semantiek).
pub fn copy_strs(arr: [str], n: int) -> [str] {
    let out: [str] = alloc(n)
    let i: int = 0
    while i < n {
        out[i] = arr[i]
        i = i + 1
    }
    return out
}

// Shallow copy van een List: nieuwe lijst, zelfde element-pointers.
pub fn copy_list(list: *List) -> *List {
    return list_copy(list)
}

// Shallow copy van een Dict: nieuwe tabel, zelfde key/value-pointers.
pub fn copy_dict(dict: *Dict) -> *Dict {
    return dict_copy(dict)
}

// Deep copy van een List of Dict is zonder type-tag niet onderscheidbaar van een
// shallow copy (een element is een kale *void): daarom bestaat deepcopy hier alleen
// voor getypte arrays, waar de diepte bekend is.
pub fn deepcopy_ints(arr: [int], n: int) -> [int] {
    return copy_ints(arr, n)
}

pub fn deepcopy_floats(arr: [float], n: int) -> [float] {
    return copy_floats(arr, n)
}

pub fn deepcopy_strs(arr: [str], n: int) -> [str] {
    return copy_strs(arr, n)
}

// Structuur gelijkheid van twee getypte arrays (Python: deep_equal).
pub fn deep_equal_ints(a: [int], n_a: int, b: [int], n_b: int) -> bool {
    if n_a != n_b { return false }
    let i: int = 0
    while i < n_a {
        if a[i] != b[i] { return false }
        i = i + 1
    }
    return true
}

pub fn deep_equal_floats(a: [float], n_a: int, b: [float], n_b: int) -> bool {
    if n_a != n_b { return false }
    let i: int = 0
    while i < n_a {
        if a[i] != b[i] { return false }
        i = i + 1
    }
    return true
}

pub fn deep_equal_strs(a: [str], n_a: int, b: [str], n_b: int) -> bool {
    if n_a != n_b { return false }
    let i: int = 0
    while i < n_a {
        if string_equals(a[i], b[i]) == false { return false }
        i = i + 1
    }
    return true
}
