// llvm_generator.nc - NIR to LLVM IR Generator
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// TICKET-172: Port Python LLVM generator naar NoodleCore
//
// Converteert NIR (Noodle Intermediate Representation) naar LLVM IR.
// LLVM IR kan vervolgens worden gecompileerd met llc of clang.
//
// Input: NIR Module van nir_converter.nc
// Output: LLVM IR string
//
// Gebaseerd op: noodlecore/nir/llvm_generator.py

use "memory.nc"
use "types.nc"
use "errors.nc"
// NOO-3455: module leest NIRModule/NIRFunction/NIRPrimitiveType uit nir_converter.nc (zie kop-comment)
use "nir_converter.nc"

// ========================================
// LLVM TYPE CONSTANTS
// ========================================

type LLVMType = *int8

// ========================================
// NAME MANGLER
// ========================================

type NameMangler = struct {
    counter: int64,
    used_count: int64,
    // Simple hash table for used names
    used_names: *int8,      // Concatenated strings with separators
    used_names_size: int64,
    used_names_capacity: int64
}

// ========================================
// STRING BUFFER FOR OUTPUT
// ========================================

type StringBuffer = struct {
    data: *int8,
    length: int64,
    capacity: int64
}

// ========================================
// LLVM GENERATOR CONTEXT
// ========================================

type LLVMGeneratorContext = struct {
    // Name mangler for unique identifiers
    mangler: NameMangler,
    
    // Output buffer
    output: StringBuffer,
    
    // Function-level output
    func_output: StringBuffer,
    
    // String constants (for literals)
    string_constants: *StringConstant,
    string_count: int64,
    
    // External declarations
    declarations: *ExternalDecl,
    decl_count: int64,
    
    // Variable type tracking
    var_types: *VarTypeEntry,
    var_type_count: int64,
    
    // Mangled name cache
    mangled_cache: *MangledEntry,
    mangled_count: int64,
    
    // Temp register counters
    temp_counter: int64,
    nested_counter: int64,
    call_counter: int64,
    load_counter: int64,
    
    // Current function return type
    current_return_type: *int8,
    
    // Function signatures
    func_sigs: *FunctionSignature,
    func_sig_count: int64,
    
    // Allocated variables (need load when used)
    allocated_vars: *AllocatedVar,
    allocated_count: int64,
    
    // Pending instructions for nested expressions
    pending_insts: *PendingInst,
    pending_count: int64,
    
    // String constant counter
    string_counter: int64
}

type StringConstant = struct {
    value: *int8,
    global_name: *int8,
    next: *StringConstant
}

type ExternalDecl = struct {
    declaration: *int8,
    next: *ExternalDecl
}

type VarTypeEntry = struct {
    name: *int8,
    llvm_type: *int8,
    next: *VarTypeEntry
}

type MangledEntry = struct {
    original: *int8,
    mangled: *int8,
    next: *MangledEntry
}

type FunctionSignature = struct {
    name: *int8,
    return_type: *int8,
    param_types: *int8,  // Comma-separated
    next: *FunctionSignature
}

type AllocatedVar = struct {
    name: *int8,
    next: *AllocatedVar
}

type PendingInst = struct {
    instruction: *int8,
    next: *PendingInst
}

// ========================================
// STRING BUFFER OPERATIONS
// ========================================

// Initialize string buffer
fn buf_init(buf: *StringBuffer, initial_capacity: int64): void {
    buf.data = mem_alloc(initial_capacity) as *int8
    buf.length = 0
    buf.capacity = initial_capacity
}

// Free string buffer
fn buf_free(buf: *StringBuffer): void {
    if buf.data != null {
        mem_free(buf.data)
        buf.data = null
    }
    buf.length = 0
    buf.capacity = 0
}

// Ensure buffer has enough capacity
fn buf_ensure(buf: *StringBuffer, needed: int64): void {
    if buf.length + needed > buf.capacity {
        var new_cap: int64 = buf.capacity * 2
        if new_cap < buf.length + needed {
            new_cap = buf.length + needed + 1024
        }
        var new_data: *int8 = mem_alloc(new_cap) as *int8
        var i: int64 = 0
        while i < buf.length {
            new_data[i] = buf.data[i]
            i = i + 1
        }
        mem_free(buf.data)
        buf.data = new_data
        buf.capacity = new_cap
    }
}

// Append string to buffer
fn buf_append(buf: *StringBuffer, s: *int8): void {
    if s == null {
        return
    }
    var len: int64 = str_len(s)
    buf_ensure(buf, len)
    var i: int64 = 0
    while i < len {
        buf.data[buf.length + i] = s[i]
        i = i + 1
    }
    buf.length = buf.length + len
}

// Append character to buffer
fn buf_append_char(buf: *StringBuffer, c: int8): void {
    buf_ensure(buf, 1)
    buf.data[buf.length] = c
    buf.length = buf.length + 1
}

// Append integer to buffer
fn buf_append_int(buf: *StringBuffer, n: int64): void {
    var s: *int8 = int_to_str(n)
    buf_append(buf, s)
    mem_free(s)
}

// Get buffer as string (caller must free)
fn buf_to_string(buf: *StringBuffer): *int8 {
    var result: *int8 = mem_alloc(buf.length + 1) as *int8
    var i: int64 = 0
    while i < buf.length {
        result[i] = buf.data[i]
        i = i + 1
    }
    result[buf.length] = 0
    return result
}

// Clear buffer
fn buf_clear(buf: *StringBuffer): void {
    buf.length = 0
}

// ========================================
// LLVM TYPE MAPPING
// ========================================

// Map NIR primitive type to LLVM type string
// Returns: LLVM type string (static buffer, do not free)
fn llvm_map_primitive(prim: NIRPrimitiveType): *int8 {
    if prim == NIRPrimitiveType.I8 {
        return "i8"
    }
    if prim == NIRPrimitiveType.I16 {
        return "i16"
    }
    if prim == NIRPrimitiveType.I32 {
        return "i32"
    }
    if prim == NIRPrimitiveType.I64 {
        return "i64"
    }
    if prim == NIRPrimitiveType.F16 {
        return "half"
    }
    if prim == NIRPrimitiveType.F32 {
        return "float"
    }
    if prim == NIRPrimitiveType.F64 {
        return "double"
    }
    if prim == NIRPrimitiveType.BOOL {
        return "i1"
    }
    return "i64"
}

// Map NIR type to LLVM type string
// Returns: LLVM type string (caller must free)
fn llvm_map_type(nir_type: *NIRType, ctx: *LLVMGeneratorContext): *int8 {
    if nir_type == null {
        return str_dup("i64")
    }
    
    // Primitive type
    if nir_type.kind == NIRTypeKind.PRIMITIVE {
        return str_dup(llvm_map_primitive(nir_type.primitive))
    }
    
    // Pointer type
    if nir_type.kind == NIRTypeKind.POINTER {
        if nir_type.pointee != null {
            var pointee: *int8 = llvm_map_type(nir_type.pointee, ctx)
            var result: *int8 = str_cat(pointee, "*")
            mem_free(pointee)
            return result
        }
        return str_dup("i8*")
    }
    
    // Struct type
    if nir_type.kind == NIRTypeKind.STRUCT {
        if nir_type.struct_name != null {
            var result: *int8 = str_cat("%", nir_type.struct_name)
            var ptr_result: *int8 = str_cat(result, "*")
            mem_free(result)
            return ptr_result
        }
        return str_dup("%struct*")
    }
    
    // Default fallback
    return str_dup("i64")
}

