"""
NIR JIT Test Suite

Tests for the JIT prototype implementation.
Run with: python -m pytest nir_jit_test.py -v
"""

import pytest
import sys

# Check if llvmlite is available
try:
    from llvmlite import binding as llvm

    LLVM_AVAILABLE = True
except ImportError:
    LLVM_AVAILABLE = False

# Skip all tests if LLVM not available
pytestmark = pytest.mark.skipif(not LLVM_AVAILABLE, reason="llvmlite not installed")

from prototype import (
    NIRJITPrototype,
    JITCompilationError,
    FunctionNotFoundError,
    create_jit,
    compile_jit,
    execute_jit,
)


class TestNIRJITBasic:
    """Basic JIT functionality tests."""

    def test_create_jit(self):
        """Test JIT creation."""
        jit = NIRJITPrototype(opt_level=2)
        assert jit is not None
        assert jit.opt_level == 2
        assert len(jit.functions) == 0

    def test_create_jit_with_debug(self):
        """Test JIT creation with debug mode."""
        jit = NIRJITPrototype(opt_level=2, debug=True)
        assert jit.debug is True

    @pytest.mark.parametrize("opt_level", [0, 1, 2, 3])
    def test_optimization_levels(self, opt_level):
        """Test different optimization levels."""
        jit = NIRJITPrototype(opt_level=opt_level)
        assert jit.opt_level == opt_level


class TestNIRJITCompilation:
    """JIT compilation tests."""

    @pytest.fixture
    def simple_add_source(self):
        """Simple add function NIR source."""
        return """
        define @add(%x: i64, %y: i64) -> i64 {
        entry:
            %result = add %x, %y
            ret %result
        }
        """

    @pytest.fixture
    def multi_function_source(self):
        """Multiple functions NIR source."""
        return """
        define @add(%x: i64, %y: i64) -> i64 {
        entry:
            %result = add %x, %y
            ret %result
        }

        define @sub(%x: i64, %y: i64) -> i64 {
        entry:
            %result = sub %x, %y
            ret %result
        }

        define @mul(%x: i64, %y: i64) -> i64 {
        entry:
            %result = mul %x, %y
            ret %result
        }
        """

    def test_compile_simple_function(self, simple_add_source):
        """Test compiling a simple function."""
        jit = NIRJITPrototype()
        compiled = jit.add_module(simple_add_source)

        assert "add" in compiled
        assert len(compiled) == 1

    def test_compile_multiple_functions(self, multi_function_source):
        """Test compiling multiple functions."""
        jit = NIRJITPrototype()
        compiled = jit.add_module(multi_function_source)

        assert "add" in compiled
        assert "sub" in compiled
        assert "mul" in compiled
        assert len(compiled) == 3

    def test_compile_invalid_syntax(self):
        """Test that invalid syntax raises error."""
        jit = NIRJITPrototype()

        with pytest.raises(JITCompilationError):
            jit.add_module("this is not valid NIR")

    def test_compile_empty_module(self):
        """Test compiling empty module."""
        jit = NIRJITPrototype()

        # Empty module should compile (no functions)
        compiled = jit.add_module("")
        assert len(compiled) == 0


class TestNIRJITExecution:
    """JIT execution tests."""

    @pytest.fixture
    def jit(self):
        """Create JIT instance for tests."""
        return NIRJITPrototype(opt_level=2)

    def test_execute_add(self, jit):
        """Test executing add function."""
        source = """
        define @add(%x: i64, %y: i64) -> i64 {
        entry:
            %result = add %x, %y
            ret %result
        }
        """

        jit.add_module(source)
        result = jit.call("add", 10, 20)

        assert result == 30

    def test_execute_mul(self, jit):
        """Test executing mul function."""
        source = """
        define @mul(%x: i64, %y: i64) -> i64 {
        entry:
            %result = mul %x, %y
            ret %result
        }
        """

        jit.add_module(source)
        result = jit.call("mul", 6, 7)

        assert result == 42

    def test_execute_sub(self, jit):
        """Test executing sub function."""
        source = """
        define @sub(%x: i64, %y: i64) -> i64 {
        entry:
            %result = sub %x, %y
            ret %result
        }
        """

        jit.add_module(source)
        result = jit.call("sub", 100, 37)

        assert result == 63

    def test_execute_function_not_found(self, jit):
        """Test calling non-existent function."""
        source = """
        define @exists() -> i64 {
        entry:
            ret 0
        }
        """

        jit.add_module(source)

        with pytest.raises(FunctionNotFoundError):
            jit.call("does_not_exist")

    def test_execute_multiple_times(self, jit):
        """Test executing function multiple times."""
        source = """
        define @double(%x: i64) -> i64 {
        entry:
            %result = mul %x, 2
            ret %result
        }
        """

        jit.add_module(source)

        for i in range(10):
            result = jit.call("double", i)
            assert result == i * 2


