"""
NIR (Noodle Intermediate Representation) Performance Benchmarks

Benchmarks for:
- Parse speed (lexer + parser)
- Optimization speed (constant folding, DCE, CSE)
- LLVM generation speed
- Memory usage

Run with: python -m pytest tests/benchmarks/bench_nir.py -v --benchmark-only
Or standalone: python tests/benchmarks/bench_nir.py
"""

import pytest
import time
import sys
import os
import tracemalloc
from dataclasses import dataclass

# Add src to path
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '../../src'))

from noodlecore.nir import (
    # Lexer
    NIRLexer,
    NIRParser,
    parse_nir,
    tokenize_nir,

    # Generator
    NIRBuilder,
    NIROptimizer,
    optimize_module,
    ConstantFoldingPass,
    DeadCodeEliminationPass,
    CommonSubexpressionEliminationPass,

    # LLVM Generator
    generate_llvm_ir,
)


@dataclass
class BenchmarkResult:
    """Store benchmark results"""
    name: str
    time_ms: float
    ops: int = 1
    memory_kb: float = 0.0

    @property
    def ops_per_sec(self) -> float:
        return self.ops / (self.time_ms / 1000) if self.time_ms > 0 else 0


class BenchmarkRecorder:
    """Record and report benchmark results"""
    results: list[BenchmarkResult] = []

    @classmethod
    def record(cls, name: str, time_ms: float, ops: int = 1, memory_kb: float = 0.0):
        cls.results.append(BenchmarkResult(name, time_ms, ops, memory_kb))

    @classmethod
    def report(cls):
        print("\n" + "=" * 80)
        print("NIR PERFORMANCE BENCHMARK RESULTS")
        print("=" * 80)
        print(f"{'Benchmark':<50} {'Time (ms)':>10} {'Ops/sec':>12} {'Memory (KB)':>12}")
        print("-" * 80)
        for r in cls.results:
            print(f"{r.name:<50} {r.time_ms:>10.2f} {r.ops_per_sec:>12,.0f} {r.memory_kb:>12.1f}")
        print("=" * 80)

    @classmethod
    def clear(cls):
        cls.results = []


# ============================================================================
# Sample NIR Code Generators
# ============================================================================

def generate_simple_function(num_params: int = 2) -> str:
    """Generate a simple NIR function with arithmetic"""
    params = ", ".join([f"i32 %p{i}" for i in range(num_params)])
    nir = f"""define @simple_fn({params}) -> i32 {{
entry:
    %t1 = add %p0, %p1
    %t2 = mul %t1, 2
    ret %t2
}}
"""
    return nir


def generate_complex_function(num_ops: int = 100) -> str:
    """Generate a complex NIR function with many operations"""
    lines = [
        "define @complex_fn(i32 %a, i32 %b, i32 %c) -> i32 {",
        "entry:"
    ]

    # Generate a chain of operations
    prev = "%a"
    for i in range(num_ops):
        op = "add" if i % 2 == 0 else "mul"
        operand = "%b" if i % 3 == 0 else "%c"
        lines.append(f"    %t{i} = {op} {prev}, {operand}")
        prev = f"%t{i}"

    lines.append(f"    ret {prev}")
    lines.append("}")

    return "\n".join(lines)


def generate_multi_function_module(num_functions: int = 10) -> str:
    """Generate a module with multiple functions"""
    functions = []
    for fn_idx in range(num_functions):
        fn_code = f"""define @func_{fn_idx}(i32 %x, i32 %y) -> i32 {{
entry:
    %t1 = add %x, %y
    %t2 = mul %t1, {fn_idx + 1}
    ret %t2
}}
"""
        functions.append(fn_code)

    return "\n".join(functions)


def generate_function_with_constants() -> str:
    """Generate a function with constant folding opportunities"""
    return """define @const_fold(i32 %x) -> i32 {
entry:
    %c1 = add 5, 3
    %c2 = mul %c1, 2
    %c3 = add 10, 20
    %c4 = mul %c3, %c2
    %result = add %x, %c4
    ret %result
}
"""


def generate_function_with_dead_code() -> str:
    """Generate a function with dead code"""
    return """define @dead_code(i32 %x) -> i32 {
entry:
    %used1 = add %x, 1
    %dead1 = add 10, 20
    %dead2 = mul %dead1, 3
    %dead3 = sub %dead2, 5
    %used2 = mul %used1, 2
    ret %used2
}
"""