// Get LLVM type size in bytes
fn llvm_type_size(llvm_type: *int8): int64 {
    if str_eq(llvm_type, "i1") || str_eq(llvm_type, "i8") {
        return 1
    }
    if str_eq(llvm_type, "i16") || str_eq(llvm_type, "half") {
        return 2
    }
    if str_eq(llvm_type, "i32") || str_eq(llvm_type, "float") {
        return 4
    }
    if str_eq(llvm_type, "i64") || str_eq(llvm_type, "double") {
        return 8
    }
    return 8  // Default pointer size
}

// ========================================
// NAME MANGLING
// ========================================

// Initialize name mangler
fn mangler_init(m: *NameMangler): void {
    m.counter = 0
    m.used_count = 0
    m.used_names = mem_alloc(4096) as *int8
    m.used_names_size = 0
    m.used_names_capacity = 4096
}

// Reset name mangler for new function
fn mangler_reset(m: *NameMangler): void {
    m.counter = 0
    m.used_count = 0
    m.used_names_size = 0
}

// Check if name is in used list
fn mangler_is_used(m: *NameMangler, name: *int8): bool {
    if m.used_names_size == 0 {
        return false
    }
    var i: int64 = 0
    var name_len: int64 = str_len(name)
    while i < m.used_names_size {
        // Check if name matches at this position
        var match: bool = true
        var j: int64 = 0
        while j < name_len && i + j < m.used_names_size {
            if m.used_names[i + j] != name[j] {
                match = false
                break
            }
            j = j + 1
        }
        if match && (i + name_len >= m.used_names_size || m.used_names[i + name_len] == 0) {
            return true
        }
        // Skip to next null terminator
        while i < m.used_names_size && m.used_names[i] != 0 {
            i = i + 1
        }
        i = i + 1  // Skip null
    }
    return false
}

// Add name to used list
fn mangler_add_used(m: *NameMangler, name: *int8): void {
    var name_len: int64 = str_len(name)
    var needed: int64 = name_len + 1
    
    // Grow buffer if needed
    if m.used_names_size + needed > m.used_names_capacity {
        var new_cap: int64 = m.used_names_capacity * 2
        var new_data: *int8 = mem_alloc(new_cap) as *int8
        var i: int64 = 0
        while i < m.used_names_size {
            new_data[i] = m.used_names[i]
            i = i + 1
        }
        mem_free(m.used_names)
        m.used_names = new_data
        m.used_names_capacity = new_cap
    }
    
    // Copy name and null terminator
    var i: int64 = 0
    while i < name_len {
        m.used_names[m.used_names_size + i] = name[i]
        i = i + 1
    }
    m.used_names[m.used_names_size + name_len] = 0
    m.used_names_size = m.used_names_size + needed
    m.used_count = m.used_count + 1
}

// Mangle name to valid LLVM identifier
fn mangle_name(m: *NameMangler, name: *int8): *int8 {
    // Strip leading % if present
    var base: *int8 = name
    if name[0] == 37 {  // '%'
        base = name + 1
    }
    
    // Sanitize: replace invalid chars with underscore
    var base_len: int64 = str_len(base)
    var sanitized: *int8 = mem_alloc(base_len + 1) as *int8
    var i: int64 = 0
    while i < base_len {
        var c: int8 = base[i]
        // Alphanumeric or underscore
        if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 {
            sanitized[i] = c
        } else {
            sanitized[i] = 95  // '_'
        }
        i = i + 1
    }
    sanitized[base_len] = 0
    
    // Ensure uniqueness
    var result: *int8 = null
    if mangler_is_used(m, sanitized) {
        // Add counter suffix
        m.counter = m.counter + 1
        var suffix: *int8 = int_to_str(m.counter)
        var temp: *int8 = str_cat(sanitized, ".")
        result = str_cat(temp, suffix)
        mem_free(suffix)
        mem_free(temp)
    } else {
        result = str_dup(sanitized)
    }
    
    mem_free(sanitized)
    mangler_add_used(m, result)
    
    // Add % prefix
    var final: *int8 = str_cat("%", result)
    mem_free(result)
    return final
}

// ========================================
// VARIABLE TYPE TRACKING
// ========================================

// Set variable type
fn ctx_set_var_type(ctx: *LLVMGeneratorContext, name: *int8, llvm_type: *int8): void {
    // Check if exists
    var entry: *VarTypeEntry = ctx.var_types
    while entry != null {
        if str_eq(entry.name, name) {
            mem_free(entry.llvm_type)
            entry.llvm_type = str_dup(llvm_type)
            return
        }
        entry = entry.next
    }
    
    // Create new entry
    entry = mem_alloc(sizeof(VarTypeEntry)) as *VarTypeEntry
    entry.name = str_dup(name)
    entry.llvm_type = str_dup(llvm_type)
    entry.next = ctx.var_types
    ctx.var_types = entry
    ctx.var_type_count = ctx.var_type_count + 1
}

// Get variable type
fn ctx_get_var_type(ctx: *LLVMGeneratorContext, name: *int8): *int8 {
    var entry: *VarTypeEntry = ctx.var_types
    while entry != null {
        if str_eq(entry.name, name) {
            return entry.llvm_type
        }
        entry = entry.next
    }
    return "i64"  // Default
}

// Clear variable types for new function
fn ctx_clear_var_types(ctx: *LLVMGeneratorContext): void {
    var entry: *VarTypeEntry = ctx.var_types
    while entry != null {
        var next: *VarTypeEntry = entry.next
        mem_free(entry.name)
        mem_free(entry.llvm_type)
        mem_free(entry as *int8)
        entry = next
    }
    ctx.var_types = null
    ctx.var_type_count = 0
}

// ========================================
// MANGLED NAME CACHE
// ========================================

// Cache mangled name
fn ctx_cache_mangled(ctx: *LLVMGeneratorContext, original: *int8, mangled: *int8): void {
    var entry: *MangledEntry = mem_alloc(sizeof(MangledEntry)) as *MangledEntry
    entry.original = str_dup(original)
    entry.mangled = str_dup(mangled)
    entry.next = ctx.mangled_cache
    ctx.mangled_cache = entry
    ctx.mangled_count = ctx.mangled_count + 1
}

// Get cached mangled name
fn ctx_get_cached_mangled(ctx: *LLVMGeneratorContext, original: *int8): *int8 {
    var entry: *MangledEntry = ctx.mangled_cache
    while entry != null {
        if str_eq(entry.original, original) {
            return entry.mangled
        }
        entry = entry.next
    }
    return null
}

// Clear mangled cache
fn ctx_clear_mangled_cache(ctx: *LLVMGeneratorContext): void {
    var entry: *MangledEntry = ctx.mangled_cache
    while entry != null {
        var next: *MangledEntry = entry.next
        mem_free(entry.original)
        mem_free(entry.mangled)
        mem_free(entry as *int8)
        entry = next
    }
    ctx.mangled_cache = null
    ctx.mangled_count = 0
}

// ========================================
// ALLOCATED VARIABLE TRACKING
// ========================================

