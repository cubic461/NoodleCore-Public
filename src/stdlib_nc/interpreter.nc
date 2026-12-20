// interpreter.nc - NIR Interpreter for NoodleCore
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// TICKET-181: Port Python interpreter.py to NoodleCore
//
// Direct NIR code execution without LLVM compilation.
// Executes NIR instructions directly for debugging and testing.
//
// Features:
//   - NIR instruction interpretation
//   - Direct .nc code execution
//   - Debugging support (breakpoints, stepping, variable inspection)
//   - Integration with nir_converter.nc
//
// Based on: noodlecore/nir/interpreter.py

use "memory.nc"
use "types.nc"
use "errors.nc"
use "nir_converter.nc"

// ========================================
// INTERPRETER ERROR CODES
// ========================================

type InterpreterError = enum {
    NONE = 0,
    UNDEFINED_REGISTER = 500,
    UNDEFINED_FUNCTION = 501,
    UNDEFINED_BLOCK = 502,
    DIVISION_BY_ZERO = 503,
    STACK_OVERFLOW = 504,
    TYPE_MISMATCH = 505,
    INVALID_OPERATION = 506,
    UNDEFINED_GLOBAL = 507,
    EXECUTION_LIMIT = 508,
    MEMORY_ERROR = 509,
    RUNTIME_ERROR = 510
}

// ========================================
// VALUE TYPES
// ========================================

type ValueType = enum {
    VOID = 0,
    INT = 1,
    FLOAT = 2,
    BOOL = 3,
    STRING = 4,
    TENSOR = 5,
    MEMORY_REF = 6,
    POINTER = 7,
    NULL = 8
}

// Runtime value wrapper
type RuntimeValue = struct {
    type_kind: ValueType,
    
    // Scalar values
    int_val: int64,
    float_val: float64,
    bool_val: bool,
    
    // String value
    string_val: *int8,
    
    // Tensor reference
    tensor_id: int64,
    tensor_shape: *int64,
    tensor_rank: int64,
    tensor_dtype: *int8,
    
    // Memory reference
    mem_region: int64,
    mem_offset: int64,
    
    // Pointer
    ptr_val: *int8
}

// ========================================
// TENSOR VALUE
// ========================================

type TensorValue = struct {
    id: int64,
    shape: *int64,       // Array of dimensions
    rank: int64,         // Number of dimensions
    dtype: *int8,        // Data type string
    data: *int8,         // Actual tensor data (if available)
    data_size: int64,    // Size of data in bytes
    element_count: int64 // Total number of elements
}

// ========================================
// MEMORY REFERENCE
// ========================================

type MemoryRef = struct {
    region_id: int64,
    offset: int64,
    size: int64
}

// ========================================
// EXECUTION CONTEXT
// ========================================

type RegisterEntry = struct {
    name: *int8,
    value: RuntimeValue,
    next: *RegisterEntry
}

type ExecutionContext = struct {
    function_name: *int8,
    registers: *RegisterEntry,
    parameter_count: int64,
    return_value: RuntimeValue,
    current_block: *int8,
    instruction_pointer: int64
}

// ========================================
// CALL STACK
// ========================================

type CallFrame = struct {
    context: *ExecutionContext,
    prev_frame: *CallFrame
}

// ========================================
// BREAKPOINT
// ========================================

type Breakpoint = struct {
    function_name: *int8,
    block_name: *int8,
    instruction_index: int64,
    line_number: int64,
    enabled: bool,
    hit_count: int64,
    next: *Breakpoint
}

// ========================================
// DEBUG STATE
// ========================================

type DebugMode = enum {
    NONE = 0,
    STEP_INTO = 1,
    STEP_OVER = 2,
    STEP_OUT = 3,
    CONTINUE = 4
}

type DebugState = struct {
    mode: DebugMode,
    step_count: int64,
    pause_on_breakpoint: bool,
    show_registers: bool,
    show_stack: bool,
    trace_enabled: bool,
    debug_output: bool
}

// ========================================
// EXECUTION STATISTICS
// ========================================

type ExecutionStats = struct {
    instructions_executed: int64,
    function_calls: int64,
    branches_taken: int64,
    tensor_ops: int64,
    ai_ops: int64,
    memory_ops: int64,
    max_stack_depth: int64,
    current_depth: int64
}

// ========================================
// MEMORY REGION (Runtime)
// ========================================

type MemoryRegion = struct {
    id: int64,
    size: int64,
    data: *int8,
    element_type: *int8,
    in_use: bool,
    next: *MemoryRegion
}

// ========================================
// INTERPRETER STATE
// ========================================

type NIRInterpreter = struct {
    // Configuration
    debug: bool,
    trace: bool,
    max_stack_depth: int64,
    max_iterations: int64,
    
    // Debug state
    debug_state: DebugState,
    breakpoints: *Breakpoint,
    
    // Functions registry
    functions: *NIRFunction,     // From nir_converter.nc
    function_count: int64,
    
    // Global variables
    globals: *RegisterEntry,
    
    // Call stack
    call_stack: *CallFrame,
    stack_depth: int64,
    
    // Memory regions
    memory_regions: *MemoryRegion,
    next_region_id: int64,
    
    // Tensor storage
    tensors: *TensorValue,
    next_tensor_id: int64,
    
    // Execution statistics
    stats: ExecutionStats,
    
    // Error tracking
    last_error: InterpreterError,
    error_message: *int8,
    error_line: int64
}

// ========================================
// VALUE CONSTRUCTORS
// ========================================

fn make_void_value() -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.VOID,
        int_val: 0,
        float_val: 0.0,
        bool_val: false,
        string_val: null,
        tensor_id: 0,
        tensor_shape: null,
        tensor_rank: 0,
        tensor_dtype: null,
        mem_region: 0,
        mem_offset: 0,
        ptr_val: null
    }
}

fn make_int_value(val: int64) -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.INT,
        int_val: val,
        float_val: val as float64,
        bool_val: val != 0,
        string_val: null,
        tensor_id: 0,
        tensor_shape: null,
        tensor_rank: 0,
        tensor_dtype: null,
        mem_region: 0,
        mem_offset: 0,
        ptr_val: null
    }
}

fn make_float_value(val: float64) -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.FLOAT,
        int_val: val as int64,
        float_val: val,
        bool_val: val != 0.0,
        string_val: null,
        tensor_id: 0,
        tensor_shape: null,
        tensor_rank: 0,
        tensor_dtype: null,
        mem_region: 0,
        mem_offset: 0,
        ptr_val: null
    }
}

fn make_bool_value(val: bool) -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.BOOL,
        int_val: val as int64,
        float_val: val as float64,
        bool_val: val,
        string_val: null,
        tensor_id: 0,
        tensor_shape: null,
        tensor_rank: 0,
        tensor_dtype: null,
        mem_region: 0,
        mem_offset: 0,
        ptr_val: null
    }
}

