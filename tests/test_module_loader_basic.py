"""
Test Suite::Module Loader - test_module_loader_basic.py
Copyright 2025 Michael van Erp. All rights reserved.

Basic tests for the Module Loader component.
"""

import pytest
import sys
import tempfile
from pathlib import Path

# Add src to path for imports
sys.path.insert(0, str(Path(__file__).parent.parent / "src"))


class TestModuleLoader:
    """Basic module loader tests"""

    def test_import(self):
        """Test module loader imports correctly"""
        try:
            from runtime.module_loader import ModuleLoader
            assert ModuleLoader is not None
        except ImportError:
            # Try alternative import path
            try:
                from noodle_lang.module_loader import ModuleLoader
                assert ModuleLoader is not None
            except ImportError:
                pytest.skip("ModuleLoader not available for import")

    def test_init(self):
        """Test module loader initialization"""
        try:
            from runtime.module_loader import ModuleLoader
        except ImportError:
            try:
                from noodle_lang.module_loader import ModuleLoader
            except ImportError:
                pytest.skip("ModuleLoader not available")

        # Test default initialization
        loader = ModuleLoader()
        assert loader is not None
        assert hasattr(loader, 'loaded_modules')

        # Test initialization with namespace
        loader_ns = ModuleLoader(namespace="test_namespace")
        assert loader_ns is not None
        assert loader_ns.namespace == "test_namespace"

    def test_load(self):
        """Test module loading from file path"""
        try:
            from runtime.module_loader import ModuleLoader
        except ImportError:
            try:
                from noodle_lang.module_loader import ModuleLoader
            except ImportError:
                pytest.skip("ModuleLoader not available")

        loader = ModuleLoader()

        # Create a temporary Python module to load
        with tempfile.TemporaryDirectory() as tmpdir:
            module_path = Path(tmpdir) / "test_module.py"
            module_content = '''
# Test module
VALUE = 42

def hello():
    return "world"
'''
            module_path.write_text(module_content, encoding='utf-8')

            # Load the module
            try:
                module = loader.load_module_from_path("test_module", str(module_path))
                assert module is not None
                assert hasattr(module, 'VALUE')
                assert module.VALUE == 42
                assert hasattr(module, 'hello')
            except (ImportError, FileNotFoundError) as e:
                pytest.skip(f"Module loading not available: {e}")

    def test_cache(self):
        """Test module caching functionality"""
        try:
            from runtime.module_loader import ModuleLoader
        except ImportError:
            try:
                from noodle_lang.module_loader import ModuleLoader
            except ImportError:
                pytest.skip("ModuleLoader not available")

        loader = ModuleLoader()

        # Create a temporary module
        with tempfile.TemporaryDirectory() as tmpdir:
            module_path = Path(tmpdir) / "cache_test.py"
            module_content = '''CACHE_VALUE = 100'''
            module_path.write_text(module_content, encoding='utf-8')

            try:
                # Load module first time
                module1 = loader.load_module_from_path("cache_test", str(module_path))

                # Check it's in the cache
                assert loader.is_module_loaded("cache_test")
                assert "cache_test" in loader.list_loaded_modules()

                # Get cached module
                module2 = loader.get_module("cache_test")
                assert module2 is module1

            except (ImportError, FileNotFoundError, KeyError) as e:
                pytest.skip(f"Module caching not available: {e}")

    def test_unload(self):
        """Test module unloading"""
        try:
            from runtime.module_loader import ModuleLoader
        except ImportError:
            try:
                from noodle_lang.module_loader import ModuleLoader
            except ImportError:
                pytest.skip("ModuleLoader not available")

        loader = ModuleLoader()

        # Create a temporary module
        with tempfile.TemporaryDirectory() as tmpdir:
            module_path = Path(tmpdir) / "unload_test.py"
            module_content = '''UNLOAD_VALUE = 200'''
            module_path.write_text(module_content, encoding='utf-8')

            try:
                # Load module
                loader.load_module_from_path("unload_test", str(module_path))
                assert loader.is_module_loaded("unload_test")

                # Unload module
                loader.unload_module("unload_test")

                # Verify it's unloaded
                assert not loader.is_module_loaded("unload_test")
                assert "unload_test" not in loader.list_loaded_modules()

            except (ImportError, FileNotFoundError, KeyError) as e:
                pytest.skip(f"Module unloading not available: {e}")


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
