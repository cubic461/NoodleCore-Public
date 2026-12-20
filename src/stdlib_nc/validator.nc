// validator.nc - NIR Validation and Type Checking
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// TICKET-178: Complete validator.nc Implementation
//
// Provides comprehensive validation for NIR (Noodle Intermediate Representation):
// - Type checking: Ensures all operations use correct types
// - SSA validation: Validates Static Single Assignment form
// - Control flow validation: Ensures well-formed control flow graphs
// - Semantic analysis: Variable scope, function signatures, control flow
//
// Usage:
//   var validator: NIRValidator
//   val_init(validator)
//   var result: ValidationResult
//   val_validate_module(validator, module, result)
//   if result.is_valid {
//     print("Module is valid")
//   } else {
//     val_print_report(result)
//   }
//
// Based on: noodlecore/nir/validator.py (42,961 bytes)

use "memory.nc"
use "errors.nc"
use "nir_converter.nc"
use "lexer.nc"

// ========================================
// VALIDATION ERROR SEVERITY
// ========================================

type ValidationErrorSeverity = enum {
    INFO = 0,
    WARNING = 1,
    ERROR = 2
}

// ========================================
// VALIDATION ERROR
// ========================================

type ValidationError = struct {
    code: *int8,           // Error code (e.g., "SSA_UNDEFINED_USE")
    message: *int8,        // Human-readable message
    severity: ValidationErrorSeverity,
    location: *int8,       // function.block or function name
    line: int64,           // Line number (0 if unknown)
    context: *int8,        // Additional context
    next: *ValidationError // Linked list
}

// ========================================
// VALIDATION RESULT
// ========================================

type ValidationResult = struct {
    is_valid: bool,
    errors: *ValidationError,      // Linked list of errors
    warnings: *ValidationError,    // Linked list of warnings
    error_count: int64,
    warning_count: int64,
    last_error: *ValidationError,
    last_warning: *ValidationError
}

// Initialize validation result
pub fn val_result_init(result: *ValidationResult): void {
    result.is_valid = true
    result.errors = null
    result.warnings = null
    result.error_count = 0
    result.warning_count = 0
    result.last_error = null
    result.last_warning = null
}

// Add error to result
pub fn val_add_error(result: *ValidationResult, code: *int8, message: *int8, 
                 location: *int8, line: int64, context: *int8): void {
    var err: *ValidationError = mem_alloc(sizeof(ValidationError)) as *ValidationError
    err.code = str_dup(code)
    err.message = str_dup(message)
    err.severity = ValidationErrorSeverity.ERROR
    err.location = str_dup(location)
    err.line = line
    err.context = str_dup(context)
    err.next = null
    
    if result.errors == null {
        result.errors = err
    } else {
        result.last_error.next = err
    }
    result.last_error = err
    result.error_count = result.error_count + 1
    result.is_valid = false
}

// Add warning to result
pub fn val_add_warning(result: *ValidationResult, code: *int8, message: *int8,
                   location: *int8, line: int64, context: *int8): void {
    var warn: *ValidationError = mem_alloc(sizeof(ValidationError)) as *ValidationError
    warn.code = str_dup(code)
    warn.message = str_dup(message)
    warn.severity = ValidationErrorSeverity.WARNING
    warn.location = str_dup(location)
    warn.line = line
    warn.context = str_dup(context)
    warn.next = null
    
    if result.warnings == null {
        result.warnings = warn
    } else {
        result.last_warning.next = warn
    }
    result.last_warning = warn
    result.warning_count = result.warning_count + 1
}

// Merge another result into this one
fn val_merge_result(dst: *ValidationResult, src: *ValidationResult): void {
    // Merge errors
    var err: *ValidationError = src.errors
    while err != null {
        val_add_error(dst, err.code, err.message, err.location, err.line, err.context)
        err = err.next
    }
    
    // Merge warnings
    var warn: *ValidationError = src.warnings
    while warn != null {
        val_add_warning(dst, warn.code, warn.message, warn.location, warn.line, warn.context)
        warn = warn.next
    }
}

// Check if result has specific error code
pub fn val_has_error_code(result: *ValidationResult, code: *int8): bool {
    var err: *ValidationError = result.errors
    while err != null {
        if str_eq(err.code, code) {
            return true
        }
        err = err.next
    }
    return false
}

// Get errors by code
pub fn val_count_errors_by_code(result: *ValidationResult, code: *int8): int64 {
    var count: int64 = 0
    var err: *ValidationError = result.errors
    while err != null {
        if str_eq(err.code, code) {
            count = count + 1
        }
        err = err.next
    }
    return count
}

// ========================================
// TYPE ENVIRONMENT
// ========================================

type TypeEnvEntry = struct {
    name: *int8,
    type_info: *NIRType,
    next: *TypeEnvEntry
}

type TypeEnv = struct {
    entries: *TypeEnvEntry
    count: int64
}

// Initialize type environment
fn type_env_init(env: *TypeEnv): void {
    env.entries = null
    env.count = 0
}

// Add variable to type environment
fn type_env_add(env: *TypeEnv, name: *int8, type_info: *NIRType): void {
    var entry: *TypeEnvEntry = mem_alloc(sizeof(TypeEnvEntry)) as *TypeEnvEntry
    entry.name = str_dup(name)
    entry.type_info = type_info
    entry.next = env.entries
    env.entries = entry
    env.count = env.count + 1
}

// Lookup variable type
fn type_env_lookup(env: *TypeEnv, name: *int8): *NIRType {
    var entry: *TypeEnvEntry = env.entries
    while entry != null {
        if str_eq(entry.name, name) {
            return entry.type_info
        }
        entry = entry.next
    }
    return null
}

// Check if variable exists
fn type_env_contains(env: *TypeEnv, name: *int8): bool {
    return type_env_lookup(env, name) != null
}

// ========================================
// FUNCTION SIGNATURE TABLE
// ========================================

type FuncSigParam = struct {
    type_info: *NIRType,
    next: *FuncSigParam
}

type FuncSignature = struct {
    name: *int8,
    param_types: *FuncSigParam,
    param_count: int64,
    return_type: *NIRType,
    next: *FuncSignature
}

type FuncSigTable = struct {
    functions: *FuncSignature,
    count: int64
}

// Initialize function signature table
fn func_sig_init(table: *FuncSigTable): void {
    table.functions = null
    table.count = 0
}

// Add function signature
fn func_sig_add(table: *FuncSigTable, name: *int8, return_type: *NIRType): *FuncSignature {
    var sig: *FuncSignature = mem_alloc(sizeof(FuncSignature)) as *FuncSignature
    sig.name = str_dup(name)
    sig.param_types = null
    sig.param_count = 0
    sig.return_type = return_type
    sig.next = table.functions
    table.functions = sig
    table.count = table.count + 1
    return sig
}

// Add parameter to signature
fn func_sig_add_param(sig: *FuncSignature, param_type: *NIRType): void {
    var param: *FuncSigParam = mem_alloc(sizeof(FuncSigParam)) as *FuncSigParam
    param.type_info = param_type
    param.next = sig.param_types
    sig.param_types = param
    sig.param_count = sig.param_count + 1
}