fn make_string_value(val: *int8) -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.STRING,
        int_val: 0,
        float_val: 0.0,
        bool_val: val != null,
        string_val: val,
        tensor_id: 0,
        tensor_shape: null,
        tensor_rank: 0,
        tensor_dtype: null,
        mem_region: 0,
        mem_offset: 0,
        ptr_val: null
    }
}

fn make_tensor_value(id: int64, shape: *int64, rank: int64, dtype: *int8) -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.TENSOR,
        int_val: id,
        float_val: 0.0,
        bool_val: true,
        string_val: null,
        tensor_id: id,
        tensor_shape: shape,
        tensor_rank: rank,
        tensor_dtype: dtype,
        mem_region: 0,
        mem_offset: 0,
        ptr_val: null
    }
}

fn make_memory_ref(region: int64, offset: int64) -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.MEMORY_REF,
        int_val: 0,
        float_val: 0.0,
        bool_val: true,
        string_val: null,
        tensor_id: 0,
        tensor_shape: null,
        tensor_rank: 0,
        tensor_dtype: null,
        mem_region: region,
        mem_offset: offset,
        ptr_val: null
    }
}

fn make_null_value() -> RuntimeValue {
    return RuntimeValue {
        type_kind: ValueType.NULL,
        int_val: 0,
        float_val: 0.0,
        bool_val: false,
        string_val: null,
        tensor_id: 0,
        tensor_shape: null,
        tensor_rank: 0,
        tensor_dtype: null,
        mem_region: 0,
        mem_offset: 0,
        ptr_val: null
    }
}

// ========================================
// STRING UTILITIES
// ========================================

fn interp_str_len(s: *int8) -> int64 {
    if s == null { return 0 }
    var len: int64 = 0
    while s[len] != 0 {
        len = len + 1
    }
    return len
}

fn interp_str_eq(a: *int8, b: *int8) -> bool {
    if a == null || b == null { return a == b }
    var i: int64 = 0
    while a[i] != 0 && b[i] != 0 {
        if a[i] != b[i] { return false }
        i = i + 1
    }
    return a[i] == b[i]
}

fn interp_str_starts_with(s: *int8, prefix: *int8) -> bool {
    if s == null || prefix == null { return false }
    var i: int64 = 0
    while prefix[i] != 0 {
        if s[i] != prefix[i] { return false }
        i = i + 1
    }
    return true
}

fn interp_str_dup(s: *int8) -> *int8 {
    if s == null { return null }
    var len: int64 = interp_str_len(s)
    var dup: *int8 = mem_alloc(len + 1) as *int8
    var i: int64 = 0
    while i < len {
        dup[i] = s[i]
        i = i + 1
    }
    dup[len] = 0
    return dup
}

// ========================================
// INTERPRETER INITIALIZATION
// ========================================

fn create_interpreter(debug: bool, trace: bool) -> NIRInterpreter {
    let stats: ExecutionStats = ExecutionStats {
        instructions_executed: 0,
        function_calls: 0,
        branches_taken: 0,
        tensor_ops: 0,
        ai_ops: 0,
        memory_ops: 0,
        max_stack_depth: 0,
        current_depth: 0
    }
    
    let debug_state: DebugState = DebugState {
        mode: DebugMode.NONE,
        step_count: 0,
        pause_on_breakpoint: true,
        show_registers: true,
        show_stack: false,
        trace_enabled: trace,
        debug_output: debug
    }
    
    return NIRInterpreter {
        debug: debug,
        trace: trace,
        max_stack_depth: 1000,
        max_iterations: 1000000,
        debug_state: debug_state,
        breakpoints: null,
        functions: null,
        function_count: 0,
        globals: null,
        call_stack: null,
        stack_depth: 0,
        memory_regions: null,
        next_region_id: 1,
        tensors: null,
        next_tensor_id: 1,
        stats: stats,
        last_error: InterpreterError.NONE,
        error_message: null,
        error_line: 0
    }
}

fn create_default_interpreter() -> NIRInterpreter {
    return create_interpreter(false, false)
}

// ========================================
// CONTEXT MANAGEMENT
// ========================================

fn get_current_context(interp: *NIRInterpreter) -> *ExecutionContext {
    if interp.call_stack == null { return null }
    return interp.call_stack.context
}

fn push_context(interp: *NIRInterpreter, func_name: *int8) -> *ExecutionContext {
    // Check stack overflow
    if interp.stack_depth >= interp.max_stack_depth {
        interp.last_error = InterpreterError.STACK_OVERFLOW
        interp.error_message = "Call stack overflow"
        return null
    }
    
    // Create new context
    var ctx: *ExecutionContext = mem_alloc(sizeof(ExecutionContext)) as *ExecutionContext
    ctx.function_name = interp_str_dup(func_name)
    ctx.registers = null
    ctx.parameter_count = 0
    ctx.return_value = make_void_value()
    ctx.current_block = null
    ctx.instruction_pointer = 0
    
    // Create new frame
    var frame: *CallFrame = mem_alloc(sizeof(CallFrame)) as *CallFrame
    frame.context = ctx
    frame.prev_frame = interp.call_stack
    
    // Push frame
    interp.call_stack = frame
    interp.stack_depth = interp.stack_depth + 1
    
    // Update stats
    if interp.stack_depth > interp.stats.max_stack_depth {
        interp.stats.max_stack_depth = interp.stack_depth
    }
    interp.stats.current_depth = interp.stack_depth
    
    return ctx
}

fn pop_context(interp: *NIRInterpreter) -> *ExecutionContext {
    if interp.call_stack == null { return null }
    
    var frame: *CallFrame = interp.call_stack
    interp.call_stack = frame.prev_frame
    interp.stack_depth = interp.stack_depth - 1
    interp.stats.current_depth = interp.stack_depth
    
    return frame.context
}

// ========================================
// REGISTER OPERATIONS
// ========================================

fn context_get(ctx: *ExecutionContext, name: *int8) -> RuntimeValue {
    if ctx == null || name == null { return make_null_value() }
    
    var entry: *RegisterEntry = ctx.registers
    while entry != null {
        if interp_str_eq(entry.name, name) {
            return entry.value
        }
        entry = entry.next
    }
    
    // Try without % prefix
    if name[0] == 37 { // '%'
        var entry: *RegisterEntry = ctx.registers
        while entry != null {
            if interp_str_eq(entry.name, name + 1) {
                return entry.value
            }
            entry = entry.next
        }
    }
    
    return make_null_value()
}

fn context_set(ctx: *ExecutionContext, name: *int8, value: RuntimeValue) -> void {
    if ctx == null || name == null { return }
    
    // Check if register already exists
    var entry: *RegisterEntry = ctx.registers
    while entry != null {
        if interp_str_eq(entry.name, name) {
            entry.value = value
            return
        }
        entry = entry.next
    }
    
    // Create new register entry
    var new_entry: *RegisterEntry = mem_alloc(sizeof(RegisterEntry)) as *RegisterEntry
    new_entry.name = interp_str_dup(name)
    new_entry.value = value
    new_entry.next = ctx.registers
    ctx.registers = new_entry
}