class TestNIRJITConstants:
    """Tests for constant folding and optimization."""

    def test_constant_folding(self):
        """Test that constants are folded."""
        source = """
        define @constant_fold() -> i64 {
        entry:
            %a = add 5, 3
            %b = mul %a, 2
            ret %b
        }
        """

        jit = NIRJITPrototype(opt_level=2)
        jit.add_module(source)

        # Result should be (5 + 3) * 2 = 16
        result = jit.call("constant_fold")
        assert result == 16

    def test_constant_comparison(self):
        """Test constant comparison folding."""
        source = """
        define @compare() -> i64 {
        entry:
            %a = add 10, 10
            ret %a
        }
        """

        jit = NIRJITPrototype(opt_level=2)
        jit.add_module(source)
        result = jit.call("compare")
        assert result == 20


class TestNIRJITConvenience:
    """Tests for convenience functions."""

    def test_create_jit_function(self):
        """Test create_jit convenience function."""
        jit = create_jit(opt_level=2)
        assert jit is not None
        assert jit.opt_level == 2

    def test_compile_jit_function(self):
        """Test compile_jit convenience function."""
        source = """
        define @add(%x: i64, %y: i64) -> i64 {
        entry:
            %result = add %x, %y
            ret %result
        }
        """

        jit = compile_jit(source)
        result = jit.call("add", 15, 25)

        assert result == 40

    def test_execute_jit_function(self):
        """Test execute_jit convenience function."""
        source = """
        define @multiply(%x: i64, %y: i64) -> i64 {
        entry:
            %result = mul %x, %y
            ret %result
        }
        """

        result = execute_jit(source, entry="multiply", args=(7, 8))
        assert result == 56


class TestNIRJITStats:
    """Tests for JIT statistics."""

    def test_stats_after_compilation(self):
        """Test stats after compilation."""
        source = """
        define @test(%x: i64) -> i64 {
        entry:
            ret %x
        }
        """

        jit = NIRJITPrototype()
        jit.add_module(source)

        stats = jit.get_stats()

        assert stats["modules_compiled"] == 1
        assert stats["functions_compiled"] == 1
        assert stats["compilation_time"] > 0

    def test_stats_after_execution(self):
        """Test stats after execution."""
        source = """
        define @test(%x: i64) -> i64 {
        entry:
            ret %x
        }
        """

        jit = NIRJITPrototype()
        jit.add_module(source)

        # Execute multiple times
        for i in range(5):
            jit.call("test", i)

        stats = jit.get_stats()

        assert stats["total_executions"] >= 5


class TestNIRJITClear:
    """Tests for JIT cache clearing."""

    def test_clear_removes_functions(self):
        """Test that clear removes all compiled functions."""
        source = """
        define @test() -> i64 {
        entry:
            ret 42
        }
        """

        jit = NIRJITPrototype()
        jit.add_module(source)

        assert len(jit.functions) == 1

        jit.clear()

        assert len(jit.functions) == 0
        assert len(jit.modules) == 0


# Run tests if executed directly
if __name__ == "__main__":
    if not LLVM_AVAILABLE:
        print("llvmlite not installed, skipping tests")
        print("Install with: pip install llvmlite>=0.40.0")
        sys.exit(0)

    pytest.main([__file__, "-v"])
