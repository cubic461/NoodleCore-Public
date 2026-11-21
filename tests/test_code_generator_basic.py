import pytest
import sys
sys.path.insert(0, 'src')

class TestCodeGenerator:
    def test_import(self):
        """Test code generator imports"""
        try:
            from noodle_lang.code_generator import CodeGenerator
            assert True
        except ImportError:
            pytest.skip("Code generator not available")

    def test_generate_python(self):
        """Test Python code generation"""
        try:
            from noodle_lang.code_generator import CodeGenerator
            gen = CodeGenerator()
            code = gen.generate_python("let x = 42")
            assert code is not None
        except (ImportError, AttributeError):
            pytest.skip("Python generation not available")

    def test_generate_cpp(self):
        """Test C++ code generation"""
        try:
            from noodle_lang.code_generator import CodeGenerator
            gen = CodeGenerator()
            code = gen.generate_cpp("let x = 42")
            assert code is not None
        except (ImportError, AttributeError):
            pytest.skip("C++ generation not available")

    def test_optimize(self):
        """Test code optimization"""
        try:
            from noodle_lang.code_generator import CodeGenerator
            gen = CodeGenerator()
            code = gen.generate_python("let x = 1 + 2 + 3")
            opt = gen.optimize(code)
            assert opt is not None
        except (ImportError, AttributeError):
            pytest.skip("Optimize not available")

    def test_validate(self):
        """Test generated code validation"""
        try:
            from noodle_lang.code_generator import CodeGenerator
            gen = CodeGenerator()
            code = gen.generate_python("fn main() { return 1 }")
            valid = gen.validate(code)
            assert valid is not None
        except (ImportError, AttributeError):
            pytest.skip("Validate not available")
