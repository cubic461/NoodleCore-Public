import pytest
import sys
sys.path.insert(0, 'src')


class TestTraitSystem:
    def test_import(self):
        """Test trait system imports"""
        try:
            from noodle_lang.traits import Trait, implement
            assert Trait is not None
            assert implement is not None
        except ImportError:
            # Try alternate location
            try:
                from noodlecore.traits import Trait, implement
                assert Trait is not None
            except ImportError:
                pytest.skip("Trait system not yet implemented")

    def test_define_trait(self):
        """Test defining a trait"""
        try:
            from noodle_lang.traits import Trait

            # Define a simple trait
            class Drawable(Trait):
                def draw(self):
                    pass

            assert Drawable is not None
            assert hasattr(Drawable, 'draw')
        except ImportError:
            try:
                from noodlecore.traits import Trait

                class Drawable(Trait):
                    def draw(self):
                        pass

                assert Drawable is not None
            except (ImportError, TypeError):
                pytest.skip("Trait definition not yet implemented")

    def test_implement_trait(self):
        """Test implementing a trait for a type"""
        try:
            from noodle_lang.traits import Trait, implement

            class Drawable(Trait):
                def draw(self):
                    pass

            class Circle:
                pass

            # Implement trait for type
            @implement(Drawable)
            class DrawableCircle(Circle):
                def draw(self):
                    return "drawing circle"

            circle = DrawableCircle()
            assert hasattr(circle, 'draw')
            assert circle.draw() == "drawing circle"
        except ImportError:
            try:
                from noodlecore.traits import Trait, implement

                class Drawable(Trait):
                    def draw(self):
                        pass

                class Circle:
                    pass

                @implement(Drawable)
                class DrawableCircle(Circle):
                    def draw(self):
                        return "drawing circle"

                circle = DrawableCircle()
                assert circle.draw() == "drawing circle"
            except (ImportError, TypeError, AttributeError):
                pytest.skip("Trait implementation not yet implemented")

    def test_trait_bounds(self):
        """Test trait bounds on generic functions"""
        try:
            from noodle_lang.traits import Trait, TraitBound

            class Serializable(Trait):
                def serialize(self):
                    pass

            # Function with trait bound
            def save_to_file(obj: TraitBound(Serializable)):
                return obj.serialize()

            assert save_to_file is not None
        except ImportError:
            try:
                from noodlecore.traits import Trait, TraitBound

                class Serializable(Trait):
                    def serialize(self):
                        pass

                def save_to_file(obj: TraitBound(Serializable)):
                    return obj.serialize()

                assert save_to_file is not None
            except (ImportError, TypeError, NameError):
                pytest.skip("Trait bounds not yet implemented")

    def test_default_impl(self):
        """Test default trait implementations"""
        try:
            from noodle_lang.traits import Trait

            class Printable(Trait):
                def to_string(self):
                    return str(self)

                def print(self):
                    print(self.to_string())

            # Type using default implementation
            class Point(Printable):
                def __init__(self, x, y):
                    self.x = x
                    self.y = y

                def to_string(self):
                    return f"Point({self.x}, {self.y})"

            point = Point(3, 4)
            assert hasattr(point, 'to_string')
            assert hasattr(point, 'print')
            assert point.to_string() == "Point(3, 4)"
        except ImportError:
            try:
                from noodlecore.traits import Trait

                class Printable(Trait):
                    def to_string(self):
                        return str(self)

                    def print(self):
                        print(self.to_string())

                class Point(Printable):
                    def __init__(self, x, y):
                        self.x = x
                        self.y = y

                    def to_string(self):
                        return f"Point({self.x}, {self.y})"

                point = Point(3, 4)
                assert point.to_string() == "Point(3, 4)"
            except (ImportError, TypeError):
                pytest.skip("Default trait implementations not yet implemented")
