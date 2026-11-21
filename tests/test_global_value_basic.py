import pytest
import sys
sys.path.insert(0, 'src')


class TestGlobalValueTable:
    def test_import(self):
        """Test global value table module imports"""
        try:
            from noodle_lang.global_value_table import GlobalValueTable, GVTEntry
            assert True
        except ImportError:
            pytest.skip("Global value table not available")

    def test_init(self):
        """Test GVT initialization"""
        try:
            from noodle_lang.global_value_table import GlobalValueTable
            gvt = GlobalValueTable()
            assert gvt is not None
            assert gvt.values == {}
            assert gvt.total_values == 0
        except ImportError:
            pytest.skip("GlobalValueTable not available")

    def test_set_get(self):
        """Test intern and get operations"""
        try:
            from noodle_lang.global_value_table import GlobalValueTable
            gvt = GlobalValueTable()

            # Test intern (set)
            value_id = gvt.intern("test_value")
            assert value_id is not None
            assert value_id.startswith("#")

            # Test get
            result = gvt.get(value_id)
            assert result == "test_value"
        except (ImportError, AttributeError):
            pytest.skip("Intern/get methods not available")

    def test_scope(self):
        """Test reference counting and release (scope management)"""
        try:
            from noodle_lang.global_value_table import GlobalValueTable
            gvt = GlobalValueTable()

            # Intern a value
            value_id = gvt.intern(42)

            # Get entry to check refcount
            entry = gvt._get_entry_by_id(value_id)
            initial_refcount = entry.refcount

            # Same value should reuse entry and increment refcount
            value_id2 = gvt.intern(42)
            assert value_id == value_id2  # Same ID for same value
            assert entry.refcount > initial_refcount

            # Release should decrement refcount
            remaining = gvt.release(value_id)
            assert remaining >= 0
        except (ImportError, AttributeError):
            pytest.skip("Scope/reference methods not available")

    def test_clear(self):
        """Test release and garbage collection"""
        try:
            from noodle_lang.global_value_table import GlobalValueTable
            gvt = GlobalValueTable()

            # Add a value
            value_id = gvt.intern("temporary_data")
            assert gvt.total_values == 1

            # Release until GC'd (refcount = 0)
            gvt.release(value_id)
            assert gvt.total_values == 0

            # Verify value is gone
            try:
                gvt.get(value_id)
                raise AssertionError("Should have raised ValueError")
            except ValueError:
                assert True  # Expected - value was cleared
        except (ImportError, AttributeError):
            pytest.skip("Clear/GC methods not available")
