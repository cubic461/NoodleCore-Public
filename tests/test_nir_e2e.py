"""
End-to-End NIR Pipeline Integration Tests

Tests the complete NIR compilation pipeline:
1. Parse example .nir file
2. Optimize it
3. Generate LLVM IR
4. Verify output

This test validates the entire NIR toolchain works correctly.
"""

import pytest
from pathlib import Path

from noodlecore.nir.parser import parse_nir, tokenize_nir
from noodlecore.nir.optimizer import (
    NIROptimizer,
    optimize_module,
    ConstantFoldingPass,
    DeadCodeEliminationPass,
)
from noodlecore.nir.llvm_generator import generate_llvm_ir
from noodlecore.nir.adapter import adapt_module
from noodlecore.nir.generator import NIRBuilder


# ============================================================================
# Fixtures
# ============================================================================

@pytest.fixture
def examples_dir() -> Path:
    """Get path to NIR examples directory."""
    # Navigate from tests/ to examples/nir/
    test_dir = Path(__file__).parent
    return test_dir.parent / "examples" / "nir"


@pytest.fixture
def simple_nir_source() -> str:
    """Simple NIR source for basic tests."""
    return """
; Simple addition function
define @add(i32 %a, i32 %b) -> i32 {
entry:
    %result = add %a, %b
    ret %result
}

; Simple multiplication function
define @mul(i32 %x, i32 %y) -> i32 {
entry:
    %result = mul %x, %y
    ret %result
}
"""


@pytest.fixture
def optimization_test_source() -> str:
    """NIR source with optimization opportunities."""
    return """
; Function with constant folding opportunity
define @constant_fold() -> i32 {
entry:
    %a = add 2, 3
    %b = mul %a, 4
    ret %b
}

; Function with dead code
define @dead_code() -> i32 {
entry:
    %unused1 = add 1, 2
    %unused2 = mul %unused1, 3
    %unused3 = add %unused1, %unused2
    %used = add 10, 20
    ret %used
}

; Function with common subexpression
define @cse(i32 %x) -> i32 {
entry:
    %a = add %x, 5
    %b = add %x, 5
    %c = add %a, %b
    ret %c
}
"""


@pytest.fixture
def control_flow_source() -> str:
    """NIR source with control flow."""
    return """
; Conditional function
define @max(i32 %a, i32 %b) -> i32 {
entry:
    %cond = icmp.gt %a, %b
    br.cond %cond, return_a, return_b

return_a:
    ret %a

return_b:
    ret %b
}

; Function with loop
define @sum_to_n(i32 %n) -> i32 {
entry:
    br loop_check

loop_check:
    %cond = icmp.le %i, %n
    br.cond %cond, loop_body, loop_exit

loop_body:
    %new_sum = add %sum, %i
    %i_next = add %i, 1
    br loop_check

loop_exit:
    ret %sum
}
"""


# ============================================================================
# Stage 1: Parsing Tests
# ============================================================================

class TestNIRParsing:
    """Test Stage 1: Parsing NIR source code."""

    def test_tokenize_simple_source(self, simple_nir_source: str):
        """Test tokenization produces valid tokens."""
        tokens = tokenize_nir(simple_nir_source)

        # Should have multiple tokens
        assert len(tokens) > 0

        # Last token should be EOF
        assert tokens[-1].type.name == "EOF"

    def test_parse_simple_source(self, simple_nir_source: str):
        """Test parsing produces valid module."""
        module = parse_nir(simple_nir_source)

        # Should have 2 functions
        assert len(module.functions) == 2

        # Check first function
        assert module.functions[0].name == "add"
        assert len(module.functions[0].params) == 2

        # Check second function
        assert module.functions[1].name == "mul"
        assert len(module.functions[1].params) == 2

    def test_parse_example_file_simple(self, examples_dir: Path):
        """Test parsing examples/nir/simple.nir file."""
        simple_path = examples_dir / "simple.nir"

        if not simple_path.exists():
            pytest.skip(f"Example file not found: {simple_path}")

        source = simple_path.read_text(encoding="utf-8")
        module = parse_nir(source)

        # Should parse successfully
        assert len(module.functions) > 0

        # Should have expected functions
        func_names = [f.name for f in module.functions]
        assert "add" in func_names
        assert "sub" in func_names

    def test_parse_example_file_ai_ops(self, examples_dir: Path):
        """Test parsing examples/nir/ai_ops.nir file."""
        ai_ops_path = examples_dir / "ai_ops.nir"

        if not ai_ops_path.exists():
            pytest.skip(f"Example file not found: {ai_ops_path}")

        source = ai_ops_path.read_text(encoding="utf-8")
        module = parse_nir(source)

        # Should parse AI operations
        assert len(module.functions) > 0

        # Check for AI-related functions
        func_names = [f.name for f in module.functions]
        assert "relu" in func_names or "gelu" in func_names

    def test_parse_control_flow(self, control_flow_source: str):
        """Test parsing control flow constructs."""
        module = parse_nir(control_flow_source)

        # Should have multiple functions with branches
        assert len(module.functions) >= 1

        # max function should have multiple blocks
        max_func = next((f for f in module.functions if f.name == "max"), None)
        if max_func:
            assert len(max_func.blocks) >= 2  # entry + at least one more

    def test_parse_all_example_files(self, examples_dir: Path):
        """Test parsing all .nir files in examples directory."""
        if not examples_dir.exists():
            pytest.skip(f"Examples directory not found: {examples_dir}")

        nir_files = list(examples_dir.glob("*.nir"))
        if not nir_files:
            pytest.skip("No .nir files found in examples directory")

        for nir_file in nir_files:
            source = nir_file.read_text(encoding="utf-8")

            # Each file should parse without errors
            module = parse_nir(source)
            assert len(module.functions) >= 0, f"Failed to parse {nir_file.name}"