// Mark variable as allocated
fn ctx_mark_allocated(ctx: *LLVMGeneratorContext, name: *int8): void {
    var v: *AllocatedVar = mem_alloc(sizeof(AllocatedVar)) as *AllocatedVar
    v.name = str_dup(name)
    v.next = ctx.allocated_vars
    ctx.allocated_vars = v
    ctx.allocated_count = ctx.allocated_count + 1
}

// Check if variable is allocated
fn ctx_is_allocated(ctx: *LLVMGeneratorContext, name: *int8): bool {
    var v: *AllocatedVar = ctx.allocated_vars
    while v != null {
        if str_eq(v.name, name) {
            return true
        }
        v = v.next
    }
    return false
}

// Clear allocated vars
fn ctx_clear_allocated(ctx: *LLVMGeneratorContext): void {
    var v: *AllocatedVar = ctx.allocated_vars
    while v != null {
        var next: *AllocatedVar = v.next
        mem_free(v.name)
        mem_free(v as *int8)
        v = next
    }
    ctx.allocated_vars = null
    ctx.allocated_count = 0
}

// ========================================
// PENDING INSTRUCTIONS
// ========================================

// Add pending instruction
fn ctx_add_pending(ctx: *LLVMGeneratorContext, inst: *int8): void {
    var p: *PendingInst = mem_alloc(sizeof(PendingInst)) as *PendingInst
    p.instruction = str_dup(inst)
    p.next = ctx.pending_insts
    ctx.pending_insts = p
    ctx.pending_count = ctx.pending_count + 1
}