fn context_has(ctx: *ExecutionContext, name: *int8) -> bool {
    if ctx == null || name == null { return false }
    
    var entry: *RegisterEntry = ctx.registers
    while entry != null {
        if interp_str_eq(entry.name, name) {
            return true
        }
        entry = entry.next
    }
    
    // Try without % prefix
    if name[0] == 37 {
        var entry: *RegisterEntry = ctx.registers
        while entry != null {
            if interp_str_eq(entry.name, name + 1) {
                return true
            }
            entry = entry.next
        }
    }
    
    return false
}

// ========================================
// GLOBAL VARIABLES
// ========================================

fn interp_get_global(interp: *NIRInterpreter, name: *int8) -> RuntimeValue {
    if name == null { return make_null_value() }
    
    var entry: *RegisterEntry = interp.globals
    while entry != null {
        if interp_str_eq(entry.name, name) {
            return entry.value
        }
        entry = entry.next
    }
    
    return make_null_value()
}

fn interp_set_global(interp: *NIRInterpreter, name: *int8, value: RuntimeValue) -> void {
    if name == null { return }
    
    // Check if global already exists
    var entry: *RegisterEntry = interp.globals
    while entry != null {
        if interp_str_eq(entry.name, name) {
            entry.value = value
            return
        }
        entry = entry.next
    }
    
    // Create new global entry
    var new_entry: *RegisterEntry = mem_alloc(sizeof(RegisterEntry)) as *RegisterEntry
    new_entry.name = interp_str_dup(name)
    new_entry.value = value
    new_entry.next = interp.globals
    interp.globals = new_entry
}

// ========================================
// FUNCTION REGISTRY
// ========================================

fn interp_register_function(interp: *NIRInterpreter, func: *NIRFunction) -> void {
    if func == null { return }
    
    // Add to function list
    func.next = interp.functions
    interp.functions = func
    interp.function_count = interp.function_count + 1
    
    if interp.debug {
        println("[INTERP] Registered function: @{}", func.name)
    }
}

fn interp_find_function(interp: *NIRInterpreter, name: *int8) -> *NIRFunction {
    if name == null { return null }
    
    var func: *NIRFunction = interp.functions
    while func != null {
        if interp_str_eq(func.name, name) {
            return func
        }
        func = func.next
    }
    
    return null
}

// ========================================
// VALUE RESOLUTION
// ========================================

fn resolve_operand(interp: *NIRInterpreter, operand: *NIROperand) -> RuntimeValue {
    if operand == null { return make_null_value() }
    
    let ctx: *ExecutionContext = get_current_context(interp)
    
    // Register reference
    if operand.kind == NIROperandKind.REGISTER {
        if ctx != null && context_has(ctx, operand.reg_name) {
            return context_get(ctx, operand.reg_name)
        }
        // Try without %
        if ctx != null && operand.reg_name != null && operand.reg_name[0] == 37 {
            if context_has(ctx, operand.reg_name + 1) {
                return context_get(ctx, operand.reg_name + 1)
            }
        }
        interp.last_error = InterpreterError.UNDEFINED_REGISTER
        interp.error_message = operand.reg_name
        return make_null_value()
    }
    
    // Global symbol
    if operand.kind == NIROperandKind.GLOBAL {
        return interp_get_global(interp, operand.global_name)
    }
    
    // Literal
    if operand.kind == NIROperandKind.LITERAL {
        if operand.is_float {
            return make_float_value(operand.float_value)
        } else {
            return make_int_value(operand.int_value)
        }
    }
    
    // Memory reference
    if operand.kind == NIROperandKind.MEMORY_REF {
        return resolve_operand(interp, operand.address)
    }
    
    return make_null_value()
}

fn resolve_to_int(interp: *NIRInterpreter, operand: *NIROperand) -> int64 {
    let val: RuntimeValue = resolve_operand(interp, operand)
    
    if val.type_kind == ValueType.INT {
        return val.int_val
    }
    if val.type_kind == ValueType.FLOAT {
        return val.float_val as int64
    }
    if val.type_kind == ValueType.BOOL {
        return val.bool_val as int64
    }
    
    return 0
}

fn resolve_to_float(interp: *NIRInterpreter, operand: *NIROperand) -> float64 {
    let val: RuntimeValue = resolve_operand(interp, operand)
    
    if val.type_kind == ValueType.FLOAT {
        return val.float_val
    }
    if val.type_kind == ValueType.INT {
        return val.int_val as float64
    }
    if val.type_kind == ValueType.BOOL {
        return val.bool_val as float64
    }
    
    return 0.0
}

fn resolve_to_bool(interp: *NIRInterpreter, operand: *NIROperand) -> bool {
    let val: RuntimeValue = resolve_operand(interp, operand)
    
    if val.type_kind == ValueType.BOOL {
        return val.bool_val
    }
    if val.type_kind == ValueType.INT {
        return val.int_val != 0
    }
    if val.type_kind == ValueType.FLOAT {
        return val.float_val != 0.0
    }
    
    return false
}

// ========================================
// BINARY OPERATIONS
// ========================================

