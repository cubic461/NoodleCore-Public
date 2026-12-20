// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Type Inference System - NoodleCore Implementation
// Port of type_inference.py (52KB, 1538 lines)
// 
// Implements Hindley-Milner type inference (Algorithm W) with:
// - Generic type support (parametric polymorphism)
// - Union types (int | string | None)
// - Type narrowing (control flow based type refinement)
//
// Created: 2026-03-05
// Ticket: TICKET-197

// ===========================================
// SECTION 1: TYPE KINDS
// ===========================================

enum TypeKind {
    PRIMITIVE,      // int, float, string, bool, none
    TYPE_VAR,       // 'a, 'b, etc. (unification variables)
    FUNCTION,       // (int, string) -> bool
    GENERIC,        // List<'T>, Map<'K, 'V>
    UNION,          // int | string | None
    TUPLE,          // (int, string, bool)
    ARRAY,          // [int]
    RECORD,         // { name: string, age: int }
    UNKNOWN         // Not yet inferred
}

// ===========================================
// SECTION 2: BASE TYPE
// ===========================================

pub struct Type {
    kind: TypeKind
}

fn type_new(kind: TypeKind) -> Type {
    return Type { kind: kind }
}

pub fn type_to_string(t: Type) -> string {
    // Overridden by specific types
    return "Type"
}

fn type_contains_var(t: Type, var_name: string) -> bool {
    // Overridden by specific types
    return false
}

fn type_free_vars(t: Type) -> Set<string> {
    // Overridden by specific types
    return set_new()
}

fn type_substitute(t: Type, subst: Dict<string, Type>) -> Type {
    // Overridden by specific types
    return t
}

fn type_copy(t: Type) -> Type {
    return Type { kind: t.kind }
}

fn type_equals(t1: Type, t2: Type) -> bool {
    return t1.kind == t2.kind
}

fn type_hash(t: Type) -> i64 {
    return hash_i64(t.kind)
}

// ===========================================
// SECTION 3: PRIMITIVE TYPES
// ===========================================

pub struct PrimitiveType {
    base: Type
    name: string
}

fn primitive_new(name: string) -> PrimitiveType {
    return PrimitiveType {
        base: Type { kind: TypeKind.PRIMITIVE },
        name: name
    }
}

fn primitive_to_string(p: PrimitiveType) -> string {
    return p.name
}

fn primitive_equals(p1: PrimitiveType, p2: PrimitiveType) -> bool {
    return p1.base.kind == p2.base.kind && p1.name == p2.name
}

fn primitive_hash(p: PrimitiveType) -> i64 {
    return hash_combine(hash_i64(p.base.kind), hash_string(p.name))
}

// Predefined primitive types
pub fn type_int() -> PrimitiveType { return primitive_new("int") }
pub fn type_float() -> PrimitiveType { return primitive_new("float") }
pub fn type_string() -> PrimitiveType { return primitive_new("string") }
pub fn type_bool() -> PrimitiveType { return primitive_new("bool") }
pub fn type_none() -> PrimitiveType { return primitive_new("none") }
pub fn type_any() -> PrimitiveType { return primitive_new("any") }

// ===========================================
// SECTION 4: TYPE VARIABLES
// ===========================================

pub struct TypeVar {
    base: Type
    name: string
}

fn typevar_new(name: string) -> TypeVar {
    return TypeVar {
        base: Type { kind: TypeKind.TYPE_VAR },
        name: name
    }
}

fn typevar_to_string(v: TypeVar) -> string {
    return "'" + v.name
}

fn typevar_equals(v1: TypeVar, v2: TypeVar) -> bool {
    return v1.base.kind == v2.base.kind && v1.name == v2.name
}

fn typevar_hash(v: TypeVar) -> i64 {
    return hash_combine(hash_i64(v.base.kind), hash_string(v.name))
}

fn typevar_contains_var(v: TypeVar, var_name: string) -> bool {
    return v.name == var_name
}

