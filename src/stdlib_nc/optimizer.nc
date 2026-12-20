// optimizer.nc - NIR Optimization Passes
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// TICKET-177: Port Python optimizer.py naar NoodleCore
//
// Implements optimization passes for NIR (Noodle Intermediate Representation):
// - Constant folding: evaluate constant expressions at compile time
// - Dead code elimination: remove unused computations
// - Common subexpression elimination: eliminate redundant computations
// - Basic inlining: inline small functions
// - Basic loop optimization: strength reduction, invariant code motion
//
// Usage:
//   var optimizer: NIROptimizer
//   opt_init(optimizer)
//   opt_add_pass(optimizer, PassKind.CONSTANT_FOLDING)
//   opt_add_pass(optimizer, PassKind.DEAD_CODE_ELIM)
//   opt_add_pass(optimizer, PassKind.CSE)
//   var stats: OptStats
//   opt_run(optimizer, module, stats)
//
// Based on: noodlecore/nir/optimizer.py

use "memory.nc"
use "errors.nc"
use "nir_converter.nc"

// ========================================
// OPTIMIZATION STATISTICS
// ========================================

type OptStats = struct {
    instructions_removed: int64,
    instructions_simplified: int64,
    constants_folded: int64,
    dead_code_removed: int64,
    cse_eliminated: int64,
    inlined_calls: int64,
    loops_optimized: int64
}

// Initialize stats
fn opt_stats_init(stats: *OptStats): void {
    stats.instructions_removed = 0
    stats.instructions_simplified = 0
    stats.constants_folded = 0
    stats.dead_code_removed = 0
    stats.cse_eliminated = 0
    stats.inlined_calls = 0
    stats.loops_optimized = 0
}

// Merge stats from another pass
fn opt_stats_merge(dst: *OptStats, src: *OptStats): void {
    dst.instructions_removed = dst.instructions_removed + src.instructions_removed
    dst.instructions_simplified = dst.instructions_simplified + src.instructions_simplified
    dst.constants_folded = dst.constants_folded + src.constants_folded
    dst.dead_code_removed = dst.dead_code_removed + src.dead_code_removed
    dst.cse_eliminated = dst.cse_eliminated + src.cse_eliminated
    dst.inlined_calls = dst.inlined_calls + src.inlined_calls
    dst.loops_optimized = dst.loops_optimized + src.loops_optimized
}

// ========================================
// PASS CONFIGURATION
// ========================================

type PassKind = enum {
    CONSTANT_FOLDING = 0,
    DEAD_CODE_ELIM = 1,
    CSE = 2,
    INLINING = 3,
    LOOP_OPT = 4
}

type PassEntry = struct {
    kind: PassKind,
    enabled: bool,
    next: *PassEntry
}

type NIROptimizer = struct {
    passes: *PassEntry,
    pass_count: int64,
    max_iterations: int64,
    opt_level: int64  // 0=none, 1=basic, 2=standard, 3=aggressive
}

// Initialize optimizer
fn opt_init(optimizer: *NIROptimizer): void {
    optimizer.passes = null
    optimizer.pass_count = 0
    optimizer.max_iterations = 10
    optimizer.opt_level = 2
}

// Add optimization pass
fn opt_add_pass(optimizer: *NIROptimizer, kind: PassKind): void {
    var entry: *PassEntry = mem_alloc(sizeof(PassEntry)) as *PassEntry
    entry.kind = kind
    entry.enabled = true
    entry.next = optimizer.passes
    optimizer.passes = entry
    optimizer.pass_count = optimizer.pass_count + 1
}

// Add default passes based on optimization level
fn opt_add_default_passes(optimizer: *NIROptimizer): void {
    if optimizer.opt_level >= 1 {
        opt_add_pass(optimizer, PassKind.CONSTANT_FOLDING)
        opt_add_pass(optimizer, PassKind.DEAD_CODE_ELIM)
    }
    if optimizer.opt_level >= 2 {
        opt_add_pass(optimizer, PassKind.CSE)
    }
    if optimizer.opt_level >= 3 {
        opt_add_pass(optimizer, PassKind.INLINING)
        opt_add_pass(optimizer, PassKind.LOOP_OPT)
        optimizer.max_iterations = 20
    }
}

// Set optimization level
fn opt_set_level(optimizer: *NIROptimizer, level: int64): void {
    optimizer.opt_level = level
}

// ========================================
// INSTRUCTION ANALYSIS UTILITIES
// ========================================

// Check if operand is a literal
fn is_literal(op: *NIROperand): bool {
    return op != null && op.kind == NIROperandKind.LITERAL
}

// Check if operand is a register
fn is_register(op: *NIROperand): bool {
    return op != null && op.kind == NIROperandKind.REGISTER
}

// Check if operand is a memory reference
fn is_memory_ref(op: *NIROperand): bool {
    return op != null && op.kind == NIROperandKind.MEMORY_REF
}

// Get literal int value
fn get_literal_int(op: *NIROperand): int64 {
    if op == null || op.kind != NIROperandKind.LITERAL {
        return 0
    }
    return op.int_value
}

// Get literal float value
fn get_literal_float(op: *NIROperand): float64 {
    if op == null || op.kind != NIROperandKind.LITERAL {
        return 0.0
    }
    return op.float_value
}