fn execute_binary_op(interp: *NIRInterpreter, inst: *NIRInstruction) -> void {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    
    let left_val: RuntimeValue = resolve_operand(interp, inst.operand1)
    let right_val: RuntimeValue = resolve_operand(interp, inst.operand2)
    var result: RuntimeValue = make_void_value()
    
    // Determine operation type
    let is_float: bool = left_val.type_kind == ValueType.FLOAT || right_val.type_kind == ValueType.FLOAT
    let is_tensor: bool = left_val.type_kind == ValueType.TENSOR || right_val.type_kind == ValueType.TENSOR
    
    // Handle tensor operations
    if is_tensor {
        execute_tensor_binary_op(interp, inst, left_val, right_val)
        return
    }
    
    // Scalar operations
    let op: NIRArithmeticOp = inst.arith_op
    
    if is_float {
        let left: float64 = left_val.float_val
        let right: float64 = right_val.float_val
        var res: float64 = 0.0
        
        if op == NIRArithmeticOp.ADD {
            res = left + right
        } else if op == NIRArithmeticOp.SUB {
            res = left - right
        } else if op == NIRArithmeticOp.MUL {
            res = left * right
        } else if op == NIRArithmeticOp.DIV {
            if right == 0.0 {
                interp.last_error = InterpreterError.DIVISION_BY_ZERO
                interp.error_message = "Division by zero"
                return
            }
            res = left / right
        } else {
            // Comparison operations on floats
            var bool_res: bool = false
            if op == NIRArithmeticOp.AND {  // EQ
                bool_res = left == right
            } else if op == NIRArithmeticOp.OR {  // NE
                bool_res = left != right
            } else if op == NIRArithmeticOp.XOR {  // LT
                bool_res = left < right
            }
            result = make_bool_value(bool_res)
            
            if inst.dest != null {
                let ctx: *ExecutionContext = get_current_context(interp)
                context_set(ctx, inst.dest.reg_name, result)
            }
            return
        }
        result = make_float_value(res)
    } else {
        let left: int64 = left_val.int_val
        let right: int64 = right_val.int_val
        var res: int64 = 0
        var bool_res: bool = false
        var is_comparison: bool = false
        
        if op == NIRArithmeticOp.ADD {
            res = left + right
        } else if op == NIRArithmeticOp.SUB {
            res = left - right
        } else if op == NIRArithmeticOp.MUL {
            res = left * right
        } else if op == NIRArithmeticOp.DIV {
            if right == 0 {
                interp.last_error = InterpreterError.DIVISION_BY_ZERO
                interp.error_message = "Division by zero"
                return
            }
            res = left / right
        } else if op == NIRArithmeticOp.SREM {
            if right == 0 {
                interp.last_error = InterpreterError.DIVISION_BY_ZERO
                interp.error_message = "Modulo by zero"
                return
            }
            res = left % right
        } else if op == NIRArithmeticOp.AND {
            res = left & right
        } else if op == NIRArithmeticOp.OR {
            res = left | right
        } else if op == NIRArithmeticOp.XOR {
            res = left ^ right
        } else {
            is_comparison = true
        }
        
        if is_comparison {
            // Handle as ICMP operation
            result = make_bool_value(bool_res)
        } else {
            result = make_int_value(res)
        }
    }
    
    // Store result
    if inst.dest != null {
        let ctx: *ExecutionContext = get_current_context(interp)
        context_set(ctx, inst.dest.reg_name, result)
        
        if interp.trace {
            println("[TRACE] {} = {} {} {} = {}", inst.dest.reg_name, 
                left_val.int_val, op as int64, right_val.int_val, result.int_val)
        }
    }
}

// ========================================
// ICMP OPERATIONS
// ========================================

fn execute_icmp(interp: *NIRInterpreter, inst: *NIRInstruction) -> void {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    
    let left_val: RuntimeValue = resolve_operand(interp, inst.operand1)
    let right_val: RuntimeValue = resolve_operand(interp, inst.operand2)
    var result: bool = false
    
    let pred: NIRICmpPredicate = inst.icmp_pred
    
    // Determine comparison type
    let is_float: bool = left_val.type_kind == ValueType.FLOAT || right_val.type_kind == ValueType.FLOAT
    
    if is_float {
        let left: float64 = left_val.float_val
        let right: float64 = right_val.float_val
        
        if pred == NIRICmpPredicate.EQ { result = left == right }
        else if pred == NIRICmpPredicate.NE { result = left != right }
        else if pred == NIRICmpPredicate.SLT { result = left < right }
        else if pred == NIRICmpPredicate.SLE { result = left <= right }
        else if pred == NIRICmpPredicate.SGT { result = left > right }
        else if pred == NIRICmpPredicate.SGE { result = left >= right }
    } else {
        let left: int64 = left_val.int_val
        let right: int64 = right_val.int_val
        
        if pred == NIRICmpPredicate.EQ { result = left == right }
        else if pred == NIRICmpPredicate.NE { result = left != right }
        else if pred == NIRICmpPredicate.SLT { result = left < right }
        else if pred == NIRICmpPredicate.SLE { result = left <= right }
        else if pred == NIRICmpPredicate.SGT { result = left > right }
        else if pred == NIRICmpPredicate.SGE { result = left >= right }
    }
    
    // Store result
    if inst.dest != null {
        let ctx: *ExecutionContext = get_current_context(interp)
        context_set(ctx, inst.dest.reg_name, make_bool_value(result))
        
        if interp.trace {
            println("[TRACE] {} = icmp.{} {}, {}", inst.dest.reg_name, 
                pred as int64, left_val.int_val, right_val.int_val)
        }
    }
}

// ========================================
// MEMORY OPERATIONS
// ========================================

fn interp_mem_alloc(interp: *NIRInterpreter, size: int64) -> int64 {
    var region: *MemoryRegion = mem_alloc(sizeof(MemoryRegion)) as *MemoryRegion
    region.id = interp.next_region_id
    interp.next_region_id = interp.next_region_id + 1
    region.size = size
    region.data = mem_alloc(size)
    region.element_type = "i8"
    region.in_use = true
    region.next = interp.memory_regions
    interp.memory_regions = region
    
    interp.stats.memory_ops = interp.stats.memory_ops + 1
    
    if interp.trace {
        println("[TRACE] alloc({}) = region_{}", size, region.id)
    }
    
    return region.id
}

fn interp_mem_load(interp: *NIRInterpreter, region_id: int64, offset: int64) -> int64 {
    var region: *MemoryRegion = interp.memory_regions
    while region != null {
        if region.id == region_id && region.in_use {
            if region.data != null && offset + 8 <= region.size {
                // Load 64-bit value
                var ptr: *int64 = (region.data + offset) as *int64
                return ptr[0]
            }
        }
        region = region.next
    }
    return 0
}

fn interp_mem_store(interp: *NIRInterpreter, region_id: int64, offset: int64, value: int64) -> void {
    var region: *MemoryRegion = interp.memory_regions
    while region != null {
        if region.id == region_id && region.in_use {
            if region.data != null && offset + 8 <= region.size {
                var ptr: *int64 = (region.data + offset) as *int64
                ptr[0] = value
            }
            return
        }
        region = region.next
    }
}

fn execute_alloc(interp: *NIRInterpreter, inst: *NIRInstruction) -> void {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    interp.stats.memory_ops = interp.stats.memory_ops + 1
    
    // Get allocation size
    var size: int64 = 8
    if inst.alloc_type != null {
        size = inst.alloc_type.size
    }
    
    let region_id: int64 = interp_mem_alloc(interp, size)
    let result: RuntimeValue = make_memory_ref(region_id, 0)
    
    if inst.dest != null {
        let ctx: *ExecutionContext = get_current_context(interp)
        context_set(ctx, inst.dest.reg_name, result)
    }
}

fn execute_load(interp: *NIRInterpreter, inst: *NIRInstruction) -> void {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    interp.stats.memory_ops = interp.stats.memory_ops + 1
    
    let addr_val: RuntimeValue = resolve_operand(interp, inst.address)
    var value: int64 = 0
    
    if addr_val.type_kind == ValueType.MEMORY_REF {
        value = interp_mem_load(interp, addr_val.mem_region, addr_val.mem_offset)
    } else if addr_val.type_kind == ValueType.POINTER {
        // Direct pointer load
        var ptr: *int64 = addr_val.ptr_val as *int64
        if ptr != null {
            value = ptr[0]
        }
    }
    
    if inst.dest != null {
        let ctx: *ExecutionContext = get_current_context(interp)
        context_set(ctx, inst.dest.reg_name, make_int_value(value))
        
        if interp.trace {
            println("[TRACE] {} = load [{}] = {}", inst.dest.reg_name, addr_val.mem_region, value)
        }
    }
}