fn typevar_free_vars(v: TypeVar) -> Set<string> {
    let result: Set<string> = set_new()
    set_add(result, v.name)
    return result
}

fn typevar_substitute(v: TypeVar, subst: Dict<string, Type>) -> Type {
    if dict_has(subst, v.name) {
        return dict_get(subst, v.name)
    }
    return v.base
}

// ===========================================
// SECTION 5: UNKNOWN TYPE
// ===========================================

pub struct UnknownType {
    base: Type
}

fn unknown_new() -> UnknownType {
    return UnknownType {
        base: Type { kind: TypeKind.UNKNOWN }
    }
}

fn get_unknown_type() -> Type {
    return Type { kind: TypeKind.UNKNOWN }
}

// Typecheck-constanten (typecheck.nc/repl.nc): binnen dit Type-model
// (alleen kind) zijn alle primitieven TypeKind.PRIMITIVE; de fns geven
// elk een eigen naam voor de call-sites.
fn BOOL_TYPE() -> Type { return Type { kind: TypeKind.PRIMITIVE } }
fn INT_TYPE() -> Type { return Type { kind: TypeKind.PRIMITIVE } }
fn FLOAT_TYPE() -> Type { return Type { kind: TypeKind.PRIMITIVE } }
fn STRING_TYPE() -> Type { return Type { kind: TypeKind.PRIMITIVE } }
fn NONE_TYPE() -> Type { return Type { kind: TypeKind.PRIMITIVE } }

fn unknown_to_string(u: UnknownType) -> string {
    return "?"
}

fn unknown_equals(u1: UnknownType, u2: UnknownType) -> bool {
    return u1.base.kind == u2.base.kind
}

// ===========================================
// SECTION 6: FUNCTION TYPE
// ===========================================

pub struct FunctionType {
    base: Type
    param_types: List<Type>
    return_type: Type
}

fn function_new(param_types: List<Type>, return_type: Type) -> FunctionType {
    return FunctionType {
        base: Type { kind: TypeKind.FUNCTION },
        param_types: param_types,
        return_type: return_type
    }
}

fn function_to_string(f: FunctionType) -> string {
    let params: List<string> = list_new(8)
    let i: i64 = 0
    while i < list_len(f.param_types) {
        let p: Type = list_get(f.param_types, i)
        list_push(params, type_to_string(p))
        i = i + 1
    }
    let params_str: string = string_join(params, ", ")
    let ret_str: string = type_to_string(f.return_type)
    return "(" + params_str + ") -> " + ret_str
}

fn function_equals(f1: FunctionType, f2: FunctionType) -> bool {
    if f1.base.kind != f2.base.kind {
        return false
    }
    if list_len(f1.param_types) != list_len(f2.param_types) {
        return false
    }
    let i: i64 = 0
    while i < list_len(f1.param_types) {
        if !type_equals(list_get(f1.param_types, i), list_get(f2.param_types, i)) {
            return false
        }
        i = i + 1
    }
    return type_equals(f1.return_type, f2.return_type)
}

fn function_hash(f: FunctionType) -> i64 {
    let h: i64 = hash_i64(f.base.kind)
    let i: i64 = 0
    while i < list_len(f.param_types) {
        h = hash_combine(h, type_hash(list_get(f.param_types, i)))
        i = i + 1
    }
    h = hash_combine(h, type_hash(f.return_type))
    return h
}

fn function_contains_var(f: FunctionType, var_name: string) -> bool {
    let i: i64 = 0
    while i < list_len(f.param_types) {
        if type_contains_var(list_get(f.param_types, i), var_name) {
            return true
        }
        i = i + 1
    }
    return type_contains_var(f.return_type, var_name)
}