// Lookup function signature
fn func_sig_lookup(table: *FuncSigTable, name: *int8): *FuncSignature {
    var sig: *FuncSignature = table.functions
    while sig != null {
        if str_eq(sig.name, name) {
            return sig
        }
        sig = sig.next
    }
    return null
}

// Get parameter type at index (reverse order due to linked list)
fn func_sig_get_param(sig: *FuncSignature, index: int64): *NIRType {
    if index < 0 || index >= sig.param_count {
        return null
    }
    
    // Count backwards from end
    var target: int64 = sig.param_count - 1 - index
    var param: *FuncSigParam = sig.param_types
    var i: int64 = 0
    while param != null && i < target {
        param = param.next
        i = i + 1
    }
    
    if param != null {
        return param.type_info
    }
    return null
}

// ========================================
// SSA DEFINITION TRACKING
// ========================================

type SSADefEntry = struct {
    var_name: *int8,
    block_label: *int8,
    inst_idx: int64,
    instruction: *NIRInstruction,
    next: *SSADefEntry
}

type SSADefList = struct {
    entries: *SSADefEntry,
    count: int64
}

// Initialize SSA definition list
fn ssa_def_init(list: *SSADefList): void {
    list.entries = null
    list.count = 0
}

// Add definition
fn ssa_def_add(list: *SSADefList, var_name: *int8, block_label: *int8, 
               inst_idx: int64, inst: *NIRInstruction): void {
    var entry: *SSADefEntry = mem_alloc(sizeof(SSADefEntry)) as *SSADefEntry
    entry.var_name = str_dup(var_name)
    entry.block_label = str_dup(block_label)
    entry.inst_idx = inst_idx
    entry.instruction = inst
    entry.next = list.entries
    list.entries = entry
    list.count = list.count + 1
}

// Count definitions for variable
fn ssa_def_count(list: *SSADefList, var_name: *int8): int64 {
    var count: int64 = 0
    var entry: *SSADefEntry = list.entries
    while entry != null {
        if str_eq(entry.var_name, var_name) {
            count = count + 1
        }
        entry = entry.next
    }
    return count
}

// Get first definition location
fn ssa_def_first_loc(list: *SSADefList, var_name: *int8): *int8 {
    var entry: *SSADefEntry = list.entries
    while entry != null {
        if str_eq(entry.var_name, var_name) {
            // Format: "block:idx"
            var block: *int8 = entry.block_label
            var idx_str: *int8 = int_to_str(entry.inst_idx)
            var result: *int8 = str_cat(block, ":")
            result = str_cat(result, idx_str)
            mem_free(idx_str)
            return result
        }
        entry = entry.next
    }
    return str_dup("unknown")
}

// ========================================
// SSA USE TRACKING
// ========================================

type SSAUseEntry = struct {
    var_name: *int8,
    block_label: *int8,
    inst_idx: int64,
    instruction: *NIRInstruction,
    next: *SSAUseEntry
}

type SSAUseList = struct {
    entries: *SSAUseEntry,
    count: int64
}

// Initialize SSA use list
fn ssa_use_init(list: *SSAUseList): void {
    list.entries = null
    list.count = 0
}

// Add use
fn ssa_use_add(list: *SSAUseList, var_name: *int8, block_label: *int8,
               inst_idx: int64, inst: *NIRInstruction): void {
    var entry: *SSAUseEntry = mem_alloc(sizeof(SSAUseEntry)) as *SSAUseEntry
    entry.var_name = str_dup(var_name)
    entry.block_label = str_dup(block_label)
    entry.inst_idx = inst_idx
    entry.instruction = inst
    entry.next = list.entries
    list.count = list.count + 1
}

// Check if variable is used
fn ssa_use_has_uses(list: *SSAUseList, var_name: *int8): bool {
    var entry: *SSAUseEntry = list.entries
    while entry != null {
        if str_eq(entry.var_name, var_name) {
            return true
        }
        entry = entry.next
    }
    return false
}

// ========================================
// CONTROL FLOW GRAPH
// ========================================

type CFGEdge = struct {
    from_block: *int8,
    to_block: *int8,
    next: *CFGEdge
}

type CFGBlockInfo = struct {
    label: *int8,
    has_terminator: bool,
    is_entry: bool,
    is_exit: bool,
    predecessors: *CFGEdge,
    successors: *CFGEdge,
    pred_count: int64,
    succ_count: int64,
    next: *CFGBlockInfo
}

type ControlFlowGraph = struct {
    blocks: *CFGBlockInfo,
    block_count: int64,
    entry_block: *CFGBlockInfo,
    exit_blocks: *CFGBlockInfo,
    exit_count: int64
}

// Initialize CFG
fn cfg_init(cfg: *ControlFlowGraph): void {
    cfg.blocks = null
    cfg.block_count = 0
    cfg.entry_block = null
    cfg.exit_blocks = null
    cfg.exit_count = 0
}

// Add block to CFG
fn cfg_add_block(cfg: *ControlFlowGraph, label: *int8, has_terminator: bool, is_entry: bool): *CFGBlockInfo {
    var block: *CFGBlockInfo = mem_alloc(sizeof(CFGBlockInfo)) as *CFGBlockInfo
    block.label = str_dup(label)
    block.has_terminator = has_terminator
    block.is_entry = is_entry
    block.is_exit = false
    block.predecessors = null
    block.successors = null
    block.pred_count = 0
    block.succ_count = 0
    block.next = cfg.blocks
    cfg.blocks = block
    cfg.block_count = cfg.block_count + 1
    
    if is_entry {
        cfg.entry_block = block
    }
    
    return block
}

// Add edge to CFG
fn cfg_add_edge(cfg: *ControlFlowGraph, from_block: *int8, to_block: *int8): void {
    // Find source block
    var src: *CFGBlockInfo = cfg.blocks
    while src != null {
        if str_eq(src.label, from_block) {
            break
        }
        src = src.next
    }
    
    // Find dest block
    var dst: *CFGBlockInfo = cfg.blocks
    while dst != null {
        if str_eq(dst.label, to_block) {
            break
        }
        dst = dst.next
    }
    
    if src == null || dst == null {
        return
    }
    
    // Add successor edge
    var succ_edge: *CFGEdge = mem_alloc(sizeof(CFGEdge)) as *CFGEdge
    succ_edge.from_block = src.label
    succ_edge.to_block = dst.label
    succ_edge.next = src.successors
    src.successors = succ_edge
    src.succ_count = src.succ_count + 1
    
    // Add predecessor edge
    var pred_edge: *CFGEdge = mem_alloc(sizeof(CFGEdge)) as *CFGEdge
    pred_edge.from_block = src.label
    pred_edge.to_block = dst.label
    pred_edge.next = dst.predecessors
    dst.predecessors = pred_edge
    dst.pred_count = dst.pred_count + 1
}