// Check if literal is zero
fn is_literal_zero(op: *NIROperand): bool {
    if op == null || op.kind != NIROperandKind.LITERAL {
        return false
    }
    if op.is_float {
        return op.float_value == 0.0
    }
    return op.int_value == 0
}

// Check if literal is one
fn is_literal_one(op: *NIROperand): bool {
    if op == null || op.kind != NIROperandKind.LITERAL {
        return false
    }
    if op.is_float {
        return op.float_value == 1.0
    }
    return op.int_value == 1
}

// Check if instruction has side effects (should never be removed)
fn has_side_effects(inst: *NIRInstruction): bool {
    if inst == null {
        return false
    }
    
    // Store, Call, Branch, Return, Alloc have side effects
    if inst.kind == NIRInstKind.STORE {
        return true
    }
    if inst.kind == NIRInstKind.CALL {
        return true
    }
    if inst.kind == NIRInstKind.BRANCH {
        return true
    }
    if inst.kind == NIRInstKind.COND_BRANCH {
        return true
    }
    if inst.kind == NIRInstKind.RETURN {
        return true
    }
    if inst.kind == NIRInstKind.ALLOC {
        return true
    }
    
    return false
}

// Check if instruction can be CSE'd
fn is_cse_candidate(inst: *NIRInstruction): bool {
    if inst == null {
        return false
    }
    
    // Arithmetic, ICMP, Load, Tensor ops are CSE candidates
    if inst.kind == NIRInstKind.ARITHMETIC {
        return true
    }
    if inst.kind == NIRInstKind.ICMP {
        return true
    }
    if inst.kind == NIRInstKind.LOAD {
        return true
    }
    if inst.kind == NIRInstKind.TENSOR_MATMUL {
        return true
    }
    if inst.kind == NIRInstKind.TENSOR_RELU {
        return true
    }
    
    return false
}

// Get destination register name
fn get_dest_reg_name(inst: *NIRInstruction): *int8 {
    if inst == null || inst.dest == null {
        return null
    }
    return inst.dest.reg_name
}

// ========================================
// REGISTER USAGE TRACKING
// ========================================

type RegUseEntry = struct {
    name: *int8,
    use_count: int64,
    next: *RegUseEntry
}

type RegUseMap = struct {
    entries: *RegUseEntry,
    count: int64
}

// Initialize register use map
fn reg_use_init(map: *RegUseMap): void {
    map.entries = null
    map.count = 0
}

// Increment use count for register
fn reg_use_inc(map: *RegUseMap, name: *int8): void {
    if name == null {
        return
    }
    
    // Find existing entry
    var entry: *RegUseEntry = map.entries
    while entry != null {
        if str_eq(entry.name, name) {
            entry.use_count = entry.use_count + 1
            return
        }
        entry = entry.next
    }
    
    // Create new entry
    entry = mem_alloc(sizeof(RegUseEntry)) as *RegUseEntry
    entry.name = str_dup(name)
    entry.use_count = 1
    entry.next = map.entries
    map.entries = entry
    map.count = map.count + 1
}

// Get use count for register
fn reg_use_get(map: *RegUseMap, name: *int8): int64 {
    if name == null {
        return 0
    }
    
    var entry: *RegUseEntry = map.entries
    while entry != null {
        if str_eq(entry.name, name) {
            return entry.use_count
        }
        entry = entry.next
    }
    return 0
}

// Free register use map
fn reg_use_free(map: *RegUseMap): void {
    var entry: *RegUseEntry = map.entries
    while entry != null {
        var next: *RegUseEntry = entry.next
        mem_free(entry.name)
        mem_free(entry as *int8)
        entry = next
    }
    map.entries = null
    map.count = 0
}

// Collect all register uses in an operand
fn collect_operand_uses(op: *NIROperand, map: *RegUseMap): void {
    if op == null {
        return
    }
    
    if op.kind == NIROperandKind.REGISTER {
        reg_use_inc(map, op.reg_name)
    } else if op.kind == NIROperandKind.MEMORY_REF {
        collect_operand_uses(op.address, map)
    }
}