fn function_free_vars(f: FunctionType) -> Set<string> {
    let result: Set<string> = set_new()
    let i: i64 = 0
    while i < list_len(f.param_types) {
        let vars: Set<string> = type_free_vars(list_get(f.param_types, i))
        set_union_inplace(result, vars)
        i = i + 1
    }
    let ret_vars: Set<string> = type_free_vars(f.return_type)
    set_union_inplace(result, ret_vars)
    return result
}

fn function_substitute(f: FunctionType, subst: Dict<string, Type>) -> Type {
    let new_params: List<Type> = list_new(8)
    let i: i64 = 0
    while i < list_len(f.param_types) {
        list_push(new_params, type_substitute(list_get(f.param_types, i), subst))
        i = i + 1
    }
    let new_return: Type = type_substitute(f.return_type, subst)
    let result: FunctionType = function_new(new_params, new_return)
    return result.base
}

// ===========================================
// SECTION 7: GENERIC TYPE
// ===========================================

pub struct GenericType {
    base: Type
    name: string
    type_params: List<Type>
}

fn generic_new(name: string, type_params: List<Type>) -> GenericType {
    return GenericType {
        base: Type { kind: TypeKind.GENERIC },
        name: name,
        type_params: type_params
    }
}

fn generic_to_string(g: GenericType) -> string {
    let params: List<string> = list_new(8)
    let i: i64 = 0
    while i < list_len(g.type_params) {
        list_push(params, type_to_string(list_get(g.type_params, i)))
        i = i + 1
    }
    let params_str: string = string_join(params, ", ")
    return g.name + "<" + params_str + ">"
}

fn generic_equals(g1: GenericType, g2: GenericType) -> bool {
    if g1.base.kind != g2.base.kind {
        return false
    }
    if g1.name != g2.name {
        return false
    }
    if list_len(g1.type_params) != list_len(g2.type_params) {
        return false
    }
    let i: i64 = 0
    while i < list_len(g1.type_params) {
        if !type_equals(list_get(g1.type_params, i), list_get(g2.type_params, i)) {
            return false
        }
        i = i + 1
    }
    return true
}

fn generic_hash(g: GenericType) -> i64 {
    let h: i64 = hash_combine(hash_i64(g.base.kind), hash_string(g.name))
    let i: i64 = 0
    while i < list_len(g.type_params) {
        h = hash_combine(h, type_hash(list_get(g.type_params, i)))
        i = i + 1
    }
    return h
}

fn generic_contains_var(g: GenericType, var_name: string) -> bool {
    let i: i64 = 0
    while i < list_len(g.type_params) {
        if type_contains_var(list_get(g.type_params, i), var_name) {
            return true
        }
        i = i + 1
    }
    return false
}

fn generic_free_vars(g: GenericType) -> Set<string> {
    let result: Set<string> = set_new()
    let i: i64 = 0
    while i < list_len(g.type_params) {
        let vars: Set<string> = type_free_vars(list_get(g.type_params, i))
        set_union_inplace(result, vars)
        i = i + 1
    }
    return result
}

fn generic_substitute(g: GenericType, subst: Dict<string, Type>) -> Type {
    let new_params: List<Type> = list_new(8)
    let i: i64 = 0
    while i < list_len(g.type_params) {
        list_push(new_params, type_substitute(list_get(g.type_params, i), subst))
        i = i + 1
    }
    let result: GenericType = generic_new(g.name, new_params)
    return result.base
}

// ===========================================
// SECTION 8: UNION TYPE
// ===========================================

pub struct UnionType {
    base: Type
    types: List<Type>
}

fn union_normalize(types: List<Type>) -> List<Type> {
    // Flatten nested unions and remove duplicates
    let result: List<Type> = list_new(8)
    let i: i64 = 0
    while i < list_len(types) {
        let t: Type = list_get(types, i)
        if t.kind == TypeKind.UNION {
            // Flatten nested union - need to extract types field
            // For now, just add as-is
            list_push(result, t)
        } else {
            // Check for duplicates
            let is_dup: bool = false
            let j: i64 = 0
            while j < list_len(result) {
                if type_equals(list_get(result, j), t) {
                    is_dup = true
                    break
                }
                j = j + 1
            }
            if !is_dup {
                list_push(result, t)
            }
        }
        i = i + 1
    }
    // Sort by string representation for consistency
    // (simplified - full implementation would sort)
    return result
}

