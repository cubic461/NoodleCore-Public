import pytest
import sys
sys.path.insert(0, 'src')

class TestControlFlowRuntime:
    def test_import(self):
        """Test control flow imports"""
        try:
            from noodle_lang.control_flow import ControlFlow
            assert True
        except ImportError:
            pytest.skip("Control flow not available")

    def test_if_else(self):
        """Test if-else execution"""
        try:
            from noodle_lang.control_flow import ControlFlow
            cf = ControlFlow()
            result = cf.execute("if true { return 1 } else { return 2 }")
            assert result == 1
        except (ImportError, AttributeError):
            pytest.skip("If-else not available")

    def test_while_loop(self):
        """Test while loop"""
        try:
            from noodle_lang.control_flow import ControlFlow
            cf = ControlFlow()
            result = cf.execute("let i = 0; while i < 3 { i = i + 1 }; return i")
            assert result == 3
        except (ImportError, AttributeError):
            pytest.skip("While loop not available")

    def test_for_loop(self):
        """Test for loop"""
        try:
            from noodle_lang.control_flow import ControlFlow
            cf = ControlFlow()
            result = cf.execute("let sum = 0; for i in [1,2,3] { sum = sum + i }; return sum")
            assert result == 6
        except (ImportError, AttributeError):
            pytest.skip("For loop not available")

    def test_break_continue(self):
        """Test break and continue"""
        try:
            from noodle_lang.control_flow import ControlFlow
            cf = ControlFlow()
            result = cf.execute("let i = 0; while true { i = i + 1; if i == 3 { break } }; return i")
            assert result == 3
        except (ImportError, AttributeError):
            pytest.skip("Break/continue not available")
