// nir_converter.nc - NoodleCore AST to NIR Converter
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// TICKET-171: Port Python NIR converter naar NoodleCore
// 
// Converteert AST (van parser.nc) naar NIR (Noodle Intermediate Representation).
// NIR is een register-based IR voor LLVM compilatie.
//
// Input: AST nodes van parser.nc
// Output: NIR Module met Functions, BasicBlocks en Instructions
//
// Gebaseerd op: noodlecore/nir/nc_to_nir.py

use "memory.nc"
use "types.nc"
use "errors.nc"
use "lexer.nc"

// ========================================
// NIR PRIMITIVE TYPES
// ========================================

type NIRPrimitiveType = enum {
    VOID = 0,
    I8 = 1,
    I16 = 2,
    I32 = 3,
    I64 = 4,
    F16 = 5,
    F32 = 6,
    F64 = 7,
    BOOL = 8
}

// ========================================
// NIR TYPE SYSTEM
// ========================================

type NIRTypeKind = enum {
    PRIMITIVE = 0,
    POINTER = 1,
    STRUCT = 2,
    TENSOR = 3,
    SIMD = 4,
    FUNCTION = 5
}

type NIRType = struct {
    kind: NIRTypeKind,
    
    // For primitive types
    primitive: NIRPrimitiveType,
    
    // For pointer types
    pointee: *NIRType,
    
    // For struct types
    struct_name: *int8,
    struct_fields: *NIRStructField,
    field_count: int64,
    
    // For tensor types
    element_type: *NIRType,
    dimensions: *int64,
    dim_count: int64,
    
    // For SIMD types
    simd_width: int64,
    
    // Size in bytes
    size: int64
}

type NIRStructField = struct {
    name: *int8,
    field_type: *NIRType,
    offset: int64,
    next: *NIRStructField
}

// ========================================
// NIR OPERANDS
// ========================================

type NIROperandKind = enum {
    REGISTER = 0,
    GLOBAL = 1,
    LITERAL = 2,
    MEMORY_REF = 3
}

type NIROperand = struct {
    kind: NIROperandKind,
    
    // For register
    reg_name: *int8,
    
    // For global symbol
    global_name: *int8,
    
    // For literal
    int_value: int64,
    float_value: float64,
    is_float: bool,
    
    // For memory reference
    address: *NIROperand,
    
    // Type info
    operand_type: *NIRType
}

// ========================================
// NIR INSTRUCTIONS
// ========================================

type NIRInstKind = enum {
    // Core instructions
    ALLOC = 0,
    LOAD = 1,
    STORE = 2,
    ARITHMETIC = 3,
    ICMP = 4,
    BRANCH = 5,
    COND_BRANCH = 6,
    RETURN = 7,
    CALL = 8,
    GEP = 9,
    BITCAST = 10,
    SELECT = 11,
    
    // Tensor instructions
    TENSOR_NEW = 20,
    TENSOR_MATMUL = 21,
    TENSOR_RELU = 22,
    
    // SIMD instructions
    SIMD_LOAD = 30,
    SIMD_STORE = 31,
    SIMD_ARITHMETIC = 32,
    SIMD_FMA = 33,
    
    // AI instructions
    ATTENTION_SCALED = 40,
    NORM_LAYER = 41,
    ACTIVATION = 42
}

type NIRArithmeticOp = enum {
    ADD = 0,
    SUB = 1,
    MUL = 2,
    DIV = 3,
    SREM = 4,
    AND = 5,
    OR = 6,
    XOR = 7
}

type NIRICmpPredicate = enum {
    EQ = 0,
    NE = 1,
    SLT = 2,
    SLE = 3,
    SGT = 4,
    SGE = 5
}

type NIRInstruction = struct {
    kind: NIRInstKind,
    
    // Destination register
    dest: *NIROperand,
    
    // For arithmetic
    arith_op: NIRArithmeticOp,
    operand1: *NIROperand,
    operand2: *NIROperand,
    
    // For ICMP
    icmp_pred: NIRICmpPredicate,
    
    // For load/store
    address: *NIROperand,
    value: *NIROperand,
    alloc_type: *NIRType,
    
    // For branches
    condition: *NIROperand,
    true_label: *int8,
    false_label: *int8,
    target_label: *int8,
    
    // For call
    func_name: *int8,
    args: *NIRCallArg,
    arg_count: int64,
    
    // For GEP
    base_ptr: *NIROperand,
    source_type: *NIRType,
    indices: *NIROperand,
    index_count: int64,
    
    // For bitcast
    src_type: *NIRType,
    dst_type: *NIRType,
    
    // Linked list
    next: *NIRInstruction
}

type NIRCallArg = struct {
    value: *NIROperand,
    next: *NIRCallArg
}

// ========================================
// NIR BASIC BLOCK
// ========================================

type NIRBasicBlock = struct {
    label: *int8,
    instructions: *NIRInstruction,
    last_instruction: *NIRInstruction,
    is_terminated: bool,
    next: *NIRBasicBlock
}

// ========================================
// NIR FUNCTION
// ========================================

type NIRParameter = struct {
    name: *int8,
    param_type: *NIRType,
    next: *NIRParameter
}

type NIRFunction = struct {
    name: *int8,
    parameters: *NIRParameter,
    param_count: int64,
    return_type: *NIRType,
    blocks: *NIRBasicBlock,
    block_count: int64,
    first_block: *NIRBasicBlock,
    current_block: *NIRBasicBlock,
    next: *NIRFunction
}

// ========================================
// NIR MODULE
// ========================================

type NIRModule = struct {
    functions: *NIRFunction,
    function_count: int64,
    structs: *NIRStructDef,
    struct_count: int64
}

type NIRStructDef = struct {
    name: *int8,
    fields: *NIRStructField,
    field_count: int64,
    size: int64,
    next: *NIRStructDef
}

// ========================================
// CONVERSION CONTEXT
// ========================================

type LoopContext = struct {
    continue_target: *int8,
    break_target: *int8,
    next: *LoopContext
}

type VariableEntry = struct {
    name: *int8,
    var_type: *NIRType,
    next: *VariableEntry
}

type ConversionContext = struct {
    // Current function being converted
    current_function: *NIRFunction,
    
    // Current block being built
    current_block: *NIRBasicBlock,
    
    // Variable type tracking
    variables: *VariableEntry,
    
    // Counter for temp registers
    temp_counter: int64,
    
    // Counter for block labels
    block_counter: int64,
    
    // Loop stack for break/continue
    loop_stack: *LoopContext,
    
    // Pending allocas to hoist to entry block
    pending_allocas: *NIRInstruction,
    last_alloca: *NIRInstruction,
    
    // Error tracking
    error_count: int64
}

// ========================================
// STRING UTILITIES
// ========================================

// String length
pub fn str_len(s: *int8): int64 {
    if s == null {
        return 0
    }
    var len: int64 = 0
    while s[len] != 0 {
        len = len + 1
    }
    return len
}

// String compare
pub fn str_eq(a: *int8, b: *int8): bool {
    if a == null || b == null {
        return a == b
    }
    var i: int64 = 0
    while a[i] != 0 && b[i] != 0 {
        if a[i] != b[i] {
            return false
        }
        i = i + 1
    }
    return a[i] == b[i]
}

// String duplicate
pub fn str_dup(s: *int8): *int8 {
    if s == null {
        return null
    }
    var len: int64 = str_len(s)
    var dup: *int8 = mem_alloc(len + 1) as *int8
    var i: int64 = 0
    while i < len {
        dup[i] = s[i]
        i = i + 1
    }
    dup[len] = 0
    return dup
}

// String to number
pub fn str_to_int(s: *int8): int64 {
    if s == null {
        return 0
    }
    var result: int64 = 0
    var sign: int64 = 1
    var i: int64 = 0
    
    if s[0] == 45 { // '-'
        sign = -1
        i = 1
    }
    
    while s[i] >= 48 && s[i] <= 57 { // '0' to '9'
        result = result * 10 + (s[i] - 48)
        i = i + 1
    }
    
    return result * sign
}

// Format integer to string
fn int_to_str(n: int64): *int8 {
    var buf: int8[32]
    var i: int64 = 30
    var neg: bool = false
    
    buf[31] = 0
    
    if n < 0 {
        neg = true
        n = -n
    }
    
    if n == 0 {
        buf[30] = 48 // '0'
        return str_dup(buf + 30)
    }
    
    while n > 0 && i > 0 {
        buf[i] = 48 + (n % 10)
        n = n / 10
        i = i - 1
    }
    
    if neg {
        buf[i] = 45 // '-'
        i = i - 1
    }
    
    return str_dup(buf + i + 1)
}

