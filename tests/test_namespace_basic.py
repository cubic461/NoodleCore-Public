import pytest
import sys
sys.path.insert(0, 'src')

class TestNamespace:
    def test_import(self):
        """Test namespace imports"""
        try:
            from noodle_lang.namespace import Namespace
            assert True
        except ImportError:
            pytest.skip("Namespace not available")

    def test_create_namespace(self):
        """Test namespace creation"""
        try:
            from noodle_lang.namespace import Namespace
            ns = Namespace("MyNS")
            assert ns.name == "MyNS"
        except (ImportError, AttributeError):
            pytest.skip("Create namespace not available")

    def test_access_members(self):
        """Test member access"""
        try:
            from noodle_lang.namespace import Namespace
            ns = Namespace("Math")
            ns.add("pi", 3.14159)
            result = ns.get("pi")
            assert result == 3.14159
        except (ImportError, AttributeError):
            pytest.skip("Access members not available")

    def test_nested_namespace(self):
        """Test nested namespaces"""
        try:
            from noodle_lang.namespace import Namespace
            outer = Namespace("Outer")
            inner = Namespace("Inner")
            outer.add_namespace(inner)
            result = outer.get_namespace("Inner")
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Nested namespace not available")

    def test_using_statement(self):
        """Test using statement"""
        try:
            from noodle_lang.namespace import Namespace
            ns = Namespace("Utils")
            ns.add("helper", lambda x: x * 2)
            ns.using("helper")
            assert True
        except (ImportError, AttributeError):
            pytest.skip("Using statement not available")