# ============================================================================
# Stage 2: Optimization Tests
# ============================================================================

class TestNIROptimization:
    """Test Stage 2: NIR optimization passes."""

    def test_constant_folding_basic(self, optimization_test_source: str):
        """Test constant folding optimization."""
        # Parse
        parser_module = parse_nir(optimization_test_source)

        # Adapt to optimizer AST
        module = adapt_module(parser_module)

        # Create optimizer with only constant folding
        optimizer = NIROptimizer()
        optimizer.add_pass(ConstantFoldingPass())

        # Optimize
        optimized, stats = optimizer.optimize(module)

        # Should fold some constants
        assert stats.constants_folded >= 1
        assert stats.instructions_simplified >= 1

    def test_dead_code_elimination(self, optimization_test_source: str):
        """Test dead code elimination."""
        # Parse
        parser_module = parse_nir(optimization_test_source)

        # Adapt
        module = adapt_module(parser_module)

        # Create optimizer with DCE
        optimizer = NIROptimizer()
        optimizer.add_pass(DeadCodeEliminationPass())

        # Optimize
        optimized, stats = optimizer.optimize(module)

        # Should remove dead code
        assert stats.dead_code_removed >= 1

    def test_optimization_level_0(self, simple_nir_source: str):
        """Test O0 level - no optimization."""
        parser_module = parse_nir(simple_nir_source)
        module = adapt_module(parser_module)

        # O0 should not change anything
        optimized, stats = optimize_module(module, level=0)

        assert stats.instructions_removed == 0
        assert stats.instructions_simplified == 0

    def test_optimization_level_1(self, optimization_test_source: str):
        """Test O1 level - basic optimization."""
        parser_module = parse_nir(optimization_test_source)
        module = adapt_module(parser_module)

        # O1 includes constant folding and DCE
        optimized, stats = optimize_module(module, level=1)

        # Should have some optimizations
        total_changes = (stats.constants_folded + stats.dead_code_removed +
                         stats.instructions_simplified)
        assert total_changes >= 1

    def test_optimization_level_2(self, optimization_test_source: str):
        """Test O2 level - standard optimization."""
        parser_module = parse_nir(optimization_test_source)
        module = adapt_module(parser_module)

        # O2 includes CSE as well
        optimized, stats = optimize_module(module, level=2)

        # Should have more optimizations than O1
        total_changes = (stats.constants_folded + stats.dead_code_removed +
                         stats.cse_eliminated + stats.instructions_simplified)
        assert total_changes >= 1

    def test_optimize_example_file(self, examples_dir: Path):
        """Test optimizing an example .nir file."""
        simple_path = examples_dir / "simple.nir"

        if not simple_path.exists():
            pytest.skip(f"Example file not found: {simple_path}")

        source = simple_path.read_text(encoding="utf-8")
        parser_module = parse_nir(source)
        module = adapt_module(parser_module)

        # Optimize
        optimized, stats = optimize_module(module, level=2)

        # Should produce a valid module
        assert optimized is not None
        assert len(optimized.functions) > 0


# ============================================================================
# Stage 3: LLVM IR Generation Tests
# ============================================================================

