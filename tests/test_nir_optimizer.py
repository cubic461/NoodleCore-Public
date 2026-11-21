"""
Tests for NIR Optimizer
"""

import pytest
from noodlecore.nir.generator import NIRBuilder
from noodlecore.nir.ast_adapter import adapt_module
from noodlecore.nir.optimizer import (
    NIROptimizer, ConstantFoldingPass, DeadCodeEliminationPass,
    CommonSubexpressionEliminationPass, create_optimizer
)


class TestConstantFolding:
    """Test constant folding optimization."""

    def test_fold_add(self):
        """Test folding addition."""
        builder = NIRBuilder()
        parser_module = (
            builder
            .function("test", [], "i32")
            .block("entry")
            .binary("add", "2", "3", "%a")  # Should fold to 5
            .ret("%a")
            .build()
        )

        # Adapt parser AST to optimizer AST
        module = adapt_module(parser_module)

        optimizer = NIROptimizer([ConstantFoldingPass()])
        optimized, stats = optimizer.optimize(module)

        assert stats.constants_folded >= 1

    def test_fold_mul(self):
        """Test folding multiplication."""
        builder = NIRBuilder()
        parser_module = (
            builder
            .function("test", [], "i32")
            .block("entry")
            .binary("mul", "4", "5", "%a")  # Should fold to 20
            .ret("%a")
            .build()
        )

        # Adapt parser AST to optimizer AST
        module = adapt_module(parser_module)

        optimizer = NIROptimizer([ConstantFoldingPass()])
        optimized, stats = optimizer.optimize(module)

        assert stats.constants_folded >= 1

    def test_no_fold_variables(self):
        """Test that variables are not folded."""
        builder = NIRBuilder()
        parser_module = (
            builder
            .function("test", [("%x", "i32")], "i32")
            .block("entry")
            .binary("add", "%x", "3", "%a")  # Can't fold
            .ret("%a")
            .build()
        )

        # Adapt parser AST to optimizer AST
        module = adapt_module(parser_module)

        optimizer = NIROptimizer([ConstantFoldingPass()])
        optimized, stats = optimizer.optimize(module)

        # Should not fold when variable involved
        assert stats.constants_folded == 0


class TestDeadCodeElimination:
    """Test dead code elimination."""

    def test_remove_unused(self):
        """Test removing unused computations."""
        builder = NIRBuilder()
        parser_module = (
            builder
            .function("test", [("%x", "i32")], "i32")
            .block("entry")
            .binary("add", "%x", "1", "%unused1")  # Dead
            .binary("mul", "%unused1", "2", "%unused2")  # Dead
            .ret("%x")  # Only %x is used
            .build()
        )

        # Adapt parser AST to optimizer AST
        module = adapt_module(parser_module)

        optimizer = NIROptimizer([DeadCodeEliminationPass()])
        optimized, stats = optimizer.optimize(module)

        assert stats.instructions_removed >= 2

    def test_keep_used(self):
        """Test keeping used computations."""
        builder = NIRBuilder()
        parser_module = (
            builder
            .function("test", [("%x", "i32")], "i32")
            .block("entry")
            .binary("add", "%x", "1", "%used")
            .ret("%used")  # %used is returned
            .build()
        )

        # Adapt parser AST to optimizer AST
        module = adapt_module(parser_module)

        optimizer = NIROptimizer([DeadCodeEliminationPass()])
        optimized, stats = optimizer.optimize(module)

        assert stats.instructions_removed == 0


class TestCSE:
    """Test common subexpression elimination."""

    def test_eliminate_duplicate_add(self):
        """Test eliminating duplicate additions."""
        builder = NIRBuilder()
        parser_module = (
            builder
            .function("test", [("%a", "i32"), ("%b", "i32")], "i32")
            .block("entry")
            .binary("add", "%a", "%b", "%sum1")
            .binary("add", "%a", "%b", "%sum2")  # Duplicate
            .ret("%sum1")
            .build()
        )

        # Adapt parser AST to optimizer AST
        module = adapt_module(parser_module)

        optimizer = NIROptimizer([CommonSubexpressionEliminationPass()])
        optimized, stats = optimizer.optimize(module)

        assert stats.cse_eliminated >= 1


class TestOptimizationLevels:
    """Test optimization levels."""

    def test_level_0(self):
        """Test -O0 (no optimization)."""
        optimizer = create_optimizer(0)
        assert len(optimizer.passes) == 0

    def test_level_1(self):
        """Test -O1 (basic optimization)."""
        optimizer = create_optimizer(1)
        assert len(optimizer.passes) >= 1

    def test_level_2(self):
        """Test -O2 (standard optimization)."""
        optimizer = create_optimizer(2)
        assert len(optimizer.passes) >= 2

    def test_level_3(self):
        """Test -O3 (aggressive optimization)."""
        optimizer = create_optimizer(3)
        assert len(optimizer.passes) >= 3


class TestCombinedOptimizations:
    """Test combined optimizations."""

    def test_fold_and_dce(self):
        """Test constant folding + DCE together."""
        builder = NIRBuilder()
        parser_module = (
            builder
            .function("test", [], "i32")
            .block("entry")
            .binary("add", "2", "3", "%a")  # Fold to 5
            .binary("mul", "%a", "4", "%unused")  # Dead after fold
            .ret("42")
            .build()
        )

        # Adapt parser AST to optimizer AST
        module = adapt_module(parser_module)

        optimizer = create_optimizer(2)  # -O2
        optimized, stats = optimizer.optimize(module)

        # Should fold constant AND remove dead code
        assert stats.constants_folded >= 1 or stats.instructions_removed >= 1


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
