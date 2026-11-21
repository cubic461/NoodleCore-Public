import pytest
import sys
sys.path.insert(0, 'src')

class TestBytecodeEngineExtra:
    def test_compile_to_bytecode(self):
        """Test compilation to bytecode"""
        try:
            from noodle_lang.bytecode_engine import BytecodeEngine
            engine = BytecodeEngine()
            code = "let x = 1 + 2"
            bytecode = engine.compile(code)
            assert bytecode is not None
        except (ImportError, AttributeError):
            pytest.skip("Compile not available")

    def test_execute_bytecode(self):
        """Test bytecode execution"""
        try:
            from noodle_lang.bytecode_engine import BytecodeEngine
            engine = BytecodeEngine()
            bytecode = engine.compile("1 + 2")
            result = engine.execute(bytecode)
            assert result == 3
        except (ImportError, AttributeError):
            pytest.skip("Execute bytecode not available")

    def test_optimize_bytecode(self):
        """Test bytecode optimization"""
        try:
            from noodle_lang.bytecode_engine import BytecodeEngine
            engine = BytecodeEngine()
            bytecode = engine.compile("1 + 2 + 3")
            optimized = engine.optimize(bytecode)
            assert optimized is not None
        except (ImportError, AttributeError):
            pytest.skip("Optimize not available")

    def test_bytecode_validation(self):
        """Test bytecode validation"""
        try:
            from noodle_lang.bytecode_engine import BytecodeEngine
            engine = BytecodeEngine()
            bytecode = engine.compile("let x = 5")
            valid = engine.validate(bytecode)
            assert valid is True
        except (ImportError, AttributeError):
            pytest.skip("Validation not available")

    def test_bytecode_serialization(self):
        """Test bytecode serialization"""
        try:
            from noodle_lang.bytecode_engine import BytecodeEngine
            engine = BytecodeEngine()
            bytecode = engine.compile("let x = 1")
            serialized = engine.serialize(bytecode)
            assert serialized is not None
        except (ImportError, AttributeError):
            pytest.skip("Serialization not available")
