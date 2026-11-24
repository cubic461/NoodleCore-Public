// VM.nc - NoodleCore Bytecode Virtual Machine
// Self-Hosting Stap 4: Bytecode interpreter written in .nc
// Ported from nbc_vm_v3.py with enhanced opcode support
//
// Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

// ============================================================
// OPCODE CONSTANTS
// Must match bytecode_engine.py and compiler.nc
// ============================================================

// Stack & Data Operations
let OP_PUSH_CONST: int = 0
let OP_LOAD: int = 1
let OP_STORE: int = 2
let OP_POP: int = 3

// Arithmetic Operations (Scalar or SIMD)
let OP_ADD: int = 10
let OP_SUB: int = 11
let OP_MUL: int = 12
let OP_DIV: int = 13
let OP_MOD: int = 14

// Comparison Operations
let OP_EQ: int = 20
let OP_NE: int = 21
let OP_LT: int = 22
let OP_GT: int = 23
let OP_LE: int = 24
let OP_GE: int = 25

// Logical Operations
let OP_AND: int = 30
let OP_OR: int = 31
let OP_NOT: int = 32

// Control Flow
let OP_JUMP: int = 100
let OP_JUMP_IF_TRUE: int = 101
let OP_JUMP_IF_FALSE: int = 102

// Function Operations
let OP_CALL: int = 110
let OP_RET: int = 111

// Arrays & Vectors
let OP_ARRAY_CREATE: int = 120
let OP_VECTOR_ADD: int = 121
let OP_VECTOR_SUB: int = 122
let OP_VECTOR_MUL: int = 123
let OP_VECTOR_DOT: int = 124
let OP_ARRAY_SET: int = 125
let OP_ARRAY_GET: int = 126

// String Methods
let OP_STR_SPLIT: int = 130
let OP_STR_TRIM: int = 131
let OP_STR_UPPER: int = 132
let OP_STR_LOWER: int = 133
let OP_STR_CONTAINS: int = 134
let OP_STR_STARTS_WITH: int = 135
let OP_STR_ENDS_WITH: int = 136
let OP_STR_REPLACE: int = 137
let OP_STR_SUBSTRING: int = 138
let OP_METHOD_CALL: int = 139

// Additional opcodes from bytecode_engine.py
let OP_PUSH: int = 0x01
let OP_DUP: int = 0x03
let OP_SWAP: int = 0x04
let OP_POW: int = 0x15
let OP_NEG: int = 0x16
let OP_ABS: int = 0x17
let OP_XOR: int = 0x33
let OP_JMP: int = 0x40
let OP_JZ: int = 0x41
let OP_JNZ: int = 0x42
let OP_LOAD_VAR: int = 0x50
let OP_STORE_VAR: int = 0x51
let OP_ARRAY_NEW: int = 0x60
let OP_ARRAY_LEN: int = 0x61
let OP_ARRAY_PUSH: int = 0x64
let OP_ARRAY_POP: int = 0x65
let OP_PRINT: int = 0x90
let OP_READ: int = 0x91
let OP_NOP: int = 0xF0
let OP_HALT: int = 0xF1

// ============================================================
// VM STATE CONSTANTS
// ============================================================

let VM_RUNNING: int = 0
let VM_HALTED: int = 1
let VM_ERROR: int = 2

// Result Codes
let INTERPRET_OK: int = 0
let INTERPRET_COMPILE_ERROR: int = 1
let INTERPRET_RUNTIME_ERROR: int = 2

// Stack Limits
let STACK_MAX: int = 256
let FRAMES_MAX: int = 64
let MAX_FUNCTIONS: int = 128
let MAX_CONSTANTS: int = 1024
let MAX_INSTRUCTIONS: int = 4096

// ============================================================
// DATA STRUCTURES
// ============================================================