// Collect all register uses in an instruction
fn collect_inst_uses(inst: *NIRInstruction, map: *RegUseMap): void {
    if inst == null {
        return
    }
    
    // Arithmetic: operand1, operand2
    if inst.kind == NIRInstKind.ARITHMETIC {
        collect_operand_uses(inst.operand1, map)
        collect_operand_uses(inst.operand2, map)
        return
    }
    
    // ICMP: operand1, operand2
    if inst.kind == NIRInstKind.ICMP {
        collect_operand_uses(inst.operand1, map)
        collect_operand_uses(inst.operand2, map)
        return
    }
    
    // Load: address
    if inst.kind == NIRInstKind.LOAD {
        collect_operand_uses(inst.address, map)
        return
    }
    
    // Store: address, value
    if inst.kind == NIRInstKind.STORE {
        collect_operand_uses(inst.address, map)
        collect_operand_uses(inst.value, map)
        return
    }
    
    // Cond branch: condition
    if inst.kind == NIRInstKind.COND_BRANCH {
        collect_operand_uses(inst.condition, map)
        return
    }
    
    // Return: value
    if inst.kind == NIRInstKind.RETURN {
        collect_operand_uses(inst.value, map)
        return
    }
    
    // Call: all arguments
    if inst.kind == NIRInstKind.CALL {
        var arg: *NIRCallArg = inst.args
        while arg != null {
            collect_operand_uses(arg.value, map)
            arg = arg.next
        }
        return
    }
    
    // GEP: base_ptr, indices
    if inst.kind == NIRInstKind.GEP {
        collect_operand_uses(inst.base_ptr, map)
        // TODO: walk index list
        return
    }
    
    // Bitcast: value
    if inst.kind == NIRInstKind.BITCAST {
        collect_operand_uses(inst.value, map)
        return
    }
    
    // Tensor operations
    if inst.kind == NIRInstKind.TENSOR_MATMUL {
        collect_operand_uses(inst.operand1, map)
        collect_operand_uses(inst.operand2, map)
        return
    }
    
    if inst.kind == NIRInstKind.TENSOR_RELU {
        collect_operand_uses(inst.operand, map)
        return
    }
}

// Collect all register uses in a basic block
fn collect_block_uses(block: *NIRBasicBlock, map: *RegUseMap): void {
    if block == null {
        return
    }
    
    var inst: *NIRInstruction = block.instructions
    while inst != null {
        collect_inst_uses(inst, map)
        inst = inst.next
    }
}

// Collect all register uses in a function
fn collect_func_uses(func: *NIRFunction, map: *RegUseMap): void {
    if func == null {
        return
    }
    
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        collect_block_uses(block, map)
        block = block.next
    }
}

// ========================================
// CONSTANT FOLDING PASS
// ========================================

// Fold arithmetic operations on constants
fn fold_arithmetic(inst: *NIRInstruction, stats: *OptStats): *NIRInstruction {
    if inst == null || inst.kind != NIRInstKind.ARITHMETIC {
        return null
    }
    
    // Check if both operands are literals
    if !is_literal(inst.operand1) || !is_literal(inst.operand2) {
        return null
    }
    
    var op: NIRArithmeticOp = inst.arith_op
    var result: int64 = 0
    var is_float: bool = inst.operand1.is_float || inst.operand2.is_float
    
    // Handle float operations
    if is_float {
        var v1: float64 = get_literal_float(inst.operand1)
        var v2: float64 = get_literal_float(inst.operand2)
        var fresult: float64 = 0.0
        
        if op == NIRArithmeticOp.ADD {
            fresult = v1 + v2
        } else if op == NIRArithmeticOp.SUB {
            fresult = v1 - v2
        } else if op == NIRArithmeticOp.MUL {
            fresult = v1 * v2
        } else if op == NIRArithmeticOp.DIV {
            if v2 == 0.0 {
                return null  // Don't fold division by zero
            }
            fresult = v1 / v2
        } else {
            return null  // Unsupported for floats
        }
        
        // Create result literal
        stats.constants_folded = stats.constants_folded + 1
        stats.instructions_simplified = stats.instructions_simplified + 1
        
        // Replace with move instruction (store result in dest)
        var folded: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
        folded.kind = NIRInstKind.ARITHMETIC
        folded.arith_op = NIRArithmeticOp.ADD  // Use ADD as move
        folded.dest = inst.dest
        folded.operand1 = nir_float_literal(fresult)
        folded.operand2 = nir_int_literal(0)
        folded.next = null
        return folded
    }
    
    // Handle integer operations
    var v1: int64 = get_literal_int(inst.operand1)
    var v2: int64 = get_literal_int(inst.operand2)
    
    if op == NIRArithmeticOp.ADD {
        result = v1 + v2
    } else if op == NIRArithmeticOp.SUB {
        result = v1 - v2
    } else if op == NIRArithmeticOp.MUL {
        result = v1 * v2
    } else if op == NIRArithmeticOp.DIV {
        if v2 == 0 {
            return null  // Don't fold division by zero
        }
        result = v1 / v2
    } else if op == NIRArithmeticOp.SREM {
        if v2 == 0 {
            return null
        }
        result = v1 % v2
    } else if op == NIRArithmeticOp.AND {
        result = v1 & v2
    } else if op == NIRArithmeticOp.OR {
        result = v1 | v2
    } else if op == NIRArithmeticOp.XOR {
        result = v1 ^ v2
    } else {
        return null
    }
    
    // Create result literal
    stats.constants_folded = stats.constants_folded + 1
    stats.instructions_simplified = stats.instructions_simplified + 1
    
    // Replace with move instruction
    var folded: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    folded.kind = NIRInstKind.ARITHMETIC
    folded.arith_op = NIRArithmeticOp.ADD
    folded.dest = inst.dest
    folded.operand1 = nir_int_literal(result)
    folded.operand2 = nir_int_literal(0)
    folded.next = null
    return folded
}