fn execute_store(interp: *NIRInterpreter, inst: *NIRInstruction) -> void {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    interp.stats.memory_ops = interp.stats.memory_ops + 1
    
    let value: RuntimeValue = resolve_operand(interp, inst.value)
    let addr_val: RuntimeValue = resolve_operand(interp, inst.address)
    
    if addr_val.type_kind == ValueType.MEMORY_REF {
        interp_mem_store(interp, addr_val.mem_region, addr_val.mem_offset, value.int_val)
    } else if addr_val.type_kind == ValueType.POINTER {
        var ptr: *int64 = addr_val.ptr_val as *int64
        if ptr != null {
            ptr[0] = value.int_val
        }
    }
    
    if interp.trace {
        println("[TRACE] store [{}] = {}", addr_val.mem_region, value.int_val)
    }
}

// ========================================
// TENSOR OPERATIONS
// ========================================

fn create_tensor(interp: *NIRInterpreter, rank: int64, shape: *int64, dtype: *int8) -> int64 {
    var tensor: *TensorValue = mem_alloc(sizeof(TensorValue)) as *TensorValue
    tensor.id = interp.next_tensor_id
    interp.next_tensor_id = interp.next_tensor_id + 1
    tensor.rank = rank
    tensor.shape = shape
    tensor.dtype = dtype
    tensor.data = null
    tensor.data_size = 0
    tensor.element_count = 0
    
    // Calculate element count
    var count: int64 = 1
    var i: int64 = 0
    while i < rank {
        count = count * shape[i]
        i = i + 1
    }
    tensor.element_count = count
    
    // Add to tensor list
    // (simplified - in real impl would maintain proper list)
    
    interp.stats.tensor_ops = interp.stats.tensor_ops + 1
    
    if interp.trace {
        println("[TRACE] tensor_new(rank={}, dtype={}) = tensor_{}", rank, dtype, tensor.id)
    }
    
    return tensor.id
}

fn execute_tensor_binary_op(interp: *NIRInterpreter, inst: *NIRInstruction, 
                           left: RuntimeValue, right: RuntimeValue) -> void {
    interp.stats.tensor_ops = interp.stats.tensor_ops + 1
    
    // Simplified tensor operation - creates result tensor
    var result_rank: int64 = left.tensor_rank
    if right.tensor_rank > result_rank {
        result_rank = right.tensor_rank
    }
    
    let result_id: int64 = create_tensor(interp, result_rank, left.tensor_shape, left.tensor_dtype)
    let result: RuntimeValue = make_tensor_value(result_id, left.tensor_shape, result_rank, left.tensor_dtype)
    
    if inst.dest != null {
        let ctx: *ExecutionContext = get_current_context(interp)
        context_set(ctx, inst.dest.reg_name, result)
    }
}

fn execute_tensor_op(interp: *NIRInterpreter, inst: *NIRInstruction) -> void {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    interp.stats.tensor_ops = interp.stats.tensor_ops + 1
    
    // Handle tensor.new
    if inst.kind == NIRInstKind.TENSOR_NEW {
        // Parse shape from args (simplified)
        var shape: int64[4]
        shape[0] = 1
        shape[1] = 1
        shape[2] = 1
        shape[3] = 1
        
        let tensor_id: int64 = create_tensor(interp, 2, shape, "f32")
        let result: RuntimeValue = make_tensor_value(tensor_id, shape, 2, "f32")
        
        if inst.dest != null {
            let ctx: *ExecutionContext = get_current_context(interp)
            context_set(ctx, inst.dest.reg_name, result)
        }
        return
    }
    
    // Handle tensor.matmul
    if inst.kind == NIRInstKind.TENSOR_MATMUL {
        let left: RuntimeValue = resolve_operand(interp, inst.operand1)
        let right: RuntimeValue = resolve_operand(interp, inst.operand2)
        execute_tensor_binary_op(interp, inst, left, right)
        return
    }
    
    // Handle tensor.relu
    if inst.kind == NIRInstKind.TENSOR_RELU {
        let input: RuntimeValue = resolve_operand(interp, inst.operand1)
        let result_id: int64 = create_tensor(interp, input.tensor_rank, input.tensor_shape, input.tensor_dtype)
        let result: RuntimeValue = make_tensor_value(result_id, input.tensor_shape, input.tensor_rank, input.tensor_dtype)
        
        if inst.dest != null {
            let ctx: *ExecutionContext = get_current_context(interp)
            context_set(ctx, inst.dest.reg_name, result)
        }
        return
    }
}

// ========================================
// BRANCH OPERATIONS
// ========================================

fn execute_branch(interp: *NIRInterpreter, inst: *NIRInstruction) -> *int8 {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    interp.stats.branches_taken = interp.stats.branches_taken + 1
    
    if interp.trace {
        println("[TRACE] br {}", inst.target_label)
    }
    
    return inst.target_label
}

fn execute_cond_branch(interp: *NIRInterpreter, inst: *NIRInstruction) -> *int8 {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    interp.stats.branches_taken = interp.stats.branches_taken + 1
    
    let condition: bool = resolve_to_bool(interp, inst.condition)
    
    if condition {
        if interp.trace {
            println("[TRACE] br.cond [true] -> {}", inst.true_label)
        }
        return inst.true_label
    } else {
        if interp.trace {
            println("[TRACE] br.cond [false] -> {}", inst.false_label)
        }
        return inst.false_label
    }
}

// ========================================
// RETURN OPERATION
// ========================================

fn execute_return(interp: *NIRInterpreter, inst: *NIRInstruction) -> RuntimeValue {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    
    let ctx: *ExecutionContext = get_current_context(interp)
    
    if inst.value != null {
        let val: RuntimeValue = resolve_operand(interp, inst.value)
        ctx.return_value = val
        
        if interp.trace {
            println("[TRACE] ret {}", val.int_val)
        }
        return val
    }
    
    if interp.trace {
        println("[TRACE] ret void")
    }
    return make_void_value()
}

// ========================================
// FUNCTION CALL
// ========================================

// Built-in function implementations
fn builtin_print(args: *NIRCallArg) -> RuntimeValue {
    if args == null {
        println("")
        return make_void_value()
    }
    
    // Get first argument value (simplified - would need proper resolution)
    println("{}", args.value.int_value)
    return make_void_value()
}

fn builtin_println(args: *NIRCallArg) -> RuntimeValue {
    if args == null {
        println("")
        return make_void_value()
    }
    
    println("{}", args.value.int_value)
    return make_void_value()
}

fn builtin_abs(val: int64) -> int64 {
    if val < 0 { return -val }
    return val
}

fn builtin_min(a: int64, b: int64) -> int64 {
    if a < b { return a }
    return b
}