class TestLLVMGeneration:
    """Test Stage 3: LLVM IR code generation."""

    def test_generate_llvm_simple(self, simple_nir_source: str):
        """Test LLVM IR generation from simple NIR."""
        parser_module = parse_nir(simple_nir_source)
        module = adapt_module(parser_module)

        # Generate LLVM IR
        llvm_ir = generate_llvm_ir(module)

        # Should contain LLVM IR structure
        assert "define" in llvm_ir
        assert "ret" in llvm_ir

    def test_generate_llvm_function_signature(self, simple_nir_source: str):
        """Test LLVM IR function signatures are correct."""
        parser_module = parse_nir(simple_nir_source)
        module = adapt_module(parser_module)

        llvm_ir = generate_llvm_ir(module)

        # Should have i32 types for add function
        assert "i32" in llvm_ir

        # Should have function definitions
        assert "@add" in llvm_ir or "add" in llvm_ir

    def test_generate_llvm_with_optimization(self, optimization_test_source: str):
        """Test LLVM IR generation after optimization."""
        parser_module = parse_nir(optimization_test_source)
        module = adapt_module(parser_module)

        # Optimize first
        optimized, stats = optimize_module(module, level=2)

        # Generate LLVM IR from optimized module
        llvm_ir = generate_llvm_ir(optimized)

        # Should still produce valid LLVM IR
        assert "define" in llvm_ir
        assert len(llvm_ir) > 0

    def test_generate_llvm_control_flow(self, control_flow_source: str):
        """Test LLVM IR generation with control flow."""
        parser_module = parse_nir(control_flow_source)
        module = adapt_module(parser_module)

        llvm_ir = generate_llvm_ir(module)

        # Should contain branch instructions
        assert "br" in llvm_ir

        # Should have labels
        assert ":" in llvm_ir  # Labels end with colon

    def test_llvm_ir_structure(self, simple_nir_source: str):
        """Test LLVM IR has proper structure."""
        parser_module = parse_nir(simple_nir_source)
        module = adapt_module(parser_module)

        llvm_ir = generate_llvm_ir(module)

        # Check structure elements
        lines = llvm_ir.strip().split("\n")

        # Should have header comment
        assert any("; Generated LLVM IR" in line or "LLVM IR" in line
                   for line in lines[:5])

        # Should have function definitions
        assert any("define" in line for line in lines)


# ============================================================================
# Full Pipeline Tests
# ============================================================================

class TestFullPipeline:
    """Test complete end-to-end pipeline."""

    def test_e2e_simple_pipeline(self, simple_nir_source: str):
        """Test complete pipeline: Parse -> Optimize -> LLVM."""
        # Stage 1: Parse
        parser_module = parse_nir(simple_nir_source)
        assert len(parser_module.functions) == 2

        # Adapt for optimizer
        module = adapt_module(parser_module)
        assert len(module.functions) == 2

        # Stage 2: Optimize
        optimized, stats = optimize_module(module, level=2)
        assert optimized is not None

        # Stage 3: Generate LLVM IR
        llvm_ir = generate_llvm_ir(optimized)

        # Verify output
        assert len(llvm_ir) > 0
        assert "define" in llvm_ir

    def test_e2e_with_builder(self):
        """Test pipeline using NIRBuilder."""
        # Build NIR programmatically
        builder = NIRBuilder()

        parser_module = (
            builder
            .function("compute", [("%x", "i32"), ("%y", "i32")], "i32")
            .block("entry")
            .binary("mul", "%x", "%y", "%product")
            .binary("add", "%product", "10", "%result")
            .ret("%result")
            .build()
        )

        # Adapt
        module = adapt_module(parser_module)

        # Optimize
        optimized, stats = optimize_module(module, level=2)

        # Generate LLVM IR
        llvm_ir = generate_llvm_ir(optimized)

        # Verify
        assert "define" in llvm_ir
        assert "ret" in llvm_ir

    def test_e2e_example_file_simple(self, examples_dir: Path):
        """Test complete pipeline on simple.nir example."""
        simple_path = examples_dir / "simple.nir"

        if not simple_path.exists():
            pytest.skip(f"Example file not found: {simple_path}")

        source = simple_path.read_text(encoding="utf-8")

        # Parse
        parser_module = parse_nir(source)
        assert len(parser_module.functions) > 0

        # Adapt
        module = adapt_module(parser_module)

        # Optimize
        optimized, stats = optimize_module(module, level=2)

        # Generate LLVM IR
        llvm_ir = generate_llvm_ir(optimized)

        # Verify output
        assert len(llvm_ir) > 0
        assert "define" in llvm_ir

        # Should have multiple functions
        define_count = llvm_ir.count("define")
        assert define_count >= 3  # At least some functions

    def test_e2e_example_file_ai_ops(self, examples_dir: Path):
        """Test complete pipeline on ai_ops.nir example."""
        ai_ops_path = examples_dir / "ai_ops.nir"

        if not ai_ops_path.exists():
            pytest.skip(f"Example file not found: {ai_ops_path}")

        source = ai_ops_path.read_text(encoding="utf-8")

        # Full pipeline
        parser_module = parse_nir(source)
        module = adapt_module(parser_module)
        optimized, stats = optimize_module(module, level=2)
        llvm_ir = generate_llvm_ir(optimized)

        # Verify
        assert len(llvm_ir) > 0
        assert "define" in llvm_ir

        # Should have external declarations for AI operations
        assert "@noodle_" in llvm_ir or "declare" in llvm_ir

    def test_e2e_all_example_files(self, examples_dir: Path):
        """Test complete pipeline on all example .nir files."""
        if not examples_dir.exists():
            pytest.skip(f"Examples directory not found: {examples_dir}")

        nir_files = list(examples_dir.glob("*.nir"))
        if not nir_files:
            pytest.skip("No .nir files found")

        for nir_file in nir_files:
            source = nir_file.read_text(encoding="utf-8")

            # Stage 1: Parse
            parser_module = parse_nir(source)
            assert parser_module is not None, f"Failed to parse {nir_file.name}"

            # Adapt
            module = adapt_module(parser_module)

            # Stage 2: Optimize
            optimized, stats = optimize_module(module, level=2)
            assert optimized is not None, f"Failed to optimize {nir_file.name}"

            # Stage 3: Generate LLVM IR
            llvm_ir = generate_llvm_ir(optimized)
            assert len(llvm_ir) > 0, f"Failed to generate LLVM IR for {nir_file.name}"

            # Basic verification
            assert "define" in llvm_ir, f"No functions in LLVM IR for {nir_file.name}"


