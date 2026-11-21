"""
Tests for NIR Generator
"""

import pytest
from noodlecore.nir.generator import NIRBuilder, NIRGenerator
from noodlecore.nir.parser import Function, Block, PrimitiveType


class TestNIRBuilder:
    """Test NIR builder."""

    def test_build_simple_function(self):
        """Test building a simple function."""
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
        assert "%a" in nir_code
        assert "%b" in nir_code
        assert "add %a, %b" in nir_code
        assert "ret %result" in nir_code

    def test_build_tensor_op(self):
        """Test building tensor operations."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("matmul", [("%A", "tensor"), ("%B", "tensor")], "tensor")
            .block("entry")
            .tensor("matmul", ["%A", "%B"], "%C")
            .ret("%C")
            .generate()
        )

        assert "tensor.matmul" in nir_code

    def test_build_call(self):
        """Test building function calls."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("compute", [("%x", "i32")], "i32")
            .block("entry")
            .call("helper", ["%x"], "%result")
            .ret("%result")
            .generate()
        )

        assert "call @helper" in nir_code

    def test_build_branch(self):
        """Test building branches."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("abs", [("%n", "i32")], "i32")
            .block("entry")
            .br("end")
            .block("end")
            .ret("%n")
            .generate()
        )

        assert "br end" in nir_code

    def test_build_conditional_branch(self):
        """Test building conditional branches."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("select", [("%cond", "bool")], "i32")
            .block("entry")
            .br_cond("%cond", "then", "else")
            .block("then")
            .ret("1")
            .block("else")
            .ret("0")
            .generate()
        )

        assert "br (" in nir_code or "br %cond" in nir_code


class TestNIRGenerator:
    """Test NIR generator."""

    def test_generate_function(self):
        """Test generating function code."""
        func = Function(
            name="test",
            params=[("%x", PrimitiveType("i32"))],
            return_type=PrimitiveType("i32"),
            blocks=[
                Block("entry", [])
            ]
        )

        generator = NIRGenerator()
        code = generator.generate_function(func)

        assert "define @test" in code
        assert "entry:" in code


class TestNIRBuilderFluent:
    """Test fluent builder API."""

    def test_chained_operations(self):
        """Test chaining multiple operations."""
        builder = NIRBuilder()

        module = (
            builder
            .function("compute", [("%x", "i32"), ("%y", "i32")], "i32")
            .block("entry")
            .binary("mul", "%x", "%y", "%prod")
            .binary("add", "%prod", "10", "%result")
            .ret("%result")
            .build()
        )

        assert len(module.functions) == 1
        assert module.functions[0].name == "compute"

    def test_multiple_functions(self):
        """Test building multiple functions."""
        builder = NIRBuilder()

        nir_code = (
            builder
            .function("add", [("%a", "i32"), ("%b", "i32")], "i32")
            .block("entry")
            .binary("add", "%a", "%b", "%r")
            .ret("%r")
            .function("sub", [("%a", "i32"), ("%b", "i32")], "i32")
            .block("entry")
            .binary("sub", "%a", "%b", "%r")
            .ret("%r")
            .generate()
        )

        assert "define @add" in nir_code
        assert "define @sub" in nir_code


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