def generate_function_with_cse() -> str:
    """Generate a function with common subexpression opportunities"""
    return """define @cse_test(i32 %a, i32 %b) -> i32 {
entry:
    %x1 = add %a, %b
    %x2 = add %a, %b
    %x3 = mul %x1, 2
    %x4 = add %a, %b
    %x5 = mul %x4, 3
    %result = add %x3, %x5
    ret %result
}
"""


def generate_tensor_operations_function() -> str:
    """Generate a function with tensor operations for LLVM IR"""
    return """define @tensor_ops() -> void {
entry:
    %t1 = tensor.new<f32, [100, 100]>
    %t2 = tensor.new<f32, [100, 100]>
    %t3 = tensor.matmul %t1, %t2
    %t4 = tensor.relu %t3
    ret void
}
"""


def generate_ai_operations_function() -> str:
    """Generate a function with AI operations"""
    return """define @ai_ops() -> void {
entry:
    %q = tensor.new<f32, [64, 128]>
    %k = tensor.new<f32, [64, 128]>
    %v = tensor.new<f32, [64, 128]>
    %attn = attn.scaled_dot %q, %k, %v
    %norm = norm.layer %attn, %gamma, %beta
    %act = act.relu %norm
    ret void
}
"""


# ============================================================================
# Parse Speed Benchmarks
# ============================================================================

class TestLexerBenchmarks:
    """Benchmark NIR lexer performance"""

    def test_benchmark_lexer_simple(self, benchmark):
        """Benchmark lexing a simple function"""
        source = generate_simple_function()

        def lex():
            lexer = NIRLexer(source)
            return lexer.tokenize()

        benchmark(lex)
        BenchmarkRecorder.record('Lexer: Simple function', benchmark.stats.mean * 1000)

    def test_benchmark_lexer_complex(self, benchmark):
        """Benchmark lexing a complex function (100 ops)"""
        source = generate_complex_function(100)

        def lex():
            lexer = NIRLexer(source)
            return lexer.tokenize()

        benchmark(lex)
        BenchmarkRecorder.record('Lexer: Complex function (100 ops)', benchmark.stats.mean * 1000, 100)

    def test_benchmark_lexer_multi_function(self, benchmark):
        """Benchmark lexing a module with 50 functions"""
        source = generate_multi_function_module(50)

        def lex():
            lexer = NIRLexer(source)
            return lexer.tokenize()

        benchmark(lex)
        BenchmarkRecorder.record('Lexer: 50 functions module', benchmark.stats.mean * 1000, 50)


class TestParserBenchmarks:
    """Benchmark NIR parser performance"""

    def test_benchmark_parser_simple(self, benchmark):
        """Benchmark parsing a simple function"""
        source = generate_simple_function()

        def parse():
            return parse_nir(source)

        result = benchmark(parse)
        BenchmarkRecorder.record('Parser: Simple function', benchmark.stats.mean * 1000)
        assert result is not None

    def test_benchmark_parser_complex(self, benchmark):
        """Benchmark parsing a complex function (100 ops)"""
        source = generate_complex_function(100)

        def parse():
            return parse_nir(source)

        result = benchmark(parse)
        BenchmarkRecorder.record('Parser: Complex function (100 ops)', benchmark.stats.mean * 1000, 100)
        assert result is not None

    def test_benchmark_parser_multi_function(self, benchmark):
        """Benchmark parsing a module with 50 functions"""
        source = generate_multi_function_module(50)

        def parse():
            return parse_nir(source)

        result = benchmark(parse)
        BenchmarkRecorder.record('Parser: 50 functions module', benchmark.stats.mean * 1000, 50)
        assert result is not None