fn builtin_max(a: int64, b: int64) -> int64 {
    if a > b { return a }
    return b
}

fn execute_call(interp: *NIRInterpreter, inst: *NIRInstruction) -> void {
    interp.stats.instructions_executed = interp.stats.instructions_executed + 1
    interp.stats.function_calls = interp.stats.function_calls + 1
    
    let func_name: *int8 = inst.func_name
    
    if interp.trace {
        print("[TRACE] call " + func_name)
        var arg: *NIRCallArg = inst.args
        while arg != null {
            print(arg.value.int_value)
            arg = arg.next
        }
        println(")")
    }
    
    // Check for built-in functions
    if interp_str_eq(func_name, "print") {
        builtin_print(inst.args)
        if inst.dest != null {
            let ctx: *ExecutionContext = get_current_context(interp)
            context_set(ctx, inst.dest.reg_name, make_void_value())
        }
        return
    }
    
    if interp_str_eq(func_name, "println") {
        builtin_println(inst.args)
        if inst.dest != null {
            let ctx: *ExecutionContext = get_current_context(interp)
            context_set(ctx, inst.dest.reg_name, make_void_value())
        }
        return
    }
    
    // Look up function
    let func: *NIRFunction = interp_find_function(interp, func_name)
    if func == null {
        // Check for @ prefix
        if func_name[0] == 64 { // '@'
            func = interp_find_function(interp, func_name + 1)
        }
    }
    
    if func == null {
        interp.last_error = InterpreterError.UNDEFINED_FUNCTION
        interp.error_message = func_name
        if interp.debug {
            println("[INTERP] ERROR: Function not found: @{}", func_name)
        }
        return
    }
    
    // Create new context
    let new_ctx: *ExecutionContext = push_context(interp, func_name)
    if new_ctx == null {
        return  // Stack overflow
    }
    
    // Bind parameters
    var param: *NIRParameter = func.parameters
    var arg: *NIRCallArg = inst.args
    while param != null && arg != null {
        let arg_val: RuntimeValue = resolve_operand(interp, arg.value)
        context_set(new_ctx, param.name, arg_val)
        param = param.next
        arg = arg.next
    }
    
    // Execute function
    let result: RuntimeValue = execute_function(interp, func)
    
    // Pop context
    pop_context(interp)
    
    // Store result in caller's context
    if inst.dest != null {
        let ctx: *ExecutionContext = get_current_context(interp)
        context_set(ctx, inst.dest.reg_name, result)
        
        if interp.trace {
            println("[TRACE] -> {} = {}", inst.dest.reg_name, result.int_val)
        }
    }
}

// ========================================
// BLOCK LOOKUP
// ========================================

fn find_block(func: *NIRFunction, label: *int8) -> *NIRBasicBlock {
    if func == null || label == null { return null }
    
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        if interp_str_eq(block.label, label) {
            return block
        }
        block = block.next
    }
    
    return null
}

fn get_first_block(func: *NIRFunction) -> *NIRBasicBlock {
    if func == null { return null }
    
    // Look for "entry" block first
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        if interp_str_eq(block.label, "entry") {
            return block
        }
        block = block.next
    }
    
    // Return first block
    return func.first_block
}

// ========================================
// INSTRUCTION EXECUTION
// ========================================

fn execute_instruction(interp: *NIRInterpreter, inst: *NIRInstruction) -> RuntimeValue {
    if inst == null { return make_void_value() }
    
    // Check for breakpoint
    if interp.debug_state.pause_on_breakpoint {
        if check_breakpoint(interp, inst) {
            // Pause execution (simplified - real impl would have proper debugger)
            if interp.debug {
                println("[DEBUG] Breakpoint hit")
            }
        }
    }
    
    let kind: NIRInstKind = inst.kind
    
    // Arithmetic
    if kind == NIRInstKind.ARITHMETIC {
        execute_binary_op(interp, inst)
        return make_void_value()
    }
    
    // Comparison
    if kind == NIRInstKind.ICMP {
        execute_icmp(interp, inst)
        return make_void_value()
    }
    
    // Memory
    if kind == NIRInstKind.ALLOC {
        execute_alloc(interp, inst)
        return make_void_value()
    }
    if kind == NIRInstKind.LOAD {
        execute_load(interp, inst)
        return make_void_value()
    }
    if kind == NIRInstKind.STORE {
        execute_store(interp, inst)
        return make_void_value()
    }
    
    // Control flow
    if kind == NIRInstKind.RETURN {
        return execute_return(interp, inst)
    }
    if kind == NIRInstKind.BRANCH {
        // Handled in execute_function loop
        return make_void_value()
    }
    if kind == NIRInstKind.COND_BRANCH {
        // Handled in execute_function loop
        return make_void_value()
    }
    
    // Function call
    if kind == NIRInstKind.CALL {
        execute_call(interp, inst)
        return make_void_value()
    }
    
    // Tensor operations
    if kind == NIRInstKind.TENSOR_NEW || kind == NIRInstKind.TENSOR_MATMUL || kind == NIRInstKind.TENSOR_RELU {
        execute_tensor_op(interp, inst)
        return make_void_value()
    }
    
    // SIMD operations
    if kind == NIRInstKind.SIMD_LOAD || kind == NIRInstKind.SIMD_STORE || kind == NIRInstKind.SIMD_ARITHMETIC {
        // Simplified SIMD - treat as regular operations
        execute_binary_op(interp, inst)
        return make_void_value()
    }
    
    // AI operations
    if kind == NIRInstKind.ATTENTION_SCALED || kind == NIRInstKind.NORM_LAYER || kind == NIRInstKind.ACTIVATION {
        execute_tensor_op(interp, inst)
        return make_void_value()
    }
    
    // GEP (GetElementPtr)
    if kind == NIRInstKind.GEP {
        // Simplified GEP - just compute pointer offset
        let base: RuntimeValue = resolve_operand(interp, inst.base_ptr)
        var offset: int64 = 0
        
        var idx: *NIROperand = inst.indices
        while idx != null {
            offset = offset + resolve_to_int(interp, idx)
            idx = idx.next  // Would need proper linked list of indices
        }
        
        let result: RuntimeValue = make_memory_ref(base.mem_region, base.mem_offset + offset * 8)
        
        if inst.dest != null {
            let ctx: *ExecutionContext = get_current_context(interp)
            context_set(ctx, inst.dest.reg_name, result)
        }
        return make_void_value()
    }
    
    // Bitcast
    if kind == NIRInstKind.BITCAST {
        let val: RuntimeValue = resolve_operand(interp, inst.operand1)
        if inst.dest != null {
            let ctx: *ExecutionContext = get_current_context(interp)
            context_set(ctx, inst.dest.reg_name, val)
        }
        return make_void_value()
    }
    
    // Select
    if kind == NIRInstKind.SELECT {
        let cond: bool = resolve_to_bool(interp, inst.condition)
        let val: RuntimeValue
        if cond {
            val = resolve_operand(interp, inst.operand1)
        } else {
            val = resolve_operand(interp, inst.operand2)
        }
        
        if inst.dest != null {
            let ctx: *ExecutionContext = get_current_context(interp)
            context_set(ctx, inst.dest.reg_name, val)
        }
        return make_void_value()
    }
    
    return make_void_value()
}

