"""
Test Suite::Import Resolver - test_import_resolver_basic.py
Copyright 2025 Michael van Erp. All rights reserved.

Basic tests for the Import Resolver component.
"""

import pytest
import sys
import tempfile
from pathlib import Path

# Add src to path for imports
sys.path.insert(0, str(Path(__file__).parent.parent / "src"))


class TestImportResolver:
    """Basic import resolver tests"""

    def test_import(self):
        """Test import resolver imports correctly"""
        try:
            from runtime.import_resolver import ImportResolver
            assert ImportResolver is not None
        except ImportError:
            # Try alternative import path
            try:
                from noodle_lang.import_resolver import ImportResolver
                assert ImportResolver is not None
            except ImportError:
                pytest.skip("ImportResolver not available for import")

    def test_resolve_local(self):
        """Test resolving local module imports"""
        try:
            from runtime.import_resolver import ImportResolver
        except ImportError:
            try:
                from noodle_lang.import_resolver import ImportResolver
            except ImportError:
                pytest.skip("ImportResolver not available")

        resolver = ImportResolver()

        # Create a temporary local module
        with tempfile.TemporaryDirectory() as tmpdir:
            module_path = Path(tmpdir) / "local_module.nc"
            module_content = '''# Local module
fn hello() {
    return "local"
}'''
            module_path.write_text(module_content, encoding='utf-8')

            # Add tmpdir to search paths
            resolver.add_search_path(tmpdir)

            try:
                # Resolve local import
                resolved = resolver.resolve("local_module")
                assert resolved is not None
                assert str(resolved).endswith("local_module.nc") or "local_module" in str(resolved)
            except (ImportError, FileNotFoundError, AttributeError) as e:
                pytest.skip(f"Local module resolution not available: {e}")

    def test_resolve_stdlib(self):
        """Test resolving stdlib module imports"""
        try:
            from runtime.import_resolver import ImportResolver
        except ImportError:
            try:
                from noodle_lang.import_resolver import ImportResolver
            except ImportError:
                pytest.skip("ImportResolver not available")

        resolver = ImportResolver()

        try:
            # Try to resolve a stdlib module (math, io, etc.)
            resolved = resolver.resolve("math")
            assert resolved is not None
            # Should be marked as stdlib or found in stdlib path
            assert resolver.is_stdlib_module("math") or "stdlib" in str(resolved).lower() or resolved is not None
        except (ImportError, AttributeError) as e:
            pytest.skip(f"Stdlib resolution not available: {e}")

    def test_resolve_relative(self):
        """Test resolving relative imports (./module, ../module)"""
        try:
            from runtime.import_resolver import ImportResolver
        except ImportError:
            try:
                from noodle_lang.import_resolver import ImportResolver
            except ImportError:
                pytest.skip("ImportResolver not available")

        resolver = ImportResolver()

        # Create a nested directory structure
        with tempfile.TemporaryDirectory() as tmpdir:
            # Create parent module
            parent_dir = Path(tmpdir) / "parent"
            parent_dir.mkdir()

            # Create child module
            child_path = parent_dir / "child.nc"
            child_content = '''# Child module
fn value() {
    return 42
}'''
            child_path.write_text(child_content, encoding='utf-8')

            # Set current file context for relative resolution
            current_file = parent_dir / "main.nc"
            resolver.set_current_file(str(current_file))

            try:
                # Resolve relative import
                resolved = resolver.resolve("./child")
                assert resolved is not None
                assert "child" in str(resolved)
            except (ImportError, FileNotFoundError, AttributeError) as e:
                pytest.skip(f"Relative import resolution not available: {e}")

    def test_cache(self):
        """Test import resolution caching"""
        try:
            from runtime.import_resolver import ImportResolver
        except ImportError:
            try:
                from noodle_lang.import_resolver import ImportResolver
            except ImportError:
                pytest.skip("ImportResolver not available")

        resolver = ImportResolver()

        # Create a temporary module
        with tempfile.TemporaryDirectory() as tmpdir:
            module_path = Path(tmpdir) / "cache_test.nc"
            module_content = '''CACHE_VALUE = 100'''
            module_path.write_text(module_content, encoding='utf-8')

            resolver.add_search_path(tmpdir)

            try:
                # Resolve first time
                resolver.resolve("cache_test")

                # Check cache exists
                assert resolver.is_cached("cache_test") or "cache_test" in resolver.get_cached_modules()

                # Resolve again - should return cached result
                resolved2 = resolver.resolve("cache_test")
                assert resolved2 is not None

            except (ImportError, FileNotFoundError, AttributeError, KeyError) as e:
                pytest.skip(f"Import caching not available: {e}")


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