// Instruction: represents a single bytecode instruction
// opcode: int - the operation code
// operand: int - optional operand (index, offset, etc.)
struct Instruction {
    opcode: int,
    operand: int

// BytecodeFunction: represents a compiled function
// name: string - function name
// instructions: list of Instruction
// constants: list of values (ints, floats, strings)
// locals: list of local variable names
// parameters: list of parameter names
}
struct BytecodeFunction {
    name: str,
    instructions: [Instruction],
    constants: [int],
    locals: [str],
    parameters: [str]

// StackFrame: represents a call stack frame
// return_ip: int - instruction pointer to return to
// func_name: string - name of the function
// locals: list of local variable values
}
struct StackFrame {
    return_ip: int,
    func_name: str,
    locals: [int]

// VM: the virtual machine state
// state: int - VM_RUNNING, VM_HALTED, or VM_ERROR
// ip: int - instruction pointer
// value_stack: list of values - operand stack
// call_stack: list of StackFrame - function call stack
// globals: dict of global variables
// functions: list of BytecodeFunction
// current_function: index of currently executing function
// instruction_count: number of instructions executed
// function_calls: number of function calls made
// errors: list of error messages
}
struct VM {
    state: int,
    ip: int,
    value_stack: [int],
    call_stack: [StackFrame],
    globals: [int],
    functions: [BytecodeFunction],
    current_function_idx: int,
    instruction_count: int,
    function_calls: int,
    errors: [str],
    verbose: int

// ============================================================
// VM CREATION AND INITIALIZATION
// ============================================================

// Create a new empty instruction
}
pub fn instruction_new(opcode: int, operand: int) -> Instruction {
    let instr: Instruction = Instruction {
        opcode: opcode,
        operand: operand
    }
    return instr

// Create a new bytecode function
}
pub fn bytecode_function_new(name: str) -> BytecodeFunction {
    let func: BytecodeFunction = BytecodeFunction {
        name: name,
        instructions: [],
        constants: [],
        locals: [],
        parameters: []
    }
    return func

// Create a new stack frame
}
fn stack_frame_new(return_ip: int, func_name: str, locals_count: int) -> StackFrame {
    let frame: StackFrame = StackFrame {
        return_ip: return_ip,
        func_name: func_name,
        locals: []
    }
    // Initialize locals to 0
    let i: int = 0
    while (i < locals_count) {
        frame.locals = array_push_int(frame.locals, 0)
        i = i + 1
    }
    return frame

// Create a new VM
}
fn vm_new() -> VM {
    let vm: VM = VM {
        state: VM_RUNNING,
        ip: 0,
        value_stack: [],
        call_stack: [],
        globals: [],
        functions: [],
        current_function_idx: 0,
        instruction_count: 0,
        function_calls: 0,
        errors: [],
        verbose: 0
    }
    return vm

// ============================================================
// STACK OPERATIONS
// ============================================================

// Push value onto value stack
}
fn vm_push(vm: VM, value: int) -> void {
    vm.value_stack = array_push_int(vm.value_stack, value)

// Pop value from value stack
}
fn vm_pop(vm: VM) -> int {
    let len: int = array_length_int(vm.value_stack)
    if (len == 0) {
        return 0
    let value: int = vm.value_stack[len - 1]
    }
    vm.value_stack = array_pop_int(vm.value_stack)
    return value

// Peek at value on stack without removing
}
fn vm_peek(vm: VM, distance: int) -> int {
    let len: int = array_length_int(vm.value_stack)
    let idx: int = len - 1 - distance
    if (idx < 0) {
        return 0
    }
    return vm.value_stack[idx]

// Get current stack size
}
fn vm_stack_size(vm: VM) -> int {
    return array_length_int(vm.value_stack)

// ============================================================
// FUNCTION MANAGEMENT
// ============================================================

// Add a function to the VM
}
fn vm_add_function(vm: VM, func: BytecodeFunction) -> int {
    let idx: int = array_length_bcfunc(vm.functions)
    vm.functions = array_push_bcfunc(vm.functions, func)
    return idx

// Find function by name
}
fn vm_find_function(vm: VM, name: str) -> int {
    let i: int = 0
    let count: int = array_length_bcfunc(vm.functions)
    while (i < count) {
        let func: BytecodeFunction = vm.functions[i]
        if (func.name == name) {
            return i
        }
        i = i + 1
    }
    return -1

// Get current function
}
fn vm_current_function(vm: VM) -> BytecodeFunction {
    let idx: int = vm.current_function_idx
    if (idx < 0 || idx >= array_length_bcfunc(vm.functions)) {
        // Return empty function
        return bytecode_function_new("unknown")
    }
    return vm.functions[idx]

// ============================================================
// INSTRUCTION FETCHING
// ============================================================

// Read current instruction
}
fn vm_fetch_instruction(vm: VM) -> Instruction {
    let func: BytecodeFunction = vm_current_function(vm)
    let instrs: [Instruction] = func.instructions
    let count: int = array_length_instr(instrs)

    if (vm.ip < 0 || vm.ip >= count) {
        // Return NOP if out of bounds
        return instruction_new(OP_NOP, 0)

    }
    return instrs[vm.ip]

// Read constant from current function
}
fn vm_read_constant(vm: VM, idx: int) -> int {
    let func: BytecodeFunction = vm_current_function(vm)
    let count: int = array_length_int(func.constants)

    if (idx < 0 || idx >= count) {
        return 0

    }
    return func.constants[idx]

// ============================================================
// ARITHMETIC OPERATIONS
// ============================================================

// Addition: pop two values, push sum
}
fn op_add(vm: VM) -> void {
    let b: int = vm_pop(vm)
    let a: int = vm_pop(vm)
    vm_push(vm, a + b)

// Subtraction: pop two values, push difference
}
fn op_sub(vm: VM) -> void {
    let b: int = vm_pop(vm)
    let a: int = vm_pop(vm)
    vm_push(vm, a - b)

// Multiplication: pop two values, push product
}
fn op_mul(vm: VM) -> void {
    let b: int = vm_pop(vm)
    let a: int = vm_pop(vm)
    vm_push(vm, a * b)

// Division: pop two values, push quotient
}
fn op_div(vm: VM) -> void {
    let b: int = vm_pop(vm)
    let a: int = vm_pop(vm)
    if (b == 0) {
        // Division by zero - push 0 and set error
        vm_push(vm, 0)
        vm.errors = array_push_str(vm.errors, "Division by zero")
        vm.state = VM_ERROR
        else {
            vm_push(vm, a / b)

    // Modulo: pop two values, push remainder
        }
    }
}
fn op_mod(vm: VM) -> void {
        let b: int = vm_pop(vm)
        let a: int = vm_pop(vm)
        if (b == 0) {
            vm_push(vm, 0)
            else {
                vm_push(vm, a % b)

        // Power: pop two values, push a^b
            }
        }
}
fn op_pow(vm: VM) -> void {
            let b: int = vm_pop(vm)
            let a: int = vm_pop(vm)
            vm_push(vm, math_pow(a, b))

        // Negate: pop value, push negated
}
fn op_negate(vm: VM) -> void {
            let a: int = vm_pop(vm)
            vm_push(vm, -a)

        // Absolute: pop value, push absolute
}
fn op_abs(vm: VM) -> void {
            let a: int = vm_pop(vm)
            if (a < 0) {
                vm_push(vm, -a)
                else {
                    vm_push(vm, a)

            // ============================================================
            // COMPARISON OPERATIONS
            // ============================================================

            // Equal: pop two values, push 1 if equal, 0 otherwise
                }
            }
}
fn op_eq(vm: VM) -> void {
                let b: int = vm_pop(vm)
                let a: int = vm_pop(vm)
                if (a == b) {
                    vm_push(vm, 1)
                    else {
                        vm_push(vm, 0)

                // Not Equal: pop two values, push 1 if not equal
                    }
                }
}
fn op_ne(vm: VM) -> void {
                    let b: int = vm_pop(vm)
                    let a: int = vm_pop(vm)
                    if (a != b) {
                        vm_push(vm, 1)
                        else {
                            vm_push(vm, 0)

                    // Less Than
                        }
                    }
}
fn op_lt(vm: VM) -> void {
                        let b: int = vm_pop(vm)
                        let a: int = vm_pop(vm)
                        if (a < b) {
                            vm_push(vm, 1)
                            else {
                                vm_push(vm, 0)

                        // Greater Than
                            }
                        }
}
fn op_gt(vm: VM) -> void {
                            let b: int = vm_pop(vm)
                            let a: int = vm_pop(vm)
                            if (a > b) {
                                vm_push(vm, 1)
                                else {
                                    vm_push(vm, 0)

                            // Less Than or Equal
                                }
                            }
}
fn op_le(vm: VM) -> void {
                                let b: int = vm_pop(vm)
                                let a: int = vm_pop(vm)
                                if (a <= b) {
                                    vm_push(vm, 1)
                                    else {
                                        vm_push(vm, 0)

                                // Greater Than or Equal
                                    }
                                }
}
fn op_ge(vm: VM) -> void {
                                    let b: int = vm_pop(vm)
                                    let a: int = vm_pop(vm)
                                    if (a >= b) {
                                        vm_push(vm, 1)
                                        else {
                                            vm_push(vm, 0)

                                    // ============================================================
                                    // LOGICAL OPERATIONS
                                    // ============================================================

                                    // Logical AND
                                        }
                                    }
}
fn op_and(vm: VM) -> void {
                                        let b: int = vm_pop(vm)
                                        let a: int = vm_pop(vm)
                                        if (a != 0 && b != 0) {
                                            vm_push(vm, 1)
                                            else {
                                                vm_push(vm, 0)

                                        // Logical OR
                                            }
                                        }
}
fn op_or(vm: VM) -> void {
                                            let b: int = vm_pop(vm)
                                            let a: int = vm_pop(vm)
                                            if (a != 0 || b != 0) {
                                                vm_push(vm, 1)
                                                else {
                                                    vm_push(vm, 0)

                                            // Logical NOT
                                                }
                                            }
}
fn op_not(vm: VM) -> void {
                                                let a: int = vm_pop(vm)
                                                if (a == 0) {
                                                    vm_push(vm, 1)
                                                    else {
                                                        vm_push(vm, 0)

                                                // Logical XOR
                                                    }
                                                }
}
fn op_xor(vm: VM) -> void {
                                                    let b: int = vm_pop(vm)
                                                    let a: int = vm_pop(vm)
                                                    if ((a != 0) != (b != 0)) {
                                                        vm_push(vm, 1)
                                                        else {
                                                            vm_push(vm, 0)

                                                    // ============================================================
                                                    // CONTROL FLOW OPERATIONS
                                                    // ============================================================

                                                    // Unconditional Jump
                                                        }
                                                    }
}
fn op_jump(vm: VM, offset: int) -> void {
                                                        vm.ip = vm.ip + offset

                                                    // Jump if true
}
fn op_jump_if_true(vm: VM, offset: int) -> void {
                                                        let cond: int = vm_pop(vm)
                                                        if (cond != 0) {
                                                            vm.ip = vm.ip + offset
                                                            else {
                                                                vm.ip = vm.ip + 1

                                                        // Jump if false
                                                            }
                                                        }
}
fn op_jump_if_false(vm: VM, offset: int) -> void {
                                                            let cond: int = vm_pop(vm)
                                                            if (cond == 0) {
                                                                vm.ip = vm.ip + offset
                                                                else {
                                                                    vm.ip = vm.ip + 1

                                                            // Jump if Zero (alias for JUMP_IF_FALSE)
                                                                }
                                                            }
}
fn op_jz(vm: VM, offset: int) -> void {
                                                                op_jump_if_false(vm, offset)

                                                            // Jump if Not Zero
}
fn op_jnz(vm: VM, offset: int) -> void {
                                                                let cond: int = vm_pop(vm)
                                                                if (cond != 0) {
                                                                    vm.ip = vm.ip + offset
                                                                    else {
                                                                        vm.ip = vm.ip + 1

                                                                // ============================================================
                                                                // FUNCTION OPERATIONS
                                                                // ============================================================

                                                                // Call function
                                                                    }
                                                                }
}
fn op_call(vm: VM, func_name: str) -> void {
                                                                    // Find function by name
                                                                    let func_idx: int = vm_find_function(vm, func_name)
                                                                    if (func_idx < 0) {
                                                                        vm.errors = array_push_str(vm.errors, "Function not found: " + func_name)
                                                                        vm.state = VM_ERROR
                                                                        return

                                                                    let func: BytecodeFunction = vm.functions[func_idx]

                                                                    // Create stack frame
                                                                    let param_count: int = array_length_str(func.parameters)
                                                                    let locals_count: int = array_length_str(func.locals)
                                                                    let total_locals: int = param_count + locals_count
                                                                    let frame: StackFrame = stack_frame_new(vm.ip + 1, func_name, total_locals)

                                                                    // Pop arguments and store in locals
                                                                    let i: int = param_count - 1
                                                                    }
                                                                    while (i >= 0) {
                                                                        let arg: int = vm_pop(vm)
                                                                        frame.locals[i] = arg
                                                                        i = i - 1

                                                                    // Push frame to call stack
                                                                    }
                                                                    vm.call_stack = array_push_frame(vm.call_stack, frame)

                                                                    // Switch to new function
                                                                    vm.current_function_idx = func_idx
                                                                    vm.ip = 0
                                                                    vm.function_calls = vm.function_calls + 1

                                                                // Return from function
}
fn op_ret(vm: VM) -> void {
                                                                    let frame_count: int = array_length_frame(vm.call_stack)

                                                                    if (frame_count == 0) {
                                                                        // No caller, halt execution
                                                                        vm.state = VM_HALTED
                                                                        return

                                                                    // Pop frame from call stack
                                                                    let frame: StackFrame = vm.call_stack[frame_count - 1]
                                                                    }
                                                                    vm.call_stack = array_pop_frame(vm.call_stack)

                                                                    // Return to caller
                                                                    vm.ip = frame.return_ip

                                                                // ============================================================
                                                                // ARRAY OPERATIONS
                                                                // ============================================================

                                                                // Create array from stack elements
}
fn op_array_create(vm: VM, count: int) -> void {
                                                                    // In a full implementation, we would create an actual array
                                                                    // For now, we just pop elements and push a count
                                                                    let i: int = 0
                                                                    while (i < count) {
                                                                        vm_pop(vm)
                                                                        i = i + 1
                                                                    }
                                                                    vm_push(vm, count)

                                                                // Get array element
}
fn op_array_get(vm: VM) -> void {
                                                                    let index: int = vm_pop(vm)
                                                                    let arr: int = vm_pop(vm)
                                                                    // Placeholder - in real impl, would access array
                                                                    vm_push(vm, 0)

                                                                // Set array element
}
fn op_array_set(vm: VM) -> void {
                                                                    let value: int = vm_pop(vm)
                                                                    let index: int = vm_pop(vm)
                                                                    let arr: int = vm_pop(vm)
                                                                    // Placeholder - in real impl, would set array element
                                                                    vm_push(vm, arr)

                                                                // ============================================================
                                                                // PRINT OPERATION
                                                                // ============================================================

                                                                // Print top of stack
}
fn op_print(vm: VM) -> void {
                                                                    let value: int = vm_pop(vm)
                                                                    print_int(value)

                                                                // ============================================================
                                                                // MAIN EXECUTION LOOP
                                                                // ============================================================

                                                                // Execute one instruction
}
fn vm_step(vm: VM) -> void {
                                                                    if (vm.state != VM_RUNNING) {
                                                                        return

                                                                    let instr: Instruction = vm_fetch_instruction(vm)
                                                                    let opcode: int = instr.opcode
                                                                    let operand: int = instr.operand

                                                                    // Stack & Data
                                                                    }
                                                                    if (opcode == OP_PUSH_CONST) {
                                                                        let value: int = vm_read_constant(vm, operand)
                                                                        vm_push(vm, value)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_LOAD) {
                                                                        // Load from variable
                                                                        let value: int = vm.globals[operand]
                                                                        vm_push(vm, value)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_STORE) {
                                                                        let value: int = vm_pop(vm)
                                                                        vm.globals[operand] = value
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_POP) {
                                                                        vm_pop(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_DUP) {
                                                                        let value: int = vm_peek(vm, 0)
                                                                        vm_push(vm, value)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_SWAP) {
                                                                        let a: int = vm_pop(vm)
                                                                        let b: int = vm_pop(vm)
                                                                        vm_push(vm, a)
                                                                        vm_push(vm, b)
                                                                        vm.ip = vm.ip + 1
                                                                    // Arithmetic
                                                                    }
                                                                    else if (opcode == OP_ADD) {
                                                                        op_add(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_SUB) {
                                                                        op_sub(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_MUL) {
                                                                        op_mul(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_DIV) {
                                                                        op_div(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_MOD) {
                                                                        op_mod(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_POW) {
                                                                        op_pow(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_NEG) {
                                                                        op_negate(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_ABS) {
                                                                        op_abs(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    // Comparison
                                                                    }
                                                                    else if (opcode == OP_EQ) {
                                                                        op_eq(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_NE) {
                                                                        op_ne(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_LT) {
                                                                        op_lt(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_GT) {
                                                                        op_gt(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_LE) {
                                                                        op_le(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_GE) {
                                                                        op_ge(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    // Logical
                                                                    }
                                                                    else if (opcode == OP_AND) {
                                                                        op_and(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_OR) {
                                                                        op_or(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_NOT) {
                                                                        op_not(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_XOR) {
                                                                        op_xor(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    // Control Flow
                                                                    }
                                                                    else if (opcode == OP_JUMP) {
                                                                        op_jump(vm, operand)
                                                                    }
                                                                    else if (opcode == OP_JUMP_IF_TRUE) {
                                                                        op_jump_if_true(vm, operand)
                                                                    }
                                                                    else if (opcode == OP_JUMP_IF_FALSE) {
                                                                        op_jump_if_false(vm, operand)
                                                                    }
                                                                    else if (opcode == OP_JZ) {
                                                                        op_jz(vm, operand)
                                                                    }
                                                                    else if (opcode == OP_JNZ) {
                                                                        op_jnz(vm, operand)
                                                                    // Functions
                                                                    }
                                                                    else if (opcode == OP_CALL) {
                                                                        // Get function name from constants
                                                                        let func_name: str = "placeholder"
                                                                        op_call(vm, func_name)
                                                                    }
                                                                    else if (opcode == OP_RET) {
                                                                        op_ret(vm)
                                                                    // Arrays
                                                                    }
                                                                    else if (opcode == OP_ARRAY_CREATE) {
                                                                        op_array_create(vm, operand)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_ARRAY_GET) {
                                                                        op_array_get(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_ARRAY_SET) {
                                                                        op_array_set(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    // Print
                                                                    }
                                                                    else if (opcode == OP_PRINT) {
                                                                        op_print(vm)
                                                                        vm.ip = vm.ip + 1
                                                                    // Special
                                                                    }
                                                                    else if (opcode == OP_NOP) {
                                                                        vm.ip = vm.ip + 1
                                                                    }
                                                                    else if (opcode == OP_HALT) {
                                                                        vm.state = VM_HALTED
                                                                    }
                                                                    else {
                                                                        // Unknown opcode
                                                                        vm.errors = array_push_str(vm.errors, "Unknown opcode")
                                                                        vm.state = VM_ERROR

                                                                    }
                                                                    vm.instruction_count = vm.instruction_count + 1

                                                                // Run VM until halt or error
}
pub fn vm_run(vm: VM) -> int {
                                                                    while (vm.state == VM_RUNNING) {
                                                                        vm_step(vm)

                                                                    }
                                                                    if (vm.state == VM_ERROR) {
                                                                        return INTERPRET_RUNTIME_ERROR
                                                                    }
                                                                    return INTERPRET_OK

                                                                // Run with entry point function
}
fn vm_run_entry(vm: VM, entry_point: str) -> int {
                                                                    // Find and set entry function
                                                                    let func_idx: int = vm_find_function(vm, entry_point)
                                                                    if (func_idx < 0) {
                                                                        // Try first function if main not found
                                                                        let func_count: int = array_length_bcfunc(vm.functions)
                                                                        if (func_count > 0) {
                                                                            func_idx = 0
                                                                            else {
                                                                                vm.errors = array_push_str(vm.errors, "No entry point found")
                                                                                return INTERPRET_COMPILE_ERROR

                                                                            }
                                                                        }
                                                                        vm.current_function_idx = func_idx
                                                                        vm.ip = 0
                                                                        vm.state = VM_RUNNING

                                                                        return vm_run(vm)

                                                                    // ============================================================
                                                                    // HIGH-LEVEL API
                                                                    // ============================================================

                                                                    // Interpret bytecode from a single function
                                                                    }
}
pub fn interpret_function(func: BytecodeFunction) -> int {
                                                                        let vm: VM = vm_new()
                                                                        vm_add_function(vm, func)
                                                                        return vm_run_entry(vm, func.name)

                                                                    // Create a simple test function
}
pub fn create_test_function() -> BytecodeFunction {
                                                                        let func: BytecodeFunction = bytecode_function_new("main")

                                                                        // Add constants
                                                                        func.constants = array_push_int(func.constants, 10)
                                                                        func.constants = array_push_int(func.constants, 20)
                                                                        func.constants = array_push_int(func.constants, 30)

                                                                        // Add instructions: push 10, push 20, add, print, halt
                                                                        func.instructions = array_push_instr(func.instructions, instruction_new(OP_PUSH_CONST, 0))
                                                                        func.instructions = array_push_instr(func.instructions, instruction_new(OP_PUSH_CONST, 1))
                                                                        func.instructions = array_push_instr(func.instructions, instruction_new(OP_ADD, 0))
                                                                        func.instructions = array_push_instr(func.instructions, instruction_new(OP_PRINT, 0))
                                                                        func.instructions = array_push_instr(func.instructions, instruction_new(OP_HALT, 0))

                                                                        return func

                                                                    // Test the VM
}

fn main() -> int {
    print_str("VM loaded")
    print_nl()
    return 0
}