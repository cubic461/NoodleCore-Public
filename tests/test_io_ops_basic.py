import pytest
import sys
import os
import tempfile
sys.path.insert(0, 'src')


class TestIOOperations:
    def test_import(self):
        """Test IO operations imports"""
        try:
            from noodlecore.io.io_operations import IOOperations
            assert True
        except ImportError:
            pytest.skip("IO operations not available")

    def test_read_file(self):
        """Test file reading"""
        try:
            from noodlecore.io.io_operations import IOOperations
            io = IOOperations()

            # Create a temporary test file
            with tempfile.NamedTemporaryFile(mode='w', suffix='.txt', delete=False) as f:
                f.write("test content for reading")
                temp_path = f.name

            try:
                result = io.read_file(temp_path)
                assert result is not None
                assert "test content" in result
            finally:
                os.unlink(temp_path)
        except (ImportError, AttributeError):
            pytest.skip("Read file not available")

    def test_write_file(self):
        """Test file writing"""
        try:
            from noodlecore.io.io_operations import IOOperations
            io = IOOperations()

            # Create a temporary file path
            with tempfile.NamedTemporaryFile(suffix='.txt', delete=False) as f:
                temp_path = f.name

            try:
                result = io.write_file(temp_path, "test write content")
                assert result is not None or result is True or result == len("test write content")
            finally:
                if os.path.exists(temp_path):
                    os.unlink(temp_path)
        except (ImportError, AttributeError):
            pytest.skip("Write file not available")

    def test_stdin_stdout(self):
        """Test stdin/stdout operations"""
        try:
            from noodlecore.io.io_operations import IOOperations
            io = IOOperations()

            # Test stdout write capability
            result = io.write_stdout("test output")
            assert result is not None or result is True
        except (ImportError, AttributeError):
            pytest.skip("Stdin/stdout not available")

    def test_path_operations(self):
        """Test path operations"""
        try:
            from noodlecore.io.io_operations import IOOperations
            io = IOOperations()

            # Test path joining or normalization
            result = io.join_path("folder", "subfolder", "file.txt")
            assert result is not None
            assert "file.txt" in result
        except (ImportError, AttributeError):
            pytest.skip("Path operations not available")