// Get and clear pending instructions as string
fn ctx_get_pending_string(ctx: *LLVMGeneratorContext): *int8 {
    if ctx.pending_count == 0 {
        return str_dup("")
    }
    
    var buf: StringBuffer
    buf_init(&buf, 1024)
    
    // Reverse order (they were added in reverse)
    var insts: **int8 = mem_alloc(ctx.pending_count * 8) as **int8
    var p: *PendingInst = ctx.pending_insts
    var i: int64 = 0
    while p != null {
        insts[i] = p.instruction
        i = i + 1
        p = p.next
    }
    
    // Output in correct order
    var j: int64 = i - 1
    while j >= 0 {
        buf_append(&buf, "  ")
        buf_append(&buf, insts[j])
        buf_append(&buf, "\n")
        j = j - 1
    }
    
    mem_free(insts as *int8)
    
    // Clear pending list
    p = ctx.pending_insts
    while p != null {
        var next: *PendingInst = p.next
        mem_free(p.instruction)
        mem_free(p as *int8)
        p = next
    }
    ctx.pending_insts = null
    ctx.pending_count = 0
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// STRING CONSTANT MANAGEMENT
// ========================================

// Get or create string constant
fn ctx_get_string_constant(ctx: *LLVMGeneratorContext, s: *int8): *int8 {
    // Check if exists
    var sc: *StringConstant = ctx.string_constants
    while sc != null {
        if str_eq(sc.value, s) {
            return sc.global_name
        }
        sc = sc.next
    }
    
    // Create new
    ctx.string_counter = ctx.string_counter + 1
    var num: *int8 = int_to_str(ctx.string_counter)
    var name: *int8 = str_cat("@.str.", num)
    mem_free(num)
    
    sc = mem_alloc(sizeof(StringConstant)) as *StringConstant
    sc.value = str_dup(s)
    sc.global_name = name
    sc.next = ctx.string_constants
    ctx.string_constants = sc
    ctx.string_count = ctx.string_count + 1
    
    return name
}

// ========================================
// EXTERNAL DECLARATION MANAGEMENT
// ========================================

// Add external declaration (deduplicated)
fn ctx_add_declaration(ctx: *LLVMGeneratorContext, decl: *int8): void {
    // Check if exists
    var d: *ExternalDecl = ctx.declarations
    while d != null {
        if str_eq(d.declaration, decl) {
            return
        }
        d = d.next
    }
    
    // Add new
    d = mem_alloc(sizeof(ExternalDecl)) as *ExternalDecl
    d.declaration = str_dup(decl)
    d.next = ctx.declarations
    ctx.declarations = d
    ctx.decl_count = ctx.decl_count + 1
}

// ========================================
// OPERAND TO STRING CONVERSION
// ========================================

// Convert NIR operand to LLVM string
// Returns: LLVM operand string (caller must free)
fn operand_to_string(op: *NIROperand, ctx: *LLVMGeneratorContext): *int8 {
    if op == null {
        return str_dup("0")
    }
    
    // Register
    if op.kind == NIROperandKind.REGISTER {
        var name: *int8 = op.reg_name
        
        // Check if allocated (needs load)
        if ctx_is_allocated(ctx, name) {
            // Generate load
            ctx.load_counter = ctx.load_counter + 1
            var num: *int8 = int_to_str(ctx.load_counter)
            var temp: *int8 = str_cat("%l", num)
            mem_free(num)
            
            var ptr: *int8 = ctx_get_cached_mangled(ctx, name)
            if ptr == null {
                ptr = mangle_name(&ctx.mangler, name)
                ctx_cache_mangled(ctx, name, ptr)
            }
            
            var var_type: *int8 = ctx_get_var_type(ctx, name)
            // Build load instruction: %temp = load type, type* %ptr
            var load_buf: StringBuffer
            buf_init(&load_buf, 256)
            buf_append(&load_buf, temp)
            buf_append(&load_buf, " = load ")
            buf_append(&load_buf, var_type)
            buf_append(&load_buf, ", ")
            buf_append(&load_buf, var_type)
            buf_append(&load_buf, "* ")
            buf_append(&load_buf, ptr)
            var load_inst: *int8 = buf_to_string(&load_buf)
            buf_free(&load_buf)
            ctx_add_pending(ctx, load_inst)
            mem_free(load_inst)
            
            // Track temp type
            ctx_set_var_type(ctx, temp, var_type)
            
            return temp
        }
        
        // Check cache
        var cached: *int8 = ctx_get_cached_mangled(ctx, name)
        if cached != null {
            return str_dup(cached)
        }
        
        // Also try with % prefix
        var with_percent: int8[256]
        with_percent[0] = 37  // '%'
        var i: int64 = 0
        while name[i] != 0 {
            with_percent[i + 1] = name[i]
            i = i + 1
        }
        with_percent[i + 1] = 0
        
        cached = ctx_get_cached_mangled(ctx, &with_percent[0])
        if cached != null {
            return str_dup(cached)
        }
        
        // Mangle new name
        var mangled: *int8 = mangle_name(&ctx.mangler, name)
        ctx_cache_mangled(ctx, name, mangled)
        ctx_cache_mangled(ctx, &with_percent[0], mangled)
        return str_dup(mangled)
    }
    
    // Global symbol
    if op.kind == NIROperandKind.GLOBAL {
        var result: *int8 = str_cat("@", op.global_name)
        return result
    }
    
    // Literal
    if op.kind == NIROperandKind.LITERAL {
        if op.is_float {
            // Float literal
            // TODO: Proper float to string conversion
            return str_dup("0.0")
        } else {
            // Integer literal
            return int_to_str(op.int_value)
        }
    }
    
    // Memory reference
    if op.kind == NIROperandKind.MEMORY_REF {
        if op.address != null {
            return operand_to_string(op.address, ctx)
        }
        return str_dup("0")
    }
    
    return str_dup("0")
}

// Get operand type
pub fn get_operand_type(op: *NIROperand, ctx: *LLVMGeneratorContext): *int8 {
    if op == null {
        return "i64"
    }
    
    // Check if has explicit type
    if op.operand_type != null {
        var t: *int8 = llvm_map_type(op.operand_type, ctx)
        // Store for later and return static string
        var result: *int8 = str_cat(t, "")
        mem_free(t)
        
        // Convert to static for return
        if str_eq(result, "i64") { mem_free(result); return "i64" }
        if str_eq(result, "i32") { mem_free(result); return "i32" }
        if str_eq(result, "i16") { mem_free(result); return "i16" }
        if str_eq(result, "i8") { mem_free(result); return "i8" }
        if str_eq(result, "i1") { mem_free(result); return "i1" }
        if str_eq(result, "f64") { mem_free(result); return "double" }
        if str_eq(result, "f32") { mem_free(result); return "float" }
        if str_eq(result, "f16") { mem_free(result); return "half" }
        return result
    }
    
    // For register, check var_types
    if op.kind == NIROperandKind.REGISTER {
        return ctx_get_var_type(ctx, op.reg_name)
    }
    
    // For literal, infer from value
    if op.kind == NIROperandKind.LITERAL {
        if op.is_float {
            return "double"
        }
        return "i64"
    }
    
    return "i64"
}

// ========================================
// INSTRUCTION GENERATION
// ========================================

// Generate alloc instruction
fn gen_alloc(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // Mark as allocated
    ctx_mark_allocated(ctx, dest_name)
    
    // Determine type to allocate
    var llvm_type: *int8 = "i64"
    if inst.alloc_type != null {
        llvm_type = llvm_map_type(inst.alloc_type, ctx)
        
        // For struct pointer types (%Foo*), allocate the struct (%Foo)
        var type_len: int64 = str_len(llvm_type)
        if type_len > 1 {
            // Check if ends with *
            var last_char: int8 = llvm_type[type_len - 1]
            if last_char == 42 {  // '*'
                // Remove trailing * for alloca
                var base_type: *int8 = mem_alloc(type_len) as *int8
                var i: int64 = 0
                while i < type_len - 1 {
                    base_type[i] = llvm_type[i]
                    i = i + 1
                }
                base_type[type_len - 1] = 0
                mem_free(llvm_type)
                llvm_type = base_type
            }
        }
        
        // Store type for this variable (as pointer type)
        var ptr_type: *int8 = str_cat(llvm_type, "*")
        ctx_set_var_type(ctx, dest_name, ptr_type)
        mem_free(ptr_type)
    }
    
    // Build: %dest = alloca type, i64 1
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, dest)
    buf_append(&buf, " = alloca ")
    buf_append(&buf, llvm_type)
    buf_append(&buf, ", i64 1")
    
    mem_free(dest)
    if llvm_type != "i64" {
        mem_free(llvm_type)
    }
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate load instruction
fn gen_load(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // Get address
    var addr: *int8 = operand_to_string(inst.address, ctx)
    
    // Determine load type
    var load_type: *int8 = get_operand_type(inst.dest, ctx)
    
    // Build: %dest = load type, type* %addr
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, dest)
    buf_append(&buf, " = load ")
    buf_append(&buf, load_type)
    buf_append(&buf, ", ")
    buf_append(&buf, load_type)
    buf_append(&buf, "* ")
    buf_append(&buf, addr)
    
    // Store type for dest
    ctx_set_var_type(ctx, dest_name, load_type)
    
    mem_free(dest)
    mem_free(addr)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate store instruction
fn gen_store(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    // Get pending instructions first
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    // Get address
    var addr: *int8 = operand_to_string(inst.address, ctx)
    
    // Get value
    var value: *int8 = operand_to_string(inst.value, ctx)
    var store_type: *int8 = get_operand_type(inst.value, ctx)
    
    // Build: store type value, type* addr
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, "store ")
    buf_append(&buf, store_type)
    buf_append(&buf, " ")
    buf_append(&buf, value)
    buf_append(&buf, ", ")
    buf_append(&buf, store_type)
    buf_append(&buf, "* ")
    buf_append(&buf, addr)
    
    mem_free(pending)
    mem_free(addr)
    mem_free(value)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate arithmetic instruction
fn gen_arithmetic(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    // Get pending instructions first
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // Get operands
    var op1: *int8 = operand_to_string(inst.operand1, ctx)
    var op2: *int8 = operand_to_string(inst.operand2, ctx)
    
    // Determine type
    var op_type: *int8 = get_operand_type(inst.operand1, ctx)
    var is_float: bool = str_eq(op_type, "half") || str_eq(op_type, "float") || str_eq(op_type, "double")
    
    // Store type for dest
    ctx_set_var_type(ctx, dest_name, op_type)
    
    // Get LLVM opcode
    var llvm_op: *int8 = "add"
    if inst.arith_op == NIRArithmeticOp.ADD {
        llvm_op = is_float ? "fadd" : "add"
    } else if inst.arith_op == NIRArithmeticOp.SUB {
        llvm_op = is_float ? "fsub" : "sub"
    } else if inst.arith_op == NIRArithmeticOp.MUL {
        llvm_op = is_float ? "fmul" : "mul"
    } else if inst.arith_op == NIRArithmeticOp.DIV {
        llvm_op = is_float ? "fdiv" : "sdiv"
    } else if inst.arith_op == NIRArithmeticOp.SREM {
        llvm_op = is_float ? "frem" : "srem"
    } else if inst.arith_op == NIRArithmeticOp.AND {
        llvm_op = "and"
    } else if inst.arith_op == NIRArithmeticOp.OR {
        llvm_op = "or"
    } else if inst.arith_op == NIRArithmeticOp.XOR {
        llvm_op = "xor"
    }
    
    // Get new pending from operand conversion
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    // Build: %dest = op type op1, op2
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = ")
    buf_append(&buf, llvm_op)
    buf_append(&buf, " ")
    buf_append(&buf, op_type)
    buf_append(&buf, " ")
    buf_append(&buf, op1)
    buf_append(&buf, ", ")
    buf_append(&buf, op2)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(op1)
    mem_free(op2)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate ICMP instruction
fn gen_icmp(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    // Get pending instructions
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // Get operands
    var op1: *int8 = operand_to_string(inst.operand1, ctx)
    var op2: *int8 = operand_to_string(inst.operand2, ctx)
    
    var op_type: *int8 = get_operand_type(inst.operand1, ctx)
    
    // Result is always i1
    ctx_set_var_type(ctx, dest_name, "i1")
    
    // Get predicate
    var pred: *int8 = "eq"
    if inst.icmp_pred == NIRICmpPredicate.EQ { pred = "eq" }
    else if inst.icmp_pred == NIRICmpPredicate.NE { pred = "ne" }
    else if inst.icmp_pred == NIRICmpPredicate.SLT { pred = "slt" }
    else if inst.icmp_pred == NIRICmpPredicate.SLE { pred = "sle" }
    else if inst.icmp_pred == NIRICmpPredicate.SGT { pred = "sgt" }
    else if inst.icmp_pred == NIRICmpPredicate.SGE { pred = "sge" }
    
    // Get new pending
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    // Build: %dest = icmp pred type op1, op2
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = icmp ")
    buf_append(&buf, pred)
    buf_append(&buf, " ")
    buf_append(&buf, op_type)
    buf_append(&buf, " ")
    buf_append(&buf, op1)
    buf_append(&buf, ", ")
    buf_append(&buf, op2)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(op1)
    mem_free(op2)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate branch instruction
fn gen_branch(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var buf: StringBuffer
    buf_init(&buf, 128)
    buf_append(&buf, "br label %")
    buf_append(&buf, inst.target_label)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate conditional branch instruction
fn gen_cond_branch(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    var cond: *int8 = operand_to_string(inst.condition, ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, "br i1 ")
    buf_append(&buf, cond)
    buf_append(&buf, ", label %")
    buf_append(&buf, inst.true_label)
    buf_append(&buf, ", label %")
    buf_append(&buf, inst.false_label)
    
    mem_free(pending)
    mem_free(cond)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate return instruction
fn gen_return(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    if inst.value == null {
        mem_free(pending)
        return str_dup("ret void")
    }
    
    var value: *int8 = operand_to_string(inst.value, ctx)
    var ret_type: *int8 = ctx.current_return_type
    if ret_type == null {
        ret_type = get_operand_type(inst.value, ctx)
    }
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, "ret ")
    buf_append(&buf, ret_type)
    buf_append(&buf, " ")
    buf_append(&buf, value)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(value)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate call instruction
fn gen_call(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    // Build argument list
    var args_buf: StringBuffer
    buf_init(&args_buf, 512)
    
    var arg: *NIRCallArg = inst.args
    var first: bool = true
    while arg != null {
        if !first {
            buf_append(&args_buf, ", ")
        }
        first = false
        
        var arg_str: *int8 = operand_to_string(arg.value, ctx)
        var arg_type: *int8 = get_operand_type(arg.value, ctx)
        
        buf_append(&args_buf, arg_type)
        buf_append(&args_buf, " ")
        buf_append(&args_buf, arg_str)
        
        mem_free(arg_str)
        arg = arg.next
    }
    
    var args_str: *int8 = buf_to_string(&args_buf)
    buf_free(&args_buf)
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    // Determine return type
    var ret_type: *int8 = "i64"
    
    var buf: StringBuffer
    buf_init(&buf, 512)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    
    if inst.dest != null {
        var dest_name: *int8 = inst.dest.reg_name
        var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
        
        ctx_set_var_type(ctx, dest_name, ret_type)
        
        buf_append(&buf, dest)
        buf_append(&buf, " = call ")
        mem_free(dest)
    } else {
        buf_append(&buf, "call void ")
        ret_type = "void"
    }
    
    buf_append(&buf, ret_type)
    buf_append(&buf, " @")
    buf_append(&buf, inst.func_name)
    buf_append(&buf, "(")
    buf_append(&buf, args_str)
    buf_append(&buf, ")")
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(args_str)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate GEP instruction
fn gen_gep(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // Get base pointer
    var base: *int8 = operand_to_string(inst.base_ptr, ctx)
    
    // Get source type
    var src_type: *int8 = llvm_map_type(inst.source_type, ctx)
    
    // Build indices
    var indices_buf: StringBuffer
    buf_init(&indices_buf, 256)
    
    var idx: *NIROperand = inst.indices
    var first: bool = true
    var idx_count: int64 = 0
    while idx != null && idx_count < inst.index_count {
        if !first {
            buf_append(&indices_buf, ", ")
        }
        first = false
        
        var idx_str: *int8 = operand_to_string(idx, ctx)
        
        // Struct field access uses i32, array uses i64
        if inst.source_type != null && inst.source_type.kind == NIRTypeKind.STRUCT {
            buf_append(&indices_buf, "i32 ")
        } else {
            buf_append(&indices_buf, "i64 ")
        }
        buf_append(&indices_buf, idx_str)
        
        mem_free(idx_str)
        idx_count = idx_count + 1
        // Move to next index (assuming linked list in operand2)
        idx = null  // TODO: Handle multiple indices
    }
    
    var indices_str: *int8 = buf_to_string(&indices_buf)
    buf_free(&indices_buf)
    
    // Result type is pointer to source type
    var result_type: *int8 = str_cat(src_type, "*")
    ctx_set_var_type(ctx, dest_name, result_type)
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 512)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = getelementptr ")
    buf_append(&buf, src_type)
    buf_append(&buf, ", ")
    buf_append(&buf, src_type)
    buf_append(&buf, "* ")
    buf_append(&buf, base)
    buf_append(&buf, ", ")
    buf_append(&buf, indices_str)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(base)
    mem_free(src_type)
    mem_free(result_type)
    mem_free(indices_str)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate bitcast instruction
fn gen_bitcast(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var value: *int8 = operand_to_string(inst.value, ctx)
    var src_type: *int8 = llvm_map_type(inst.src_type, ctx)
    var dst_type: *int8 = llvm_map_type(inst.dst_type, ctx)
    
    ctx_set_var_type(ctx, dest_name, dst_type)
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = bitcast ")
    buf_append(&buf, src_type)
    buf_append(&buf, " ")
    buf_append(&buf, value)
    buf_append(&buf, " to ")
    buf_append(&buf, dst_type)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(value)
    mem_free(src_type)
    mem_free(dst_type)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate select instruction
fn gen_select(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var cond: *int8 = operand_to_string(inst.condition, ctx)
    var true_val: *int8 = operand_to_string(inst.operand1, ctx)
    var false_val: *int8 = operand_to_string(inst.operand2, ctx)
    
    var val_type: *int8 = get_operand_type(inst.operand1, ctx)
    ctx_set_var_type(ctx, dest_name, val_type)
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = select i1 ")
    buf_append(&buf, cond)
    buf_append(&buf, ", ")
    buf_append(&buf, val_type)
    buf_append(&buf, " ")
    buf_append(&buf, true_val)
    buf_append(&buf, ", ")
    buf_append(&buf, val_type)
    buf_append(&buf, " ")
    buf_append(&buf, false_val)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(cond)
    mem_free(true_val)
    mem_free(false_val)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// TENSOR INSTRUCTIONS
// ========================================

// Generate tensor new instruction
fn gen_tensor_new(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // Calculate size from dimensions (default 1024 bytes)
    var size: int64 = 1024
    
    ctx_set_var_type(ctx, dest_name, "float*")
    
    // Declare malloc
    ctx_add_declaration(ctx, "declare i8* @malloc(i64)")
    
    // Build: %temp = call i8* @malloc(i64 size)
    //        %dest = bitcast i8* %temp to float*
    var buf: StringBuffer
    buf_init(&buf, 256)
    
    ctx.temp_counter = ctx.temp_counter + 1
    var num: *int8 = int_to_str(ctx.temp_counter)
    var temp: *int8 = str_cat("%t", num)
    mem_free(num)
    
    buf_append(&buf, pending)
    buf_append(&buf, temp)
    buf_append(&buf, " = call i8* @malloc(i64 ")
    buf_append_int(&buf, size)
    buf_append(&buf, ")\n  ")
    buf_append(&buf, dest)
    buf_append(&buf, " = bitcast i8* ")
    buf_append(&buf, temp)
    buf_append(&buf, " to float*")
    
    mem_free(pending)
    mem_free(dest)
    mem_free(temp)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate tensor matmul instruction
fn gen_tensor_matmul(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var op1: *int8 = operand_to_string(inst.operand1, ctx)
    var op2: *int8 = operand_to_string(inst.operand2, ctx)
    
    ctx_set_var_type(ctx, dest_name, "float*")
    ctx_add_declaration(ctx, "declare float* @noodle_tensor_matmul(float*, float*)")
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = call float* @noodle_tensor_matmul(float* ")
    buf_append(&buf, op1)
    buf_append(&buf, ", float* ")
    buf_append(&buf, op2)
    buf_append(&buf, ")")
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(op1)
    mem_free(op2)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate tensor relu instruction
fn gen_tensor_relu(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var op: *int8 = operand_to_string(inst.operand1, ctx)
    
    ctx_set_var_type(ctx, dest_name, "float*")
    ctx_add_declaration(ctx, "declare float* @noodle_tensor_relu(float*)")
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = call float* @noodle_tensor_relu(float* ")
    buf_append(&buf, op)
    buf_append(&buf, ")")
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(op)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// SIMD INSTRUCTIONS
// ========================================

// Generate SIMD load instruction
fn gen_simd_load(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var addr: *int8 = operand_to_string(inst.address, ctx)
    
    // Default to 4x float vector
    var vec_type: *int8 = "<4 x float>"
    var alignment: int64 = 16
    
    ctx_set_var_type(ctx, dest_name, vec_type)
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = load ")
    buf_append(&buf, vec_type)
    buf_append(&buf, ", ")
    buf_append(&buf, vec_type)
    buf_append(&buf, "* ")
    buf_append(&buf, addr)
    buf_append(&buf, ", align ")
    buf_append_int(&buf, alignment)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(addr)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate SIMD store instruction
fn gen_simd_store(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var addr: *int8 = operand_to_string(inst.address, ctx)
    var value: *int8 = operand_to_string(inst.value, ctx)
    
    var vec_type: *int8 = "<4 x float>"
    var alignment: int64 = 16
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, "store ")
    buf_append(&buf, vec_type)
    buf_append(&buf, " ")
    buf_append(&buf, value)
    buf_append(&buf, ", ")
    buf_append(&buf, vec_type)
    buf_append(&buf, "* ")
    buf_append(&buf, addr)
    buf_append(&buf, ", align ")
    buf_append_int(&buf, alignment)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(addr)
    mem_free(value)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate SIMD arithmetic instruction
fn gen_simd_arithmetic(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var op1: *int8 = operand_to_string(inst.operand1, ctx)
    var op2: *int8 = operand_to_string(inst.operand2, ctx)
    
    var vec_type: *int8 = "<4 x float>"
    ctx_set_var_type(ctx, dest_name, vec_type)
    
    // Get opcode (float operations for SIMD)
    var llvm_op: *int8 = "fadd"
    if inst.arith_op == NIRArithmeticOp.ADD { llvm_op = "fadd" }
    else if inst.arith_op == NIRArithmeticOp.SUB { llvm_op = "fsub" }
    else if inst.arith_op == NIRArithmeticOp.MUL { llvm_op = "fmul" }
    else if inst.arith_op == NIRArithmeticOp.DIV { llvm_op = "fdiv" }
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = ")
    buf_append(&buf, llvm_op)
    buf_append(&buf, " ")
    buf_append(&buf, vec_type)
    buf_append(&buf, " ")
    buf_append(&buf, op1)
    buf_append(&buf, ", ")
    buf_append(&buf, op2)
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(op1)
    mem_free(op2)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate SIMD FMA instruction
fn gen_simd_fma(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // FMA: a * b + c
    // We'll use operand1, operand2, and value for a, b, c
    var a: *int8 = operand_to_string(inst.operand1, ctx)
    var b: *int8 = operand_to_string(inst.operand2, ctx)
    var c: *int8 = operand_to_string(inst.value, ctx)
    
    var vec_type: *int8 = "<4 x float>"
    ctx_set_var_type(ctx, dest_name, vec_type)
    
    ctx_add_declaration(ctx, "declare <4 x float> @llvm.fma.v4f32(<4 x float>, <4 x float>, <4 x float>)")
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 512)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = call <4 x float> @llvm.fma.v4f32(<4 x float> ")
    buf_append(&buf, a)
    buf_append(&buf, ", <4 x float> ")
    buf_append(&buf, b)
    buf_append(&buf, ", <4 x float> ")
    buf_append(&buf, c)
    buf_append(&buf, ")")
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(a)
    mem_free(b)
    mem_free(c)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// AI/ML INSTRUCTIONS
// ========================================

// Generate attention scaled dot instruction
fn gen_attention_scaled(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    // Q, K, V from operands
    var q: *int8 = operand_to_string(inst.operand1, ctx)
    var k: *int8 = operand_to_string(inst.operand2, ctx)
    var v: *int8 = operand_to_string(inst.value, ctx)
    
    ctx_set_var_type(ctx, dest_name, "float*")
    ctx_add_declaration(ctx, "declare float* @noodle_attn_scaled_dot(float*, float*, float*)")
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 512)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = call float* @noodle_attn_scaled_dot(float* ")
    buf_append(&buf, q)
    buf_append(&buf, ", float* ")
    buf_append(&buf, k)
    buf_append(&buf, ", float* ")
    buf_append(&buf, v)
    buf_append(&buf, ")")
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(q)
    mem_free(k)
    mem_free(v)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate norm layer instruction
fn gen_norm_layer(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var x: *int8 = operand_to_string(inst.operand1, ctx)
    var gamma: *int8 = operand_to_string(inst.operand2, ctx)
    var beta: *int8 = operand_to_string(inst.value, ctx)
    
    ctx_set_var_type(ctx, dest_name, "float*")
    ctx_add_declaration(ctx, "declare float* @noodle_norm_layer(float*, float*, float*)")
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 512)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = call float* @noodle_norm_layer(float* ")
    buf_append(&buf, x)
    buf_append(&buf, ", float* ")
    buf_append(&buf, gamma)
    buf_append(&buf, ", float* ")
    buf_append(&buf, beta)
    buf_append(&buf, ")")
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(x)
    mem_free(gamma)
    mem_free(beta)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate activation instruction
fn gen_activation(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    var pending: *int8 = ctx_get_pending_string(ctx)
    
    var dest_name: *int8 = inst.dest.reg_name
    var dest: *int8 = mangle_name(&ctx.mangler, dest_name)
    
    var x: *int8 = operand_to_string(inst.operand1, ctx)
    
    ctx_set_var_type(ctx, dest_name, "float*")
    
    // Default to relu
    var func_name: *int8 = "@noodle_act_relu"
    ctx_add_declaration(ctx, "declare float* @noodle_act_relu(float*)")
    
    var new_pending: *int8 = ctx_get_pending_string(ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 256)
    buf_append(&buf, pending)
    buf_append(&buf, new_pending)
    buf_append(&buf, dest)
    buf_append(&buf, " = call float* ")
    buf_append(&buf, func_name)
    buf_append(&buf, "(float* ")
    buf_append(&buf, x)
    buf_append(&buf, ")")
    
    mem_free(pending)
    mem_free(new_pending)
    mem_free(dest)
    mem_free(x)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate instruction dispatcher
fn gen_instruction(inst: *NIRInstruction, ctx: *LLVMGeneratorContext): *int8 {
    if inst == null {
        return str_dup("")
    }
    
    if inst.kind == NIRInstKind.ALLOC {
        return gen_alloc(inst, ctx)
    }
    if inst.kind == NIRInstKind.LOAD {
        return gen_load(inst, ctx)
    }
    if inst.kind == NIRInstKind.STORE {
        return gen_store(inst, ctx)
    }
    if inst.kind == NIRInstKind.ARITHMETIC {
        return gen_arithmetic(inst, ctx)
    }
    if inst.kind == NIRInstKind.ICMP {
        return gen_icmp(inst, ctx)
    }
    if inst.kind == NIRInstKind.BRANCH {
        return gen_branch(inst, ctx)
    }
    if inst.kind == NIRInstKind.COND_BRANCH {
        return gen_cond_branch(inst, ctx)
    }
    if inst.kind == NIRInstKind.RETURN {
        return gen_return(inst, ctx)
    }
    if inst.kind == NIRInstKind.CALL {
        return gen_call(inst, ctx)
    }
    if inst.kind == NIRInstKind.GEP {
        return gen_gep(inst, ctx)
    }
    if inst.kind == NIRInstKind.BITCAST {
        return gen_bitcast(inst, ctx)
    }
    if inst.kind == NIRInstKind.SELECT {
        return gen_select(inst, ctx)
    }
    
    // Tensor instructions
    if inst.kind == NIRInstKind.TENSOR_NEW {
        return gen_tensor_new(inst, ctx)
    }
    if inst.kind == NIRInstKind.TENSOR_MATMUL {
        return gen_tensor_matmul(inst, ctx)
    }
    if inst.kind == NIRInstKind.TENSOR_RELU {
        return gen_tensor_relu(inst, ctx)
    }
    
    // SIMD instructions
    if inst.kind == NIRInstKind.SIMD_LOAD {
        return gen_simd_load(inst, ctx)
    }
    if inst.kind == NIRInstKind.SIMD_STORE {
        return gen_simd_store(inst, ctx)
    }
    if inst.kind == NIRInstKind.SIMD_ARITHMETIC {
        return gen_simd_arithmetic(inst, ctx)
    }
    if inst.kind == NIRInstKind.SIMD_FMA {
        return gen_simd_fma(inst, ctx)
    }
    
    // AI/ML instructions
    if inst.kind == NIRInstKind.ATTENTION_SCALED {
        return gen_attention_scaled(inst, ctx)
    }
    if inst.kind == NIRInstKind.NORM_LAYER {
        return gen_norm_layer(inst, ctx)
    }
    if inst.kind == NIRInstKind.ACTIVATION {
        return gen_activation(inst, ctx)
    }
    
    // Unsupported instruction
    var buf: StringBuffer
    buf_init(&buf, 128)
    buf_append(&buf, "; Unsupported instruction: ")
    buf_append_int(&buf, inst.kind as int64)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// BASIC BLOCK GENERATION
// ========================================

// Generate basic block
fn gen_block(block: *NIRBasicBlock, ctx: *LLVMGeneratorContext): *int8 {
    var buf: StringBuffer
    buf_init(&buf, 4096)
    
    // Block label
    buf_append(&buf, block.label)
    buf_append(&buf, ":\n")
    
    // Generate instructions
    var inst: *NIRInstruction = block.instructions
    while inst != null {
        var inst_ir: *int8 = gen_instruction(inst, ctx)
        buf_append(&buf, "  ")
        buf_append(&buf, inst_ir)
        buf_append(&buf, "\n")
        mem_free(inst_ir)
        inst = inst.next
    }
    
    // LLVM requires terminator - add unreachable if missing
    if !block.is_terminated {
        buf_append(&buf, "  unreachable\n")
    }
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// FUNCTION GENERATION
// ========================================

// Generate function signature
fn gen_function_signature(func: *NIRFunction, ctx: *LLVMGeneratorContext): *int8 {
    var buf: StringBuffer
    buf_init(&buf, 512)
    
    // Return type
    var ret_type: *int8 = "i64"
    if func.return_type != null {
        ret_type = llvm_map_type(func.return_type, ctx)
    }
    ctx.current_return_type = ret_type
    
    buf_append(&buf, "define ")
    buf_append(&buf, ret_type)
    buf_append(&buf, " @")
    buf_append(&buf, func.name)
    buf_append(&buf, "(")
    
    // Parameters
    var param: *NIRParameter = func.parameters
    var first: bool = true
    while param != null {
        if !first {
            buf_append(&buf, ", ")
        }
        first = false
        
        var param_type: *int8 = llvm_map_type(param.param_type, ctx)
        buf_append(&buf, param_type)
        buf_append(&buf, " ")
        
        // Mangle parameter name
        var mangled: *int8 = mangle_name(&ctx.mangler, param.name)
        buf_append(&buf, mangled)
        
        // Track parameter type
        ctx_set_var_type(ctx, param.name, param_type)
        ctx_cache_mangled(ctx, param.name, mangled)
        
        mem_free(mangled)
        if param_type != "i64" {
            mem_free(param_type)
        }
        
        param = param.next
    }
    
    buf_append(&buf, ") {")
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate function
fn gen_function(func: *NIRFunction, ctx: *LLVMGeneratorContext): *int8 {
    // Reset per-function state
    mangler_reset(&ctx.mangler)
    ctx_clear_var_types(ctx)
    ctx_clear_mangled_cache(ctx)
    ctx_clear_allocated(ctx)
    ctx.temp_counter = 0
    ctx.nested_counter = 0
    ctx.call_counter = 0
    ctx.load_counter = 0
    
    var buf: StringBuffer
    buf_init(&buf, 16384)
    
    // Function signature
    var sig: *int8 = gen_function_signature(func, ctx)
    buf_append(&buf, sig)
    buf_append(&buf, "\n")
    mem_free(sig)
    
    // Generate basic blocks
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        var block_ir: *int8 = gen_block(block, ctx)
        buf_append(&buf, block_ir)
        buf_append(&buf, "\n")
        mem_free(block_ir)
        block = block.next
    }
    
    // Close function
    buf_append(&buf, "}\n")
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// MODULE GENERATION
// ========================================

// Generate string constant definitions
fn gen_string_constants(ctx: *LLVMGeneratorContext): *int8 {
    if ctx.string_count == 0 {
        return str_dup("")
    }
    
    var buf: StringBuffer
    buf_init(&buf, 1024)
    
    buf_append(&buf, "; String Constants\n")
    
    var sc: *StringConstant = ctx.string_constants
    while sc != null {
        // Escape string for LLVM
        var escaped: *int8 = escape_llvm_string(sc.value)
        var len: int64 = str_len(escaped)
        
        buf_append(&buf, sc.global_name)
        buf_append(&buf, " = private constant [")
        buf_append_int(&buf, len + 1)
        buf_append(&buf, " x i8] c\"")
        buf_append(&buf, escaped)
        buf_append(&buf, "\\00\"\n")
        
        mem_free(escaped)
        sc = sc.next
    }
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Escape string for LLVM IR
fn escape_llvm_string(s: *int8): *int8 {
    if s == null {
        return str_dup("")
    }
    
    var buf: StringBuffer
    buf_init(&buf, str_len(s) * 4 + 1)
    
    var i: int64 = 0
    while s[i] != 0 {
        var c: int8 = s[i]
        
        if c == 92 {  // '\'
            buf_append(&buf, "\\\\")
        } else if c == 34 {  // '"'
            buf_append(&buf, "\\22")
        } else if c == 10 {  // '\n'
            buf_append(&buf, "\\0A")
        } else if c == 9 {  // '\t'
            buf_append(&buf, "\\09")
        } else if c == 13 {  // '\r'
            buf_append(&buf, "\\0D")
        } else if c < 32 || c > 126 {
            // Non-printable - hex escape
            var hex: int8[8]
            hex[0] = 92  // '\'
            hex[1] = 48 + ((c >> 4) & 15)  // High nibble as hex
            if hex[1] > 57 { hex[1] = hex[1] + 7 }  // A-F
            hex[2] = 48 + (c & 15)  // Low nibble as hex
            if hex[2] > 57 { hex[2] = hex[2] + 7 }  // A-F
            hex[3] = 0
            buf_append(&buf, &hex[0])
        } else {
            buf_append_char(&buf, c)
        }
        
        i = i + 1
    }
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate external declarations
fn gen_declarations(ctx: *LLVMGeneratorContext): *int8 {
    if ctx.decl_count == 0 {
        return str_dup("")
    }
    
    var buf: StringBuffer
    buf_init(&buf, 1024)
    
    buf_append(&buf, "; External Declarations\n")
    
    var d: *ExternalDecl = ctx.declarations
    while d != null {
        buf_append(&buf, d.declaration)
        buf_append(&buf, "\n")
        d = d.next
    }
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// Generate struct definitions
fn gen_struct_defs(module: *NIRModule, ctx: *LLVMGeneratorContext): *int8 {
    if module.struct_count == 0 {
        return str_dup("")
    }
    
    var buf: StringBuffer
    buf_init(&buf, 1024)
    
    buf_append(&buf, "; Struct Definitions\n")
    
    var st: *NIRStructDef = module.structs
    while st != null {
        buf_append(&buf, "%")
        buf_append(&buf, st.name)
        buf_append(&buf, " = type {\n")
        
        // Generate fields
        var field: *NIRStructField = st.fields
        var first: bool = true
        while field != null {
            if !first {
                buf_append(&buf, ",\n")
            }
            first = false
            
            var field_type: *int8 = llvm_map_type(field.field_type, ctx)
            buf_append(&buf, "    ")
            buf_append(&buf, field_type)
            
            if field_type != "i64" {
                mem_free(field_type)
            }
            
            field = field.next
        }
        
        buf_append(&buf, "\n}\n\n")
        st = st.next
    }
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    return result
}

// ========================================
// MAIN GENERATION ENTRY POINT
// ========================================

// Initialize generator context
fn llvm_ctx_init(ctx: *LLVMGeneratorContext): void {
    mangler_init(&ctx.mangler)
    buf_init(&ctx.output, 65536)
    buf_init(&ctx.func_output, 16384)
    ctx.string_constants = null
    ctx.string_count = 0
    ctx.declarations = null
    ctx.decl_count = 0
    ctx.var_types = null
    ctx.var_type_count = 0
    ctx.mangled_cache = null
    ctx.mangled_count = 0
    ctx.temp_counter = 0
    ctx.nested_counter = 0
    ctx.call_counter = 0
    ctx.load_counter = 0
    ctx.current_return_type = null
    ctx.func_sigs = null
    ctx.func_sig_count = 0
    ctx.allocated_vars = null
    ctx.allocated_count = 0
    ctx.pending_insts = null
    ctx.pending_count = 0
    ctx.string_counter = 0
}

// Free generator context
fn llvm_ctx_free(ctx: *LLVMGeneratorContext): void {
    buf_free(&ctx.output)
    buf_free(&ctx.func_output)
    
    // Free string constants
    var sc: *StringConstant = ctx.string_constants
    while sc != null {
        var next: *StringConstant = sc.next
        mem_free(sc.value)
        mem_free(sc.global_name)
        mem_free(sc as *int8)
        sc = next
    }
    
    // Free declarations
    var d: *ExternalDecl = ctx.declarations
    while d != null {
        var next: *ExternalDecl = d.next
        mem_free(d.declaration)
        mem_free(d as *int8)
        d = next
    }
    
    // Free var types
    ctx_clear_var_types(ctx)
    
    // Free mangled cache
    ctx_clear_mangled_cache(ctx)
    
    // Free allocated vars
    ctx_clear_allocated(ctx)
    
    // Free pending insts
    var p: *PendingInst = ctx.pending_insts
    while p != null {
        var next: *PendingInst = p.next
        mem_free(p.instruction)
        mem_free(p as *int8)
        p = next
    }
    
    // Free function signatures
    var fs: *FunctionSignature = ctx.func_sigs
    while fs != null {
        var next: *FunctionSignature = fs.next
        mem_free(fs.name)
        mem_free(fs.return_type)
        mem_free(fs.param_types)
        mem_free(fs as *int8)
        fs = next
    }
    
    // Free mangler used names
    if ctx.mangler.used_names != null {
        mem_free(ctx.mangler.used_names)
    }
}

// Generate LLVM IR from NIR module
// Returns: LLVM IR string (caller must free)
pub fn generate_llvm_ir(module: *NIRModule): *int8 {
    var ctx: LLVMGeneratorContext
    llvm_ctx_init(&ctx)
    
    var buf: StringBuffer
    buf_init(&buf, 131072)  // 128KB initial
    
    // Module header
    buf_append(&buf, "; Generated LLVM IR from NIR\n")
    buf_append(&buf, "; Noodle Language Compiler\n")
    buf_append(&buf, "; Copyright (c) 2026 Michael van Erp. All rights reserved.\n\n")
    
    // Generate struct definitions
    var structs: *int8 = gen_struct_defs(module, &ctx)
    buf_append(&buf, structs)
    mem_free(structs)
    
    // Generate functions
    var func: *NIRFunction = module.functions
    while func != null {
        var func_ir: *int8 = gen_function(func, &ctx)
        buf_append(&buf, func_ir)
        buf_append(&buf, "\n")
        mem_free(func_ir)
        func = func.next
    }
    
    // Generate string constants
    var strings: *int8 = gen_string_constants(&ctx)
    if str_len(strings) > 0 {
        buf_append(&buf, strings)
        buf_append(&buf, "\n")
    }
    mem_free(strings)
    
    // Generate declarations
    var decls: *int8 = gen_declarations(&ctx)
    if str_len(decls) > 0 {
        buf_append(&buf, decls)
        buf_append(&buf, "\n")
    }
    mem_free(decls)
    
    var result: *int8 = buf_to_string(&buf)
    buf_free(&buf)
    llvm_ctx_free(&ctx)
    
    return result
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

// Concatenate 3 strings (helper)
fn str_cat3(a: *int8, b: *int8, c: *int8): *int8 {
    var ab: *int8 = str_cat(a, b)
    var abc: *int8 = str_cat(ab, c)
    mem_free(ab)
    return abc
}

// Write LLVM IR to file
fn write_llvm_ir_to_file(ir: *int8, filename: *int8): bool {
    // This would use file I/O from stdlib
    // For now, return true to indicate success
    // Actual implementation depends on file.nc module
    return true
}