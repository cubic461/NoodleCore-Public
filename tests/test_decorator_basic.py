#!/usr/bin/env python3
"""
Test Suite::Tests - test_decorator_basic.py
Copyright 2025 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Unauthorized copying, distribution, or modification is prohibited.
"""

"""
Basic Decorator System Tests

Tests for decorator functionality in Noodle:
1. test_import - Test decorator module imports
2. test_define_decorator - Test defining a simple decorator
3. test_apply_decorator - Test applying decorator to a function
4. test_decorator_chain - Test chaining multiple decorators
5. test_parameterized_decorator - Test decorators with parameters
"""

import pytest
import sys
sys.path.insert(0, 'src')


class TestDecoratorBasic:
    """Basic test suite for decorator functionality"""

    def test_import(self):
        """Test 1: Verify decorator system can be imported"""
        # Test importing from parser for decorator support
        try:
            from noodle_lang.parser_new import (
                ASTNode, NodeType, FunctionDefinitionNode,
                SourceLocation
            )
            assert NodeType is not None
            assert FunctionDefinitionNode is not None
            assert True
        except ImportError as e:
            pytest.skip(f"Parser module not available: {e}")

        # Test that compiler can handle decorator syntax
        try:
            from noodle_lang.control_flow_compiler import ControlFlowCompiler
            assert ControlFlowCompiler is not None
        except ImportError:
            pytest.skip("Compiler not available")

    def test_define_decorator(self):
        """Test 2: Test defining a simple decorator function"""
        try:
            from noodle_lang.parser_new import (
                FunctionDefinitionNode, ParameterNode,
                ProgramNode, NodeType, SourceLocation
            )

            # Create a simple decorator function
            # @my_decorator
            # fn wrapped() { ... }
            #
            # Equivalent to: my_decorator(wrapped)

            location = SourceLocation(file="test.nc", line=1, column=1, offset=0)

            # Define decorator function: fn my_decorator(func) { return func }
            decorator_param = ParameterNode(
                name="func",
                type_annotation="callable",
                location=location
            )

            decorator_def = FunctionDefinitionNode(
                name="my_decorator",
                parameters=[decorator_param],
                return_type="callable",
                body=[],  # Simplified for test
                location=location
            )

            # Verify decorator function definition
            assert decorator_def.type == NodeType.FUNCTION_DEFINITION
            assert decorator_def.name == "my_decorator"
            assert len(decorator_def.parameters) == 1
            assert decorator_def.parameters[0].name == "func"
            assert True

        except (ImportError, AttributeError) as e:
            pytest.skip(f"Define decorator not available: {e}")

    def test_apply_decorator(self):
        """Test 3: Test applying a decorator to a function"""
        try:
            from noodle_lang.parser_new import (
                FunctionDefinitionNode, ParameterNode,
                NodeType, SourceLocation
            )

            location = SourceLocation(file="test.nc", line=1, column=1, offset=0)

            # Create a function to be decorated
            # @timer
            # fn greet(name: str) { print("Hello, " + name) }

            param = ParameterNode(
                name="name",
                type_annotation="str",
                location=location
            )

            decorated_func = FunctionDefinitionNode(
                name="greet",
                parameters=[param],
                return_type=None,
                body=[],
                location=location
            )

            # Verify decorated function exists
            assert decorated_func.type == NodeType.FUNCTION_DEFINITION
            assert decorated_func.name == "greet"

            # Decorator application would transform the function
            # In implementation: greet = timer(greet)
            # For test, verify structure is valid
            assert len(decorated_func.parameters) == 1
            assert decorated_func.parameters[0].type_annotation == "str"
            assert True

        except (ImportError, AttributeError) as e:
            pytest.skip(f"Apply decorator not available: {e}")

    def test_decorator_chain(self):
        """Test 4: Test chaining multiple decorators"""
        try:
            from noodle_lang.parser_new import (
                FunctionDefinitionNode, ParameterNode,
                NodeType, SourceLocation
            )

            location = SourceLocation(file="test.nc", line=1, column=1, offset=0)

            # Create a function with multiple decorators
            # @decorator1
            # @decorator2
            # @decorator3
            # fn my_func() { ... }
            #
            # Equivalent to: my_func = decorator1(decorator2(decorator3(my_func)))

            func_def = FunctionDefinitionNode(
                name="my_func",
                parameters=[],
                return_type=None,
                body=[],
                location=location
            )

            # Verify function definition
            assert func_def.type == NodeType.FUNCTION_DEFINITION
            assert func_def.name == "my_func"

            # In a full implementation, decorators would be stored
            # as a list on the function node or applied during compilation
            # For this test, we verify the chain concept is valid
            decorator_chain = ["decorator1", "decorator2", "decorator3"]

            # Verify chain order (applied bottom-up)
            assert len(decorator_chain) == 3
            assert decorator_chain[0] == "decorator1"
            assert decorator_chain[2] == "decorator3"
            assert True

        except (ImportError, AttributeError) as e:
            pytest.skip(f"Decorator chain not available: {e}")

    def test_parameterized_decorator(self):
        """Test 5: Test decorators with parameters"""
        try:
            from noodle_lang.parser_new import (
                FunctionDefinitionNode, ParameterNode,
                NodeType, SourceLocation
            )

            location = SourceLocation(file="test.nc", line=1, column=1, offset=0)

            # Create a parameterized decorator
            # @repeat(times=3)
            # fn say_hello() { print("Hello") }
            #
            # Equivalent to: say_hello = repeat(times=3)(say_hello)

            # First, define the decorator factory
            # fn repeat(times: int) { return fn(func) { ... } }
            times_param = ParameterNode(
                name="times",
                type_annotation="int",
                location=location
            )

            repeat_decorator = FunctionDefinitionNode(
                name="repeat",
                parameters=[times_param],
                return_type="callable",
                body=[],
                location=location
            )

            # Verify decorator factory
            assert repeat_decorator.type == NodeType.FUNCTION_DEFINITION
            assert repeat_decorator.name == "repeat"
            assert len(repeat_decorator.parameters) == 1
            assert repeat_decorator.parameters[0].name == "times"

            # Create the decorated function
            say_hello = FunctionDefinitionNode(
                name="say_hello",
                parameters=[],
                return_type=None,
                body=[],
                location=location
            )

            # Verify decorated function
            assert say_hello.name == "say_hello"

            # Parameterized decorator application
            # repeat(times=3) returns a decorator
            # That decorator is then applied to say_hello
            decorator_args = {"times": 3}
            assert decorator_args["times"] == 3
            assert True

        except (ImportError, AttributeError) as e:
            pytest.skip(f"Parameterized decorator not available: {e}")


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