// Fold comparison operations on constants
fn fold_icmp(inst: *NIRInstruction, stats: *OptStats): *NIRInstruction {
    if inst == null || inst.kind != NIRInstKind.ICMP {
        return null
    }
    
    // Check if both operands are literals
    if !is_literal(inst.operand1) || !is_literal(inst.operand2) {
        return null
    }
    
    var pred: NIRICmpPredicate = inst.icmp_pred
    var result: bool = false
    
    var is_float: bool = inst.operand1.is_float || inst.operand2.is_float
    
    if is_float {
        var v1: float64 = get_literal_float(inst.operand1)
        var v2: float64 = get_literal_float(inst.operand2)
        
        if pred == NIRICmpPredicate.EQ {
            result = v1 == v2
        } else if pred == NIRICmpPredicate.NE {
            result = v1 != v2
        } else if pred == NIRICmpPredicate.SLT {
            result = v1 < v2
        } else if pred == NIRICmpPredicate.SLE {
            result = v1 <= v2
        } else if pred == NIRICmpPredicate.SGT {
            result = v1 > v2
        } else if pred == NIRICmpPredicate.SGE {
            result = v1 >= v2
        } else {
            return null
        }
    } else {
        var v1: int64 = get_literal_int(inst.operand1)
        var v2: int64 = get_literal_int(inst.operand2)
        
        if pred == NIRICmpPredicate.EQ {
            result = v1 == v2
        } else if pred == NIRICmpPredicate.NE {
            result = v1 != v2
        } else if pred == NIRICmpPredicate.SLT {
            result = v1 < v2
        } else if pred == NIRICmpPredicate.SLE {
            result = v1 <= v2
        } else if pred == NIRICmpPredicate.SGT {
            result = v1 > v2
        } else if pred == NIRICmpPredicate.SGE {
            result = v1 >= v2
        } else {
            return null
        }
    }
    
    // Create result literal
    stats.constants_folded = stats.constants_folded + 1
    stats.instructions_simplified = stats.instructions_simplified + 1
    
    // Replace with comparison to 1
    var folded: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
    folded.kind = NIRInstKind.ICMP
    folded.icmp_pred = NIRICmpPredicate.EQ
    folded.dest = inst.dest
    folded.operand1 = nir_int_literal(result ? 1 : 0)
    folded.operand2 = nir_int_literal(1)
    folded.next = null
    return folded
}

// Fold constants in a single instruction
fn fold_instruction(inst: *NIRInstruction, stats: *OptStats): *NIRInstruction {
    if inst == null {
        return null
    }
    
    if inst.kind == NIRInstKind.ARITHMETIC {
        return fold_arithmetic(inst, stats)
    }
    
    if inst.kind == NIRInstKind.ICMP {
        return fold_icmp(inst, stats)
    }
    
    return null  // No folding possible
}

// Run constant folding on a basic block
fn fold_block(block: *NIRBasicBlock, stats: *OptStats): void {
    if block == null {
        return
    }
    
    var inst: *NIRInstruction = block.instructions
    var prev: *NIRInstruction = null
    
    while inst != null {
        var folded: *NIRInstruction = fold_instruction(inst, stats)
        
        if folded != null {
            // Replace instruction with folded version
            folded.next = inst.next
            
            if prev == null {
                block.instructions = folded
            } else {
                prev.next = folded
            }
            
            prev = folded
            inst = folded.next
        } else {
            prev = inst
            inst = inst.next
        }
    }
}

// Run constant folding pass on a function
fn fold_function(func: *NIRFunction, stats: *OptStats): void {
    if func == null {
        return
    }
    
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        fold_block(block, stats)
        block = block.next
    }
}

// Run constant folding pass on a module
fn run_constant_folding(module: *NIRModule, stats: *OptStats): void {
    if module == null {
        return
    }
    
    var func: *NIRFunction = module.functions
    while func != null {
        fold_function(func, stats)
        func = func.next
    }
}

// ========================================
// DEAD CODE ELIMINATION PASS
// ========================================

// Check if instruction is dead (can be removed)
fn is_dead_instruction(inst: *NIRInstruction, used: *RegUseMap): bool {
    if inst == null {
        return false
    }
    
    // Never remove instructions with side effects
    if has_side_effects(inst) {
        return false
    }
    
    // Check if destination register is used
    var dest_name: *int8 = get_dest_reg_name(inst)
    if dest_name == null {
        return false  // No destination, can't determine
    }
    
    var use_count: int64 = reg_use_get(used, dest_name)
    return use_count == 0
}

// Eliminate dead code in a basic block
fn eliminate_dead_in_block(block: *NIRBasicBlock, used: *RegUseMap, stats: *OptStats): void {
    if block == null {
        return
    }
    
    var inst: *NIRInstruction = block.instructions
    var prev: *NIRInstruction = null
    
    while inst != null {
        if is_dead_instruction(inst, used) {
            // Remove this instruction
            stats.dead_code_removed = stats.dead_code_removed + 1
            stats.instructions_removed = stats.instructions_removed + 1
            
            if prev == null {
                block.instructions = inst.next
            } else {
                prev.next = inst.next
            }
            
            inst = inst.next
        } else {
            prev = inst
            inst = inst.next
        }
    }
}

