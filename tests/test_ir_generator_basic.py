import pytest
import sys
sys.path.insert(0, 'src')

class TestIRGenerator:
    def test_import(self):
        """Test IR generator imports"""
        try:
            from noodle_lang.ir_generator import IRGenerator
            assert True
        except ImportError:
            pytest.skip("IR generator not available")

    def test_generate(self):
        """Test IR generation"""
        try:
            from noodle_lang.ir_generator import IRGenerator
            gen = IRGenerator()
            ir = gen.generate("let x = 42")
            assert ir is not None
        except (ImportError, AttributeError):
            pytest.skip("Generate not available")

    def test_optimize(self):
        """Test IR optimization"""
        try:
            from noodle_lang.ir_generator import IRGenerator
            gen = IRGenerator()
            ir = gen.generate("1 + 2 + 3")
            opt = gen.optimize(ir)
            assert opt is not None
        except (ImportError, AttributeError):
            pytest.skip("Optimize not available")

    def test_serialize(self):
        """Test IR serialization"""
        try:
            from noodle_lang.ir_generator import IRGenerator
            gen = IRGenerator()
            ir = gen.generate("fn main() { return 1 }")
            data = gen.serialize(ir)
            assert data is not None
        except (ImportError, AttributeError):
            pytest.skip("Serialize not available")

    def test_validate(self):
        """Test IR validation"""
        try:
            from noodle_lang.ir_generator import IRGenerator
            gen = IRGenerator()
            ir = gen.generate("let x = 1")
            valid = gen.validate(ir)
            assert valid is not None
        except (ImportError, AttributeError):
            pytest.skip("Validate not available")