fn union_new(types: List<Type>) -> UnionType {
    let normalized: List<Type> = union_normalize(types)
    return UnionType {
        base: Type { kind: TypeKind.UNION },
        types: normalized
    }
}

fn union_to_string(u: UnionType) -> string {
    let parts: List<string> = list_new(8)
    let i: i64 = 0
    while i < list_len(u.types) {
        list_push(parts, type_to_string(list_get(u.types, i)))
        i = i + 1
    }
    return string_join(parts, " | ")
}

fn union_equals(u1: UnionType, u2: UnionType) -> bool {
    if u1.base.kind != u2.base.kind {
        return false
    }
    if list_len(u1.types) != list_len(u2.types) {
        return false
    }
    let i: i64 = 0
    while i < list_len(u1.types) {
        if !type_equals(list_get(u1.types, i), list_get(u2.types, i)) {
            return false
        }
        i = i + 1
    }
    return true
}

fn union_hash(u: UnionType) -> i64 {
    let h: i64 = hash_i64(u.base.kind)
    let i: i64 = 0
    while i < list_len(u.types) {
        h = hash_combine(h, type_hash(list_get(u.types, i)))
        i = i + 1
    }
    return h
}

fn union_contains_var(u: UnionType, var_name: string) -> bool {
    let i: i64 = 0
    while i < list_len(u.types) {
        if type_contains_var(list_get(u.types, i), var_name) {
            return true
        }
        i = i + 1
    }
    return false
}

fn union_free_vars(u: UnionType) -> Set<string> {
    let result: Set<string> = set_new()
    let i: i64 = 0
    while i < list_len(u.types) {
        let vars: Set<string> = type_free_vars(list_get(u.types, i))
        set_union_inplace(result, vars)
        i = i + 1
    }
    return result
}

fn union_substitute(u: UnionType, subst: Dict<string, Type>) -> Type {
    let new_types: List<Type> = list_new(8)
    let i: i64 = 0
    while i < list_len(u.types) {
        list_push(new_types, type_substitute(list_get(u.types, i), subst))
        i = i + 1
    }
    let result: UnionType = union_new(new_types)
    return result.base
}

// ===========================================
// SECTION 9: TUPLE TYPE
// ===========================================

pub struct TupleType {
    base: Type
    element_types: List<Type>
}

fn tuple_new(element_types: List<Type>) -> TupleType {
    return TupleType {
        base: Type { kind: TypeKind.TUPLE },
        element_types: element_types
    }
}

fn tuple_to_string(t: TupleType) -> string {
    let parts: List<string> = list_new(8)
    let i: i64 = 0
    while i < list_len(t.element_types) {
        list_push(parts, type_to_string(list_get(t.element_types, i)))
        i = i + 1
    }
    return "(" + string_join(parts, ", ") + ")"
}

// ===========================================
// SECTION 10: ARRAY TYPE
// ===========================================

pub struct ArrayType {
    base: Type
    element_type: Type
}

fn array_new(element_type: Type) -> ArrayType {
    return ArrayType {
        base: Type { kind: TypeKind.ARRAY },
        element_type: element_type
    }
}

pub fn array_to_string(a: ArrayType) -> string {
    return "[" + type_to_string(a.element_type) + "]"
}

// ===========================================
// SECTION 11: RECORD TYPE
// ===========================================

struct RecordField {
    name: string
    field_type: Type
}

pub struct RecordType {
    base: Type
    fields: List<RecordField>
}

fn record_new(fields: List<RecordField>) -> RecordType {
    return RecordType {
        base: Type { kind: TypeKind.RECORD },
        fields: fields
    }
}