class TestFullParsePipeline:
    """Benchmark full parse pipeline (tokenize + parse)"""

    def test_benchmark_full_parse_small(self, benchmark):
        """Benchmark full parsing of small code"""
        source = generate_simple_function(3)

        def full_parse():
            tokens = tokenize_nir(source)
            parser = NIRParser(tokens)
            return parser.parse_module()

        benchmark(full_parse)
        BenchmarkRecorder.record('Full Parse: Small function', benchmark.stats.mean * 1000)

    def test_benchmark_full_parse_medium(self, benchmark):
        """Benchmark full parsing of medium code (10 functions)"""
        source = generate_multi_function_module(10)

        def full_parse():
            tokens = tokenize_nir(source)
            parser = NIRParser(tokens)
            return parser.parse_module()

        benchmark(full_parse)
        BenchmarkRecorder.record('Full Parse: 10 functions', benchmark.stats.mean * 1000, 10)

    def test_benchmark_full_parse_large(self, benchmark):
        """Benchmark full parsing of large code (100 functions)"""
        source = generate_multi_function_module(100)

        def full_parse():
            tokens = tokenize_nir(source)
            parser = NIRParser(tokens)
            return parser.parse_module()

        benchmark(full_parse)
        BenchmarkRecorder.record('Full Parse: 100 functions', benchmark.stats.mean * 1000, 100)


# ============================================================================
# Optimization Speed Benchmarks
# ============================================================================

class TestOptimizerBenchmarks:
    """Benchmark NIR optimizer performance"""

    def test_benchmark_constant_folding(self, benchmark):
        """Benchmark constant folding pass"""
        source = generate_function_with_constants()
        parse_nir(source)

        optimizer = NIROptimizer()
        optimizer.add_pass(ConstantFoldingPass())

        def run_opt():
            # Need fresh module each time since optimizer modifies in place
            fresh_module = parse_nir(source)
            return optimizer.optimize(fresh_module)

        benchmark(run_opt)
        BenchmarkRecorder.record('Optimizer: Constant folding', benchmark.stats.mean * 1000)

    def test_benchmark_dead_code_elimination(self, benchmark):
        """Benchmark dead code elimination pass"""
        source = generate_function_with_dead_code()

        optimizer = NIROptimizer()
        optimizer.add_pass(DeadCodeEliminationPass())

        def run_opt():
            fresh_module = parse_nir(source)
            return optimizer.optimize(fresh_module)

        benchmark(run_opt)
        BenchmarkRecorder.record('Optimizer: Dead code elimination', benchmark.stats.mean * 1000)

    def test_benchmark_cse(self, benchmark):
        """Benchmark common subexpression elimination"""
        source = generate_function_with_cse()

        optimizer = NIROptimizer()
        optimizer.add_pass(CommonSubexpressionEliminationPass())

        def run_opt():
            fresh_module = parse_nir(source)
            return optimizer.optimize(fresh_module)

        benchmark(run_opt)
        BenchmarkRecorder.record('Optimizer: CSE', benchmark.stats.mean * 1000)

    def test_benchmark_full_optimization_level1(self, benchmark):
        """Benchmark full optimization at level 1"""
        source = generate_complex_function(50)

        def run_opt():
            fresh_module = parse_nir(source)
            return optimize_module(fresh_module, level=1)

        benchmark(run_opt)
        BenchmarkRecorder.record('Optimizer: Full O1 (50 ops)', benchmark.stats.mean * 1000, 50)

    def test_benchmark_full_optimization_level2(self, benchmark):
        """Benchmark full optimization at level 2"""
        source = generate_complex_function(50)

        def run_opt():
            fresh_module = parse_nir(source)
            return optimize_module(fresh_module, level=2)

        benchmark(run_opt)
        BenchmarkRecorder.record('Optimizer: Full O2 (50 ops)', benchmark.stats.mean * 1000, 50)

    def test_benchmark_full_optimization_level3(self, benchmark):
        """Benchmark full optimization at level 3"""
        source = generate_complex_function(50)

        def run_opt():
            fresh_module = parse_nir(source)
            return optimize_module(fresh_module, level=3)

        benchmark(run_opt)
        BenchmarkRecorder.record('Optimizer: Full O3 (50 ops)', benchmark.stats.mean * 1000, 50)


# ============================================================================
# LLVM Generation Speed Benchmarks
# ============================================================================