// Find block by label
fn cfg_find_block(cfg: *ControlFlowGraph, label: *int8): *CFGBlockInfo {
    var block: *CFGBlockInfo = cfg.blocks
    while block != null {
        if str_eq(block.label, label) {
            return block
        }
        block = block.next
    }
    return null
}

// Mark block as exit
fn cfg_mark_exit(cfg: *ControlFlowGraph, block: *CFGBlockInfo): void {
    block.is_exit = true
    // Track in exit list
    var exit_entry: *CFGBlockInfo = mem_alloc(sizeof(CFGBlockInfo)) as *CFGBlockInfo
    exit_entry.label = block.label
    exit_entry.next = cfg.exit_blocks
    cfg.exit_blocks = exit_entry
    cfg.exit_count = cfg.exit_count + 1
}

// ========================================
// REACHABILITY ANALYSIS
// ========================================

type ReachabilitySet = struct {
    labels: **int8,    // Array of label pointers
    count: int64,
    capacity: int64
}

// Initialize reachability set
fn reach_init(set: *ReachabilitySet): void {
    set.capacity = 64
    set.labels = mem_alloc(set.capacity * 8) as **int8
    set.count = 0
}

// Add label to set
fn reach_add(set: *ReachabilitySet, label: *int8): bool {
    // Check if already present
    var i: int64 = 0
    while i < set.count {
        if str_eq(set.labels[i], label) {
            return false
        }
        i = i + 1
    }
    
    // Grow if needed
    if set.count >= set.capacity {
        set.capacity = set.capacity * 2
        var new_labels: **int8 = mem_alloc(set.capacity * 8) as **int8
        i = 0
        while i < set.count {
            new_labels[i] = set.labels[i]
            i = i + 1
        }
        mem_free(set.labels as *int8)
        set.labels = new_labels
    }
    
    set.labels[set.count] = str_dup(label)
    set.count = set.count + 1
    return true
}

// Check if label is in set
fn reach_contains(set: *ReachabilitySet, label: *int8): bool {
    var i: int64 = 0
    while i < set.count {
        if str_eq(set.labels[i], label) {
            return true
        }
        i = i + 1
    }
    return false
}

// Find all reachable blocks using BFS
fn cfg_find_reachable(cfg: *ControlFlowGraph, start_label: *int8, result: *ReachabilitySet): void {
    var queue: **int8 = mem_alloc(cfg.block_count * 8) as **int8
    var queue_head: int64 = 0
    var queue_tail: int64 = 0
    
    // Start with entry block
    queue[queue_tail] = str_dup(start_label)
    queue_tail = queue_tail + 1
    
    while queue_head < queue_tail {
        var current: *int8 = queue[queue_head]
        queue_head = queue_head + 1
        
        if reach_contains(result, current) {
            continue
        }
        reach_add(result, current)
        
        // Add successors to queue
        var block: *CFGBlockInfo = cfg_find_block(cfg, current)
        if block != null {
            var edge: *CFGEdge = block.successors
            while edge != null {
                if !reach_contains(result, edge.to_block) {
                    queue[queue_tail] = str_dup(edge.to_block)
                    queue_tail = queue_tail + 1
                }
                edge = edge.next
            }
        }
    }
    
    mem_free(queue as *int8)
}

// ========================================
// SSA VALIDATOR
// ========================================

type SSAValidator = struct {
    strict: bool     // If true, enforce strict SSA (no reassignments)
}

// Initialize SSA validator
fn ssa_val_init(validator: *SSAValidator, strict: bool): void {
    validator.strict = strict
}

// Get destination register from instruction
fn ssa_get_dest(inst: *NIRInstruction): *NIROperand {
    if inst == null {
        return null
    }
    
    // Instructions that produce a value
    if inst.kind == NIRInstKind.ARITHMETIC ||
       inst.kind == NIRInstKind.ICMP ||
       inst.kind == NIRInstKind.LOAD ||
       inst.kind == NIRInstKind.ALLOC ||
       inst.kind == NIRInstKind.CALL ||
       inst.kind == NIRInstKind.GEP ||
       inst.kind == NIRInstKind.BITCAST ||
       inst.kind == NIRInstKind.SELECT ||
       inst.kind == NIRInstKind.TENSOR_NEW ||
       inst.kind == NIRInstKind.TENSOR_MATMUL ||
       inst.kind == NIRInstKind.TENSOR_RELU ||
       inst.kind == NIRInstKind.ATTENTION_SCALED ||
       inst.kind == NIRInstKind.NORM_LAYER ||
       inst.kind == NIRInstKind.ACTIVATION ||
       inst.kind == NIRInstKind.SIMD_LOAD ||
       inst.kind == NIRInstKind.SIMD_ARITHMETIC ||
       inst.kind == NIRInstKind.SIMD_FMA {
        return inst.dest
    }
    
    return null
}

// Collect operands used by instruction
fn ssa_get_operands(inst: *NIRInstruction, out_operands: **NIROperand, out_count: *int64): void {
    out_count[0] = 0
    
    if inst == null {
        return
    }
    
    if inst.kind == NIRInstKind.ARITHMETIC {
        out_operands[0] = inst.operand1
        out_operands[1] = inst.operand2
        out_count[0] = 2
    } else if inst.kind == NIRInstKind.ICMP {
        out_operands[0] = inst.operand1
        out_operands[1] = inst.operand2
        out_count[0] = 2
    } else if inst.kind == NIRInstKind.LOAD {
        if inst.address != null && inst.address.kind == NIROperandKind.MEMORY_REF {
            out_operands[0] = inst.address.address
            out_count[0] = 1
        }
    } else if inst.kind == NIRInstKind.STORE {
        if inst.address != null && inst.address.kind == NIROperandKind.MEMORY_REF {
            out_operands[0] = inst.address.address
        }
        out_operands[1] = inst.value
        out_count[0] = 2
    } else if inst.kind == NIRInstKind.COND_BRANCH {
        out_operands[0] = inst.condition
        out_count[0] = 1
    } else if inst.kind == NIRInstKind.RETURN {
        out_operands[0] = inst.value
        out_count[0] = 1
    } else if inst.kind == NIRInstKind.CALL {
        // Collect call arguments
        var arg: *NIRCallArg = inst.args
        while arg != null && out_count[0] < 16 {
            out_operands[out_count[0]] = arg.value
            out_count[0] = out_count[0] + 1
            arg = arg.next
        }
    } else if inst.kind == NIRInstKind.TENSOR_MATMUL {
        out_operands[0] = inst.operand1
        out_operands[1] = inst.operand2
        out_count[0] = 2
    } else if inst.kind == NIRInstKind.TENSOR_RELU {
        out_operands[0] = inst.operand1
        out_count[0] = 1
    } else if inst.kind == NIRInstKind.ATTENTION_SCALED {
        out_operands[0] = inst.operand1  // query
        out_operands[1] = inst.operand2  // key
        out_operands[2] = inst.value     // value (reusing field)
        out_count[0] = 3
    } else if inst.kind == NIRInstKind.NORM_LAYER {
        out_operands[0] = inst.operand1  // input
        out_operands[1] = inst.operand2  // gamma
        out_operands[2] = inst.value     // beta
        out_count[0] = 3
    } else if inst.kind == NIRInstKind.ACTIVATION {
        out_operands[0] = inst.operand1  // input
        out_count[0] = 1
    } else if inst.kind == NIRInstKind.GEP {
        out_operands[0] = inst.base_ptr
        out_count[0] = 1
    } else if inst.kind == NIRInstKind.BITCAST {
        out_operands[0] = inst.value
        out_count[0] = 1
    }
}