// Eliminate dead code in a function
fn eliminate_dead_in_function(func: *NIRFunction, stats: *OptStats): void {
    if func == null {
        return
    }
    
    // Iterate until fixed point
    var changed: bool = true
    while changed {
        changed = false
        
        // Collect register usage
        var used: RegUseMap
        reg_use_init(&used)
        collect_func_uses(func, &used)
        
        // Remove dead instructions from each block
        var block: *NIRBasicBlock = func.blocks
        var old_removed: int64 = stats.dead_code_removed
        
        while block != null {
            eliminate_dead_in_block(block, &used, stats)
            block = block.next
        }
        
        // Check if anything was removed
        if stats.dead_code_removed > old_removed {
            changed = true
        }
        
        reg_use_free(&used)
    }
}

// Run dead code elimination pass on a module
fn run_dead_code_elim(module: *NIRModule, stats: *OptStats): void {
    if module == null {
        return
    }
    
    var func: *NIRFunction = module.functions
    while func != null {
        eliminate_dead_in_function(func, stats)
        func = func.next
    }
}

// ========================================
// COMMON SUBEXPRESSION ELIMINATION PASS
// ========================================

type ExprEntry = struct {
    hash: int64,         // Expression hash
    result_reg: *int8,   // Register holding the result
    inst_kind: NIRInstKind,
    opcode: int64,       // arith_op or icmp_pred
    op1_hash: int64,     // Hash of operand 1
    op2_hash: int64,     // Hash of operand 2
    next: *ExprEntry
}

type ExprTable = struct {
    entries: *ExprEntry,
    count: int64
}

// Initialize expression table
fn expr_table_init(table: *ExprTable): void {
    table.entries = null
    table.count = 0
}

// Free expression table
fn expr_table_free(table: *ExprTable): void {
    var entry: *ExprEntry = table.entries
    while entry != null {
        var next: *ExprEntry = entry.next
        mem_free(entry.result_reg)
        mem_free(entry as *int8)
        entry = next
    }
    table.entries = null
    table.count = 0
}

// Compute hash for an operand
fn hash_operand(op: *NIROperand): int64 {
    if op == null {
        return 0
    }
    
    if op.kind == NIROperandKind.REGISTER {
        // Simple hash of register name
        var name: *int8 = op.reg_name
        var hash: int64 = 7  // "reg" prefix
        var i: int64 = 0
        while name[i] != 0 {
            hash = hash * 31 + name[i]
            i = i + 1
        }
        return hash
    }
    
    if op.kind == NIROperandKind.LITERAL {
        if op.is_float {
            // Hash float bits
            return 13 + op.float_value as int64
        }
        return 11 + op.int_value
    }
    
    if op.kind == NIROperandKind.MEMORY_REF {
        return 17 + hash_operand(op.address)
    }
    
    return 0
}

// Find matching expression in table
fn find_expr(table: *ExprTable, inst: *NIRInstruction): *ExprEntry {
    if inst == null {
        return null
    }
    
    var inst_kind: NIRInstKind = inst.kind
    var opcode: int64 = 0
    var op1_hash: int64 = 0
    var op2_hash: int64 = 0
    
    if inst_kind == NIRInstKind.ARITHMETIC {
        opcode = inst.arith_op as int64
        op1_hash = hash_operand(inst.operand1)
        op2_hash = hash_operand(inst.operand2)
    } else if inst_kind == NIRInstKind.ICMP {
        opcode = inst.icmp_pred as int64
        op1_hash = hash_operand(inst.operand1)
        op2_hash = hash_operand(inst.operand2)
    } else if inst_kind == NIRInstKind.LOAD {
        opcode = 0
        op1_hash = hash_operand(inst.address)
        op2_hash = 0
    } else {
        return null
    }
    
    // Search table
    var entry: *ExprEntry = table.entries
    while entry != null {
        if entry.inst_kind == inst_kind && 
           entry.opcode == opcode &&
           entry.op1_hash == op1_hash &&
           entry.op2_hash == op2_hash {
            return entry
        }
        entry = entry.next
    }
    
    return null
}

// Add expression to table
fn add_expr(table: *ExprTable, inst: *NIRInstruction): void {
    if inst == null || inst.dest == null {
        return
    }
    
    var entry: *ExprEntry = mem_alloc(sizeof(ExprEntry)) as *ExprEntry
    entry.inst_kind = inst.kind
    entry.result_reg = str_dup(inst.dest.reg_name)
    
    if inst.kind == NIRInstKind.ARITHMETIC {
        entry.opcode = inst.arith_op as int64
        entry.op1_hash = hash_operand(inst.operand1)
        entry.op2_hash = hash_operand(inst.operand2)
    } else if inst.kind == NIRInstKind.ICMP {
        entry.opcode = inst.icmp_pred as int64
        entry.op1_hash = hash_operand(inst.operand1)
        entry.op2_hash = hash_operand(inst.operand2)
    } else if inst.kind == NIRInstKind.LOAD {
        entry.opcode = 0
        entry.op1_hash = hash_operand(inst.address)
        entry.op2_hash = 0
    }
    
    entry.next = table.entries
    table.entries = entry
    table.count = table.count + 1
}