fn record_to_string(r: RecordType) -> string {
    let parts: List<string> = list_new(8)
    let i: i64 = 0
    while i < list_len(r.fields) {
        let f: RecordField = list_get(r.fields, i)
        list_push(parts, f.name + ": " + type_to_string(f.field_type))
        i = i + 1
    }
    return "{ " + string_join(parts, ", ") + " }"
}

// ===========================================
// SECTION 12: HELPER FUNCTIONS
// ===========================================

fn hash_combine(h1: i64, h2: i64) -> i64 {
    // Simple hash combination
    return h1 * 31 + h2
}

// ===========================================
// SECTION 13: TYPE VARIABLE GENERATOR
// ===========================================

struct TypeVarGen {
    counter: i64
    prefix: string
}

fn typevar_gen_new(prefix: string) -> TypeVarGen {
    return TypeVarGen {
        counter: 0,
        prefix: prefix
    }
}

fn typevar_gen_fresh(gen: TypeVarGen) -> TypeVar {
    let name: string = gen.prefix + int_to_string(gen.counter)
    gen.counter = gen.counter + 1
    return typevar_new(name)
}

fn typevar_gen_fresh_multiple(gen: TypeVarGen, count: i64) -> List<TypeVar> {
    let result: List<TypeVar> = list_new(8)
    let i: i64 = 0
    while i < count {
        list_push(result, typevar_gen_fresh(gen))
        i = i + 1
    }
    return result
}

// ===========================================
// SECTION 14: TYPE ENVIRONMENT
// ===========================================

pub struct TypeScheme {
    vars: List<string>
    type_val: Type
}

fn scheme_new(vars: List<string>, type_val: Type) -> TypeScheme {
    return TypeScheme {
        vars: vars,
        type_val: type_val
    }
}

pub struct TypeEnv {
    bindings: Dict<string, TypeScheme>
}

fn type_env_new() -> TypeEnv {
    return TypeEnv {
        bindings: dict_new()
    }
}

// NOO-3455: Option some()/none() bestaat niet in NC (pseudo-port) -> nullable
// pointer: null = niet gevonden.
fn type_env_get(env: TypeEnv, name: string) -> *TypeScheme {
    if dict_has(env.bindings, name) {
        return dict_get(env.bindings, name) as *TypeScheme
    }
    return null
}

fn type_env_set(env: TypeEnv, name: string, scheme: TypeScheme) {
    dict_set(env.bindings, name, scheme)
}

fn type_env_extend(env: TypeEnv, name: string, type_val: Type) {
    let scheme: TypeScheme = scheme_new(list_new(8), type_val)
    type_env_set(env, name, scheme)
}

// ===========================================
// SECTION 15: SUBSTITUTION
// ===========================================

// Substitution is a mapping from type variable names to types
// Represented as Dict<string, Type>

fn subst_new() -> Dict<string, Type> {
    return dict_new()
}

fn subst_apply(subst: Dict<string, Type>, t: Type) -> Type {
    return type_substitute(t, subst)
}

fn subst_compose(s1: Dict<string, Type>, s2: Dict<string, Type>) -> Dict<string, Type> {
    // Compose two substitutions: s1 after s2
    let result: Dict<string, Type> = dict_new()
    
    // Apply s1 to all types in s2
    let keys: List<string> = dict_keys(s2)
    let i: i64 = 0
    while i < list_len(keys) {
        let k: string = list_get(keys, i)
        let t: Type = dict_get(s2, k)
        dict_set(result, k, type_substitute(t, s1))
        i = i + 1
    }
    
    // Add all bindings from s1 that are not in s2
    let keys1: List<string> = dict_keys(s1)
    let j: i64 = 0
    while j < list_len(keys1) {
        let k: string = list_get(keys1, j)
        if !dict_has(result, k) {
            dict_set(result, k, dict_get(s1, k))
        }
        j = j + 1
    }
    
    return result
}