class TestLLVMGeneratorBenchmarks:
    """Benchmark LLVM IR generation performance"""

    def test_benchmark_llvm_simple_function(self, benchmark):
        """Benchmark LLVM IR generation for simple function"""
        source = generate_simple_function()
        module = parse_nir(source)

        def gen_llvm():
            return generate_llvm_ir(module)

        result = benchmark(gen_llvm)
        BenchmarkRecorder.record('LLVM Gen: Simple function', benchmark.stats.mean * 1000)
        assert 'define' in result

    def test_benchmark_llvm_complex_function(self, benchmark):
        """Benchmark LLVM IR generation for complex function"""
        source = generate_complex_function(100)
        module = parse_nir(source)

        def gen_llvm():
            return generate_llvm_ir(module)

        result = benchmark(gen_llvm)
        BenchmarkRecorder.record('LLVM Gen: Complex function (100 ops)', benchmark.stats.mean * 1000, 100)
        assert 'define' in result

    def test_benchmark_llvm_multi_function(self, benchmark):
        """Benchmark LLVM IR generation for module with 20 functions"""
        source = generate_multi_function_module(20)
        module = parse_nir(source)

        def gen_llvm():
            return generate_llvm_ir(module)

        result = benchmark(gen_llvm)
        BenchmarkRecorder.record('LLVM Gen: 20 functions module', benchmark.stats.mean * 1000, 20)
        assert 'define' in result

    def test_benchmark_llvm_tensor_ops(self, benchmark):
        """Benchmark LLVM IR generation for tensor operations"""
        source = generate_tensor_operations_function()
        module = parse_nir(source)

        def gen_llvm():
            return generate_llvm_ir(module)

        benchmark(gen_llvm)
        BenchmarkRecorder.record('LLVM Gen: Tensor operations', benchmark.stats.mean * 1000)

    def test_benchmark_llvm_ai_ops(self, benchmark):
        """Benchmark LLVM IR generation for AI operations"""
        source = generate_ai_operations_function()
        module = parse_nir(source)

        def gen_llvm():
            return generate_llvm_ir(module)

        benchmark(gen_llvm)
        BenchmarkRecorder.record('LLVM Gen: AI operations', benchmark.stats.mean * 1000)


class TestFullCompilationPipeline:
    """Benchmark full NIR to LLVM IR compilation"""

    def test_benchmark_compile_simple(self, benchmark):
        """Benchmark full compilation of simple function"""
        source = generate_simple_function()

        def compile():
            module = parse_nir(source)
            optimized, _ = optimize_module(module, level=2)
            return generate_llvm_ir(optimized)

        benchmark(compile)
        BenchmarkRecorder.record('Full Compile: Simple function', benchmark.stats.mean * 1000)

    def test_benchmark_compile_medium(self, benchmark):
        """Benchmark full compilation of 10 functions"""
        source = generate_multi_function_module(10)

        def compile():
            module = parse_nir(source)
            optimized, _ = optimize_module(module, level=2)
            return generate_llvm_ir(optimized)

        benchmark(compile)
        BenchmarkRecorder.record('Full Compile: 10 functions', benchmark.stats.mean * 1000, 10)


# ============================================================================
# Memory Usage Benchmarks
# ============================================================================

class TestMemoryBenchmarks:
    """Benchmark memory usage of NIR operations"""

    def test_memory_lexer_large_file(self):
        """Measure memory usage for lexing a large file"""
        source = generate_multi_function_module(100)

        tracemalloc.start()

        lexer = NIRLexer(source)
        lexer.tokenize()

        current, peak = tracemalloc.get_traced_memory()
        tracemalloc.stop()

        memory_kb = peak / 1024
        BenchmarkRecorder.record('Memory: Lexer 100 functions', 0, 0, memory_kb)

        # Should not use more than 10MB for this
        assert peak < 10 * 1024 * 1024

    def test_memory_parser_large_file(self):
        """Measure memory usage for parsing a large file"""
        source = generate_multi_function_module(100)

        tracemalloc.start()

        parse_nir(source)

        current, peak = tracemalloc.get_traced_memory()
        tracemalloc.stop()

        memory_kb = peak / 1024
        BenchmarkRecorder.record('Memory: Parser 100 functions', 0, 0, memory_kb)

        # Should not use more than 20MB for this
        assert peak < 20 * 1024 * 1024

    def test_memory_llvm_generation(self):
        """Measure memory usage for LLVM IR generation"""
        source = generate_multi_function_module(50)
        module = parse_nir(source)

        tracemalloc.start()

        generate_llvm_ir(module)

        current, peak = tracemalloc.get_traced_memory()
        tracemalloc.stop()

        memory_kb = peak / 1024
        BenchmarkRecorder.record('Memory: LLVM gen 50 functions', 0, 0, memory_kb)

        # Should not use more than 20MB for this
        assert peak < 20 * 1024 * 1024

    def test_memory_full_compilation(self):
        """Measure memory usage for full compilation pipeline"""
        source = generate_multi_function_module(50)

        tracemalloc.start()

        module = parse_nir(source)
        optimized, _ = optimize_module(module, level=2)
        generate_llvm_ir(optimized)

        current, peak = tracemalloc.get_traced_memory()
        tracemalloc.stop()

        memory_kb = peak / 1024
        BenchmarkRecorder.record('Memory: Full compile 50 functions', 0, 0, memory_kb)

        # Should not use more than 30MB for this
        assert peak < 30 * 1024 * 1024