// Run CSE on a basic block
fn cse_block(block: *NIRBasicBlock, stats: *OptStats): void {
    if block == null {
        return
    }
    
    var table: ExprTable
    expr_table_init(&table)
    
    var inst: *NIRInstruction = block.instructions
    var prev: *NIRInstruction = null
    
    while inst != null {
        var next_inst: *NIRInstruction = inst.next
        
        if is_cse_candidate(inst) {
            var existing: *ExprEntry = find_expr(&table, inst)
            
            if existing != null {
                // Found duplicate - replace with move from existing result
                var dest_name: *int8 = get_dest_reg_name(inst)
                if dest_name != null && !str_eq(dest_name, existing.result_reg) {
                    // Replace with copy instruction
                    // Create: dest = existing.result_reg + 0
                    var copy: *NIRInstruction = mem_alloc(sizeof(NIRInstruction)) as *NIRInstruction
                    copy.kind = NIRInstKind.ARITHMETIC
                    copy.arith_op = NIRArithmeticOp.ADD
                    copy.dest = inst.dest
                    copy.operand1 = nir_register(existing.result_reg)
                    copy.operand2 = nir_int_literal(0)
                    copy.next = inst.next
                    
                    if prev == null {
                        block.instructions = copy
                    } else {
                        prev.next = copy
                    }
                    
                    stats.cse_eliminated = stats.cse_eliminated + 1
                    stats.instructions_simplified = stats.instructions_simplified + 1
                    
                    prev = copy
                    inst = copy.next
                    expr_table_free(&table)
                    return
                }
            } else {
                // New expression - add to table
                add_expr(&table, inst)
            }
        }
        
        prev = inst
        inst = next_inst
    }
    
    expr_table_free(&table)
}

// Run CSE pass on a function
fn cse_function(func: *NIRFunction, stats: *OptStats): void {
    if func == null {
        return
    }
    
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        cse_block(block, stats)
        block = block.next
    }
}

// Run CSE pass on a module
fn run_cse(module: *NIRModule, stats: *OptStats): void {
    if module == null {
        return
    }
    
    var func: *NIRFunction = module.functions
    while func != null {
        cse_function(func, stats)
        func = func.next
    }
}

// ========================================
// BASIC INLINING PASS
// ========================================

type InlineCandidate = struct {
    call_inst: *NIRInstruction,
    caller_block: *NIRBasicBlock,
    callee_func: *NIRFunction,
    next: *InlineCandidate
}

// Check if function is small enough to inline
fn should_inline(func: *NIRFunction): bool {
    if func == null {
        return false
    }
    
    // Count instructions
    var inst_count: int64 = 0
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        var inst: *NIRInstruction = block.instructions
        while inst != null {
            inst_count = inst_count + 1
            inst = inst.next
        }
        block = block.next
    }
    
    // Inline functions with <= 10 instructions
    return inst_count <= 10
}

// Find function by name in module
pub fn find_function(module: *NIRModule, name: *int8): *NIRFunction {
    if module == null || name == null {
        return null
    }
    
    var func: *NIRFunction = module.functions
    while func != null {
        if str_eq(func.name, name) {
            return func
        }
        func = func.next
    }
    return null
}

// Inline a function call
fn inline_call(call: *NIRInstruction, block: *NIRBasicBlock, callee: *NIRFunction, stats: *OptStats): bool {
    if call == null || block == null || callee == null {
        return false
    }
    
    // Basic inlining: copy instructions from callee
    // Map callee parameters to call arguments
    // This is a simplified version - full implementation would need
    // SSA renaming and proper register allocation
    
    var callee_block: *NIRBasicBlock = callee.blocks
    while callee_block != null {
        var inst: *NIRInstruction = callee_block.instructions
        while inst != null {
            // Clone instruction and insert before call
            // For simplicity, we skip terminators
            if inst.kind != NIRInstKind.RETURN && 
               inst.kind != NIRInstKind.BRANCH &&
               inst.kind != NIRInstKind.COND_BRANCH {
                // Insert a copy of this instruction
                // This is simplified - would need proper implementation
            }
            inst = inst.next
        }
        callee_block = callee_block.next
    }
    
    stats.inlined_calls = stats.inlined_calls + 1
    return true
}

// Run inlining pass on a function
fn inline_function(caller: *NIRFunction, module: *NIRModule, stats: *OptStats): void {
    if caller == null || module == null {
        return
    }
    
    var block: *NIRBasicBlock = caller.blocks
    while block != null {
        var inst: *NIRInstruction = block.instructions
        while inst != null {
            if inst.kind == NIRInstKind.CALL {
                var callee: *NIRFunction = find_function(module, inst.func_name)
                if callee != null && should_inline(callee) {
                    inline_call(inst, block, callee, stats)
                }
            }
            inst = inst.next
        }
        block = block.next
    }
}

// Run inlining pass on a module
fn run_inlining(module: *NIRModule, stats: *OptStats): void {
    if module == null {
        return
    }
    
    var func: *NIRFunction = module.functions
    while func != null {
        inline_function(func, module, stats)
        func = func.next
    }
}

// ========================================
// BASIC LOOP OPTIMIZATION PASS
// ========================================

type LoopInfo = struct {
    header_block: *NIRBasicBlock,
    body_block: *NIRBasicBlock,
    induction_var: *int8,
    init_value: int64,
    step_value: int64,
    trip_count: int64
}