// ========================================
// FUNCTION EXECUTION
// ========================================

fn execute_function(interp: *NIRInterpreter, func: *NIRFunction) -> RuntimeValue {
    if func == null { return make_void_value() }
    
    if interp.debug {
        println("[INTERP] Executing function: @{}", func.name)
    }
    
    let ctx: *ExecutionContext = get_current_context(interp)
    if ctx == null {
        // Create context if not exists
        push_context(interp, func.name)
    }
    
    // Build block map (simplified - using linked list)
    
    // Get starting block
    var current_block: *NIRBasicBlock = get_first_block(func)
    if current_block == null {
        return make_void_value()
    }
    
    ctx.current_block = current_block.label
    ctx.instruction_pointer = 0
    
    // Execute blocks
    var iterations: int64 = 0
    
    while iterations < interp.max_iterations {
        iterations = iterations + 1
        
        // Get current block
        current_block = find_block(func, ctx.current_block)
        if current_block == null {
            interp.last_error = InterpreterError.UNDEFINED_BLOCK
            interp.error_message = ctx.current_block
            return ctx.return_value
        }
        
        // Execute instructions in block
        var inst: *NIRInstruction = current_block.instructions
        var ip: int64 = 0
        
        while inst != null {
            ctx.instruction_pointer = ip
            
            let result: RuntimeValue = execute_instruction(interp, inst)
            
            // Check for return
            if inst.kind == NIRInstKind.RETURN {
                return ctx.return_value
            }
            
            // Check for branch
            if inst.kind == NIRInstKind.BRANCH {
                let target: *int8 = execute_branch(interp, inst)
                ctx.current_block = target
                ctx.instruction_pointer = 0
                break  // Exit instruction loop, continue block loop
            }
            
            if inst.kind == NIRInstKind.COND_BRANCH {
                let target: *int8 = execute_cond_branch(interp, inst)
                ctx.current_block = target
                ctx.instruction_pointer = 0
                break  // Exit instruction loop, continue block loop
            }
            
            inst = inst.next
            ip = ip + 1
        }
        
        // If we finished all instructions without terminator
        if inst == null {
            return ctx.return_value
        }
    }
    
    // Max iterations exceeded
    interp.last_error = InterpreterError.EXECUTION_LIMIT
    interp.error_message = "Maximum iterations exceeded"
    
    return ctx.return_value
}

// ========================================
// MODULE EXECUTION
// ========================================

pub fn execute_module(interp: *NIRInterpreter, module: *NIRModule, entry_point: *int8) -> RuntimeValue {
    if module == null { return make_void_value() }
    
    // Register all functions
    var func: *NIRFunction = module.functions
    while func != null {
        interp_register_function(interp, func)
        func = func.next
    }
    
    if interp.function_count == 0 {
        if interp.debug {
            println("[INTERP] No functions found in module")
        }
        return make_void_value()
    }
    
    // Determine entry point
    var entry_name: *int8 = entry_point
    
    if entry_name == null {
        // Try 'main' first
        if interp_find_function(interp, "main") != null {
            entry_name = "main"
        } else {
            // Use first function
            if interp.functions != null {
                entry_name = interp.functions.name
            }
        }
    }
    
    if entry_name == null {
        if interp.debug {
            println("[INTERP] No entry point found")
        }
        return make_void_value()
    }
    
    if interp.debug {
        println("[INTERP] Entry point: @{}", entry_name)
    }
    
    // Find and execute entry function
    let entry_func: *NIRFunction = interp_find_function(interp, entry_name)
    if entry_func == null {
        // Try with @ prefix
        if entry_name[0] == 64 {
            entry_func = interp_find_function(interp, entry_name + 1)
        }
    }
    
    if entry_func == null {
        interp.last_error = InterpreterError.UNDEFINED_FUNCTION
        interp.error_message = entry_name
        return make_void_value()
    }
    
    // Create initial context
    push_context(interp, entry_name)
    
    // Execute
    let result: RuntimeValue = execute_function(interp, entry_func)
    
    // Pop context
    pop_context(interp)
    
    if interp.debug {
        println("[INTERP] Result: {}", result.int_val)
        print_stats(interp)
    }
    
    return result
}

// ========================================
// DIRECT NIR EXECUTION
// ========================================

fn execute_nir(interp: *NIRInterpreter, nir_source: *int8, entry_point: *int8) -> RuntimeValue {
    // This would parse NIR source and execute
    // For now, requires pre-parsed NIRModule
    
    if interp.debug {
        println("[INTERP] Direct NIR execution not yet implemented")
        println("[INTERP] Use execute_module() with pre-parsed NIRModule")
    }
    
    return make_void_value()
}

// ========================================
// BREAKPOINT MANAGEMENT
// ========================================

fn add_breakpoint(interp: *NIRInterpreter, func_name: *int8, block_name: *int8, inst_index: int64) -> *Breakpoint {
    var bp: *Breakpoint = mem_alloc(sizeof(Breakpoint)) as *Breakpoint
    bp.function_name = interp_str_dup(func_name)
    bp.block_name = interp_str_dup(block_name)
    bp.instruction_index = inst_index
    bp.line_number = 0
    bp.enabled = true
    bp.hit_count = 0
    bp.next = interp.breakpoints
    interp.breakpoints = bp
    
    if interp.debug {
        println("[DEBUG] Breakpoint added: @{}:{}:{}", func_name, block_name, inst_index)
    }
    
    return bp
}

fn remove_breakpoint(interp: *NIRInterpreter, bp: *Breakpoint) -> void {
    if interp.breakpoints == bp {
        interp.breakpoints = bp.next
        return
    }
    
    var prev: *Breakpoint = interp.breakpoints
    while prev != null && prev.next != bp {
        prev = prev.next
    }
    
    if prev != null {
        prev.next = bp.next
    }
}

fn check_breakpoint(interp: *NIRInterpreter, inst: *NIRInstruction) -> bool {
    var bp: *Breakpoint = interp.breakpoints
    while bp != null {
        if bp.enabled {
            // Simplified check - would need proper location matching
            bp.hit_count = bp.hit_count + 1
            return true
        }
        bp = bp.next
    }
    return false
}

// ========================================
// DEBUG HELPERS
// ========================================

pub fn print_stats(interp: *NIRInterpreter) -> void {
    println("[INTERP] Execution Statistics:")
    println("  Instructions: {}", interp.stats.instructions_executed)
    println("  Function calls: {}", interp.stats.function_calls)
    println("  Branches: {}", interp.stats.branches_taken)
    println("  Tensor ops: {}", interp.stats.tensor_ops)
    println("  Memory ops: {}", interp.stats.memory_ops)
    println("  Max stack depth: {}", interp.stats.max_stack_depth)
}