# ============================================================================
# Stress Tests
# ============================================================================

class TestStressBenchmarks:
    """Stress tests for NIR components"""

    def test_benchmark_lexer_stress_1000_functions(self, benchmark):
        """Stress test lexer with 1000 functions"""
        source = generate_multi_function_module(1000)

        def lex():
            lexer = NIRLexer(source)
            return lexer.tokenize()

        benchmark(lex)
        BenchmarkRecorder.record('Stress: Lexer 1000 functions', benchmark.stats.mean * 1000, 1000)

    def test_benchmark_parser_stress_500_functions(self, benchmark):
        """Stress test parser with 500 functions"""
        source = generate_multi_function_module(500)

        def parse():
            return parse_nir(source)

        benchmark(parse)
        BenchmarkRecorder.record('Stress: Parser 500 functions', benchmark.stats.mean * 1000, 500)

    def test_benchmark_llvm_stress_200_functions(self, benchmark):
        """Stress test LLVM generator with 200 functions"""
        source = generate_multi_function_module(200)
        module = parse_nir(source)

        def gen():
            return generate_llvm_ir(module)

        benchmark(gen)
        BenchmarkRecorder.record('Stress: LLVM gen 200 functions', benchmark.stats.mean * 1000, 200)


# ============================================================================
# Builder Pattern Benchmarks
# ============================================================================

class TestNIRBuilderBenchmarks:
    """Benchmark NIR builder pattern"""

    def test_benchmark_build_simple_function(self, benchmark):
        """Benchmark building a simple function with NIRBuilder"""
        def build():
            builder = NIRBuilder()
            return (
                builder
                .function("add", [("%a", "i32"), ("%b", "i32")], "i32")
                .block("entry")
                .binary("add", "%a", "%b", "%result")
                .ret("%result")
                .generate()
            )

        result = benchmark(build)
        BenchmarkRecorder.record('Builder: Simple function', benchmark.stats.mean * 1000)
        assert "define @add" in result

    def test_benchmark_build_complex_function(self, benchmark):
        """Benchmark building a complex function with NIRBuilder"""
        def build():
            builder = NIRBuilder()
            builder.function("complex", [("%a", "i32"), ("%b", "i32")], "i32")
            builder.block("entry")

            prev = "%a"
            for i in range(50):
                builder.binary("add", prev, "%b", f"%t{i}")
                prev = f"%t{i}"

            builder.ret(prev)
            return builder.generate()

        benchmark(build)
        BenchmarkRecorder.record('Builder: Complex function (50 ops)', benchmark.stats.mean * 1000, 50)

    def test_benchmark_build_10_functions(self, benchmark):
        """Benchmark building 10 functions with NIRBuilder"""
        def build():
            builder = NIRBuilder()

            for fn_idx in range(10):
                builder.function(f"func_{fn_idx}", [("%x", "i32")], "i32")
                builder.block("entry")
                builder.binary("add", "%x", "1", "%result")
                builder.ret("%result")

            return builder.generate()

        benchmark(build)
        BenchmarkRecorder.record('Builder: 10 functions', benchmark.stats.mean * 1000, 10)


# ============================================================================
# Final Report
# ============================================================================

def test_final_report():
    """Print final benchmark report and validate results"""
    BenchmarkRecorder.report()

    # Assert we have results
    assert len(BenchmarkRecorder.results) > 0, "No benchmarks ran"

    # All benchmarks should complete in reasonable time (< 5 seconds each)
    for r in BenchmarkRecorder.results:
        assert r.time_ms < 5000, f"{r.name} took too long: {r.time_ms}ms"