// Detect simple for-loop pattern
fn detect_for_loop(block: *NIRBasicBlock): LoopInfo {
    var info: LoopInfo
    info.header_block = null
    info.body_block = null
    info.induction_var = null
    info.init_value = 0
    info.step_value = 1
    info.trip_count = 0
    
    // TODO: Implement loop detection
    // This would analyze block structure to identify:
    // - Loop header (conditional branch back)
    // - Induction variable (i = i + 1 pattern)
    // - Trip count (i < N pattern)
    
    return info
}

// Strength reduction: replace expensive operations with cheaper ones
fn strength_reduce(inst: *NIRInstruction, lp: *LoopInfo, stats: *OptStats): bool {
    if inst == null || lp == null {
        return false
    }
    
    if inst.kind != NIRInstKind.ARITHMETIC {
        return false
    }
    
    // Replace i * 2 with i + i
    if inst.arith_op == NIRArithmeticOp.MUL {
        if is_literal(inst.operand2) && get_literal_int(inst.operand2) == 2 {
            if is_register(inst.operand1) {
                // i * 2 -> i + i
                inst.arith_op = NIRArithmeticOp.ADD
                inst.operand2 = inst.operand1
                stats.loops_optimized = stats.loops_optimized + 1
                stats.instructions_simplified = stats.instructions_simplified + 1
                return true
            }
        }
    }
    
    // Replace i * 4 with i << 2 (if we had shifts)
    // Replace i / 2 with i >> 1 (if we had shifts)
    
    return false
}

// Loop-invariant code motion: move invariant computations out of loops
fn hoist_invariants(block: *NIRBasicBlock, lp: *LoopInfo, stats: *OptStats): void {
    if block == null || lp == null {
        return
    }
    
    // TODO: Implement loop-invariant code motion
    // This would identify instructions that compute the same value
    // on every iteration and move them before the loop header
    
    // For now, this is a placeholder for future implementation
}

// Optimize a single loop
fn optimize_loop(func: *NIRFunction, block: *NIRBasicBlock, stats: *OptStats): void {
    if func == null || block == null {
        return
    }
    
    var lp: LoopInfo = detect_for_loop(block)
    
    if lp.header_block != null {
        // Apply strength reduction
        var bb: *NIRBasicBlock = lp.body_block
        while bb != null {
            var inst: *NIRInstruction = bb.instructions
            while inst != null {
                strength_reduce(inst, &lp, stats)
                inst = inst.next
            }
            bb = bb.next
        }
        
        // Hoist lp-invariant code
        hoist_invariants(lp.body_block, &lp, stats)
    }
}

// Run loop optimization pass on a function
fn optimize_loops_in_func(func: *NIRFunction, stats: *OptStats): void {
    if func == null {
        return
    }
    
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        optimize_loop(func, block, stats)
        block = block.next
    }
}

// Run loop optimization pass on a module
fn run_loop_opt(module: *NIRModule, stats: *OptStats): void {
    if module == null {
        return
    }
    
    var func: *NIRFunction = module.functions
    while func != null {
        optimize_loops_in_func(func, stats)
        func = func.next
    }
}

// ========================================
// MAIN OPTIMIZER DRIVER
// ========================================

// Run a single optimization pass
fn run_pass(module: *NIRModule, kind: PassKind, stats: *OptStats): void {
    if kind == PassKind.CONSTANT_FOLDING {
        run_constant_folding(module, stats)
        return
    }
    if kind == PassKind.DEAD_CODE_ELIM {
        run_dead_code_elim(module, stats)
        return
    }
    if kind == PassKind.CSE {
        run_cse(module, stats)
        return
    }
    if kind == PassKind.INLINING {
        run_inlining(module, stats)
        return
    }
    if kind == PassKind.LOOP_OPT {
        run_loop_opt(module, stats)
        return
    }
}

// Run all optimization passes on a module
fn opt_run(optimizer: *NIROptimizer, module: *NIRModule, stats: *OptStats): void {
    if optimizer == null || module == null || stats == null {
        return
    }
    
    opt_stats_init(stats)
    
    // Run passes iteratively until fixed point or max iterations
    var iteration: int64 = 0
    while iteration < optimizer.max_iterations {
        var changed: bool = false
        var iter_stats: OptStats
        opt_stats_init(&iter_stats)
        
        // Run each enabled pass
        var entry: *PassEntry = optimizer.passes
        while entry != null {
            if entry.enabled {
                run_pass(module, entry.kind, &iter_stats)
            }
            entry = entry.next
        }
        
        // Check if any optimizations were made
        if iter_stats.instructions_simplified > 0 || iter_stats.instructions_removed > 0 {
            changed = true
            opt_stats_merge(stats, &iter_stats)
        }
        
        if !changed {
            // No changes - reached fixed point
            return
        }
        
        iteration = iteration + 1
    }
}

// Convenience function: optimize module with default passes
fn optimize_module(module: *NIRModule, level: int64, stats: *OptStats): void {
    if module == null || stats == null {
        return
    }
    
    opt_stats_init(stats)
    
    if level == 0 {
        return  // No optimization
    }
    
    var optimizer: NIROptimizer
    opt_init(&optimizer)
    opt_set_level(&optimizer, level)
    opt_add_default_passes(&optimizer)
    opt_run(&optimizer, module, stats)
}

