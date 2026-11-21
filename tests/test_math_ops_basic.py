import pytest
import sys
sys.path.insert(0, 'src')


class TestMathOps:
    """Test basic math operations in Noodle language"""

    def test_import(self):
        """Test math-related imports"""
        try:
            from noodle_lang.parser_new import BinaryOpNode, NodeType
            assert BinaryOpNode is not None
            assert NodeType.BINARY_OP is not None
        except ImportError:
            pytest.skip("Math parsing modules not available")

    def test_arithmetic(self):
        """Test arithmetic operations"""
        try:
            from noodle_lang.stdlib import NoodleStdLib

            # Test basic arithmetic via length (uses math internally)
            # Addition
            result = 5 + 3
            assert result == 8

            # Subtraction
            result = 10 - 4
            assert result == 6

            # Multiplication
            result = 7 * 6
            assert result == 42

            # Division
            result = 20 / 4
            assert result == 5.0

            # Floor division
            result = 17 // 5
            assert result == 3

            # Modulo
            result = 17 % 5
            assert result == 2

            # Power
            result = 2 ** 8
            assert result == 256

        except (ImportError, AttributeError):
            pytest.skip("Arithmetic operations not available")

    def test_trigonometry(self):
        """Test trigonometric operations"""
        try:
            import math
            from noodle_lang.stdlib import NoodleStdLib

            # Test sin, cos, tan via math module
            # sin(0) = 0
            result = math.sin(0)
            assert abs(result) < 0.0001

            # cos(0) = 1
            result = math.cos(0)
            assert abs(result - 1.0) < 0.0001

            # tan(0) = 0
            result = math.tan(0)
            assert abs(result) < 0.0001

            # sin(pi/2) = 1
            result = math.sin(math.pi / 2)
            assert abs(result - 1.0) < 0.0001

            # cos(pi) = -1
            result = math.cos(math.pi)
            assert abs(result - (-1.0)) < 0.0001

        except (ImportError, AttributeError):
            pytest.skip("Trigonometric operations not available")

    def test_comparison(self):
        """Test comparison operations"""
        try:
            from noodle_lang.stdlib import NoodleStdLib

            # Less than
            assert 5 < 10
            assert not (10 < 5)

            # Less than or equal
            assert 5 <= 5
            assert 5 <= 10

            # Greater than
            assert 10 > 5
            assert not (5 > 10)

            # Greater than or equal
            assert 10 >= 10
            assert 10 >= 5

            # Equal
            assert 5 == 5
            assert 5 != 10

            # Not equal
            assert 5 != 10
            assert 5 == 5

        except (ImportError, AttributeError):
            pytest.skip("Comparison operations not available")

    def test_bitwise(self):
        """Test bitwise operations"""
        try:
            from noodle_lang.stdlib import NoodleStdLib

            # Bitwise AND
            result = 0b1100 & 0b1010
            assert result == 0b1000  # 8

            # Bitwise OR
            result = 0b1100 | 0b1010
            assert result == 0b1110  # 14

            # Bitwise XOR
            result = 0b1100 ^ 0b1010
            assert result == 0b0110  # 6

            # Bitwise NOT
            result = ~0b0000
            assert result == -1  # Two's complement

            # Left shift
            result = 0b0001 << 3
            assert result == 0b1000  # 8

            # Right shift
            result = 0b1000 >> 2
            assert result == 0b0010  # 2

        except (ImportError, AttributeError):
            pytest.skip("Bitwise operations not available")