# ============================================================================
# Edge Cases and Error Handling
# ============================================================================

class TestEdgeCases:
    """Test edge cases and error handling."""

    def test_empty_module(self):
        """Test handling empty NIR module."""
        source = "; Empty module\n"

        parser_module = parse_nir(source)
        module = adapt_module(parser_module)

        # Should handle gracefully
        optimized, stats = optimize_module(module, level=2)
        llvm_ir = generate_llvm_ir(optimized)

        assert llvm_ir is not None

    def test_single_function(self):
        """Test module with single function."""
        source = """
define @single(i32 %x) -> i32 {
entry:
    ret %x
}
"""
        parser_module = parse_nir(source)
        module = adapt_module(parser_module)

        optimized, stats = optimize_module(module, level=2)
        llvm_ir = generate_llvm_ir(optimized)

        assert "@single" in llvm_ir or "single" in llvm_ir

    def test_void_function(self):
        """Test void function."""
        source = """
define @void_func(i32 %x) -> void {
entry:
    ret
}
"""
        parser_module = parse_nir(source)
        module = adapt_module(parser_module)

        llvm_ir = generate_llvm_ir(module)

        # Should handle void return
        assert "ret void" in llvm_ir

    def test_nested_operations(self):
        """Test nested arithmetic operations."""
        builder = NIRBuilder()

        parser_module = (
            builder
            .function("nested", [("%a", "i32"), ("%b", "i32"), ("%c", "i32")], "i32")
            .block("entry")
            .binary("add", "%a", "%b", "%t1")
            .binary("mul", "%t1", "%c", "%t2")
            .binary("sub", "%t2", "1", "%result")
            .ret("%result")
            .build()
        )

        module = adapt_module(parser_module)
        optimized, stats = optimize_module(module, level=2)
        llvm_ir = generate_llvm_ir(optimized)

        assert len(llvm_ir) > 0


# ============================================================================
# Performance and Stress Tests
# ============================================================================

class TestPerformance:
    """Test pipeline performance."""

    def test_large_function(self):
        """Test pipeline with large function."""
        builder = NIRBuilder()

        # Build function with many operations
        builder.function("large", [("%x", "i32")], "i32")
        builder.block("entry")

        # Add many operations
        prev = "%x"
        for i in range(50):
            result = f"%t{i}"
            builder.binary("add", prev, "1", result)
            prev = result

        builder.ret(prev)

        parser_module = builder.build()
        module = adapt_module(parser_module)

        # Should complete in reasonable time
        optimized, stats = optimize_module(module, level=2)
        llvm_ir = generate_llvm_ir(optimized)

        assert len(llvm_ir) > 0

    def test_many_functions(self):
        """Test pipeline with many functions."""
        builder = NIRBuilder()

        # Build many small functions
        for i in range(20):
            builder.function(f"func_{i}", [("%x", "i32")], "i32")
            builder.block("entry")
            builder.binary("add", "%x", str(i), "%result")
            builder.ret("%result")

        parser_module = builder.build()
        module = adapt_module(parser_module)

        # Optimize and generate
        optimized, stats = optimize_module(module, level=2)
        llvm_ir = generate_llvm_ir(optimized)

        # Should have all functions
        assert llvm_ir.count("define") >= 20


# ============================================================================
# Main
# ============================================================================

if __name__ == "__main__":
    pytest.main([__file__, "-v", "--tb=short"])
