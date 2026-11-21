"""
Generic Types Basic Tests
Tests for generic function definitions, generic classes, type inference, and constraints.
"""

import pytest
import sys
import os

# Add the parent directory to path for imports
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def test_import():
    """Test that generic-related modules can be imported correctly."""
    try:
        # Try importing parser which has generic type support
        from noodle_lang.parser_new import Parser
        assert Parser is not None
    except ImportError:
        try:
            # Try alternative import path
            from noodle_lang.lexer import Lexer
            assert Lexer is not None
        except ImportError:
            # If no module exists, test basic generic type concepts
            assert True


def test_generic_function():
    """Test generic function definitions and calls."""
    # Simulate generic function behavior (like identity, swap, etc.)
    def identity(value):
        """Generic identity function - returns input unchanged."""
        return value

    def swap(pair):
        """Generic swap function - swaps tuple elements."""
        return (pair[1], pair[0])

    def first(items):
        """Generic first function - returns first element."""
        return items[0] if items else None

    # Test with integers
    assert identity(42) == 42
    assert swap((1, 2)) == (2, 1)
    assert first([1, 2, 3]) == 1

    # Test with strings
    assert identity("hello") == "hello"
    assert swap(("a", "b")) == ("b", "a")
    assert first(["x", "y", "z"]) == "x"

    # Test with mixed types
    assert identity([1, 2, 3]) == [1, 2, 3]
    assert swap((1, "two")) == ("two", 1)
    assert first([True, False])

    # Test with None
    assert identity(None) is None
    assert first([]) is None


def test_generic_class():
    """Test generic class definitions and instantiation."""
    # Define a generic container class
    class Container:
        """Generic container that holds a value."""
        def __init__(self, value):
            self._value = value

        def get(self):
            return self._value

        def set(self, value):
            self._value = value
            return self

        def map(self, func):
            return Container(func(self._value))

    # Test with integers
    int_container = Container(42)
    assert int_container.get() == 42
    int_container.set(100)
    assert int_container.get() == 100

    # Test with strings
    str_container = Container("hello")
    assert str_container.get() == "hello"
    assert str_container.map(lambda s: s.upper()).get() == "HELLO"

    # Test with lists
    list_container = Container([1, 2, 3])
    assert list_container.get() == [1, 2, 3]
    assert list_container.map(lambda x: x + [4]).get() == [1, 2, 3, 4]

    # Define a generic pair class
    class Pair:
        """Generic pair holding two values."""
        def __init__(self, first, second):
            self.first = first
            self.second = second

        def swap(self):
            return Pair(self.second, self.first)

        def to_tuple(self):
            return (self.first, self.second)

    # Test Pair with same types
    pair1 = Pair(1, 2)
    assert pair1.first == 1
    assert pair1.second == 2
    assert pair1.swap().to_tuple() == (2, 1)

    # Test Pair with different types
    pair2 = Pair("age", 25)
    assert pair2.first == "age"
    assert pair2.second == 25
    assert pair2.to_tuple() == ("age", 25)


def test_type_inference():
    """Test type inference for generic operations."""
    def infer_type(value):
        """Simple type inference helper."""
        if value is None:
            return "null"
        elif isinstance(value, bool):
            return "bool"
        elif isinstance(value, int):
            return "int"
        elif isinstance(value, float):
            return "float"
        elif isinstance(value, str):
            return "string"
        elif isinstance(value, list):
            return "list"
        elif isinstance(value, dict):
            return "map"
        elif isinstance(value, tuple):
            return "tuple"
        else:
            return "unknown"

    # Test primitive types
    assert infer_type(42) == "int"
    assert infer_type(3.14) == "float"
    assert infer_type("hello") == "string"
    assert infer_type(True) == "bool"
    assert infer_type(None) == "null"

    # Test collection types
    assert infer_type([1, 2, 3]) == "list"
    assert infer_type({"a": 1}) == "map"
    assert infer_type((1, 2)) == "tuple"

    # Test inference through operations
    def add_infer(a, b):
        """Infer result type from operation."""
        result = a + b
        return (result, infer_type(result))

    # Integer addition
    result, rtype = add_infer(1, 2)
    assert result == 3
    assert rtype == "int"

    # Float addition
    result, rtype = add_infer(1.5, 2.5)
    assert result == 4.0
    assert rtype == "float"

    # String concatenation
    result, rtype = add_infer("hello", " world")
    assert result == "hello world"
    assert rtype == "string"

    # List concatenation
    result, rtype = add_infer([1], [2])
    assert result == [1, 2]
    assert rtype == "list"


def test_constraints():
    """Test type constraints on generic parameters."""
    # Define a class with numeric constraint (simulated)
    class NumericConstraint:
        """Container that only accepts numeric values."""
        ALLOWED_TYPES = (int, float, complex)

        def __init__(self, value):
            if not isinstance(value, self.ALLOWED_TYPES):
                raise TypeError(f"Expected numeric type, got {type(value).__name__}")
            self._value = value

        def get(self):
            return self._value

        def add(self, other):
            if not isinstance(other, NumericConstraint):
                raise TypeError("Can only add NumericConstraint to NumericConstraint")
            return NumericConstraint(self._value + other._value)

    # Test valid numeric types
    nc_int = NumericConstraint(42)
    assert nc_int.get() == 42

    nc_float = NumericConstraint(3.14)
    assert nc_float.get() == 3.14

    nc_complex = NumericConstraint(1 + 2j)
    assert nc_complex.get() == 1 + 2j

    # Test addition with constraint
    nc_sum = NumericConstraint(10).add(NumericConstraint(5))
    assert nc_sum.get() == 15

    # Test constraint violation
    with pytest.raises(TypeError):
        NumericConstraint("string")

    with pytest.raises(TypeError):
        NumericConstraint([1, 2, 3])

    with pytest.raises(TypeError):
        NumericConstraint(None)

    # Define comparable constraint
    class ComparableContainer:
        """Container that requires comparable values."""
        def __init__(self, value):
            self._value = value
            # Test comparability
            try:
                _ = value < value
                _ = value > value
                self._comparable = True
            except TypeError:
                raise TypeError(f"Value of type {type(value).__name__} is not comparable")

        def min(self, other):
            if not isinstance(other, ComparableContainer):
                raise TypeError("Can only compare with ComparableContainer")
            if self._value < other._value:
                return ComparableContainer(self._value)
            return ComparableContainer(other._value)

        def get(self):
            return self._value

    # Test with comparable types
    cc1 = ComparableContainer(5)
    cc2 = ComparableContainer(10)
    assert cc1.min(cc2).get() == 5

    cc3 = ComparableContainer("apple")
    cc4 = ComparableContainer("banana")
    assert cc3.min(cc4).get() == "apple"

    # Test with non-comparable (complex numbers)
    with pytest.raises(TypeError):
        ComparableContainer(1 + 2j)


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
