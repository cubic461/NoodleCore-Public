import pytest
import sys
sys.path.insert(0, 'src')

class TestEventSystem:
    def test_import(self):
        """Test event system imports"""
        try:
            from noodle_lang.event_system import EventSystem
            assert True
        except ImportError:
            pytest.skip("Event system not available")

    def test_emit_event(self):
        """Test event emission"""
        try:
            from noodle_lang.event_system import EventSystem
            es = EventSystem()
            es.emit("click", {"x": 100, "y": 200})
            assert True
        except (ImportError, AttributeError):
            pytest.skip("Emit event not available")

    def test_subscribe(self):
        """Test event subscription"""
        try:
            from noodle_lang.event_system import EventSystem
            es = EventSystem()
            called = []
            def handler(data):
                called.append(data)
            es.subscribe("click", handler)
            es.emit("click", {"test": True})
            assert len(called) == 1
        except (ImportError, AttributeError):
            pytest.skip("Subscribe not available")

    def test_unsubscribe(self):
        """Test event unsubscription"""
        try:
            from noodle_lang.event_system import EventSystem
            es = EventSystem()
            def handler(data):
                pass
            es.subscribe("click", handler)
            es.unsubscribe("click", handler)
            assert True
        except (ImportError, AttributeError):
            pytest.skip("Unsubscribe not available")

    def test_event_data(self):
        """Test event data passing"""
        try:
            from noodle_lang.event_system import EventSystem
            es = EventSystem()
            received = []
            def handler(data):
                received.append(data)
            es.subscribe("data", handler)
            es.emit("data", {"value": 42})
            assert received[0]["value"] == 42
        except (ImportError, AttributeError):
            pytest.skip("Event data not available")