// Validate SSA for a function
fn ssa_validate_function(validator: *SSAValidator, func: *NIRFunction, result: *ValidationResult): void {
    var definitions: SSADefList
    var uses: SSAUseList
    
    ssa_def_init(definitions)
    ssa_use_init(uses)
    
    // Collect all definitions and uses
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        var inst: *NIRInstruction = block.instructions
        var idx: int64 = 0
        while inst != null {
            // Collect definition
            var dest: *NIROperand = ssa_get_dest(inst)
            if dest != null && dest.kind == NIROperandKind.REGISTER && dest.reg_name != null {
                ssa_def_add(definitions, dest.reg_name, block.label, idx, inst)
            }
            
            // Collect uses
            var operands: [16]*NIROperand
            var op_count: int64 = 0
            ssa_get_operands(inst, &operands[0], &op_count)
            
            var i: int64 = 0
            while i < op_count {
                var op: *NIROperand = operands[i]
                if op != null && op.kind == NIROperandKind.REGISTER && op.reg_name != null {
                    ssa_use_add(uses, op.reg_name, block.label, idx, inst)
                }
                i = i + 1
            }
            
            idx = idx + 1
            inst = inst.next
        }
        block = block.next
    }
    
    // Build parameter name set
    var param_set: TypeEnv
    type_env_init(param_set)
    var param: *NIRParameter = func.parameters
    while param != null {
        type_env_add(param_set, param.name, param.param_type)
        param = param.next
    }
    
    // Check SSA property: single definition per variable
    var def_entry: *SSADefEntry = definitions.entries
    while def_entry != null {
        var var_name: *int8 = def_entry.var_name
        var def_count: int64 = ssa_def_count(definitions, var_name)
        
        if def_count > 1 {
            if validator.strict {
                val_add_error(result, "SSA_MULTIPLE_DEFS", 
                    "Variable defined multiple times (SSA requires single definition)",
                    func.name, 0, null)
            } else {
                val_add_warning(result, "SSA_MULTIPLE_DEFS",
                    "Variable defined multiple times",
                    func.name, 0, null)
            }
        }
        
        def_entry = def_entry.next
    }
    
    // Check that all uses have a preceding definition
    var use_entry: *SSAUseEntry = uses.entries
    while use_entry != null {
        var var_name: *int8 = use_entry.var_name
        
        // Check if defined or is a parameter
        var is_param: bool = type_env_contains(param_set, var_name)
        var is_defined: bool = ssa_def_count(definitions, var_name) > 0
        
        if !is_param && !is_defined {
            val_add_error(result, "SSA_UNDEFINED_USE",
                "Variable used but never defined",
                func.name, 0, var_name)
        }
        
        use_entry = use_entry.next
    }
    
    // Check for unused definitions
    def_entry = definitions.entries
    while def_entry != null {
        var var_name: *int8 = def_entry.var_name
        
        // Skip if it's a parameter
        if type_env_contains(param_set, var_name) {
            def_entry = def_entry.next
            continue
        }
        
        // Check if used
        if !ssa_use_has_uses(uses, var_name) {
            // Check if this is a return value
            var is_return: bool = false
            var inst: *NIRInstruction = def_entry.instruction
            if inst != null && inst.kind == NIRInstKind.RETURN {
                is_return = true
            }
            
            if !is_return {
                val_add_warning(result, "SSA_UNUSED_DEF",
                    "Variable defined but never used",
                    func.name, 0, var_name)
            }
        }
        
        def_entry = def_entry.next
    }
}

// ========================================
// CONTROL FLOW VALIDATOR
// ========================================

type CFGValidator = struct {
    require_single_exit: bool
}

// Initialize CFG validator
fn cfg_val_init(validator: *CFGValidator, require_single_exit: bool): void {
    validator.require_single_exit = require_single_exit
}

// Get terminator instruction
fn cfg_get_terminator(block: *NIRBasicBlock): *NIRInstruction {
    if block == null || block.instructions == null {
        return null
    }
    
    // Find last instruction
    var inst: *NIRInstruction = block.instructions
    var last: *NIRInstruction = null
    while inst != null {
        last = inst
        inst = inst.next
    }
    
    // Check if it's a terminator
    if last != null {
        if last.kind == NIRInstKind.RETURN ||
           last.kind == NIRInstKind.BRANCH ||
           last.kind == NIRInstKind.COND_BRANCH {
            return last
        }
    }
    
    return null
}

// Get successor labels from terminator
fn cfg_get_successors(term: *NIRInstruction, out_labels: **int8, out_count: *int64): void {
    out_count[0] = 0
    
    if term == null {
        return
    }
    
    if term.kind == NIRInstKind.RETURN {
        // No successors
        out_count[0] = 0
    } else if term.kind == NIRInstKind.BRANCH {
        out_labels[0] = term.target_label
        out_count[0] = 1
    } else if term.kind == NIRInstKind.COND_BRANCH {
        out_labels[0] = term.true_label
        out_labels[1] = term.false_label
        out_count[0] = 2
    }
}