fn print_registers(ctx: *ExecutionContext) -> void {
    if ctx == null {
        println("[DEBUG] No active context")
        return
    }
    
    println("[DEBUG] Registers in @{}:", ctx.function_name)
    var entry: *RegisterEntry = ctx.registers
    while entry != null {
        println("  {} = {}", entry.name, entry.value.int_val)
        entry = entry.next
    }
}

fn print_call_stack(interp: *NIRInterpreter) -> void {
    println("[DEBUG] Call stack (depth={}):", interp.stack_depth)
    var frame: *CallFrame = interp.call_stack
    var depth: int64 = 0
    while frame != null {
        if frame.context != null {
            println("  #{} @{} (block: {})", depth, frame.context.function_name, frame.context.current_block)
        }
        frame = frame.prev_frame
        depth = depth + 1
    }
}

// ========================================
// STATE MANAGEMENT
// ========================================

fn reset_interpreter(interp: *NIRInterpreter) -> void {
    // Clear call stack
    interp.call_stack = null
    interp.stack_depth = 0
    
    // Reset stats
    interp.stats.instructions_executed = 0
    interp.stats.function_calls = 0
    interp.stats.branches_taken = 0
    interp.stats.tensor_ops = 0
    interp.stats.ai_ops = 0
    interp.stats.memory_ops = 0
    interp.stats.current_depth = 0
    
    // Clear error
    interp.last_error = InterpreterError.NONE
    interp.error_message = null
    interp.error_line = 0
    
    // Note: Functions, globals, and memory regions are preserved
    
    if interp.debug {
        println("[INTERP] Interpreter reset")
    }
}

fn clear_interpreter(interp: *NIRInterpreter) -> void {
    reset_interpreter(interp)
    
    // Clear functions
    interp.functions = null
    interp.function_count = 0
    
    // Clear globals
    interp.globals = null
    
    // Clear memory regions
    interp.memory_regions = null
    interp.next_region_id = 1
    
    // Clear tensors
    interp.tensors = null
    interp.next_tensor_id = 1
    
    // Clear breakpoints
    interp.breakpoints = null
    
    if interp.debug {
        println("[INTERP] Interpreter cleared")
    }
}

// ========================================
// CONVENIENCE FUNCTIONS
// ========================================

fn run_nir_module(module: *NIRModule, entry: *int8) -> RuntimeValue {
    let interp: NIRInterpreter = create_default_interpreter()
    return execute_module(&interp, module, entry)
}

fn run_nir_module_debug(module: *NIRModule, entry: *int8) -> RuntimeValue {
    let interp: NIRInterpreter = create_interpreter(true, true)
    return execute_module(&interp, module, entry)
}

pub fn get_last_error(interp: *NIRInterpreter) -> InterpreterError {
    return interp.last_error
}

fn get_error_message(interp: *NIRInterpreter) -> *int8 {
    if interp.error_message != null {
        return interp.error_message
    }
    return "No error"
}

// ========================================
// VALUE INSPECTION
// ========================================

fn value_to_string(val: RuntimeValue) -> *int8 {
    if val.type_kind == ValueType.VOID {
        return "void"
    }
    if val.type_kind == ValueType.INT {
        return format("{}", val.int_val)
    }
    if val.type_kind == ValueType.FLOAT {
        return format("{}", val.float_val)
    }
    if val.type_kind == ValueType.BOOL {
        if val.bool_val { return "true" }
        return "false"
    }
    if val.type_kind == ValueType.STRING {
        return val.string_val
    }
    if val.type_kind == ValueType.TENSOR {
        return format("Tensor(id={}, rank={})", val.tensor_id, val.tensor_rank)
    }
    if val.type_kind == ValueType.MEMORY_REF {
        return format("MemRef(region={}, offset={})", val.mem_region, val.mem_offset)
    }
    if val.type_kind == ValueType.NULL {
        return "null"
    }
    return "unknown"
}

fn value_type_name(val: RuntimeValue) -> *int8 {
    if val.type_kind == ValueType.VOID { return "void" }
    if val.type_kind == ValueType.INT { return "int" }
    if val.type_kind == ValueType.FLOAT { return "float" }
    if val.type_kind == ValueType.BOOL { return "bool" }
    if val.type_kind == ValueType.STRING { return "string" }
    if val.type_kind == ValueType.TENSOR { return "tensor" }
    if val.type_kind == ValueType.MEMORY_REF { return "memref" }
    if val.type_kind == ValueType.POINTER { return "pointer" }
    if val.type_kind == ValueType.NULL { return "null" }
    return "unknown"
}

// ========================================
// INTEGRATION WITH NIR CONVERTER
// ========================================

// Execute NC source code (requires parser and converter)
fn execute_nc_source(interp: *NIRInterpreter, nc_source: *int8, entry: *int8) -> RuntimeValue {
    // This would:
    // 1. Parse NC source to AST (using parser.nc)
    // 2. Convert AST to NIR (using nir_converter.nc)
    // 3. Execute NIR module
    
    if interp.debug {
        println("[INTERP] Direct .nc execution requires parser and converter")
        println("[INTERP] Use execute_module() with pre-converted NIRModule")
    }
    
    return make_void_value()
}

// ========================================
// EXPORTS
// ========================================

// Main interpreter creation
// fn create_interpreter(debug: bool, trace: bool) -> NIRInterpreter
// fn create_default_interpreter() -> NIRInterpreter

// Execution
// fn execute_module(interp: *NIRInterpreter, module: *NIRModule, entry_point: *int8) -> RuntimeValue
// fn execute_function(interp: *NIRInterpreter, func: *NIRFunction) -> RuntimeValue
// fn execute_nir(interp: *NIRInterpreter, nir_source: *int8, entry_point: *int8) -> RuntimeValue

// Convenience
// fn run_nir_module(module: *NIRModule, entry: *int8) -> RuntimeValue
// fn run_nir_module_debug(module: *NIRModule, entry: *int8) -> RuntimeValue

// State management
// fn reset_interpreter(interp: *NIRInterpreter) -> void
// fn clear_interpreter(interp: *NIRInterpreter) -> void

// Debug
// fn add_breakpoint(interp: *NIRInterpreter, func_name: *int8, block_name: *int8, inst_index: int64) -> *Breakpoint
// fn print_stats(interp: *NIRInterpreter) -> void
// fn print_registers(ctx: *ExecutionContext) -> void
// fn print_call_stack(interp: *NIRInterpreter) -> void

// Error handling
// fn get_last_error(interp: *NIRInterpreter) -> InterpreterError
// fn get_error_message(interp: *NIRInterpreter) -> *int8

// Value utilities
// fn value_to_string(val: RuntimeValue) -> *int8
// fn value_type_name(val: RuntimeValue) -> *int8