// Concatenate strings
pub fn str_cat(a: *int8, b: *int8): *int8 {
    var len_a: int64 = str_len(a)
    var len_b: int64 = str_len(b)
    var result: *int8 = mem_alloc(len_a + len_b + 1) as *int8
    
    var i: int64 = 0
    while i < len_a {
        result[i] = a[i]
        i = i + 1
    }
    
    var j: int64 = 0
    while j < len_b {
        result[i + j] = b[j]
        j = j + 1
    }
    result[i + j] = 0
    
    return result
}

// ========================================
// NIR TYPE CREATION
// ========================================

// Create primitive type
pub fn nir_primitive_type(prim: NIRPrimitiveType): *NIRType {
    var t: *NIRType = mem_alloc(sizeof(NIRType)) as *NIRType
    t.kind = NIRTypeKind.PRIMITIVE
    t.primitive = prim
    
    // Set size
    if prim == NIRPrimitiveType.I8 || prim == NIRPrimitiveType.BOOL {
        t.size = 1
    } else if prim == NIRPrimitiveType.I16 || prim == NIRPrimitiveType.F16 {
        t.size = 2
    } else if prim == NIRPrimitiveType.I32 || prim == NIRPrimitiveType.F32 {
        t.size = 4
    } else if prim == NIRPrimitiveType.I64 || prim == NIRPrimitiveType.F64 {
        t.size = 8
    } else {
        t.size = 0 // VOID
    }
    
    return t
}

// Create pointer type
fn nir_pointer_type(pointee: *NIRType): *NIRType {
    var t: *NIRType = mem_alloc(sizeof(NIRType)) as *NIRType
    t.kind = NIRTypeKind.POINTER
    t.pointee = pointee
    t.size = 8 // 64-bit pointer
    return t
}

// Create struct type
fn nir_struct_type(name: *int8): *NIRType {
    var t: *NIRType = mem_alloc(sizeof(NIRType)) as *NIRType
    t.kind = NIRTypeKind.STRUCT
    t.struct_name = str_dup(name)
    t.struct_fields = null
    t.field_count = 0
    t.size = 0
    return t
}

// ========================================
// NIR OPERAND CREATION
// ========================================

// Create register operand
pub fn nir_register(name: *int8): *NIROperand {
    var op: *NIROperand = mem_alloc(sizeof(NIROperand)) as *NIROperand
    op.kind = NIROperandKind.REGISTER
    op.reg_name = str_dup(name)
    op.operand_type = null
    return op
}

// Create global symbol operand
fn nir_global(name: *int8): *NIROperand {
    var op: *NIROperand = mem_alloc(sizeof(NIROperand)) as *NIROperand
    op.kind = NIROperandKind.GLOBAL
    op.global_name = str_dup(name)
    op.operand_type = null
    return op
}

// Create integer literal operand
pub fn nir_int_literal(value: int64): *NIROperand {
    var op: *NIROperand = mem_alloc(sizeof(NIROperand)) as *NIROperand
    op.kind = NIROperandKind.LITERAL
    op.int_value = value
    op.is_float = false
    op.operand_type = nir_primitive_type(NIRPrimitiveType.I64)
    return op
}

// Create float literal operand
pub fn nir_float_literal(value: float64): *NIROperand {
    var op: *NIROperand = mem_alloc(sizeof(NIROperand)) as *NIROperand
    op.kind = NIROperandKind.LITERAL
    op.float_value = value
    op.is_float = true
    op.operand_type = nir_primitive_type(NIRPrimitiveType.F64)
    return op
}

// Create memory reference operand
fn nir_memory_ref(addr: *NIROperand): *NIROperand {
    var op: *NIROperand = mem_alloc(sizeof(NIROperand)) as *NIROperand
    op.kind = NIROperandKind.MEMORY_REF
    op.address = addr
    op.operand_type = null
    return op
}

// ========================================
// NIR INSTRUCTION CREATION
// ========================================

// Create alloc instruction
pub fn nir_alloc(dest: *NIROperand, alloc_type: *NIRType): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.ALLOC
    inst.dest = dest
    inst.alloc_type = alloc_type
    inst.next = null
    return inst
}

// Create load instruction
fn nir_load(dest: *NIROperand, addr: *NIROperand): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.LOAD
    inst.dest = dest
    inst.address = addr
    inst.next = null
    return inst
}

// Create store instruction
fn nir_store(addr: *NIROperand, value: *NIROperand): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.STORE
    inst.address = addr
    inst.value = value
    inst.next = null
    return inst
}

// Create arithmetic instruction
pub fn nir_arithmetic(op: NIRArithmeticOp, dest: *NIROperand, op1: *NIROperand, op2: *NIROperand): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.ARITHMETIC
    inst.arith_op = op
    inst.dest = dest
    inst.operand1 = op1
    inst.operand2 = op2
    inst.next = null
    return inst
}

// Create ICMP instruction
fn nir_icmp(pred: NIRICmpPredicate, dest: *NIROperand, op1: *NIROperand, op2: *NIROperand): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.ICMP
    inst.icmp_pred = pred
    inst.dest = dest
    inst.operand1 = op1
    inst.operand2 = op2
    inst.next = null
    return inst
}

// Create unconditional branch
pub fn nir_branch(target: *int8): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.BRANCH
    inst.target_label = str_dup(target)
    inst.next = null
    return inst
}

// Create conditional branch
pub fn nir_cond_branch(cond: *NIROperand, true_lbl: *int8, false_lbl: *int8): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.COND_BRANCH
    inst.condition = cond
    inst.true_label = str_dup(true_lbl)
    inst.false_label = str_dup(false_lbl)
    inst.next = null
    return inst
}

// Create return instruction
pub fn nir_return(value: *NIROperand): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.RETURN
    inst.value = value
    inst.next = null
    return inst
}

// Create call instruction
pub fn nir_call(dest: *NIROperand, func: *int8, args: *NIRCallArg, arg_count: int64): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.CALL
    inst.dest = dest
    inst.func_name = str_dup(func)
    inst.args = args
    inst.arg_count = arg_count
    inst.next = null
    return inst
}

// Create GEP instruction
fn nir_gep(dest: *NIROperand, base: *NIROperand, src_type: *NIRType, indices: *NIROperand, idx_count: int64): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.GEP
    inst.dest = dest
    inst.base_ptr = base
    inst.source_type = src_type
    inst.indices = indices
    inst.index_count = idx_count
    inst.next = null
    return inst
}

// Create bitcast instruction
fn nir_bitcast(dest: *NIROperand, value: *NIROperand, src: *NIRType, dst: *NIRType): *NIRInstruction {
    var inst: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    inst.kind = NIRInstKind.BITCAST
    inst.dest = dest
    inst.value = value
    inst.src_type = src
    inst.dst_type = dst
    inst.next = null
    return inst
}

// ========================================
// BASIC BLOCK MANAGEMENT
// ========================================

// Create new basic block
pub fn nir_create_block(label: *int8): *NIRBasicBlock {
    var block: *NIRBasicBlock = mem_alloc(sizeof(NIRBasicBlock)) as *NIRBasicBlock
    block.label = str_dup(label)
    block.instructions = null
    block.last_instruction = null
    block.is_terminated = false
    block.next = null
    return block
}

// Append instruction to block
pub fn nir_append_inst(block: *NIRBasicBlock, inst: *NIRInstruction): void {
    if block.instructions == null {
        block.instructions = inst
    } else {
        block.last_instruction.next = inst
    }
    block.last_instruction = inst
    
    // Check if this is a terminator
    if inst.kind == NIRInstKind.BRANCH || inst.kind == NIRInstKind.COND_BRANCH || inst.kind == NIRInstKind.RETURN {
        block.is_terminated = true
    }
}

// ========================================
// FUNCTION MANAGEMENT
// ========================================

// Create new NIR function
pub fn nir_create_function(name: *int8, return_type: *NIRType): *NIRFunction {
    var func: *NIRFunction = mem_alloc(sizeof(NIRFunction)) as *NIRFunction
    func.name = str_dup(name)
    func.parameters = null
    func.param_count = 0
    func.return_type = return_type
    func.blocks = null
    func.block_count = 0
    func.first_block = null
    func.current_block = null
    func.next = null
    return func
}

// Add parameter to function
pub fn nir_add_param(func: *NIRFunction, name: *int8, param_type: *NIRType): void {
    var param: *NIRParameter = mem_alloc(sizeof(NIRParameter)) as *NIRParameter
    param.name = str_dup(name)
    param.param_type = param_type
    param.next = func.parameters
    func.parameters = param
    func.param_count = func.param_count + 1
}

// Add block to function
fn nir_add_block(func: *NIRFunction, block: *NIRBasicBlock): void {
    if func.blocks == null {
        func.blocks = block
        func.first_block = block
    } else {
        var last: *NIRBasicBlock = func.blocks
        while last.next != null {
            last = last.next
        }
        last.next = block
    }
    func.block_count = func.block_count + 1
}

// ========================================
// MODULE MANAGEMENT
// ========================================