// Validate CFG for a function
fn cfg_validate_function(validator: *CFGValidator, func: *NIRFunction, result: *ValidationResult): void {
    if func == null || func.blocks == null {
        val_add_error(result, "CFG_NO_BLOCKS",
            "Function has no basic blocks",
            func.name, 0, null)
        return
    }
    
    var cfg: ControlFlowGraph
    cfg_init(cfg)
    
    // Collect block labels
    var block_labels: TypeEnv
    type_env_init(block_labels)
    
    var block: *NIRBasicBlock = func.blocks
    var is_first: bool = true
    while block != null {
        if block.label == null {
            if is_first {
                val_add_error(result, "CFG_ENTRY_UNLABELED",
                    "Entry block has no label",
                    func.name, 0, null)
            }
            block = block.next
            is_first = false
            continue
        }
        
        type_env_add(block_labels, block.label, null)
        
        var term: *NIRInstruction = cfg_get_terminator(block)
        var has_term: bool = term != null
        var is_exit: bool = term != null && term.kind == NIRInstKind.RETURN
        
        var cfg_block: *CFGBlockInfo = cfg_add_block(cfg, block.label, has_term, is_first)
        
        if is_exit {
            cfg_mark_exit(cfg, cfg_block)
        }
        
        if !has_term {
            val_add_error(result, "CFG_NO_TERMINATOR",
                "Block has no terminator instruction",
                func.name, 0, block.label)
        }
        
        is_first = false
        block = block.next
    }
    
    // Build CFG edges and check branch targets
    block = func.blocks
    while block != null {
        if block.label == null {
            block = block.next
            continue
        }
        
        var term: *NIRInstruction = cfg_get_terminator(block)
        if term == null {
            block = block.next
            continue
        }
        
        // NOO-3455: `var succs: [2]*int8` (vaste-grootte stack-array) is geen ondersteund runtime-type;
        // 2 pointer-sloten op de heap (zelfde layout als cfg_get_successors verwacht: **int8).
        var succs: **int8 = mem_alloc(16) as **int8
        var succ_count: int64 = 0
        cfg_get_successors(term, &succs[0], &succ_count)
        
        var i: int64 = 0
        while i < succ_count {
            var target: *int8 = succs[i]
            if target != null {
                if !type_env_contains(block_labels, target) {
                    val_add_error(result, "CFG_INVALID_TARGET",
                        "Block branches to non-existent block",
                        func.name, 0, target)
                } else {
                    cfg_add_edge(cfg, block.label, target)
                }
            }
            i = i + 1
        }
        mem_free(succs as *int8)
        
        block = block.next
    }
    
    // Check reachability from entry
    if cfg.entry_block != null {
        var reachable: ReachabilitySet
        reach_init(reachable)
        cfg_find_reachable(cfg, cfg.entry_block.label, &reachable)
        
        // Check for unreachable blocks
        block = func.blocks
        while block != null {
            if block.label != null {
                if !reach_contains(reachable, block.label) {
                    val_add_warning(result, "CFG_UNREACHABLE",
                        "Block is unreachable from entry",
                        func.name, 0, block.label)
                }
            }
            block = block.next
        }
        
        // Check for blocks without predecessors (except entry)
        var cfg_block: *CFGBlockInfo = cfg.blocks
        while cfg_block != null {
            if !cfg_block.is_entry && cfg_block.pred_count == 0 {
                if reach_contains(reachable, cfg_block.label) {
                    val_add_warning(result, "CFG_NO_PREDECESSORS",
                        "Block has no predecessors but is reachable",
                        func.name, 0, cfg_block.label)
                }
            }
            cfg_block = cfg_block.next
        }
    }
    
    // Check for multiple exits if required
    if validator.require_single_exit && cfg.exit_count > 1 {
        val_add_warning(result, "CFG_MULTIPLE_EXITS",
            "Function has multiple exit blocks",
            func.name, 0, null)
    }
}

// ========================================
// TYPE VALIDATOR
// ========================================

type TypeValidator = struct {
    func_table: *FuncSigTable
}

// Initialize type validator
fn type_val_init(validator: *TypeValidator, func_table: *FuncSigTable): void {
    validator.func_table = func_table
}

// Check if type is numeric
fn type_is_numeric(t: *NIRType): bool {
    if t == null {
        return false
    }
    
    if t.kind == NIRTypeKind.TENSOR {
        return true  // Tensors are numeric
    }
    
    if t.kind == NIRTypeKind.PRIMITIVE {
        if t.primitive == NIRPrimitiveType.I8 ||
           t.primitive == NIRPrimitiveType.I16 ||
           t.primitive == NIRPrimitiveType.I32 ||
           t.primitive == NIRPrimitiveType.I64 ||
           t.primitive == NIRPrimitiveType.F16 ||
           t.primitive == NIRPrimitiveType.F32 ||
           t.primitive == NIRPrimitiveType.F64 {
            return true
        }
    }
    
    return false
}

// Check if type is integer
fn type_is_integer(t: *NIRType): bool {
    if t == null || t.kind != NIRTypeKind.PRIMITIVE {
        return false
    }
    
    return t.primitive == NIRPrimitiveType.I8 ||
           t.primitive == NIRPrimitiveType.I16 ||
           t.primitive == NIRPrimitiveType.I32 ||
           t.primitive == NIRPrimitiveType.I64 ||
           t.primitive == NIRPrimitiveType.BOOL
}

// Check if type is float
fn type_is_float(t: *NIRType): bool {
    if t == null || t.kind != NIRTypeKind.PRIMITIVE {
        return false
    }
    
    return t.primitive == NIRPrimitiveType.F16 ||
           t.primitive == NIRPrimitiveType.F32 ||
           t.primitive == NIRPrimitiveType.F64
}

// Check if types are equal
fn types_equal(t1: *NIRType, t2: *NIRType): bool {
    if t1 == null && t2 == null {
        return true
    }
    if t1 == null || t2 == null {
        return false
    }
    if t1.kind != t2.kind {
        return false
    }
    
    if t1.kind == NIRTypeKind.PRIMITIVE {
        return t1.primitive == t2.primitive
    }
    
    if t1.kind == NIRTypeKind.POINTER {
        return types_equal(t1.pointee, t2.pointee)
    }
    
    if t1.kind == NIRTypeKind.TENSOR {
        if !types_equal(t1.element_type, t2.element_type) {
            return false
        }
        if t1.dim_count != t2.dim_count {
            return false
        }
        // Check dimensions
        var i: int64 = 0
        while i < t1.dim_count {
            if t1.dimensions[i] != t2.dimensions[i] {
                return false
            }
            i = i + 1
        }
        return true
    }
    
    return false
}

// Check if types are compatible (for arguments)
fn types_compatible(actual: *NIRType, expected: *NIRType): bool {
    // For now, just check equality
    // Could implement subtyping, implicit conversions, etc.
    return types_equal(actual, expected)
}

// Get type of operand
fn get_operand_type(op: *NIROperand, env: *TypeEnv): *NIRType {
    if op == null {
        return null
    }
    
    if op.kind == NIROperandKind.REGISTER {
        if op.operand_type != null {
            return op.operand_type
        }
        return type_env_lookup(env, op.reg_name)
    }
    
    if op.kind == NIROperandKind.LITERAL {
        return op.operand_type
    }
    
    return null
}

// Validate arithmetic instruction
fn validate_arithmetic(inst: *NIRInstruction, env: *TypeEnv, 
                       loc: *int8, result: *ValidationResult): void {
    // Check destination exists
    if inst.dest == null || inst.dest.reg_name == null {
        val_add_error(result, "TYPE_NO_DEST",
            "Arithmetic instruction has no destination register",
            loc, 0, null)
        return
    }
    
    // Check operand 1
    if inst.operand1 != null && inst.operand1.kind == NIROperandKind.REGISTER {
        var type1: *NIRType = get_operand_type(inst.operand1, env)
        if type1 == null {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined variable in arithmetic",
                loc, 0, inst.operand1.reg_name)
        } else if !type_is_numeric(type1) {
            val_add_error(result, "TYPE_MISMATCH",
                "Arithmetic operation requires numeric types",
                loc, 0, null)
        }
    }
    
    // Check operand 2
    if inst.operand2 != null && inst.operand2.kind == NIROperandKind.REGISTER {
        var type2: *NIRType = get_operand_type(inst.operand2, env)
        if type2 == null {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined variable in arithmetic",
                loc, 0, inst.operand2.reg_name)
        } else if !type_is_numeric(type2) {
            val_add_error(result, "TYPE_MISMATCH",
                "Arithmetic operation requires numeric types",
                loc, 0, null)
        }
    }
}