# ============================================================================
# Standalone Runner
# ============================================================================

def run_standalone():
    """Run benchmarks without pytest-benchmark"""
    print("\n" + "=" * 80)
    print("NIR BENCHMARKS - Standalone Mode")
    print("=" * 80)

    iterations = 10
    results = []

    # Lexer benchmarks
    print("\n[Lexer Benchmarks]")

    source = generate_simple_function()
    times = []
    for _ in range(iterations):
        start = time.perf_counter()
        NIRLexer(source).tokenize()
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('Lexer: Simple function', avg_time))
    print(f"  Simple function: {avg_time:.2f} ms")

    source = generate_complex_function(100)
    times = []
    for _ in range(iterations):
        start = time.perf_counter()
        NIRLexer(source).tokenize()
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('Lexer: Complex function (100 ops)', avg_time))
    print(f"  Complex function (100 ops): {avg_time:.2f} ms")

    # Parser benchmarks
    print("\n[Parser Benchmarks]")

    source = generate_simple_function()
    times = []
    for _ in range(iterations):
        start = time.perf_counter()
        parse_nir(source)
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('Parser: Simple function', avg_time))
    print(f"  Simple function: {avg_time:.2f} ms")

    source = generate_complex_function(100)
    times = []
    for _ in range(iterations):
        start = time.perf_counter()
        parse_nir(source)
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('Parser: Complex function (100 ops)', avg_time))
    print(f"  Complex function (100 ops): {avg_time:.2f} ms")

    # Optimizer benchmarks
    print("\n[Optimizer Benchmarks]")

    source = generate_function_with_constants()
    times = []
    for _ in range(iterations):
        module = parse_nir(source)
        start = time.perf_counter()
        optimize_module(module, level=2)
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('Optimizer: Constant folding', avg_time))
    print(f"  Constant folding: {avg_time:.2f} ms")

    source = generate_function_with_dead_code()
    times = []
    for _ in range(iterations):
        module = parse_nir(source)
        start = time.perf_counter()
        optimize_module(module, level=2)
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('Optimizer: DCE', avg_time))
    print(f"  Dead code elimination: {avg_time:.2f} ms")

    # LLVM generation benchmarks
    print("\n[LLVM Generation Benchmarks]")

    source = generate_simple_function()
    module = parse_nir(source)
    times = []
    for _ in range(iterations):
        start = time.perf_counter()
        generate_llvm_ir(module)
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('LLVM Gen: Simple function', avg_time))
    print(f"  Simple function: {avg_time:.2f} ms")

    source = generate_complex_function(100)
    module = parse_nir(source)
    times = []
    for _ in range(iterations):
        start = time.perf_counter()
        generate_llvm_ir(module)
        times.append((time.perf_counter() - start) * 1000)
    avg_time = sum(times) / len(times)
    results.append(('LLVM Gen: Complex function (100 ops)', avg_time))
    print(f"  Complex function (100 ops): {avg_time:.2f} ms")

    # Memory benchmarks
    print("\n[Memory Benchmarks]")

    source = generate_multi_function_module(100)
    tracemalloc.start()
    NIRLexer(source).tokenize()
    _, peak = tracemalloc.get_traced_memory()
    tracemalloc.stop()
    print(f"  Lexer 100 functions: {peak / 1024:.1f} KB")

    tracemalloc.start()
    parse_nir(source)
    _, peak = tracemalloc.get_traced_memory()
    tracemalloc.stop()
    print(f"  Parser 100 functions: {peak / 1024:.1f} KB")

    # Summary
    print("\n" + "=" * 80)
    print("SUMMARY")
    print("=" * 80)
    print(f"{'Benchmark':<40} {'Avg Time (ms)':>15}")
    print("-" * 80)
    for name, time_ms in results:
        print(f"{name:<40} {time_ms:>15.2f}")
    print("=" * 80)


if __name__ == '__main__':
    # Check if running with pytest
    if '--benchmark-only' in sys.argv or 'pytest' in sys.modules:
        pytest.main([__file__, '-v', '--benchmark-only'])
    else:
        # Run standalone
        run_standalone()
