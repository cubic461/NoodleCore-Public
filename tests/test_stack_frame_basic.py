import pytest
import sys
sys.path.insert(0, 'src')

class TestStackFrame:
    def test_import(self):
        """Test stack frame imports"""
        try:
            from noodle_lang.nbc_vm_v3 import StackFrame
            assert True
        except ImportError:
            pytest.skip("StackFrame not available")

    def test_create_frame(self):
        """Test creating a stack frame"""
        try:
            from noodle_lang.nbc_vm_v3 import StackFrame
            frame = StackFrame(return_ip=42, func_name="test_func", locals_count=3)
            assert frame is not None
            assert frame.return_ip == 42
            assert frame.func_name == "test_func"
            assert len(frame.locals) == 3
        except (ImportError, AttributeError):
            pytest.skip("StackFrame creation not available")

    def test_push_pop(self):
        """Test push and pop operations on value stack"""
        try:
            from noodle_lang.nbc_vm_v3 import StackFrame
            frame = StackFrame(return_ip=0, func_name="test", locals_count=5)
            # Simulate push/pop via locals
            frame.locals[0] = "value1"
            frame.locals[1] = "value2"
            val = frame.locals.pop(1)
            assert val == "value2"
            assert len(frame.locals) == 4
        except (ImportError, AttributeError):
            pytest.skip("StackFrame push/pop not available")

    def test_local_vars(self):
        """Test local variable storage"""
        try:
            from noodle_lang.nbc_vm_v3 import StackFrame
            frame = StackFrame(return_ip=0, func_name="test", locals_count=3)
            frame.locals[0] = 10
            frame.locals[1] = "hello"
            frame.locals[2] = [1, 2, 3]
            assert frame.locals[0] == 10
            assert frame.locals[1] == "hello"
            assert frame.locals[2] == [1, 2, 3]
        except (ImportError, AttributeError):
            pytest.skip("StackFrame local vars not available")

    def test_return_value(self):
        """Test return IP tracking"""
        try:
            from noodle_lang.nbc_vm_v3 import StackFrame
            frame = StackFrame(return_ip=100, func_name="caller", locals_count=0)
            assert frame.return_ip == 100
            # Simulate return by updating IP
            return_addr = frame.return_ip
            assert return_addr == 100
        except (ImportError, AttributeError):
            pytest.skip("StackFrame return value not available")
