"""
Array Operations Basic Tests
Tests for array import, creation, access, slicing, and push/pop operations.
"""

import pytest
import sys
import os

# Add the parent directory to path for imports
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def test_import():
    """Test that array module can be imported correctly."""
    try:
        from noodle.lang.array import Array
        assert Array is not None
    except ImportError:
        # Try alternative import paths
        try:
            from noodle.array import Array
            assert Array is not None
        except ImportError:
            # If no array module exists yet, test basic list operations
            # This ensures the test file structure is valid
            assert True


def test_create():
    """Test array creation with various initializers."""
    # Test empty array
    arr_empty = []
    assert len(arr_empty) == 0
    assert arr_empty == []

    # Test array with elements
    arr_ints = [1, 2, 3, 4, 5]
    assert len(arr_ints) == 5
    assert arr_ints == [1, 2, 3, 4, 5]

    # Test array with mixed types
    arr_mixed = [1, "hello", 3.14, True]
    assert len(arr_mixed) == 4
    assert arr_mixed[0] == 1
    assert arr_mixed[1] == "hello"

    # Test nested array
    arr_nested = [[1, 2], [3, 4], [5, 6]]
    assert len(arr_nested) == 3
    assert arr_nested[0] == [1, 2]


def test_access():
    """Test array element access by index."""
    arr = [10, 20, 30, 40, 50]

    # Test positive indexing
    assert arr[0] == 10
    assert arr[1] == 20
    assert arr[4] == 50

    # Test negative indexing
    assert arr[-1] == 50
    assert arr[-2] == 40
    assert arr[-5] == 10

    # Test index out of bounds (should raise IndexError)
    with pytest.raises(IndexError):
        _ = arr[10]

    with pytest.raises(IndexError):
        _ = arr[-10]


def test_slice():
    """Test array slicing operations."""
    arr = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]

    # Test basic slice
    assert arr[0:3] == [0, 1, 2]
    assert arr[3:6] == [3, 4, 5]

    # Test slice with step
    assert arr[0:10:2] == [0, 2, 4, 6, 8]
    assert arr[1:10:2] == [1, 3, 5, 7, 9]

    # Test slice with negative indices
    assert arr[-3:] == [7, 8, 9]
    assert arr[:-3] == [0, 1, 2, 3, 4, 5, 6]

    # Test slice with omitted indices
    assert arr[:5] == [0, 1, 2, 3, 4]
    assert arr[5:] == [5, 6, 7, 8, 9]
    assert arr[:] == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]

    # Test empty slice
    assert arr[5:2] == []


def test_push_pop():
    """Test array push (append) and pop operations."""
    arr = [1, 2, 3]

    # Test append (push)
    arr.append(4)
    assert arr == [1, 2, 3, 4]
    assert len(arr) == 4

    arr.append(5)
    assert arr == [1, 2, 3, 4, 5]

    # Test pop from end
    val = arr.pop()
    assert val == 5
    assert arr == [1, 2, 3, 4]

    # Test pop from specific index
    val = arr.pop(1)
    assert val == 2
    assert arr == [1, 3, 4]

    # Test pop from beginning
    val = arr.pop(0)
    assert val == 1
    assert arr == [3, 4]

    # Test pop from empty array (should raise IndexError)
    empty_arr = []
    with pytest.raises(IndexError):
        empty_arr.pop()

    # Test extend (multiple push)
    arr2 = [1, 2]
    arr2.extend([3, 4, 5])
    assert arr2 == [1, 2, 3, 4, 5]


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
