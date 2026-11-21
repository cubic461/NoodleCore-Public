"""
Integration tests for NIR Pipeline

Tests the complete: Source → NIR → Optimized NIR → LLVM IR
"""

import pytest
from noodlecore.nir.parser import parse_nir
from noodlecore.nir.generator import NIRBuilder, generate_nir
from noodlecore.nir.optimizer import create_optimizer
from noodlecore.nir.llvm_generator import LLVMIRGenerator
from noodlecore.nir.adapter import adapt_module  # Import adapter


class TestNIRPipeline:
    """Test the complete NIR pipeline."""

    def test_build_and_generate(self):
        """Test building NIR programmatically."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("add", [("%a", "i32"), ("%b", "i32")], "i32")
            .block("entry")
            .binary("add", "%a", "%b", "%result")
            .ret("%result")
            .generate()
        )

        assert "define @add" in nir_code
        assert "add %a, %b" in nir_code
        assert "ret %result" in nir_code

    def test_parse_and_regenerate(self):
        """Test parsing NIR and regenerating it."""
        source = """
        define @multiply(%x: i32, %y: i32) -> i32 {
        entry:
            %result = mul %x, %y
            ret %result
        }
        """

        # Parse
        module = parse_nir(source)
        assert len(module.functions) == 1

        # Regenerate
        output = generate_nir(module)
        assert "define @multiply" in output
        assert "mul %x, %y" in output

    def test_constant_folding(self):
        """Test that constant folding works."""
        source = """
        define @compute() -> i32 {
        entry:
            %a = add 2, 3
            %b = mul %a, 4
            ret %b
        }
        """

        # Parse
        parser_module = parse_nir(source)

        # Adapt to optimizer AST
        module = adapt_module(parser_module)

        # Optimize
        optimizer = create_optimizer(level=1)  # -O1
        optimized, stats = optimizer.optimize(module)

        # Should fold 2 + 3 = 5
        assert stats.instructions_removed > 0

    def test_dead_code_elimination(self):
        """Test that dead code is eliminated."""
        source = """
        define @dead_code() -> i32 {
        entry:
            %unused1 = add 1, 2
            %unused2 = mul %unused1, 3
            %used = add 10, 20
            ret %used
        }
        """

        # Parse
        parser_module = parse_nir(source)

        # Adapt to optimizer AST
        module = adapt_module(parser_module)

        # Optimize
        optimizer = create_optimizer(level=2)  # -O2 includes DCE
        optimized, stats = optimizer.optimize(module)

        # Should remove unused1 and unused2
        assert stats.instructions_removed >= 2

    def test_llvm_generation(self):
        """Test LLVM IR generation."""
        source = """
        define @simple(%n: i32) -> i32 {
        entry:
            %doubled = add %n, %n
            ret %doubled
        }
        """

        # Parse
        parser_module = parse_nir(source)

        # Adapt to optimizer AST
        module = adapt_module(parser_module)

        # Generate LLVM IR
        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)

        # Check LLVM IR structure
        assert "define i32 @simple" in llvm_ir
        assert "%n" in llvm_ir
        assert "add i32" in llvm_ir
        assert "ret i32" in llvm_ir

    def test_full_pipeline(self):
        """Test complete pipeline: Build → Optimize → LLVM."""
        builder = NIRBuilder()

        # Build NIR
        parser_module = (
            builder
            .function("compute", [("%x", "i32"), ("%y", "i32")], "i32")
            .block("entry")
            .binary("mul", "%x", "%y", "%product")
            .binary("add", "%product", "10", "%result")
            .ret("%result")
            .build()
        )

        # Adapt to optimizer AST (builder returns parser AST)
        module = adapt_module(parser_module)

        # Optimize
        optimizer = create_optimizer(level=2)
        optimized, stats = optimizer.optimize(module)

        # Generate LLVM IR
        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(optimized)

        # Verify
        assert "define i32 @compute" in llvm_ir
        assert "ret i32" in llvm_ir


class TestNIRTensorOps:
    """Test tensor operations in NIR."""

    def test_tensor_matmul(self):
        """Test tensor matmul operation."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("matmul", [("%A", "tensor<f32, [?, ?]>"), ("%B", "tensor<f32, [?, ?]>")], "tensor<f32, [?, ?]>")
            .block("entry")
            .tensor("matmul", ["%A", "%B"], "%C")
            .ret("%C")
            .generate()
        )

        assert "tensor.matmul" in nir_code

    def test_tensor_relu(self):
        """Test tensor relu operation."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("relu_fn", [("%X", "tensor<f32, [?, ?]>")], "tensor<f32, [?, ?]>")
            .block("entry")
            .tensor("relu", ["%X"], "%Y")
            .ret("%Y")
            .generate()
        )

        assert "tensor.relu" in nir_code


class TestNIRControlFlow:
    """Test control flow in NIR."""

    def test_conditional_branch(self):
        """Test conditional branch."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("abs", [("%n", "i32")], "i32")
            .block("entry")
            .br_cond("%n", "positive", "negative")
            .block("positive")
            .ret("%n")
            .block("negative")
            .binary("sub", "0", "%n", "%result")
            .ret("%result")
            .generate()
        )

        assert "br (" in nir_code or "br %n" in nir_code


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