// Validate ICMP instruction
fn validate_icmp(inst: *NIRInstruction, env: *TypeEnv,
                 loc: *int8, result: *ValidationResult): void {
    // Check destination exists
    if inst.dest == null || inst.dest.reg_name == null {
        val_add_error(result, "TYPE_NO_DEST",
            "ICMP instruction has no destination register",
            loc, 0, null)
        return
    }
    
    // Check operands are defined
    if inst.operand1 != null && inst.operand1.kind == NIROperandKind.REGISTER {
        if !type_env_contains(env, inst.operand1.reg_name) {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined variable in comparison",
                loc, 0, inst.operand1.reg_name)
        }
    }
    
    if inst.operand2 != null && inst.operand2.kind == NIROperandKind.REGISTER {
        if !type_env_contains(env, inst.operand2.reg_name) {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined variable in comparison",
                loc, 0, inst.operand2.reg_name)
        }
    }
}

// Validate load instruction
fn validate_load(inst: *NIRInstruction, env: *TypeEnv,
                 loc: *int8, result: *ValidationResult): void {
    // Check destination exists
    if inst.dest == null || inst.dest.reg_name == null {
        val_add_error(result, "TYPE_NO_DEST",
            "Load instruction has no destination register",
            loc, 0, null)
    }
    
    // Check address operand
    if inst.address != null && inst.address.kind == NIROperandKind.MEMORY_REF {
        if inst.address.address != null && inst.address.address.kind == NIROperandKind.REGISTER {
            if !type_env_contains(env, inst.address.address.reg_name) {
                val_add_error(result, "TYPE_UNDEF_VAR",
                    "Undefined address register in load",
                    loc, 0, inst.address.address.reg_name)
            }
        }
    }
}

// Validate store instruction
fn validate_store(inst: *NIRInstruction, env: *TypeEnv,
                  loc: *int8, result: *ValidationResult): void {
    // Check address operand
    if inst.address != null && inst.address.kind == NIROperandKind.MEMORY_REF {
        if inst.address.address != null && inst.address.address.kind == NIROperandKind.REGISTER {
            if !type_env_contains(env, inst.address.address.reg_name) {
                val_add_error(result, "TYPE_UNDEF_VAR",
                    "Undefined address register in store",
                    loc, 0, inst.address.address.reg_name)
            }
        }
    }
    
    // Check value operand
    if inst.value != null && inst.value.kind == NIROperandKind.REGISTER {
        if !type_env_contains(env, inst.value.reg_name) {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined value register in store",
                loc, 0, inst.value.reg_name)
        }
    }
}

// Validate alloc instruction
fn validate_alloc(inst: *NIRInstruction, env: *TypeEnv,
                  loc: *int8, result: *ValidationResult): void {
    // Check destination exists
    if inst.dest == null || inst.dest.reg_name == null {
        val_add_error(result, "TYPE_NO_DEST",
            "Alloc instruction has no destination register",
            loc, 0, null)
    }
}

// Validate call instruction
fn validate_call(inst: *NIRInstruction, env: *TypeEnv, func_table: *FuncSigTable,
                 loc: *int8, result: *ValidationResult): void {
    var func_name: *int8 = inst.func_name
    
    if func_name == null {
        val_add_error(result, "TYPE_UNDEF_FUNC",
            "Call instruction has no function name",
            loc, 0, null)
        return
    }
    
    // Look up function signature
    var sig: *FuncSignature = func_sig_lookup(func_table, func_name)
    if sig == null {
        val_add_error(result, "TYPE_UNDEF_FUNC",
            "Undefined function called",
            loc, 0, func_name)
        return
    }
    
    // Count arguments
    var arg_count: int64 = 0
    var arg: *NIRCallArg = inst.args
    while arg != null {
        arg_count = arg_count + 1
        arg = arg.next
    }
    
    // Check argument count
    if arg_count != sig.param_count {
        val_add_error(result, "TYPE_ARG_COUNT",
            "Function argument count mismatch",
            loc, 0, func_name)
    }
    
    // Check argument types
    arg = inst.args
    var arg_idx: int64 = 0
    while arg != null && arg_idx < sig.param_count {
        if arg.value != null && arg.value.kind == NIROperandKind.REGISTER {
            var actual_type: *NIRType = get_operand_type(arg.value, env)
            var expected_type: *NIRType = func_sig_get_param(sig, arg_idx)
            
            if actual_type == null {
                val_add_error(result, "TYPE_UNDEF_VAR",
                    "Undefined argument variable",
                    loc, 0, arg.value.reg_name)
            } else if expected_type != null && !types_compatible(actual_type, expected_type) {
                val_add_warning(result, "TYPE_ARG_MISMATCH",
                    "Argument type mismatch",
                    loc, 0, null)
            }
        }
        
        arg = arg.next
        arg_idx = arg_idx + 1
    }
}

// Validate conditional branch
fn validate_cond_branch(inst: *NIRInstruction, env: *TypeEnv,
                        loc: *int8, result: *ValidationResult): void {
    // Check condition operand
    if inst.condition != null && inst.condition.kind == NIROperandKind.REGISTER {
        if !type_env_contains(env, inst.condition.reg_name) {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined condition register in branch",
                loc, 0, inst.condition.reg_name)
        }
    }
    
    // Check targets exist
    if inst.true_label == null {
        val_add_error(result, "CFG_NO_TRUE_TARGET",
            "Conditional branch has no true target",
            loc, 0, null)
    }
    
    if inst.false_label == null {
        val_add_error(result, "CFG_NO_FALSE_TARGET",
            "Conditional branch has no false target",
            loc, 0, null)
    }
}

// Validate return instruction
fn validate_return(inst: *NIRInstruction, env: *TypeEnv,
                   loc: *int8, result: *ValidationResult): void {
    if inst.value != null && inst.value.kind == NIROperandKind.REGISTER {
        if !type_env_contains(env, inst.value.reg_name) {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined return value register",
                loc, 0, inst.value.reg_name)
        }
    }
}

// Validate tensor instruction
fn validate_tensor_inst(inst: *NIRInstruction, env: *TypeEnv,
                        loc: *int8, result: *ValidationResult): void {
    // Check destination
    if inst.dest == null || inst.dest.reg_name == null {
        val_add_error(result, "TYPE_NO_DEST",
            "Tensor instruction has no destination register",
            loc, 0, null)
        return
    }
    
    // Check operand 1
    if inst.operand1 != null && inst.operand1.kind == NIROperandKind.REGISTER {
        if !type_env_contains(env, inst.operand1.reg_name) {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined tensor operand",
                loc, 0, inst.operand1.reg_name)
        }
    }
    
    // Check operand 2 if present
    if inst.operand2 != null && inst.operand2.kind == NIROperandKind.REGISTER {
        if !type_env_contains(env, inst.operand2.reg_name) {
            val_add_error(result, "TYPE_UNDEF_VAR",
                "Undefined tensor operand",
                loc, 0, inst.operand2.reg_name)
        }
    }
}

