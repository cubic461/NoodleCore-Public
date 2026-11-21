# NIR - Noodle Intermediate Representation

**Version:** 1.0.0

NIR is the intermediate representation used by the Noodle compiler. It provides a low-level, typed IR optimized for AI/ML workloads.

## Table of Contents

- [Overview](#overview)
- [Quick Start](#quick-start)
- [Architecture](#architecture)
- [Type System](#type-system)
- [Instructions](#instructions)
- [API Reference](#api-reference)
- [Examples](#examples)
- [Error Handling](#error-handling)
- [Performance Tips](#performance-tips)
- [CLI Tool](#cli-tool)

---

## Overview

NIR serves as the central intermediate representation in the Noodle compilation pipeline:

```
Noodle Source Code
       |
       v
   NIR Parser  ---->  NIR AST  ---->  Optimizer
                          |               |
                          v               v
                   LLVM IR Gen      Optimized NIR
                          |               |
                          +-------+-------+
                                  |
                                  v
                          Native Code
```

### Key Features

- **Typed IR**: Strong type system with primitives, tensors, and function types
- **AI/ML Native**: First-class support for tensor operations and AI primitives
- **Optimizable**: Rich optimization passes (constant folding, dead code elimination, CSE)
- **Multi-target**: Generates LLVM IR for native compilation
- **Interpretable**: Direct execution via interpreter for debugging

### Main Components

| Component | Purpose | File |
|-----------|---------|------|
| Lexer | Tokenizes NIR source code | `lexer.py` |
| Parser | Parses NIR into an AST | `parser.py` |
| AST Nodes | Abstract Syntax Tree definitions | `ast.py` |
| Type System | Type checking and inference | `types.py` |
| Generator | Generates NIR from higher-level ASTs | `generator.py` |
| Optimizer | Optimization passes for NIR | `optimizer.py` |
| LLVM Generator | Converts NIR to LLVM IR | `llvm_generator.py` |
| Interpreter | Direct NIR execution | `interpreter.py` |
| Validator | SSA and control flow validation | `validator.py` |
| Runtime | Runtime stubs for execution | `runtime.py` |
| CLI | Command-line interface | `cli.py` |

---

## Quick Start

### Installation

```python
from noodlecore.nir import (
    parse_nir, 
    tokenize_nir,
    optimize_module,
    generate_llvm_ir,
    NIRBuilder,
    compile_to_llvm
)
```

### Basic Example: Parse and Compile

```python
from noodlecore.nir import parse_nir, optimize_module, generate_llvm_ir

source = '''
define @add(%x: i32, %y: i32) -> i32 {
    entry:
        %result = add %x, %y
        ret %result
}
'''

# Parse
module = parse_nir(source)

# Optimize (level 0-3)
optimized, stats = optimize_module(module, level=2)

# Generate LLVM IR
llvm_ir = generate_llvm_ir(optimized)
print(llvm_ir)
```

### One-Shot Compilation

```python
from noodlecore.nir import compile_to_llvm

llvm_ir = compile_to_llvm(source, optimize=True, opt_level=2)
```

### Build NIR Programmatically

```python
from noodlecore.nir import NIRBuilder

builder = NIRBuilder()

# Define function: @square(%x: f32) -> f32
builder.function("square", [("%x", "f32")], "f32")
builder.block("entry")
builder.binary("mul", "%x", "%x", "%result")
builder.ret("%result")

# Generate NIR code
nir_code = builder.generate()
print(nir_code)
```

Output:
```nir
define @square(%x: f32) -> f32 {
  entry:
    %result = mul %x, %x
    ret %result
}
```

---

## Architecture

### Compilation Pipeline

```
+------------------+     +----------------+     +------------------+
| Noodle Source    | --> | NIR Generator  | --> | NIR Optimizer    |
+------------------+     +----------------+     +------------------+
                                                        |
                        +-------------------------------+
                        |
                        v
+------------------+     +----------------+     +------------------+
| LLVM IR          | <-- | LLVM Generator | <-- | Optimized NIR    |
+------------------+     +----------------+     +------------------+
        |
        v
+------------------+
| Native Code      |
| (via llc/clang)  |
+------------------+
```

### Optimization Passes

| Pass | Level | Description |
|------|-------|-------------|
| Constant Folding | 1+ | Evaluate constant expressions at compile time |
| Dead Code Elimination | 1+ | Remove unused instructions |
| Common Subexpression Elimination | 2+ | Eliminate redundant computations |
| Multiple Iterations | 3 | Run passes until no changes |

---

## Type System

### Primitive Types

```
i8, i16, i32, i64    - Integer types (signed)
f16, f32, f64        - Floating-point types
bool                  - Boolean type (i1 internally)
```

### Tensor Types

```
tensor<f32, [3, 4]>      - 3x4 tensor of floats (static shape)
tensor<i32, [?, ?]>      - 2D tensor with dynamic dimensions
tensor<f32, [batch, seq, 768]>  - Named symbolic dimensions
```

### Function Types

```
fn(i32, i32) -> i32                          - Binary function
fn(tensor<f32, [?, ?]>) -> tensor<f32, [?, ?]>  - Tensor transformer
```

### Type Checking

```python
from noodlecore.nir import parse_nir, type_check_module, TypeChecker

module = parse_nir(source)

# Quick check
success, errors = type_check_module(module)
if not success:
    for error in errors:
        print(f"Error: {error}")

# Detailed checking
checker = TypeChecker()
result = checker.check_module(module)
print(result.report())
```

---

## Instructions

### Arithmetic Operations

```nir
%result = add %a, %b     ; Addition
%result = sub %a, %b     ; Subtraction
%result = mul %a, %b     ; Multiplication
%result = div %a, %b     ; Division
%result = mod %a, %b     ; Modulo
```

### Comparison Operations

```nir
%cond = icmp.eq %a, %b   ; Equal
%cond = icmp.ne %a, %b   ; Not equal
%cond = icmp.gt %a, %b   ; Greater than
%cond = icmp.lt %a, %b   ; Less than
%cond = icmp.ge %a, %b   ; Greater or equal
%cond = icmp.le %a, %b   ; Less or equal
```

### Memory Operations

```nir
%ptr = alloc i32         ; Allocate memory for i32
%val = load %ptr         ; Load from memory
store %ptr, %val         ; Store to memory
```

### Control Flow

```nir
br label                 ; Unconditional branch
br.cond %cond, true_label, false_label  ; Conditional branch
%result = call @func(%arg1, %arg2)  ; Function call
ret %value               ; Return from function
```

### Tensor Operations

```nir
%t = tensor.new [3, 4]           ; Create tensor
%result = tensor.matmul %a, %b   ; Matrix multiplication
%activated = tensor.relu %x      ; ReLU activation
%added = tensor.add_bias %x, %bias  ; Add bias
```

### AI Operations

```nir
; Attention
%out = attn.scaled_dot %q, %k, %v           ; Scaled dot attention
%out = attn.multi_head %q, %k, %v, %heads   ; Multi-head attention

; Normalization
%out = norm.layer %x, %gamma, %beta         ; Layer normalization
%out = norm.batch %x, %gamma, %beta         ; Batch normalization
%out = norm.rms %x, %weight                 ; RMSNorm

; Activations
%out = act.relu %x                          ; ReLU
%out = act.gelu %x                          ; GELU
%out = act.silu %x                          ; SiLU/Swish
%out = act.softmax %x, dim=-1               ; Softmax
%out = act.sigmoid %x                       ; Sigmoid
%out = act.tanh %x                          ; Tanh
```

---

## API Reference

### Parsing

```python
from noodlecore.nir import (
    NIRLexer,      # Low-level tokenizer
    NIRParser,     # Parser for NIR source
    parse_nir,     # Convenience: source -> module
    tokenize_nir,  # Convenience: source -> tokens
)

# Quick parse
module = parse_nir(source)

# Step-by-step
lexer = NIRLexer(source)
tokens = lexer.tokenize()
parser = NIRParser(tokens)
module = parser.parse_module()
```

### Code Generation

```python
from noodlecore.nir import (
    NIRBuilder,     # Builder pattern for NIR
    NIRGenerator,   # Generate NIR code from AST
    generate_nir,   # Convenience function
)

# Builder pattern
builder = NIRBuilder()
builder.function("add", [("%x", "i32"), ("%y", "i32")], "i32")
builder.block("entry")
builder.binary("add", "%x", "%y", "%result")
builder.ret("%result")
nir_code = builder.generate()

# From existing module
nir_code = generate_nir(module)
```

### Optimization

```python
from noodlecore.nir import (
    NIROptimizer,
    ConstantFoldingPass,
    DeadCodeEliminationPass,
    CommonSubexpressionEliminationPass,
    optimize_module,
    create_optimizer,
)

# Quick optimization
optimized, stats = optimize_module(module, level=2)
print(f"Constants folded: {stats.constants_folded}")
print(f"Dead code removed: {stats.dead_code_removed}")

# Custom pipeline
optimizer = NIROptimizer()
optimizer.add_pass(ConstantFoldingPass())
optimizer.add_pass(DeadCodeEliminationPass())
optimizer.add_pass(CommonSubexpressionEliminationPass())
optimized, stats = optimizer.optimize(module)
```

### LLVM IR Generation

```python
from noodlecore.nir import LLVMIRGenerator, generate_llvm_ir

# Quick generation
llvm_ir = generate_llvm_ir(module)

# With options
generator = LLVMIRGenerator(target_triple="x86_64-pc-linux-gnu")
llvm_ir = generator.generate(module)
```

### Validation

```python
from noodlecore.nir import validate_module, NIRValidator

# Quick validation
is_valid, errors = validate_module(module)

# Detailed validation
validator = NIRValidator(strict_ssa=True)
result = validator.validate(module)
print(result.report())

# Check specific error codes
if result.has_error_code("SSA_MULTIPLE_DEFS"):
    print("SSA violations detected")
```

### Interpretation

```python
from noodlecore.nir import NIRInterpreter

# Create interpreter
interpreter = NIRInterpreter(debug=True, trace=True)

# Execute source
result = interpreter.execute(source)

# Or execute parsed module
result = interpreter.execute_module(module)

# Get statistics
print(interpreter.stats)
```

---

## Examples

### Example 1: Matrix Multiplication

```nir
; Standard matrix multiplication
define @matmul(%a: tensor<f32, [?, ?]>, %b: tensor<f32, [?, ?]>) -> tensor<f32, [?, ?]> {
entry:
  %result = tensor.matmul %a, %b
  ret %result
}
```

Python API:

```python
from noodlecore.nir import NIRBuilder

builder = NIRBuilder()
builder.function("matmul", 
    [("%a", "tensor<f32, [?, ?]>"), ("%b", "tensor<f32, [?, ?]>")], 
    "tensor<f32, [?, ?]>")
builder.block("entry")
builder.tensor("matmul", ["%a", "%b"], "%result")
builder.ret("%result")

print(builder.generate())
```

### Example 2: Dense Neural Network Layer

```nir
; Linear layer: output = ReLU(input @ weights + bias)
define @dense_layer(
    %input: tensor<f32, [?, 128]>, 
    %weights: tensor<f32, [128, 64]>,
    %bias: tensor<f32, [64]>
) -> tensor<f32, [?, 64]> {
entry:
  %linear = tensor.matmul %input, %weights
  %biased = tensor.add_bias %linear, %bias
  %output = tensor.relu %biased
  ret %output
}
```

### Example 3: Multi-Head Attention Block

```nir
; Full multi-head attention with projection
define @attention_block(
    %x: tensor<f32, [batch, seq, d_model]>,
    %wq: tensor<f32, [d_model, d_model]>,
    %wk: tensor<f32, [d_model, d_model]>,
    %wv: tensor<f32, [d_model, d_model]>,
    %wo: tensor<f32, [d_model, d_model]>,
    %num_heads: i32
) -> tensor<f32, [batch, seq, d_model]> {
entry:
  ; Project Q, K, V
  %q = tensor.matmul %x, %wq
  %k = tensor.matmul %x, %wk
  %v = tensor.matmul %x, %wv
  
  ; Multi-head attention
  %attn_out = attn.multi_head %q, %k, %v, %num_heads
  
  ; Output projection
  %output = tensor.matmul %attn_out, %wo
  ret %output
}
```

### Example 4: Loop with Accumulator

```nir
; Sum from 1 to n
define @sum_to_n(%n: i32) -> i32 {
entry:
  %sum = alloc i32
  store %sum, 0
  %i = alloc i32
  store %i, 1
  br loop

loop:
  %i_val = load %i
  %cond = icmp.le %i_val, %n
  br.cond %cond, loop_body, loop_exit

loop_body:
  %sum_val = load %sum
  %new_sum = add %sum_val, %i_val
  store %sum, %new_sum
  %i_next = add %i_val, 1
  store %i, %i_next
  br loop

loop_exit:
  %result = load %sum
  ret %result
}
```

### Example 5: Conditional with Multiple Branches

```nir
; Clamp value between bounds
define @clamp(%value: i32, %low: i32, %high: i32) -> i32 {
entry:
  %below_low = icmp.lt %value, %low
  br.cond %below_low, return_low, check_high

check_high:
  %above_high = icmp.gt %value, %high
  br.cond %above_high, return_high, return_value

return_low:
  ret %low

return_high:
  ret %high

return_value:
  ret %value
}
```

### Example 6: Optimization in Action

```python
from noodlecore.nir import parse_nir, optimize_module, generate_llvm_ir

source = '''
define @compute(%x: i32, %y: i32) -> i32 {
  entry:
    %a = add 5, 3           ; Will be folded to 8
    %b = add %x, 0          ; Will be simplified to %x
    %c = mul %a, 2          ; Will be folded to 16
    %unused = add 1, 2      ; Will be removed (dead code)
    %result = add %c, %b
    ret %result
}
'''

module = parse_nir(source)

print("=== Before Optimization ===")
print(module)

optimized, stats = optimize_module(module, level=2)

print("\n=== After Optimization ===")
print(optimized)

print("\n=== Statistics ===")
print(f"Constants folded: {stats.constants_folded}")
print(f"Instructions simplified: {stats.instructions_simplified}")
print(f"Dead code removed: {stats.dead_code_removed}")
print(f"CSE eliminated: {stats.cse_eliminated}")
```

Output:
```
=== Before Optimization ===
define @compute(%x: i32, %y: i32) -> i32 {
  entry:
    %a = add 5, 3
    %b = add %x, 0
    %c = mul %a, 2
    %unused = add 1, 2
    %result = add %c, %b
    ret %result
}

=== After Optimization ===
define @compute(%x: i32, %y: i32) -> i32 {
  entry:
    %result = add 16, %x
    ret %result
}

=== Statistics ===
Constants folded: 3
Instructions simplified: 1
Dead code removed: 1
CSE eliminated: 0
```

---

## Error Handling

### Exception Hierarchy

```
NIRError (base)
|-- LexerError          -- Tokenization failures
|-- ParseError          -- Syntax errors
|-- TypeCheckError      -- Type system violations
|   |-- TypeMismatchError
|   |-- IncompatibleTypesError
|   |-- UndefinedVariableError
|   |-- UndefinedFunctionError
|   |-- ArgumentCountError
|   |-- InferenceError
|-- ValidationError     -- SSA/CFG validation failures
|-- NIRRuntimeError     -- Execution errors
|   |-- TensorOperationError
|   |-- MemoryOperationError
|   |-- AIOperationError
|   |-- UnsupportedOperationError
|-- NIRInterpreterError -- Interpreter failures
    |-- UndefinedRegisterError
    |-- UndefinedFunctionError
    |-- UndefinedBlockError
    |-- DivisionByZeroError
    |-- StackOverflowError
```

### Common Errors and Solutions

#### Type Mismatch

```python
from noodlecore.nir import parse_nir, TypeMismatchError

try:
    module = parse_nir('''
        define @bad(%x: i32, %y: f32) -> i32 {
        entry:
            %result = add %x, %y  ; Type mismatch!
            ret %result
        }
    ''')
except TypeMismatchError as e:
    print(f"Type error: {e}")
    # Fix: Ensure both operands have the same type
```

#### Undefined Variable

```python
from noodlecore.nir import parse_nir, UndefinedVariableError

try:
    module = parse_nir('''
        define @bad() -> i32 {
        entry:
            %result = add %x, %y  ; %x and %y not defined!
            ret %result
        }
    ''')
except UndefinedVariableError as e:
    print(f"Undefined: {e}")
    # Fix: Define variables before use or add parameters
```

#### SSA Violation

```python
from noodlecore.nir import parse_nir, validate_module

module = parse_nir('''
    define @bad(%x: i32) -> i32 {
    entry:
        %x = add %x, 1  ; Re-defining %x violates SSA!
        ret %x
    }
''')

is_valid, errors = validate_module(module)
if not is_valid:
    for err in errors:
        if err.code == "SSA_MULTIPLE_DEFS":
            print(f"SSA error: {err.message}")
            # Fix: Use a different register name for the result
```

#### Division by Zero

```python
from noodlecore.nir import NIRInterpreter, DivisionByZeroError

interpreter = NIRInterpreter()

try:
    result = interpreter.execute('''
        define @bad() -> i32 {
        entry:
            %result = div 1, 0  ; Division by zero!
            ret %result
        }
    ''')
except DivisionByZeroError as e:
    print(f"Runtime error: {e}")
    # Fix: Check divisor before division
```

### Safe Error Handling Pattern

```python
from noodlecore.nir import (
    parse_nir,
    type_check_module,
    validate_module,
    optimize_module,
    generate_llvm_ir,
    NIRLexerError,
    NIRParserError,
    TypeCheckError,
    ValidationError,
)

def compile_nir_safely(source: str) -> tuple[str, list[str]]:
    """
    Compile NIR source to LLVM IR with comprehensive error handling.
    
    Returns:
        (llvm_ir, warnings) on success
        ("", [errors]) on failure
    """
    errors = []
    warnings = []
    
    try:
        # 1. Parse
        module = parse_nir(source)
    except NIRLexerError as e:
        errors.append(f"Lexer error: {e}")
        return "", errors
    except NIRParserError as e:
        errors.append(f"Parse error: {e}")
        return "", errors
    
    # 2. Type check
    success, type_errors = type_check_module(module)
    if not success:
        for err in type_errors:
            errors.append(f"Type error: {err}")
        return "", errors
    
    # 3. Validate
    is_valid, validation_result = validate_module(module)
    if not is_valid:
        for err in validation_result.errors:
            errors.append(f"Validation error [{err.code}]: {err.message}")
        for warn in validation_result.warnings:
            warnings.append(f"Warning [{warn.code}]: {warn.message}")
        
        if validation_result.errors:
            return "", errors
    
    # 4. Optimize
    optimized, stats = optimize_module(module, level=2)
    if stats.constants_folded > 0:
        warnings.append(f"Optimized: {stats.constants_folded} constants folded")
    if stats.dead_code_removed > 0:
        warnings.append(f"Optimized: {stats.dead_code_removed} dead instructions removed")
    
    # 5. Generate LLVM IR
    llvm_ir = generate_llvm_ir(optimized)
    
    return llvm_ir, warnings
```

### Validation Error Codes

| Code | Severity | Description |
|------|----------|-------------|
| `SSA_MULTIPLE_DEFS` | Error | Variable defined multiple times |
| `SSA_UNDEFINED_USE` | Error | Use of undefined variable |
| `BLOCK_UNREACHABLE` | Warning | Block not reachable from entry |
| `BLOCK_NO_TERMINATOR` | Error | Block missing terminator instruction |
| `FUNC_NO_ENTRY` | Error | Function has no entry block |
| `TYPE_MISMATCH` | Error | Operand types don't match |
| `ARG_COUNT_MISMATCH` | Error | Wrong number of arguments |

---

## Performance Tips

### 1. Use Optimal Optimization Level

```python
# Development: Fast compilation, some optimization
optimized, _ = optimize_module(module, level=1)

# Production: Full optimization, slower compilation
optimized, _ = optimize_module(module, level=3)
```

**Optimization levels:**
- **Level 0**: No optimization (fastest compilation)
- **Level 1**: Basic (constant folding, DCE)
- **Level 2**: Standard (+ CSE) - **recommended for most cases**
- **Level 3**: Aggressive (multiple iterations)

### 2. Batch Operations

```python
# BAD: Multiple parse calls
for source in sources:
    module = parse_nir(source)
    llvm = generate_llvm_ir(module)

# GOOD: Parse all, then optimize and generate
modules = [parse_nir(s) for s in sources]
optimized = [optimize_module(m, level=2)[0] for m in modules]
llvm_ir = [generate_llvm_ir(o) for o in optimized]
```

### 3. Reuse Builders

```python
# BAD: New builder for each function
for name, params in functions:
    builder = NIRBuilder()
    builder.function(name, params, "i32")
    # ...

# GOOD: Reuse builder, call reset()
builder = NIRBuilder()
for name, params in functions:
    builder.reset()
    builder.function(name, params, "i32")
    # ...
```

### 4. Use Type Inference Caching

```python
from noodlecore.nir import TypeInferrer, TypeEnvironment

# GOOD: Reuse environment for related functions
env = TypeEnvironment()
inferrer = TypeInferrer()

for module in modules:
    inferrer.infer_module(module, env)
```

### 5. Minimize Memory Allocations in Hot Paths

```nir
; BAD: Allocate inside loop
define @process(%n: i32) -> i32 {
entry:
  %i = alloc i32
  store %i, 0
  br loop
loop:
  %temp = alloc i32    ; Allocated every iteration!
  ; ...
}

; GOOD: Pre-allocate outside loop
define @process(%n: i32) -> i32 {
entry:
  %i = alloc i32
  %temp = alloc i32    ; Allocated once
  store %i, 0
  br loop
loop:
  ; ...
}
```

### 6. Use Fused Operations

```nir
; BAD: Separate operations
%c = tensor.matmul %a, %b
%output = tensor.relu %c

; GOOD: Fused operation (when available)
%output = tensor.fused_matmul_relu %a, %b
```

### 7. Prefer Static Shapes Over Dynamic

```nir
; SLOWER: Dynamic shapes require runtime dispatch
%x: tensor<f32, [?, ?]>

; FASTER: Static shapes enable compile-time optimization
%x: tensor<f32, [1024, 768]>
```

### 8. Profile Before Optimizing

```python
import time

def time_compilation(source: str, level: int) -> float:
    start = time.perf_counter()
    module = parse_nir(source)
    optimized, stats = optimize_module(module, level=level)
    llvm_ir = generate_llvm_ir(optimized)
    return time.perf_counter() - start

# Test different optimization levels
for level in range(4):
    t = time_compilation(source, level)
    print(f"Level {level}: {t:.3f}s")
```

### 9. Use the Interpreter for Debugging

```python
# Development: Use interpreter for detailed tracing
interpreter = NIRInterpreter(debug=True, trace=True)
result = interpreter.execute(source)
print(f"Instructions: {interpreter.stats['instructions_executed']}")
print(f"Tensor ops: {interpreter.stats['tensor_ops']}")

# Production: Use LLVM compilation
llvm_ir = compile_to_llvm(source, optimize=True)
```

### 10. Cache Compiled Modules

```python
from functools import lru_cache

@lru_cache(maxsize=128)
def compile_cached(source_hash: str, source: str) -> str:
    """Cache compiled LLVM IR by source hash."""
    return compile_to_llvm(source, optimize=True)

# Compute hash of source
import hashlib
source_hash = hashlib.md5(source.encode()).hexdigest()
llvm_ir = compile_cached(source_hash, source)
```

---

## CLI Tool

NIR includes a command-line interface for common operations:

### Compile NIR to LLVM IR

```bash
python -m noodlecore.nir.cli compile input.nir -o output.ll
python -m noodlecore.nir.cli compile input.nir --optimize -O2 -o output.ll
```

### Validate NIR

```bash
python -m noodlecore.nir.cli validate input.nir
python -m noodlecore.nir.cli validate input.nir --strict
```

### Interpret NIR

```bash
python -m noodlecore.nir.cli run input.nir
python -m noodlecore.nir.cli run input.nir --debug --trace
```

### Optimize NIR

```bash
python -m noodlecore.nir.cli optimize input.nir -O2 -o optimized.nir
```

### Get Information

```bash
python -m noodlecore.nir.cli info input.nir
python -m noodlecore.nir.cli info input.nir --json
```

---

## Token Types Reference

| Token | Description | Example |
|-------|-------------|---------|
| `INTEGER` | Integer literal | `42`, `-7` |
| `FLOAT` | Floating-point literal | `3.14`, `1e-5` |
| `STRING` | String literal | `"hello"` |
| `IDENTIFIER` | Identifier name | `func`, `entry` |
| `%` | Register prefix | `%result` |
| `@` | Global symbol prefix | `@main` |
| `->` | Arrow (return type) | `-> i32` |
| `define` | Function definition | `define @func(...)` |
| `ret` | Return statement | `ret %value` |
| `br` | Branch instruction | `br label` |
| `call` | Function call | `call @func(%arg)` |
| `alloc` | Memory allocation | `alloc i32` |
| `load` | Load from memory | `load %ptr` |
| `store` | Store to memory | `store %ptr, %val` |
| `tensor` | Tensor operations | `tensor.matmul` |
| `attn` | Attention operations | `attn.scaled_dot` |
| `norm` | Normalization operations | `norm.layer` |
| `act` | Activation functions | `act.relu` |

---

## Notes

- NIR is designed as an internal IR; users typically interact with higher-level Noodle syntax
- The runtime module provides stubs; real backends (PyTorch, TensorFlow) can replace these
- Type inference is unification-based and handles dynamic tensor dimensions
- LLVM IR generation produces human-readable LLVM assembly

---

## License

Part of the Noodle Language project.