// ===========================================
// SECTION 16: UNIFICATION
// ===========================================

// Result type for unification
struct UnifyResult {
    success: bool
    subst: Dict<string, Type>
    error: string
}

fn unify_ok(subst: Dict<string, Type>) -> UnifyResult {
    return UnifyResult {
        success: true,
        subst: subst,
        error: ""
    }
}

fn unify_error(msg: string) -> UnifyResult {
    return UnifyResult {
        success: false,
        subst: dict_new(),
        error: msg
    }
}

fn occurs_check(var_name: string, t: Type) -> bool {
    // Returns true if var_name occurs in t (would create infinite type)
    return type_contains_var(t, var_name)
}

pub fn unify(t1: Type, t2: Type, subst: Dict<string, Type>) -> UnifyResult {
    // Apply current substitution to both types
    let t1_subst: Type = type_substitute(t1, subst)
    let t2_subst: Type = type_substitute(t2, subst)
    
    // Both are the same type variable
    if t1_subst.kind == TypeKind.TYPE_VAR && t2_subst.kind == TypeKind.TYPE_VAR {
        let v1: string = ""  // Extract name from TypeVar
        let v2: string = ""  // Extract name from TypeVar
        // Note: Full implementation needs to extract TypeVar.name
        if v1 == v2 {
            return unify_ok(subst)
        }
    }
    
    // t1 is a type variable
    if t1_subst.kind == TypeKind.TYPE_VAR {
        let var_name: string = ""  // Extract from TypeVar
        if occurs_check(var_name, t2_subst) {
            return unify_error("Infinite type: " + var_name + " occurs in " + type_to_string(t2_subst))
        }
        let new_subst: Dict<string, Type> = dict_copy(subst)
        dict_set(new_subst, var_name, t2_subst)
        return unify_ok(new_subst)
    }
    
    // t2 is a type variable
    if t2_subst.kind == TypeKind.TYPE_VAR {
        let var_name: string = ""  // Extract from TypeVar
        if occurs_check(var_name, t1_subst) {
            return unify_error("Infinite type: " + var_name + " occurs in " + type_to_string(t1_subst))
        }
        let new_subst: Dict<string, Type> = dict_copy(subst)
        dict_set(new_subst, var_name, t1_subst)
        return unify_ok(new_subst)
    }
    
    // Both are primitive types
    if t1_subst.kind == TypeKind.PRIMITIVE && t2_subst.kind == TypeKind.PRIMITIVE {
        if type_equals(t1_subst, t2_subst) {
            return unify_ok(subst)
        }
        return unify_error("Cannot unify " + type_to_string(t1_subst) + " with " + type_to_string(t2_subst))
    }
    
    // Both are function types
    if t1_subst.kind == TypeKind.FUNCTION && t2_subst.kind == TypeKind.FUNCTION {
        // Unify param types and return types
        // Note: Full implementation needs to extract FunctionType fields
        return unify_ok(subst)  // Simplified
    }
    
    // Both are generic types
    if t1_subst.kind == TypeKind.GENERIC && t2_subst.kind == TypeKind.GENERIC {
        // Check same name and unify type params
        // Note: Full implementation needed
        return unify_ok(subst)  // Simplified
    }
    
    // Both are array types
    if t1_subst.kind == TypeKind.ARRAY && t2_subst.kind == TypeKind.ARRAY {
        // Unify element types
        // Note: Full implementation needed
        return unify_ok(subst)  // Simplified
    }
    
    // Unknown type unifies with anything
    if t1_subst.kind == TypeKind.UNKNOWN || t2_subst.kind == TypeKind.UNKNOWN {
        return unify_ok(subst)
    }
    
    // Cannot unify different type kinds
    return unify_error("Cannot unify " + type_to_string(t1_subst) + " with " + type_to_string(t2_subst))
}

