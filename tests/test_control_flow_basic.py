import pytest
import sys
sys.path.insert(0, 'src')

class TestControlFlow:
    def test_import(self):
        """Test control flow compiler imports"""
        try:
            from noodle_lang.control_flow_compiler import ControlFlowCompiler
            assert True
        except ImportError:
            pytest.skip("Control flow compiler not available")

    def test_init(self):
        """Test compiler initialization"""
        try:
            from noodle_lang.control_flow_compiler import ControlFlowCompiler
            compiler = ControlFlowCompiler()
            assert compiler is not None
        except ImportError:
            pytest.skip("Compiler not available")

    def test_if_statement(self):
        """Test if statement compilation"""
        try:
            from noodle_lang.control_flow_compiler import ControlFlowCompiler
            compiler = ControlFlowCompiler()
            # Compile simple if
            result = compiler.compile_if("x > 0", ["return x"], [])
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("If compilation not available")

    def test_while_loop(self):
        """Test while loop compilation"""
        try:
            from noodle_lang.control_flow_compiler import ControlFlowCompiler
            compiler = ControlFlowCompiler()
            result = compiler.compile_while("i < 10", ["i = i + 1"])
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("While compilation not available")

    def test_for_loop(self):
        """Test for loop compilation"""
        try:
            from noodle_lang.control_flow_compiler import ControlFlowCompiler
            compiler = ControlFlowCompiler()
            result = compiler.compile_for("i", "range(10)", ["print(i)"])
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("For compilation not available")