// Create new NIR module
pub fn nir_create_module(): *NIRModule {
    var module: *NIRModule = mem_alloc(sizeof(NIRModule)) as *NIRModule
    module.functions = null
    module.function_count = 0
    module.structs = null
    module.struct_count = 0
    return module
}

// Add function to module
pub fn nir_add_function(module: *NIRModule, func: *NIRFunction): void {
    func.next = module.functions
    module.functions = func
    module.function_count = module.function_count + 1
}

// Add struct to module
fn nir_add_struct(module: *NIRModule, st: *NIRStructDef): void {
    st.next = module.structs
    module.structs = st
    module.struct_count = module.struct_count + 1
}

// ========================================
// CONTEXT MANAGEMENT
// ========================================

// Initialize conversion context
fn ctx_init(ctx: *ConversionContext): void {
    ctx.current_function = null
    ctx.current_block = null
    ctx.variables = null
    ctx.temp_counter = 0
    ctx.block_counter = 0
    ctx.loop_stack = null
    ctx.pending_allocas = null
    ctx.last_alloca = null
    ctx.error_count = 0
}

// Generate new temp register name
fn ctx_new_temp(ctx: *ConversionContext, prefix: *int8): *NIROperand {
    ctx.temp_counter = ctx.temp_counter + 1
    var num: *int8 = int_to_str(ctx.temp_counter)
    var name: *int8 = str_cat(prefix, num)
    var reg: *NIROperand = nir_register(name)
    mem_free(num)
    mem_free(name)
    return reg
}

// Generate new block label
fn ctx_new_block_label(ctx: *ConversionContext, prefix: *int8): *int8 {
    ctx.block_counter = ctx.block_counter + 1
    var num: *int8 = int_to_str(ctx.block_counter)
    var label: *int8 = str_cat(prefix, num)
    mem_free(num)
    return label
}

// Add variable to context
fn ctx_add_var(ctx: *ConversionContext, name: *int8, var_type: *NIRType): void {
    var entry: *VariableEntry = mem_alloc(sizeof(VariableEntry)) as *VariableEntry
    entry.name = str_dup(name)
    entry.var_type = var_type
    entry.next = ctx.variables
    ctx.variables = entry
}

// Lookup variable type
fn ctx_lookup_var(ctx: *ConversionContext, name: *int8): *NIRType {
    var entry: *VariableEntry = ctx.variables
    while entry != null {
        if str_eq(entry.name, name) {
            return entry.var_type
        }
        entry = entry.next
    }
    return null
}

// Push loop_ctx context
fn ctx_push_loop(ctx: *ConversionContext, continue_lbl: *int8, break_lbl: *int8): void {
    var loop_ctx: *LoopContext = mem_alloc(sizeof(LoopContext)) as *LoopContext
    loop_ctx.continue_target = str_dup(continue_lbl)
    loop_ctx.break_target = str_dup(break_lbl)
    loop_ctx.next = ctx.loop_stack
    ctx.loop_stack = loop_ctx
}

// Pop loop_ctx context
fn ctx_pop_loop(ctx: *ConversionContext): void {
    if ctx.loop_stack != null {
        var loop_ctx: *LoopContext = ctx.loop_stack
        ctx.loop_stack = loop_ctx.next
        mem_free(loop_ctx.continue_target)
        mem_free(loop_ctx.break_target)
        mem_free(loop_ctx as *int8)
    }
}

// Get current loop_ctx context
fn ctx_current_loop(ctx: *ConversionContext): *LoopContext {
    return ctx.loop_stack
}

// Add pending alloca
fn ctx_add_alloca(ctx: *ConversionContext, inst: *NIRInstruction): void {
    if ctx.pending_allocas == null {
        ctx.pending_allocas = inst
        ctx.last_alloca = inst
    } else {
        ctx.last_alloca.next = inst
        ctx.last_alloca = inst
    }
}

// ========================================
// TYPE CONVERSION
// ========================================

// Convert AST type string to NIR type
fn convert_type(type_name: *int8, ctx: *ConversionContext): *NIRType {
    if type_name == null {
        return nir_primitive_type(NIRPrimitiveType.I64)
    }
    
    // Check for pointer type (starts with *)
    if type_name[0] == 42 { // '*'
        var pointee_name: *int8 = type_name + 1
        var pointee: *NIRType = convert_type(pointee_name, ctx)
        return nir_pointer_type(pointee)
    }
    
    // Primitive types
    if str_eq(type_name, "i8") { return nir_primitive_type(NIRPrimitiveType.I8) }
    if str_eq(type_name, "i16") { return nir_primitive_type(NIRPrimitiveType.I16) }
    if str_eq(type_name, "i32") { return nir_primitive_type(NIRPrimitiveType.I32) }
    if str_eq(type_name, "i64") || str_eq(type_name, "int") { return nir_primitive_type(NIRPrimitiveType.I64) }
    if str_eq(type_name, "f16") { return nir_primitive_type(NIRPrimitiveType.F16) }
    if str_eq(type_name, "f32") { return nir_primitive_type(NIRPrimitiveType.F32) }
    if str_eq(type_name, "f64") || str_eq(type_name, "float") { return nir_primitive_type(NIRPrimitiveType.F64) }
    if str_eq(type_name, "bool") { return nir_primitive_type(NIRPrimitiveType.BOOL) }
    if str_eq(type_name, "void") { return nir_primitive_type(NIRPrimitiveType.VOID) }
    if str_eq(type_name, "string") { return nir_pointer_type(nir_primitive_type(NIRPrimitiveType.I8)) }
    
    // Default to i64 for unknown types
    return nir_primitive_type(NIRPrimitiveType.I64)
}

// ========================================
// EXPRESSION CONVERSION
// ========================================

// Convert AST expression to NIR operand
// Returns operand directly, or emits instruction and returns result register
fn convert_expression(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    if node == null {
        return nir_int_literal(0)
    }
    
    // Integer literal
    if node.type_kind == NodeType.INT_LITERAL {
        return nir_int_literal(node.int_value)
    }
    
    // Float literal
    if node.type_kind == NodeType.FLOAT_LITERAL {
        return nir_float_literal(node.float_value)
    }
    
    // Boolean literal
    if node.type_kind == NodeType.BOOL_LITERAL {
        return nir_int_literal(node.bool_value ? 1 : 0)
    }
    
    // String literal - stored as pointer
    if node.type_kind == NodeType.STRING_LITERAL {
        return nir_int_literal(node.int_value) // String pool index
    }
    
    // Null literal
    if node.type_kind == NodeType.NULL_LITERAL {
        return nir_int_literal(0)
    }
    
    // Identifier
    if node.type_kind == NodeType.IDENTIFIER_EXPR {
        if str_eq(node.name, "null") {
            return nir_int_literal(0)
        }
        return nir_register(node.name)
    }
    
    // Binary expression
    if node.type_kind == NodeType.BINARY_EXPR {
        return convert_binary_expr(node, ctx)
    }
    
    // Unary expression
    if node.type_kind == NodeType.UNARY_EXPR {
        return convert_unary_expr(node, ctx)
    }
    
    // Function call
    if node.type_kind == NodeType.FUNCTION_CALL {
        return convert_function_call(node, ctx)
    }
    
    // Member access
    if node.type_kind == NodeType.MEMBER_ACCESS {
        return convert_member_access(node, ctx)
    }
    
    // Index access
    if node.type_kind == NodeType.INDEX_ACCESS {
        return convert_index_access(node, ctx)
    }
    
    // Cast expression
    if node.type_kind == NodeType.CAST_EXPR {
        return convert_cast_expr(node, ctx)
    }
    
    // Reference expression (&x)
    if node.type_kind == NodeType.REF_EXPR {
        return convert_ref_expr(node, ctx)
    }
    
    // Dereference expression (*ptr)
    if node.type_kind == NodeType.DEREF_EXPR {
        return convert_deref_expr(node, ctx)
    }
    
    // Default fallback
    return nir_int_literal(0)
}

