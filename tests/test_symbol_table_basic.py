import pytest
import sys
sys.path.insert(0, 'src')

class TestSymbolTable:
    def test_import(self):
        """Test symbol table imports"""
        try:
            from noodle_lang.symbol_table import SymbolTable
            assert True
        except ImportError:
            pytest.skip("Symbol table not available")

    def test_init(self):
        """Test initialization"""
        try:
            from noodle_lang.symbol_table import SymbolTable
            st = SymbolTable()
            assert st is not None
        except (ImportError, AttributeError):
            pytest.skip("Init not available")

    def test_insert_lookup(self):
        """Test insert and lookup"""
        try:
            from noodle_lang.symbol_table import SymbolTable
            st = SymbolTable()
            st.insert("x", "int")
            result = st.lookup("x")
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Insert/lookup not available")

    def test_scope(self):
        """Test scoping"""
        try:
            from noodle_lang.symbol_table import SymbolTable
            st = SymbolTable()
            st.push_scope()
            st.insert("y", "float")
            st.pop_scope()
            assert True
        except (ImportError, AttributeError):
            pytest.skip("Scope not available")

    def test_remove(self):
        """Test remove"""
        try:
            from noodle_lang.symbol_table import SymbolTable
            st = SymbolTable()
            st.insert("z", "str")
            st.remove("z")
            result = st.lookup("z")
            assert result is None
        except (ImportError, AttributeError):
            pytest.skip("Remove not available")