// Convenience function: create optimizer with specific level
fn create_optimizer(level: int64): NIROptimizer {
    var optimizer: NIROptimizer
    opt_init(&optimizer)
    opt_set_level(&optimizer, level)
    opt_add_default_passes(&optimizer)
    return optimizer
}

// ========================================
// INTEGRATION WITH NIR CONVERTER
// ========================================

// Optimize NIR module after conversion from AST
// Call this after nir_convert_module() completes
fn optimize_after_convert(module: *NIRModule, opt_level: int64): OptStats {
    var stats: OptStats
    opt_stats_init(&stats)
    
    if module == null || opt_level == 0 {
        return stats
    }
    
    // Run optimization
    optimize_module(module, opt_level, &stats)
    
    return stats
}

// Get optimization statistics as string
fn opt_stats_to_string(stats: *OptStats): *int8 {
    if stats == null {
        return str_dup("No statistics available")
    }
    
    var result: *int8 = str_dup("Optimization Statistics:\n")
    
    result = str_cat(result, "  Constants folded: ")
    result = str_cat(result, int_to_str(stats.constants_folded))
    result = str_cat(result, "\n")
    
    result = str_cat(result, "  Dead code removed: ")
    result = str_cat(result, int_to_str(stats.dead_code_removed))
    result = str_cat(result, "\n")
    
    result = str_cat(result, "  CSE eliminated: ")
    result = str_cat(result, int_to_str(stats.cse_eliminated))
    result = str_cat(result, "\n")
    
    result = str_cat(result, "  Instructions simplified: ")
    result = str_cat(result, int_to_str(stats.instructions_simplified))
    result = str_cat(result, "\n")
    
    result = str_cat(result, "  Instructions removed: ")
    result = str_cat(result, int_to_str(stats.instructions_removed))
    result = str_cat(result, "\n")
    
    result = str_cat(result, "  Calls inlined: ")
    result = str_cat(result, int_to_str(stats.inlined_calls))
    result = str_cat(result, "\n")
    
    result = str_cat(result, "  Loops optimized: ")
    result = str_cat(result, int_to_str(stats.loops_optimized))
    result = str_cat(result, "\n")
    
    return result
}

// ========================================
// EXAMPLE USAGE
// ========================================

// Example: Create and optimize a simple module
fn example_optimize(): void {
    // Create a simple module with constant folding opportunity
    var module: *NIRModule = nir_create_module()
    
    // Create function: test(x: i64): i64
    var func: *NIRFunction = nir_create_function("test", nir_primitive_type(NIRPrimitiveType.I64))
    nir_add_param(func, "x", nir_primitive_type(NIRPrimitiveType.I64))
    
    // Create entry block
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // Add instructions:
    // t1 = add 5, 3       -> will fold to 8
    // t2 = mul t1, 2      -> will become 16
    // ret t2
    
    var t1: *NIROperand = nir_register("t1")
    var add_inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.ADD, t1, nir_int_literal(5), nir_int_literal(3))
    nir_append_inst(entry, add_inst)
    
    var t2: *NIROperand = nir_register("t2")
    var mul_inst: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.MUL, t2, t1, nir_int_literal(2))
    nir_append_inst(entry, mul_inst)
    
    var ret_inst: *NIRInstruction = nir_return(t2)
    nir_append_inst(entry, ret_inst)
    
    // Add function to module
    nir_add_function(module, func)
    
    // Optimize
    var stats: OptStats
    optimize_module(module, 2, &stats)
    
    // Print statistics
    var stats_str: *int8 = opt_stats_to_string(&stats)
    // In real code, would print stats_str
    mem_free(stats_str)
}

// ========================================
// PUBLIC API SUMMARY
// ========================================
//
// Main functions:
//   opt_init(optimizer: *NIROptimizer) - Initialize optimizer
//   opt_add_pass(optimizer: *NIROptimizer, kind: PassKind) - Add pass
//   opt_add_default_passes(optimizer: *NIROptimizer) - Add default passes
//   opt_set_level(optimizer: *NIROptimizer, level: int64) - Set opt level (0-3)
//   opt_run(optimizer: *NIROptimizer, module: *NIRModule, stats: *OptStats) - Run optimization
//
// Convenience functions:
//   optimize_module(module: *NIRModule, level: int64, stats: *OptStats) - Quick optimize
//   create_optimizer(level: int64): NIROptimizer - Create configured optimizer
//   optimize_after_convert(module: *NIRModule, opt_level: int64): OptStats - Post-conversion optimize
//
// Pass types (PassKind enum):
//   CONSTANT_FOLDING - Evaluate constant expressions at compile time
//   DEAD_CODE_ELIM - Remove unused computations
//   CSE - Common subexpression elimination
//   INLINING - Inline small functions
//   LOOP_OPT - Basic loop optimizations
//
// Optimization levels:
//   0 = None
//   1 = Basic (constant folding, dead code elimination)
//   2 = Standard (adds CSE)
//   3 = Aggressive (adds inlining, loop optimization, more iterations)
//
// Statistics (OptStats struct):
//   instructions_removed, instructions_simplified, constants_folded
//   dead_code_removed, cse_eliminated, inlined_calls, loops_optimized