// Validate single instruction
fn validate_instruction(inst: *NIRInstruction, env: *TypeEnv, func_table: *FuncSigTable,
                        func_name: *int8, block_label: *int8, result: *ValidationResult): void {
    var loc: *int8 = str_cat(str_cat(func_name, "."), block_label)
    
    if inst.kind == NIRInstKind.ARITHMETIC {
        validate_arithmetic(inst, env, loc, result)
        // Add dest to type env
        if inst.dest != null && inst.dest.reg_name != null {
            type_env_add(env, inst.dest.reg_name, inst.dest.operand_type)
        }
    } else if inst.kind == NIRInstKind.ICMP {
        validate_icmp(inst, env, loc, result)
        if inst.dest != null && inst.dest.reg_name != null {
            type_env_add(env, inst.dest.reg_name, nir_primitive_type(NIRPrimitiveType.BOOL))
        }
    } else if inst.kind == NIRInstKind.LOAD {
        validate_load(inst, env, loc, result)
        if inst.dest != null && inst.dest.reg_name != null {
            type_env_add(env, inst.dest.reg_name, inst.dest.operand_type)
        }
    } else if inst.kind == NIRInstKind.STORE {
        validate_store(inst, env, loc, result)
    } else if inst.kind == NIRInstKind.ALLOC {
        validate_alloc(inst, env, loc, result)
        if inst.dest != null && inst.dest.reg_name != null {
            type_env_add(env, inst.dest.reg_name, nir_primitive_type(NIRPrimitiveType.I64))
        }
    } else if inst.kind == NIRInstKind.CALL {
        validate_call(inst, env, func_table, loc, result)
        if inst.dest != null && inst.dest.reg_name != null {
            var sig: *FuncSignature = func_sig_lookup(func_table, inst.func_name)
            if sig != null && sig.return_type != null {
                type_env_add(env, inst.dest.reg_name, sig.return_type)
            }
        }
    } else if inst.kind == NIRInstKind.COND_BRANCH {
        validate_cond_branch(inst, env, loc, result)
    } else if inst.kind == NIRInstKind.RETURN {
        validate_return(inst, env, loc, result)
    } else if inst.kind == NIRInstKind.GEP {
        if inst.dest != null && inst.dest.reg_name != null {
            type_env_add(env, inst.dest.reg_name, nir_primitive_type(NIRPrimitiveType.I64))
        }
    } else if inst.kind == NIRInstKind.BITCAST {
        if inst.dest != null && inst.dest.reg_name != null {
            type_env_add(env, inst.dest.reg_name, inst.dst_type)
        }
    } else if inst.kind == NIRInstKind.TENSOR_NEW ||
              inst.kind == NIRInstKind.TENSOR_MATMUL ||
              inst.kind == NIRInstKind.TENSOR_RELU {
        validate_tensor_inst(inst, env, loc, result)
        if inst.dest != null && inst.dest.reg_name != null {
            type_env_add(env, inst.dest.reg_name, inst.dest.operand_type)
        }
    }
    
    mem_free(loc)
}

// Validate types for a function
fn type_validate_function(validator: *TypeValidator, func: *NIRFunction, 
                          result: *ValidationResult): void {
    var env: TypeEnv
    type_env_init(env)
    
    // Add parameters to type environment
    var param: *NIRParameter = func.parameters
    while param != null {
        if param.name != null {
            if param.param_type == null {
                val_add_error(result, "TYPE_PARAM_NO_TYPE",
                    "Parameter has no type annotation",
                    func.name, 0, param.name)
            } else {
                type_env_add(env, param.name, param.param_type)
            }
        }
        param = param.next
    }
    
    // Check return type
    if func.return_type == null {
        val_add_warning(result, "TYPE_NO_RETURN",
            "Function has no return type",
            func.name, 0, null)
    }
    
    // Validate each block
    var block: *NIRBasicBlock = func.blocks
    while block != null {
        var inst: *NIRInstruction = block.instructions
        while inst != null {
            validate_instruction(inst, env, validator.func_table, func.name, block.label, result)
            inst = inst.next
        }
        block = block.next
    }
}

// Build function signature table from module
fn build_func_sig_table(module: *NIRModule, table: *FuncSigTable): void {
    func_sig_init(table)
    
    var func: *NIRFunction = module.functions
    while func != null {
        var sig: *FuncSignature = func_sig_add(table, func.name, func.return_type)
        
        // Add parameters (in reverse order for correct indexing)
        var params: [64]*NIRParameter
        var param_count: int64 = 0
        
        var param: *NIRParameter = func.parameters
        while param != null && param_count < 64 {
            params[param_count] = param
            param_count = param_count + 1
            param = param.next
        }
        
        // Add in forward order
        var i: int64 = param_count - 1
        while i >= 0 {
            func_sig_add_param(sig, params[i].param_type)
            i = i - 1
        }
        
        func = func.next
    }
}

// Validate types for a module
fn type_validate_module(validator: *TypeValidator, module: *NIRModule,
                        result: *ValidationResult): void {
    // Build function signature table
    var table: FuncSigTable
    build_func_sig_table(module, &table)
    validator.func_table = &table
    
    // Validate each function
    var func: *NIRFunction = module.functions
    while func != null {
        var func_result: ValidationResult
        val_result_init(func_result)
        type_validate_function(validator, func, &func_result)
        val_merge_result(result, &func_result)
        func = func.next
    }
}

// ========================================
// MAIN NIR VALIDATOR
// ========================================

type NIRValidator = struct {
    strict_ssa: bool,
    require_single_exit: bool,
    validate_types: bool,
    validate_ssa: bool,
    validate_cfg: bool,
    func_table: FuncSigTable
}

// Initialize NIR validator
pub fn val_init(validator: *NIRValidator): void {
    validator.strict_ssa = true
    validator.require_single_exit = false
    validator.validate_types = true
    validator.validate_ssa = true
    validator.validate_cfg = true
    func_sig_init(validator.func_table)
}

// Configure validator options
pub fn val_set_strict_ssa(validator: *NIRValidator, strict: bool): void {
    validator.strict_ssa = strict
}

fn val_set_require_single_exit(validator: *NIRValidator, require: bool): void {
    validator.require_single_exit = require
}

fn val_set_validate_types(validator: *NIRValidator, enabled: bool): void {
    validator.validate_types = enabled
}

fn val_set_validate_ssa(validator: *NIRValidator, enabled: bool): void {
    validator.validate_ssa = enabled
}

fn val_set_validate_cfg(validator: *NIRValidator, enabled: bool): void {
    validator.validate_cfg = enabled
}