// Convert binary expression
fn convert_binary_expr(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var op: TokenType = node.operator
    
    // Assignment (x = value)
    if op == TokenType.ASSIGN {
        var target: *ASTNode = node.left
        var value: *NIROperand = convert_expression(node.right, ctx)
        
        // Emit any instruction produced by value
        value = emit_if_instruction(value, ctx)
        
        // Store to variable
        if target.type_kind == NodeType.IDENTIFIER_EXPR {
            var addr: *NIROperand = nir_memory_ref(nir_register(target.name))
            var store: *NIRInstruction = nir_store(addr, value)
            nir_append_inst(ctx.current_block, store)
            return value
        }
        
        // Member assignment (obj.field = value)
        if target.type_kind == NodeType.MEMBER_ACCESS {
            var field_ref: *NIROperand = convert_member_access_lvalue(target, ctx)
            var store: *NIRInstruction = nir_store(field_ref, value)
            nir_append_inst(ctx.current_block, store)
            return value
        }
        
        return value
    }
    
    // Convert operands
    var left: *NIROperand = convert_expression(node.left, ctx)
    left = emit_if_instruction(left, ctx)
    
    // Check for pointer arithmetic
    if left.kind == NIROperandKind.REGISTER {
        var left_type: *NIRType = ctx_lookup_var(ctx, left.reg_name)
        if left_type != null && left_type.kind == NIRTypeKind.POINTER {
            if op == TokenType.PLUS || op == TokenType.MULTIPLY { // + or *
                // Pointer arithmetic - use GEP
                var right: *NIROperand = convert_expression(node.right, ctx)
                right = emit_if_instruction(right, ctx)
                
                var dest: *NIROperand = ctx_new_temp(ctx, "gep")
                var indices: *NIROperand = right
                
                var gep: *NIRInstruction = nir_gep(dest, left, left_type.pointee, indices, 1)
                nir_append_inst(ctx.current_block, gep)
                return dest
            }
        }
    }
    
    var right: *NIROperand = convert_expression(node.right, ctx)
    right = emit_if_instruction(right, ctx)
    
    // Arithmetic operators
    var dest: *NIROperand = ctx_new_temp(ctx, "t")
    
    if op == TokenType.PLUS {
        var inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.ADD, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.MINUS {
        var inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.SUB, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.MULTIPLY {
        var inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.MUL, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.DIVIDE {
        var inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.DIV, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.MODULO {
        var inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.SREM, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    
    // Comparison operators
    if op == TokenType.EQ {
        var inst: *NIRInstruction = nir_icmp(NIRICmpPredicate.EQ, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.NE {
        var inst: *NIRInstruction = nir_icmp(NIRICmpPredicate.NE, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.LT {
        var inst: *NIRInstruction = nir_icmp(NIRICmpPredicate.SLT, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.LE {
        var inst: *NIRInstruction = nir_icmp(NIRICmpPredicate.SLE, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.GT {
        var inst: *NIRInstruction = nir_icmp(NIRICmpPredicate.SGT, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    if op == TokenType.GE {
        var inst: *NIRInstruction = nir_icmp(NIRICmpPredicate.SGE, dest, left, right)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    
    // Fallback
    return dest
}

// Convert unary expression
fn convert_unary_expr(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var op: TokenType = node.operator
    var operand: *NIROperand = convert_expression(node.left, ctx)
    operand = emit_if_instruction(operand, ctx)
    
    // Negation
    if op == TokenType.MINUS {
        var dest: *NIROperand = ctx_new_temp(ctx, "neg")
        var zero: *NIROperand = nir_int_literal(0)
        var inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.SUB, dest, zero, operand)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    
    // Logical not
    if op == TokenType.NOT {
        var dest: *NIROperand = ctx_new_temp(ctx, "not")
        var zero: *NIROperand = nir_int_literal(0)
        var inst: *NIRInstruction = nir_icmp(NIRICmpPredicate.EQ, dest, operand, zero)
        nir_append_inst(ctx.current_block, inst)
        return dest
    }
    
    return operand
}

// Helper: Emit instruction if operand is actually an instruction result
fn emit_if_instruction(op: *NIROperand, ctx: *ConversionContext): *NIROperand {
    // In this implementation, we track instruction results by checking if they need loading
    // If operand is a register pointing to an allocated variable, load it
    if op.kind == NIROperandKind.REGISTER {
        var var_type: *NIRType = ctx_lookup_var(ctx, op.reg_name)
        if var_type != null {
            // This is a tracked variable - load from memory
            var load_dest: *NIROperand = ctx_new_temp(ctx, "load")
            var addr: *NIROperand = nir_memory_ref(op)
            var load_inst: *NIRInstruction = nir_load(load_dest, addr)
            nir_append_inst(ctx.current_block, load_inst)
            return load_dest
        }
    }
    return op
}

// Convert function call
fn convert_function_call(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var callee: *ASTNode = node.left // Function name or callee expression
    var func_name: *int8 = null
    
    // Direct function call
    if callee.type_kind == NodeType.IDENTIFIER_EXPR {
        func_name = callee.name
    }
    // Method call (obj.method)
    else if callee.type_kind == NodeType.MEMBER_ACCESS {
        // For method calls, we use a different convention
        // This is simplified - full implementation would handle vtables
        func_name = callee.right.name // Method name
    }
    else {
        // Unknown callee - use placeholder
        func_name = "unknown"
    }
    
    // Convert arguments
    var args: *NIRCallArg = null
    var arg_count: int64 = 0
    var last_arg: *NIRCallArg = null
    
    var arg_node: *ASTNode = node.first_child
    while arg_node != null {
        var arg_val: *NIROperand = convert_expression(arg_node, ctx)
        arg_val = emit_if_instruction(arg_val, ctx)
        
        var call_arg: *NIRCallArg = mem_alloc(sizeof(NIRCallArg)) as *NIRCallArg
        call_arg.value = arg_val
        call_arg.next = null
        
        if args == null {
            args = call_arg
        } else {
            last_arg.next = call_arg
        }
        last_arg = call_arg
        arg_count = arg_count + 1
        
        arg_node = arg_node.next_sibling
    }
    
    // Create call instruction
    var dest: *NIROperand = ctx_new_temp(ctx, "call")
    var call_inst: *NIRInstruction = nir_call(dest, func_name, args, arg_count)
    nir_append_inst(ctx.current_block, call_inst)
    
    return dest
}

// Convert member access (obj.field)
fn convert_member_access(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    // Get base object
    var obj: *ASTNode = node.left
    var field_name: *int8 = node.right.name // Field name stored in right
    
    // Convert object to get its address
    var obj_op: *NIROperand = convert_expression(obj, ctx)
    
    // Get object type
    var obj_type: *NIRType = null
    if obj.type_kind == NodeType.IDENTIFIER_EXPR {
        obj_type = ctx_lookup_var(ctx, obj.name)
    }
    
    // If it's a struct, use GEP
    if obj_type != null && obj_type.kind == NIRTypeKind.STRUCT {
        // Find field index
        var field_idx: int64 = find_struct_field_index(obj_type, field_name)
        if field_idx >= 0 {
            // GEP: dest = gep obj_type, obj, 0, field_idx
            var gep_dest: *NIROperand = ctx_new_temp(ctx, "gep")
            
            // Create indices: [0, field_idx]
            var idx0: *NIROperand = nir_int_literal(0)
            var idx1: *NIROperand = nir_int_literal(field_idx)
            
            var gep: *NIRInstruction = nir_gep(gep_dest, obj_op, obj_type, idx0, 2)
            nir_append_inst(ctx.current_block, gep)
            
            // Load the field value
            var load_dest: *NIROperand = ctx_new_temp(ctx, "load")
            var load: *NIRInstruction = nir_load(load_dest, nir_memory_ref(gep_dest))
            nir_append_inst(ctx.current_block, load)
            
            return load_dest
        }
    }
    
    // Fallback: treat as qualified name
    var full_name: *int8 = str_cat(obj.name, ".")
    full_name = str_cat(full_name, field_name)
    var result: *NIROperand = nir_register(full_name)
    mem_free(full_name)
    return result
}

// Convert member access as lvalue (returns address, not value)
fn convert_member_access_lvalue(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var obj: *ASTNode = node.left
    var field_name: *int8 = node.right.name
    
    var obj_op: *NIROperand = convert_expression(obj, ctx)
    
    var obj_type: *NIRType = null
    if obj.type_kind == NodeType.IDENTIFIER_EXPR {
        obj_type = ctx_lookup_var(ctx, obj.name)
    }
    
    if obj_type != null && obj_type.kind == NIRTypeKind.STRUCT {
        var field_idx: int64 = find_struct_field_index(obj_type, field_name)
        if field_idx >= 0 {
            var gep_dest: *NIROperand = ctx_new_temp(ctx, "gep")
            var idx0: *NIROperand = nir_int_literal(0)
            var idx1: *NIROperand = nir_int_literal(field_idx)
            
            var gep: *NIRInstruction = nir_gep(gep_dest, obj_op, obj_type, idx0, 2)
            nir_append_inst(ctx.current_block, gep)
            
            return nir_memory_ref(gep_dest)
        }
    }
    
    return nir_memory_ref(obj_op)
}

// Find field index in struct type
fn find_struct_field_index(struct_type: *NIRType, field_name: *int8): int64 {
    if struct_type == null || struct_type.kind != NIRTypeKind.STRUCT {
        return -1
    }
    
    var field: *NIRStructField = struct_type.struct_fields
    var idx: int64 = 0
    while field != null {
        if str_eq(field.name, field_name) {
            return idx
        }
        field = field.next
        idx = idx + 1
    }
    return -1
}

// Convert index access (arr[idx])
fn convert_index_access(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var array: *ASTNode = node.left
    var index: *ASTNode = node.right
    
    var array_op: *NIROperand = convert_expression(array, ctx)
    var index_op: *NIROperand = convert_expression(index, ctx)
    index_op = emit_if_instruction(index_op, ctx)
    
    // GEP to calculate address
    var gep_dest: *NIROperand = ctx_new_temp(ctx, "gep")
    var byte_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I8)
    
    var gep: *NIRInstruction = nir_gep(gep_dest, array_op, byte_type, index_op, 1)
    nir_append_inst(ctx.current_block, gep)
    
    // Load value at address
    var load_dest: *NIROperand = ctx_new_temp(ctx, "load")
    var load: *NIRInstruction = nir_load(load_dest, nir_memory_ref(gep_dest))
    nir_append_inst(ctx.current_block, load)
    
    return load_dest
}

// Convert cast expression (expr as Type)
fn convert_cast_expr(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var expr: *ASTNode = node.left
    var target_type_name: *int8 = node.type_name
    
    var expr_op: *NIROperand = convert_expression(expr, ctx)
    expr_op = emit_if_instruction(expr_op, ctx)
    
    var dst_type: *NIRType = convert_type(target_type_name, ctx)
    
    // Determine source type
    var src_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    if expr_op.kind == NIROperandKind.REGISTER {
        src_type = ctx_lookup_var(ctx, expr_op.reg_name)
        if src_type == null {
            src_type = nir_primitive_type(NIRPrimitiveType.I64)
        }
    }
    
    // Create bitcast
    var dest: *NIROperand = ctx_new_temp(ctx, "cast")
    var bitcast: *NIRInstruction = nir_bitcast(dest, expr_op, src_type, dst_type)
    nir_append_inst(ctx.current_block, bitcast)
    
    return dest
}

// Convert reference expression (&x)
fn convert_ref_expr(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var operand: *ASTNode = node.left
    
    // For identifiers, return memory reference
    if operand.type_kind == NodeType.IDENTIFIER_EXPR {
        return nir_memory_ref(nir_register(operand.name))
    }
    
    // Fallback
    return nir_int_literal(0)
}

// Convert dereference expression (*ptr)
fn convert_deref_expr(node: *ASTNode, ctx: *ConversionContext): *NIROperand {
    var ptr_expr: *ASTNode = node.left
    
    var ptr_op: *NIROperand = convert_expression(ptr_expr, ctx)
    ptr_op = emit_if_instruction(ptr_op, ctx)
    
    // First load: get the pointer value
    if ptr_op.kind == NIROperandKind.MEMORY_REF {
        var ptr_temp: *NIROperand = ctx_new_temp(ctx, "ptr")
        var load_ptr: *NIRInstruction = nir_load(ptr_temp, ptr_op)
        nir_append_inst(ctx.current_block, load_ptr)
        ptr_op = ptr_temp
    }
    
    // Second load: get the value at the pointer
    var dest: *NIROperand = ctx_new_temp(ctx, "deref")
    var load: *NIRInstruction = nir_load(dest, nir_memory_ref(ptr_op))
    nir_append_inst(ctx.current_block, load)
    
    return dest
}

// ========================================
// STATEMENT CONVERSION
// ========================================

// Convert AST statement to NIR
fn convert_statement(node: *ASTNode, ctx: *ConversionContext): void {
    if node == null || ctx.current_block == null {
        return
    }
    
    // Let statement
    if node.type_kind == NodeType.LET_STATEMENT {
        convert_let_statement(node, ctx)
        return
    }
    
    // Assignment
    if node.type_kind == NodeType.ASSIGNMENT {
        convert_assignment(node, ctx)
        return
    }
    
    // If statement
    if node.type_kind == NodeType.IF_STATEMENT {
        convert_if_statement(node, ctx)
        return
    }
    
    // While statement
    if node.type_kind == NodeType.WHILE_STATEMENT {
        convert_while_statement(node, ctx)
        return
    }
    
    // For statement
    if node.type_kind == NodeType.FOR_STATEMENT {
        convert_for_statement(node, ctx)
        return
    }
    
    // Return statement
    if node.type_kind == NodeType.RETURN_STATEMENT {
        convert_return_statement(node, ctx)
        return
    }
    
    // Break statement
    if node.type_kind == NodeType.BREAK_STATEMENT {
        convert_break_statement(node, ctx)
        return
    }
    
    // Continue statement
    if node.type_kind == NodeType.CONTINUE_STATEMENT {
        convert_continue_statement(node, ctx)
        return
    }
    
    // Expression statement
    if node.type_kind == NodeType.EXPR_STATEMENT {
        var expr: *ASTNode = node.left
        var result: *NIROperand = convert_expression(expr, ctx)
        // Result is discarded for expression statements
        return
    }
}

// Convert let statement
fn convert_let_statement(node: *ASTNode, ctx: *ConversionContext): void {
    var var_name: *int8 = node.name
    var type_name: *int8 = node.type_name
    var init_expr: *ASTNode = node.right // Initializer
    
    // Determine type
    var var_type: *NIRType = convert_type(type_name, ctx)
    
    // Type inference from initializer
    if var_type == null && init_expr != null {
        var_type = infer_type_from_expr(init_expr, ctx)
    }
    if var_type == null {
        var_type = nir_primitive_type(NIRPrimitiveType.I64)
    }
    
    // Track variable
    ctx_add_var(ctx, var_name, var_type)
    
    // Create allocation
    var dest: *NIROperand = nir_register(var_name)
    var alloc: *NIRInstruction = nir_alloc(dest, var_type)
    
    // Add to pending allocas for hoisting
    ctx_add_alloca(ctx, alloc)
    
    // Handle initializer
    if init_expr != null {
        var init_val: *NIROperand = convert_expression(init_expr, ctx)
        init_val = emit_if_instruction(init_val, ctx)
        
        var addr: *NIROperand = nir_memory_ref(dest)
        var store: *NIRInstruction = nir_store(addr, init_val)
        nir_append_inst(ctx.current_block, store)
    }
}

// Infer type from expression
fn infer_type_from_expr(node: *ASTNode, ctx: *ConversionContext): *NIRType {
    if node == null {
        return nir_primitive_type(NIRPrimitiveType.I64)
    }
    
    // Integer literal
    if node.type_kind == NodeType.INT_LITERAL {
        return nir_primitive_type(NIRPrimitiveType.I64)
    }
    
    // Float literal
    if node.type_kind == NodeType.FLOAT_LITERAL {
        return nir_primitive_type(NIRPrimitiveType.F64)
    }
    
    // Boolean literal
    if node.type_kind == NodeType.BOOL_LITERAL {
        return nir_primitive_type(NIRPrimitiveType.BOOL)
    }
    
    // String literal
    if node.type_kind == NodeType.STRING_LITERAL {
        return nir_pointer_type(nir_primitive_type(NIRPrimitiveType.I8))
    }
    
    // Reference expression (&x)
    if node.type_kind == NodeType.REF_EXPR {
        var operand: *ASTNode = node.left
        if operand.type_kind == NodeType.IDENTIFIER_EXPR {
            var inner_type: *NIRType = ctx_lookup_var(ctx, operand.name)
            if inner_type != null {
                return nir_pointer_type(inner_type)
            }
        }
        return nir_pointer_type(nir_primitive_type(NIRPrimitiveType.I64))
    }
    
    // Default
    return nir_primitive_type(NIRPrimitiveType.I64)
}

// Convert assignment statement
fn convert_assignment(node: *ASTNode, ctx: *ConversionContext): void {
    var target: *ASTNode = node.left
    var value_expr: *ASTNode = node.right
    
    var value: *NIROperand = convert_expression(value_expr, ctx)
    value = emit_if_instruction(value, ctx)
    
    // Variable assignment
    if target.type_kind == NodeType.IDENTIFIER_EXPR {
        var addr: *NIROperand = nir_memory_ref(nir_register(target.name))
        var store: *NIRInstruction = nir_store(addr, value)
        nir_append_inst(ctx.current_block, store)
        return
    }
    
    // Field assignment
    if target.type_kind == NodeType.MEMBER_ACCESS {
        var field_ref: *NIROperand = convert_member_access_lvalue(target, ctx)
        var store: *NIRInstruction = nir_store(field_ref, value)
        nir_append_inst(ctx.current_block, store)
        return
    }
}

// Convert if statement
fn convert_if_statement(node: *ASTNode, ctx: *ConversionContext): void {
    var cond_expr: *ASTNode = node.left
    var then_body: *ASTNode = node.right
    var else_body: *ASTNode = node.first_child // Else branch
    
    // Generate block labels
    var then_label: *int8 = ctx_new_block_label(ctx, "if_then")
    var else_label: *int8 = ctx_new_block_label(ctx, "if_else")
    var end_label: *int8 = ctx_new_block_label(ctx, "if_end")
    
    // Convert condition
    var cond: *NIROperand = convert_expression(cond_expr, ctx)
    cond = emit_if_instruction(cond, ctx)
    
    // Has else branch?
    var has_else: bool = else_body != null
    
    // False target: else block or end block
    var false_target: *int8 = has_else ? else_label : end_label
    
    // Add conditional branch
    var cond_br: *NIRInstruction = nir_cond_branch(cond, then_label, false_target)
    nir_append_inst(ctx.current_block, cond_br)
    
    // Create then block
    var then_block: *NIRBasicBlock = nir_create_block(then_label)
    nir_add_block(ctx.current_function, then_block)
    ctx.current_block = then_block
    
    // Process then body
    var stmt: *ASTNode = then_body
    while stmt != null {
        convert_statement(stmt, ctx)
        stmt = stmt.next_sibling
    }
    
    // Branch to end (if not terminated)
    if !then_block.is_terminated {
        var br: *NIRInstruction = nir_branch(end_label)
        nir_append_inst(then_block, br)
    }
    
    // Create else block (if exists)
    var else_terminated: bool = false
    if has_else {
        var else_block: *NIRBasicBlock = nir_create_block(else_label)
        nir_add_block(ctx.current_function, else_block)
        ctx.current_block = else_block
        
        stmt = else_body
        while stmt != null {
            convert_statement(stmt, ctx)
            stmt = stmt.next_sibling
        }
        
        if !else_block.is_terminated {
            var br: *NIRInstruction = nir_branch(end_label)
            nir_append_inst(else_block, br)
        }
    }
    
    // Create end block
    var end_block: *NIRBasicBlock = nir_create_block(end_label)
    nir_add_block(ctx.current_function, end_block)
    ctx.current_block = end_block
}

// Convert while statement
fn convert_while_statement(node: *ASTNode, ctx: *ConversionContext): void {
    var cond_expr: *ASTNode = node.left
    var body: *ASTNode = node.right
    
    // Generate block labels
    var check_label: *int8 = ctx_new_block_label(ctx, "while_check")
    var body_label: *int8 = ctx_new_block_label(ctx, "while_body")
    var exit_label: *int8 = ctx_new_block_label(ctx, "while_exit")
    
    // Jump to check block
    var br: *NIRInstruction = nir_branch(check_label)
    nir_append_inst(ctx.current_block, br)
    
    // Push loop_ctx context
    ctx_push_loop(ctx, check_label, exit_label)
    
    // Create check block
    var check_block: *NIRBasicBlock = nir_create_block(check_label)
    nir_add_block(ctx.current_function, check_block)
    ctx.current_block = check_block
    
    // Evaluate condition
    var cond: *NIROperand = convert_expression(cond_expr, ctx)
    cond = emit_if_instruction(cond, ctx)
    
    // Conditional branch
    var cond_br: *NIRInstruction = nir_cond_branch(cond, body_label, exit_label)
    nir_append_inst(check_block, cond_br)
    
    // Create body block
    var body_block: *NIRBasicBlock = nir_create_block(body_label)
    nir_add_block(ctx.current_function, body_block)
    ctx.current_block = body_block
    
    // Process body
    var stmt: *ASTNode = body
    while stmt != null {
        convert_statement(stmt, ctx)
        stmt = stmt.next_sibling
    }
    
    // Jump back to check
    if !body_block.is_terminated {
        var back_br: *NIRInstruction = nir_branch(check_label)
        nir_append_inst(body_block, back_br)
    }
    
    // Pop loop_ctx context
    ctx_pop_loop(ctx)
    
    // Create exit block
    var exit_block: *NIRBasicBlock = nir_create_block(exit_label)
    nir_add_block(ctx.current_function, exit_block)
    ctx.current_block = exit_block
}

// Convert for statement
fn convert_for_statement(node: *ASTNode, ctx: *ConversionContext): void {
    var init: *ASTNode = node.left // Initializer (let i = 0)
    var cond_expr: *ASTNode = node.right // Condition (i < 10)
    var update: *ASTNode = node.first_child // Update (i = i + 1)
    var body: *ASTNode = null
    if update != null {
        body = update.next_sibling // Body is after update
    }
    
    // Generate block labels
    var check_label: *int8 = ctx_new_block_label(ctx, "for_check")
    var body_label: *int8 = ctx_new_block_label(ctx, "for_body")
    var update_label: *int8 = ctx_new_block_label(ctx, "for_update")
    var exit_label: *int8 = ctx_new_block_label(ctx, "for_exit")
    
    // Process initializer in current block
    if init != null {
        convert_statement(init, ctx)
    }
    
    // Jump to check block
    var br: *NIRInstruction = nir_branch(check_label)
    nir_append_inst(ctx.current_block, br)
    
    // Push loop_ctx context - continue goes to update
    ctx_push_loop(ctx, update_label, exit_label)
    
    // Create check block
    var check_block: *NIRBasicBlock = nir_create_block(check_label)
    nir_add_block(ctx.current_function, check_block)
    ctx.current_block = check_block
    
    // Evaluate condition
    var cond: *NIROperand = convert_expression(cond_expr, ctx)
    cond = emit_if_instruction(cond, ctx)
    
    // Conditional branch
    var cond_br: *NIRInstruction = nir_cond_branch(cond, body_label, exit_label)
    nir_append_inst(check_block, cond_br)
    
    // Create body block
    var body_block: *NIRBasicBlock = nir_create_block(body_label)
    nir_add_block(ctx.current_function, body_block)
    ctx.current_block = body_block
    
    // Process body
    var stmt: *ASTNode = body
    while stmt != null {
        convert_statement(stmt, ctx)
        stmt = stmt.next_sibling
    }
    
    // Jump to update
    if !body_block.is_terminated {
        var update_br: *NIRInstruction = nir_branch(update_label)
        nir_append_inst(body_block, update_br)
    }
    
    // Create update block
    var update_block: *NIRBasicBlock = nir_create_block(update_label)
    nir_add_block(ctx.current_function, update_block)
    ctx.current_block = update_block
    
    // Process update statement
    if update != null {
        convert_statement(update, ctx)
    }
    
    // Jump back to check
    if !update_block.is_terminated {
        var back_br: *NIRInstruction = nir_branch(check_label)
        nir_append_inst(update_block, back_br)
    }
    
    // Pop loop_ctx context
    ctx_pop_loop(ctx)
    
    // Create exit block
    var exit_block: *NIRBasicBlock = nir_create_block(exit_label)
    nir_add_block(ctx.current_function, exit_block)
    ctx.current_block = exit_block
}

// Convert return statement
fn convert_return_statement(node: *ASTNode, ctx: *ConversionContext): void {
    var value_expr: *ASTNode = node.left
    
    var value: *NIROperand = null
    if value_expr != null {
        value = convert_expression(value_expr, ctx)
        value = emit_if_instruction(value, ctx)
    }
    
    var ret: *NIRInstruction = nir_return(value)
    nir_append_inst(ctx.current_block, ret)
}

// Convert break statement
fn convert_break_statement(node: *ASTNode, ctx: *ConversionContext): void {
    var loop_ctx: *LoopContext = ctx_current_loop(ctx)
    if loop_ctx == null {
        ctx.error_count = ctx.error_count + 1
        return
    }
    
    var br: *NIRInstruction = nir_branch(loop_ctx.break_target)
    nir_append_inst(ctx.current_block, br)
}

// Convert continue statement
fn convert_continue_statement(node: *ASTNode, ctx: *ConversionContext): void {
    var loop_ctx: *LoopContext = ctx_current_loop(ctx)
    if loop_ctx == null {
        ctx.error_count = ctx.error_count + 1
        return
    }
    
    var br: *NIRInstruction = nir_branch(loop_ctx.continue_target)
    nir_append_inst(ctx.current_block, br)
}

// ========================================
// FUNCTION CONVERSION
// ========================================

// Convert function definition
fn convert_function_def(node: *ASTNode, module: *NIRModule, ctx: *ConversionContext): void {
    var func_name: *int8 = node.name
    var return_type_name: *int8 = node.type_name
    
    // Reset context for new function
    ctx.variables = null
    ctx.temp_counter = 0
    ctx.block_counter = 0
    ctx.loop_stack = null
    ctx.pending_allocas = null
    ctx.last_alloca = null
    
    // Create function
    var return_type: *NIRType = convert_type(return_type_name, ctx)
    var func: *NIRFunction = nir_create_function(func_name, return_type)
    
    // Create entry block
    var entry_block: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry_block)
    ctx.current_block = entry_block
    ctx.current_function = func
    
    // Process parameters
    var param: *ASTNode = node.first_child
    while param != null && param.type_kind == NodeType.PARAMETER {
        var param_name: *int8 = param.name
        var param_type_name: *int8 = param.type_name
        var param_type: *NIRType = convert_type(param_type_name, ctx)
        
        nir_add_param(func, param_name, param_type)
        ctx_add_var(ctx, param_name, param_type)
        
        param = param.next_sibling
    }
    
    // Process body statements
    var body: *ASTNode = param // After parameters comes body
    while body != null {
        convert_statement(body, ctx)
        body = body.next_sibling
    }
    
    // Ensure last block has terminator
    if ctx.current_block != null && !ctx.current_block.is_terminated {
        var ret: *NIRInstruction = nir_return(null)
        nir_append_inst(ctx.current_block, ret)
    }
    
    // Hoist allocas to entry block
    if ctx.pending_allocas != null {
        var current: *NIRInstruction = ctx.pending_allocas
        while current != null {
            var next: *NIRInstruction = current.next
            current.next = entry_block.instructions
            entry_block.instructions = current
            if entry_block.last_instruction == null {
                entry_block.last_instruction = current
            }
            current = next
        }
    }
    
    // Add function to module
    nir_add_function(module, func)
}

// ========================================
// TOP-LEVEL CONVERSION
// ========================================

// Convert AST program to NIR module
pub fn convert_program_to_nir(program: *ASTNode): *NIRModule {
    if program == null || program.type_kind != NodeType.PROGRAM {
        return null
    }
    
    // Create module and context
    var module: *NIRModule = nir_create_module()
    var ctx_mem: ConversionContext
    var ctx: *ConversionContext = &ctx_mem
    ctx_init(ctx)
    
    // First pass: register struct definitions
    var node: *ASTNode = program.first_child
    while node != null {
        if node.type_kind == NodeType.STRUCT_DEF {
            register_struct(node, module)
        }
        node = node.next_sibling
    }
    
    // Check if there are function definitions
    var has_functions: bool = false
    node = program.first_child
    while node != null {
        if node.type_kind == NodeType.FUNCTION_DEF {
            has_functions = true
            break
        }
        node = node.next_sibling
    }
    
    // Convert top-level statements or functions
    if !has_functions {
        // Wrap top-level statements in main function
        create_main_wrapper(program.first_child, module, ctx)
    } else {
        // Convert each function
        node = program.first_child
        while node != null {
            if node.type_kind == NodeType.FUNCTION_DEF {
                convert_function_def(node, module, ctx)
            }
            node = node.next_sibling
        }
    }
    
    return module
}

// Register struct definition
fn register_struct(node: *ASTNode, module: *NIRModule): void {
    var name: *int8 = node.name
    
    var st: *NIRStructDef = mem_alloc(sizeof(NIRStructDef)) as *NIRStructDef
    st.name = str_dup(name)
    st.fields = null
    st.field_count = 0
    st.size = 0
    st.next = null
    
    // Process fields
    var field_node: *ASTNode = node.first_child
    var last_field: *NIRStructField = null
    var offset: int64 = 0
    
    while field_node != null {
        var field_name: *int8 = field_node.name
        var field_type_name: *int8 = field_node.type_name
        
        var field: *NIRStructField = mem_alloc(sizeof(NIRStructField)) as *NIRStructField
        field.name = str_dup(field_name)
        field.field_type = convert_type(field_type_name, null)
        field.offset = offset
        field.next = null
        
        if st.fields == null {
            st.fields = field
        } else {
            last_field.next = field
        }
        last_field = field
        
        // Update offset (simplified: 8-byte alignment)
        offset = offset + 8
        st.field_count = st.field_count + 1
        
        field_node = field_node.next_sibling
    }
    
    st.size = offset
    nir_add_struct(module, st)
}

// Create main wrapper for top-level statements
fn create_main_wrapper(statements: *ASTNode, module: *NIRModule, ctx: *ConversionContext): void {
    // Reset context
    ctx_init(ctx)
    
    // Create main function
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("main", return_type)
    
    // Create entry block
    var entry_block: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry_block)
    ctx.current_block = entry_block
    ctx.current_function = func
    
    // Process statements
    var stmt: *ASTNode = statements
    while stmt != null {
        convert_statement(stmt, ctx)
        stmt = stmt.next_sibling
    }
    
    // Add implicit return 0
    if !entry_block.is_terminated {
        var ret: *NIRInstruction = nir_return(nir_int_literal(0))
        nir_append_inst(entry_block, ret)
    }
    
    // Hoist allocas
    if ctx.pending_allocas != null {
        var current: *NIRInstruction = ctx.pending_allocas
        while current != null {
            var next: *NIRInstruction = current.next
            current.next = entry_block.instructions
            entry_block.instructions = current
            if entry_block.last_instruction == null {
                entry_block.last_instruction = current
            }
            current = next
        }
    }
    
    nir_add_function(module, func)
}

// ========================================
// NIR OUTPUT GENERATION
// ========================================

// Get string representation of NIR type
fn nir_type_to_str(t: *NIRType): *int8 {
    if t == null {
        return "i64"
    }
    
    if t.kind == NIRTypeKind.PRIMITIVE {
        if t.primitive == NIRPrimitiveType.VOID { return "void" }
        if t.primitive == NIRPrimitiveType.I8 { return "i8" }
        if t.primitive == NIRPrimitiveType.I16 { return "i16" }
        if t.primitive == NIRPrimitiveType.I32 { return "i32" }
        if t.primitive == NIRPrimitiveType.I64 { return "i64" }
        if t.primitive == NIRPrimitiveType.F16 { return "f16" }
        if t.primitive == NIRPrimitiveType.F32 { return "f32" }
        if t.primitive == NIRPrimitiveType.F64 { return "f64" }
        if t.primitive == NIRPrimitiveType.BOOL { return "bool" }
        return "i64"
    }
    
    if t.kind == NIRTypeKind.POINTER {
        var inner: *int8 = nir_type_to_str(t.pointee)
        return str_cat(inner, "*")
    }
    
    if t.kind == NIRTypeKind.STRUCT {
        return str_dup(t.struct_name)
    }
    
    return "i64"
}

// Get string representation of NIR operand
fn nir_operand_to_str(op: *NIROperand): *int8 {
    if op == null {
        return "0"
    }
    
    if op.kind == NIROperandKind.REGISTER {
        return str_cat("%", op.reg_name)
    }
    
    if op.kind == NIROperandKind.GLOBAL {
        return str_cat("@", op.global_name)
    }
    
    if op.kind == NIROperandKind.LITERAL {
        if op.is_float {
            return int_to_str(op.int_value) // Simplified
        }
        return int_to_str(op.int_value)
    }
    
    if op.kind == NIROperandKind.MEMORY_REF {
        var addr: *int8 = nir_operand_to_str(op.address)
        return str_cat("[", str_cat(addr, "]"))
    }
    
    return "0"
}

// Get string representation of arithmetic opcode
fn arith_op_to_str(op: NIRArithmeticOp): *int8 {
    if op == NIRArithmeticOp.ADD { return "add" }
    if op == NIRArithmeticOp.SUB { return "sub" }
    if op == NIRArithmeticOp.MUL { return "mul" }
    if op == NIRArithmeticOp.DIV { return "div" }
    if op == NIRArithmeticOp.SREM { return "srem" }
    if op == NIRArithmeticOp.AND { return "and" }
    if op == NIRArithmeticOp.OR { return "or" }
    if op == NIRArithmeticOp.XOR { return "xor" }
    return "add"
}

// Get string representation of ICMP predicate
fn icmp_pred_to_str(pred: NIRICmpPredicate): *int8 {
    if pred == NIRICmpPredicate.EQ { return "eq" }
    if pred == NIRICmpPredicate.NE { return "ne" }
    if pred == NIRICmpPredicate.SLT { return "slt" }
    if pred == NIRICmpPredicate.SLE { return "sle" }
    if pred == NIRICmpPredicate.SGT { return "sgt" }
    if pred == NIRICmpPredicate.SGE { return "sge" }
    return "eq"
}

// Get string representation of NIR instruction
fn nir_inst_to_str(inst: *NIRInstruction): *int8 {
    if inst == null {
        return ""
    }
    
    var result: *int8 = ""
    
    // ALLOC
    if inst.kind == NIRInstKind.ALLOC {
        var dest_str: *int8 = nir_operand_to_str(inst.dest)
        var type_str: *int8 = nir_type_to_str(inst.alloc_type)
        result = str_cat(dest_str, " = alloc ")
        result = str_cat(result, type_str)
        return result
    }
    
    // LOAD
    if inst.kind == NIRInstKind.LOAD {
        var dest_str: *int8 = nir_operand_to_str(inst.dest)
        var addr_str: *int8 = nir_operand_to_str(inst.address)
        result = str_cat(dest_str, " = load ")
        result = str_cat(result, addr_str)
        return result
    }
    
    // STORE
    if inst.kind == NIRInstKind.STORE {
        var addr_str: *int8 = nir_operand_to_str(inst.address)
        var val_str: *int8 = nir_operand_to_str(inst.value)
        result = str_cat("store ", addr_str)
        result = str_cat(result, ", ")
        result = str_cat(result, val_str)
        return result
    }
    
    // ARITHMETIC
    if inst.kind == NIRInstKind.ARITHMETIC {
        var dest_str: *int8 = nir_operand_to_str(inst.dest)
        var op_str: *int8 = arith_op_to_str(inst.arith_op)
        var op1_str: *int8 = nir_operand_to_str(inst.operand1)
        var op2_str: *int8 = nir_operand_to_str(inst.operand2)
        result = str_cat(dest_str, " = ")
        result = str_cat(result, op_str)
        result = str_cat(result, " ")
        result = str_cat(result, op1_str)
        result = str_cat(result, ", ")
        result = str_cat(result, op2_str)
        return result
    }
    
    // ICMP
    if inst.kind == NIRInstKind.ICMP {
        var dest_str: *int8 = nir_operand_to_str(inst.dest)
        var pred_str: *int8 = icmp_pred_to_str(inst.icmp_pred)
        var op1_str: *int8 = nir_operand_to_str(inst.operand1)
        var op2_str: *int8 = nir_operand_to_str(inst.operand2)
        result = str_cat(dest_str, " = icmp.")
        result = str_cat(result, pred_str)
        result = str_cat(result, " ")
        result = str_cat(result, op1_str)
        result = str_cat(result, ", ")
        result = str_cat(result, op2_str)
        return result
    }
    
    // BRANCH
    if inst.kind == NIRInstKind.BRANCH {
        return str_cat("br ", inst.target_label)
    }
    
    // COND_BRANCH
    if inst.kind == NIRInstKind.COND_BRANCH {
        var cond_str: *int8 = nir_operand_to_str(inst.condition)
        result = str_cat("br.cond ", cond_str)
        result = str_cat(result, ", ")
        result = str_cat(result, inst.true_label)
        result = str_cat(result, ", ")
        result = str_cat(result, inst.false_label)
        return result
    }
    
    // RETURN
    if inst.kind == NIRInstKind.RETURN {
        if inst.value == null {
            return str_dup("ret")
        }
        var val_str: *int8 = nir_operand_to_str(inst.value)
        return str_cat("ret ", val_str)
    }
    
    // CALL
    if inst.kind == NIRInstKind.CALL {
        var args_str: *int8 = ""
        var arg: *NIRCallArg = inst.args
        var first: bool = true
        while arg != null {
            var arg_str: *int8 = nir_operand_to_str(arg.value)
            if !first {
                args_str = str_cat(args_str, ", ")
            }
            args_str = str_cat(args_str, arg_str)
            first = false
            arg = arg.next
        }
        
        if inst.dest != null {
            var dest_str: *int8 = nir_operand_to_str(inst.dest)
            result = str_cat(dest_str, " = call @")
            result = str_cat(result, inst.func_name)
            result = str_cat(result, "(")
            result = str_cat(result, args_str)
            result = str_cat(result, ")")
        } else {
            result = str_cat("call @", inst.func_name)
            result = str_cat(result, "(")
            result = str_cat(result, args_str)
            result = str_cat(result, ")")
        }
        return result
    }
    
    // GEP
    if inst.kind == NIRInstKind.GEP {
        var dest_str: *int8 = nir_operand_to_str(inst.dest)
        var base_str: *int8 = nir_operand_to_str(inst.base_ptr)
        var type_str: *int8 = nir_type_to_str(inst.source_type)
        result = str_cat(dest_str, " = gep ")
        result = str_cat(result, type_str)
        result = str_cat(result, ", ")
        result = str_cat(result, base_str)
        // Simplified - indices would need proper handling
        return result
    }
    
    // BITCAST
    if inst.kind == NIRInstKind.BITCAST {
        var dest_str: *int8 = nir_operand_to_str(inst.dest)
        var val_str: *int8 = nir_operand_to_str(inst.value)
        var src_str: *int8 = nir_type_to_str(inst.src_type)
        var dst_str: *int8 = nir_type_to_str(inst.dst_type)
        result = str_cat(dest_str, " = bitcast ")
        result = str_cat(result, src_str)
        result = str_cat(result, " ")
        result = str_cat(result, val_str)
        result = str_cat(result, " to ")
        result = str_cat(result, dst_str)
        return result
    }
    
    return str_dup("unknown_inst")
}

// Get string representation of basic block
fn nir_block_to_str(block: *NIRBasicBlock): *int8 {
    if block == null {
        return ""
    }
    
    var result: *int8 = str_cat(block.label, ":\n")
    
    var inst: *NIRInstruction = block.instructions
    while inst != null {
        var inst_str: *int8 = nir_inst_to_str(inst)
        result = str_cat(result, "  ")
        result = str_cat(result, inst_str)
        result = str_cat(result, "\n")
        inst = inst.next
    }
    
    return result
}

// Get string representation of function
fn nir_function_to_str(func: *NIRFunction): *int8 {
    if func == null {
        return ""
    }
    
    // Build parameter list
    var params_str: *int8 = ""
    var param: *NIRParameter = func.parameters
    var first: bool = true
    while param != null {
        var type_str: *int8 = nir_type_to_str(param.param_type)
        var param_str: *int8 = str_cat(type_str, " %")
        param_str = str_cat(param_str, param.name)
        
        if !first {
            params_str = str_cat(params_str, ", ")
        }
        params_str = str_cat(params_str, param_str)
        first = false
        param = param.next
    }
    
    // Build return type
    var ret_str: *int8 = ""
    if func.return_type != null {
        var type_str: *int8 = nir_type_to_str(func.return_type)
        ret_str = str_cat(" -> ", type_str)
    }
    
    // Function header
    var result: *int8 = str_cat("define @", func.name)
    result = str_cat(result, "(")
    result = str_cat(result, params_str)
    result = str_cat(result, ")")
    result = str_cat(result, ret_str)
    result = str_cat(result, " {\n")
    
    // Blocks
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        var block_str: *int8 = nir_block_to_str(block)
        result = str_cat(result, block_str)
        block = block.next
    }
    
    result = str_cat(result, "}\n")
    return result
}

// Get string representation of module (full NIR output)
fn nir_module_to_str(module: *NIRModule): *int8 {
    if module == null {
        return ""
    }
    
    var result: *int8 = "; NIR Module\n"
    result = str_cat(result, "; Generated by nir_converter.nc\n\n")
    
    // Struct definitions
    var st: *NIRStructDef = module.structs
    while st != null {
        result = str_cat(result, "struct ")
        result = str_cat(result, st.name)
        result = str_cat(result, " {\n")
        
        var field: *NIRStructField = st.fields
        while field != null {
            var type_str: *int8 = nir_type_to_str(field.field_type)
            result = str_cat(result, "  ")
            result = str_cat(result, field.name)
            result = str_cat(result, ": ")
            result = str_cat(result, type_str)
            result = str_cat(result, "\n")
            field = field.next
        }
        
        result = str_cat(result, "}\n\n")
        st = st.next
    }
    
    // Functions
    var func: *NIRFunction = module.functions
    while func != null {
        var func_str: *int8 = nir_function_to_str(func)
        result = str_cat(result, func_str)
        result = str_cat(result, "\n")
        func = func.next
    }
    
    return result
}

// ========================================
// PUBLIC API
// ========================================

// Main entry point: convert AST to NIR
// Returns NIR module that can be converted to LLVM IR
fn ast_to_nir(ast: *ASTNode): *NIRModule {
    return convert_program_to_nir(ast)
}

// Get NIR source code from module
fn nir_to_source(module: *NIRModule): *int8 {
    return nir_module_to_str(module)
}

// Free NIR module and all allocated memory
pub fn nir_free_module(module: *NIRModule): void {
    if module == null {
        return
    }
    
    // Free functions
    var func: *NIRFunction = module.functions
    while func != null {
        // Free blocks
        var block: *NIRBasicBlock = func.blocks
        while block != null {
            // Free instructions
            var inst: *NIRInstruction = block.instructions
            while inst != null {
                var next_inst: *NIRInstruction = inst.next
                mem_free(inst as *int8)
                inst = next_inst
            }
            var next_block: *NIRBasicBlock = block.next
            mem_free(block.label)
            mem_free(block as *int8)
            block = next_block
        }
        
        // Free parameters
        var param: *NIRParameter = func.parameters
        while param != null {
            var next_param: *NIRParameter = param.next
            mem_free(param.name)
            mem_free(param as *int8)
            param = next_param
        }
        
        var next_func: *NIRFunction = func.next
        mem_free(func.name)
        mem_free(func as *int8)
        func = next_func
    }
    
    // Free structs
    var st: *NIRStructDef = module.structs
    while st != null {
        var field: *NIRStructField = st.fields
        while field != null {
            var next_field: *NIRStructField = field.next
            mem_free(field.name)
            mem_free(field as *int8)
            field = next_field
        }
        var next_st: *NIRStructDef = st.next
        mem_free(st.name)
        mem_free(st as *int8)
        st = next_st
    }
    
    mem_free(module as *int8)
}

// ========================================
// END OF nir_converter.nc
// ========================================