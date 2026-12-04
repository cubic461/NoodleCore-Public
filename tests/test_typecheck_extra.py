"""
Tests for typecheck.py - Type Checking Module
"""
import pytest
from noodle_lang.typecheck import TypeChecker, TypeCheckResult
from noodle_lang.type_inference import INT_TYPE, FLOAT_TYPE, STRING_TYPE, BOOL_TYPE
from noodle_lang.errors import NoodleError

class TestTypeCheckerBasics:
    """Basic type checker tests"""
    
    def test_typechecker_initialization(self):
        """Test TypeChecker can be initialized"""
        tc = TypeChecker()
        assert tc is not None
        assert tc.errors == []
        assert tc.warnings == []
    
    def test_typechecker_dutch_mode(self):
        """Test Dutch error messages"""
        tc = TypeChecker(use_dutch=True)
        assert tc.use_dutch is True
    
    def test_typechecker_english_mode(self):
        """Test English error messages"""
        tc = TypeChecker(use_dutch=False)
        assert tc.use_dutch is False

class TestLiteralTypes:
    """Test literal type checking"""
    
    def test_int_literal(self):
        """Test integer literal type"""
        tc = TypeChecker()
        # Integer literal should be INT_TYPE
        result = tc.check_literal(42)
        assert result.type_obj == INT_TYPE
        assert result.is_valid is True
    
    def test_float_literal(self):
        """Test float literal type"""
        tc = TypeChecker()
        result = tc.check_literal(3.14)
        assert result.type_obj == FLOAT_TYPE
        assert result.is_valid is True
    
    def test_string_literal(self):
        """Test string literal type"""
        tc = TypeChecker()
        result = tc.check_literal("hello")
        assert result.type_obj == STRING_TYPE
        assert result.is_valid is True
    
    def test_bool_literal_true(self):
        """Test boolean true literal type"""
        tc = TypeChecker()
        result = tc.check_literal(True)
        assert result.type_obj == BOOL_TYPE
        assert result.is_valid is True
    
    def test_bool_literal_false(self):
        """Test boolean false literal type"""
        tc = TypeChecker()
        result = tc.check_literal(False)
        assert result.type_obj == BOOL_TYPE
        assert result.is_valid is True

class TestBinaryOperations:
    """Test binary operation type checking"""
    
    def test_int_addition(self):
        """Test integer addition"""
        tc = TypeChecker()
        result = tc.check_binary_op(INT_TYPE, '+', INT_TYPE)
        assert result.is_valid is True
        assert result.type_obj == INT_TYPE
    
    def test_float_addition(self):
        """Test float addition"""
        tc = TypeChecker()
        result = tc.check_binary_op(FLOAT_TYPE, '+', FLOAT_TYPE)
        assert result.is_valid is True
        assert result.type_obj == FLOAT_TYPE
    
    def test_int_float_addition(self):
        """Test int + float returns float"""
        tc = TypeChecker()
        result = tc.check_binary_op(INT_TYPE, '+', FLOAT_TYPE)
        assert result.is_valid is True
        assert result.type_obj == FLOAT_TYPE
    
    def test_string_concatenation(self):
        """Test string concatenation"""
        tc = TypeChecker()
        result = tc.check_binary_op(STRING_TYPE, '+', STRING_TYPE)
        assert result.is_valid is True
        assert result.type_obj == STRING_TYPE
    
    def test_comparison_returns_bool(self):
        """Test comparison operations return bool"""
        tc = TypeChecker()
        for op in ['<', '>', '<=', '>=', '==', '!=']:
            result = tc.check_binary_op(INT_TYPE, op, INT_TYPE)
            assert result.is_valid is True
            assert result.type_obj == BOOL_TYPE, f"Operator {op} should return bool"

class TestTypeErrors:
    """Test type error detection"""
    
    def test_string_int_addition_error(self):
        """Test string + int is an error"""
        tc = TypeChecker()
        result = tc.check_binary_op(STRING_TYPE, '+', INT_TYPE)
        assert result.is_valid is False
        assert len(result.errors) > 0
    
    def test_bool_subtraction_error(self):
        """Test bool - bool is an error"""
        tc = TypeChecker()
        result = tc.check_binary_op(BOOL_TYPE, '-', BOOL_TYPE)
        assert result.is_valid is False

class TestTypeCheckResult:
    """Test TypeCheckResult dataclass"""
    
    def test_result_creation(self):
        """Test creating a TypeCheckResult"""
        result = TypeCheckResult(
            type_obj=INT_TYPE,
            is_valid=True
        )
        assert result.type_obj == INT_TYPE
        assert result.is_valid is True
        assert result.errors == []
    
    def test_result_with_errors(self):
        """Test TypeCheckResult with errors"""
        error = NoodleError("Test error")
        result = TypeCheckResult(
            type_obj=INT_TYPE,
            is_valid=False,
            errors=[error]
        )
        assert result.is_valid is False
        assert len(result.errors) == 1

class TestVariableTypes:
    """Test variable type checking"""
    
    def test_variable_assignment(self):
        """Test variable assignment type checking"""
        tc = TypeChecker()
        # Assign int to variable
        tc.registry.register_variable("x", INT_TYPE)
        info = tc.registry.get_variable("x")
        assert info is not None
        assert info.type_obj == INT_TYPE

class TestFunctionTypes:
    """Test function type checking"""
    
    def test_function_registration(self):
        """Test function can be registered"""
        tc = TypeChecker()
        from noodle_lang.type_inference import FunctionType
        func_type = FunctionType([INT_TYPE, INT_TYPE], INT_TYPE)
        tc.registry.register_function("add", func_type, ["a", "b"])
        
        info = tc.registry.get_function("add")
        assert info is not None
    
    def test_function_call_type(self):
        """Test function call returns correct type"""
        tc = TypeChecker()
        from noodle_lang.type_inference import FunctionType
        func_type = FunctionType([INT_TYPE, INT_TYPE], INT_TYPE)
        tc.registry.register_function("add", func_type, ["a", "b"])
        
        result = tc.check_function_call("add", [INT_TYPE, INT_TYPE])
        assert result.is_valid is True
        assert result.type_obj == INT_TYPE

class TestTypeInferenceIntegration:
    """Test integration with type inference"""
    
    def test_inference_available(self):
        """Test type inference is available"""
        tc = TypeChecker()
        assert tc.inference is not None
    
    def test_registry_available(self):
        """Test type registry is available"""
        tc = TypeChecker()
        assert tc.registry is not None

class TestErrorCollection:
    """Test error collection"""
    
    def test_errors_collected(self):
        """Test errors are collected"""
        tc = TypeChecker()
        # Trigger an error
        result = tc.check_binary_op(STRING_TYPE, '-', INT_TYPE)
        if not result.is_valid:
            tc.errors.extend(result.errors)
        
        assert len(tc.errors) > 0
    
    def test_errors_cleared(self):
        """Test errors can be cleared"""
        tc = TypeChecker()
        tc.errors.append(NoodleError("Test"))
        tc.errors.clear()
        assert len(tc.errors) == 0