// Validate a single function
fn val_validate_function(validator: *NIRValidator, func: *NIRFunction, 
                         result: *ValidationResult): void {
    // Build function signature table for this function's calls
    build_func_sig_table_for_func(func, validator)
    
    // SSA validation
    if validator.validate_ssa {
        var ssa_validator: SSAValidator
        ssa_val_init(ssa_validator, validator.strict_ssa)
        ssa_validate_function(ssa_validator, func, result)
    }
    
    // CFG validation
    if validator.validate_cfg {
        var cfg_validator: CFGValidator
        cfg_val_init(cfg_validator, validator.require_single_exit)
        cfg_validate_function(cfg_validator, func, result)
    }
    
    // Type validation
    if validator.validate_types {
        var type_validator: TypeValidator
        type_val_init(type_validator, &validator.func_table)
        type_validate_function(type_validator, func, result)
    }
}

// Build function signature table for a single function's context
fn build_func_sig_table_for_func(func: *NIRFunction, validator: *NIRValidator): void {
    // For now, just reinitialize
    func_sig_init(validator.func_table)
    
    // TODO: Would need module context to build complete table
    // For now, we can only validate calls within the same module
}

// Validate a complete module
pub fn val_validate_module(validator: *NIRValidator, module: *NIRModule,
                       result: *ValidationResult): void {
    val_result_init(result)
    
    if module == null {
        val_add_error(result, "VAL_NULL_MODULE",
            "Module is null",
            null, 0, null)
        return
    }
    
    // Build complete function signature table
    build_func_sig_table(module, &validator.func_table)
    
    // Validate each function
    var func: *NIRFunction = module.functions
    while func != null {
        var func_result: ValidationResult
        val_result_init(func_result)
        val_validate_function(validator, func, &func_result)
        val_merge_result(result, &func_result)
        func = func.next
    }
}

// Quick validation function
pub fn validate_module(module: *NIRModule, result: *ValidationResult): bool {
    var validator: NIRValidator
    val_init(validator)
    val_validate_module(validator, module, result)
    return result.is_valid
}

// ========================================
// ERROR REPORTING
// ========================================

// Print validation error
fn print_validation_error(err: *ValidationError): void {
    // Format: [location] SEVERITY: [CODE] message
    var severity_str: *int8 = "INFO"
    if err.severity == ValidationErrorSeverity.WARNING {
        severity_str = "WARNING"
    } else if err.severity == ValidationErrorSeverity.ERROR {
        severity_str = "ERROR"
    }
    
    // Print location if available
    if err.location != null && str_len(err.location) > 0 {
        print("[")
        print(err.location)
        print("] ")
    }
    
    print(severity_str)
    
    // Print line if available
    if err.line > 0 {
        print(":")
        print(int_to_str(err.line))
    }
    
    print(": [")
    print(err.code)
    print("] ")
    print(err.message)
    print("\n")
    
    // Print context if available
    if err.context != null && str_len(err.context) > 0 {
        print("  Context: ")
        print(err.context)
        print("\n")
    }
}

// Print validation report
pub fn val_print_report(result: *ValidationResult): void {
    if result.is_valid {
        print("[OK] Validation passed\n")
    } else {
        print("[ERROR] Validation failed\n")
    }
    
    // Print errors
    if result.error_count > 0 {
        print("\nErrors (")
        print(int_to_str(result.error_count))
        print("):\n")
        
        var err: *ValidationError = result.errors
        while err != null {
            print("  ")
            print_validation_error(err)
            err = err.next
        }
    }
    
    // Print warnings
    if result.warning_count > 0 {
        print("\nWarnings (")
        print(int_to_str(result.warning_count))
        print("):\n")
        
        var warn: *ValidationError = result.warnings
        while warn != null {
            print("  ")
            print_validation_error(warn)
            warn = warn.next
        }
    }
}

// Get summary string
fn val_get_summary(result: *ValidationResult): *int8 {
    var buf: *int8 = mem_alloc(256) as *int8
    
    if result.is_valid {
        str_copy(buf, "[OK] Validation passed")
    } else {
        str_copy(buf, "[ERROR] Validation failed: ")
        var err_str: *int8 = int_to_str(result.error_count)
        str_cat(buf, err_str)
        str_cat(buf, " errors, ")
        mem_free(err_str)
        
        var warn_str: *int8 = int_to_str(result.warning_count)
        str_cat(buf, warn_str)
        str_cat(buf, " warnings")
        mem_free(warn_str)
    }
    
    return buf
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

// String copy (helper)
fn str_copy(dst: *int8, src: *int8): void {
    if dst == null || src == null {
        return
    }
    var i: int64 = 0
    while src[i] != 0 {
        dst[i] = src[i]
        i = i + 1
    }
    dst[i] = 0
}

// Check if module is valid (quick check)
fn val_is_valid_module(module: *NIRModule): bool {
    var result: ValidationResult
    val_result_init(result)
    return validate_module(module, &result)
}

// Count total errors in result
fn val_total_errors(result: *ValidationResult): int64 {
    return result.error_count
}

// Count total warnings in result
fn val_total_warnings(result: *ValidationResult): int64 {
    return result.warning_count
}

// Check if has any errors
fn val_has_errors(result: *ValidationResult): bool {
    return result.error_count > 0
}

// Check if has any warnings
fn val_has_warnings(result: *ValidationResult): bool {
    return result.warning_count > 0
}

// ========================================
// INTEGRATION WITH NIR CONVERTER
// ========================================

// Validate NIR module after conversion
fn validate_nir_output(module: *NIRModule): bool {
    var result: ValidationResult
    val_result_init(result)
    
    var validator: NIRValidator
    val_init(validator)
    val_validate_module(validator, module, &result)
    
    if !result.is_valid {
        print("NIR validation failed:\n")
        val_print_report(result)
        return false
    }
    
    return true
}

// Validate and report errors
fn validate_and_report(module: *NIRModule): bool {
    var result: ValidationResult
    val_result_init(result)
    
    if validate_module(module, &result) {
        print("[OK] NIR module is valid\n")
        return true
    } else {
        print("[ERROR] NIR module validation failed\n")
        val_print_report(result)
        return false
    }
}

// ========================================
// EXPORT PUBLIC API
// ========================================

// Public validation function - main entry point
fn nir_validate(module: *NIRModule): bool {
    return validate_nir_output(module)
}

// Validate with custom options
fn nir_validate_with_options(module: *NIRModule, strict_ssa: bool, 
                             require_single_exit: bool, result: *ValidationResult): bool {
    var validator: NIRValidator
    val_init(validator)
    val_set_strict_ssa(validator, strict_ssa)
    val_set_require_single_exit(validator, require_single_exit)
    val_validate_module(validator, module, result)
    return result.is_valid
}

// Get error list
fn nir_get_errors(result: *ValidationResult): *ValidationError {
    return result.errors
}

// Get warning list
fn nir_get_warnings(result: *ValidationResult): *ValidationError {
    return result.warnings
}

// ========================================
// END OF VALIDATOR.NC
// ========================================
// Total: ~40KB
// Features:
//   - Type checking pass
//   - SSA validation pass
//   - Control flow validation pass
//   - Error detection and reporting
//   - Integration with nir_converter.nc
// ========================================