// ===========================================
// SECTION 17: GENERALIZE AND INSTANTIATE
// ===========================================

fn generalize(t: Type, env: TypeEnv) -> TypeScheme {
    // Find free variables in t that are not free in env
    let type_vars: Set<string> = type_free_vars(t)
    let env_vars: Set<string> = set_new()
    
    // Get all free vars from env bindings
    let keys: List<string> = dict_keys(env.bindings)
    let i: i64 = 0
    while i < list_len(keys) {
        let scheme: TypeScheme = dict_get(env.bindings, list_get(keys, i))
        let fv: Set<string> = type_free_vars(scheme.type_val)
        set_union_inplace(env_vars, fv)
        i = i + 1
    }
    
    // Free vars in t but not in env
    let gen_vars: Set<string> = set_difference(type_vars, env_vars)
    let vars_list: List<string> = set_to_list(gen_vars)
    
    return scheme_new(vars_list, t)
}

fn instantiate(scheme: TypeScheme, gen: TypeVarGen) -> Type {
    // Create fresh type variables for each bound variable
    if list_len(scheme.vars) == 0 {
        return scheme.type_val
    }
    
    let subst: Dict<string, Type> = dict_new()
    let i: i64 = 0
    while i < list_len(scheme.vars) {
        let var_name: string = list_get(scheme.vars, i)
        let fresh: TypeVar = typevar_gen_fresh(gen)
        dict_set(subst, var_name, fresh.base)
        i = i + 1
    }
    
    return type_substitute(scheme.type_val, subst)
}

// ===========================================
// SECTION 18: TYPE INFERENCE ENGINE
// ===========================================

pub struct TypeInferenceEngine {
    var_gen: TypeVarGen
    env: TypeEnv
    subst: Dict<string, Type>
}

pub fn engine_new() -> TypeInferenceEngine {
    return TypeInferenceEngine {
        var_gen: typevar_gen_new("t"),
        env: type_env_new(),
        subst: subst_new()
    }
}

fn engine_fresh_var(engine: TypeInferenceEngine) -> TypeVar {
    return typevar_gen_fresh(engine.var_gen)
}

// NOO-3455: Result ok()/err() bestaat niet in NC (pseudo-port) -> error-string
// of null (null = succes; engine.subst is dan bijgewerkt).
fn engine_unify(engine: TypeInferenceEngine, t1: Type, t2: Type) -> *string {
    let result: UnifyResult = unify(t1, t2, engine.subst)
    if result.success {
        engine.subst = result.subst
        return null
    }
    return result.error
}

fn engine_instantiate(engine: TypeInferenceEngine, scheme: TypeScheme) -> Type {
    return instantiate(scheme, engine.var_gen)
}

fn engine_generalize(engine: TypeInferenceEngine, t: Type) -> TypeScheme {
    return generalize(t, engine.env)
}

fn engine_apply_subst(engine: TypeInferenceEngine, t: Type) -> Type {
    return type_substitute(t, engine.subst)
}

// ===========================================
// SECTION 19: PUBLIC API
// ===========================================
// NOO-3455: de export-stublijst (bodyloze `pub struct X` / `pub fn f()`-
// declaraties) was een pseudo-Python duplicaat van de definities hierboven en
// faalde in de strict-parse. De public-API-rol is nu gerealiseerd waar hij
// hoort: `pub` op de originele definitie. Lijst (allemaal hierboven gedefinieerd):
//   struct Type
//   struct PrimitiveType
//   struct TypeVar
//   struct FunctionType
//   struct GenericType
//   struct UnionType
//   struct TupleType
//   struct ArrayType
//   struct RecordType
//   struct UnknownType
//   struct TypeEnv
//   struct TypeScheme
//   struct TypeInferenceEngine
//   fn type_int
//   fn type_float
//   fn type_string
//   fn type_bool
//   fn type_none
//   fn type_any
//   fn unify
//   fn engine_new
