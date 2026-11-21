#!/usr/bin/env python3
"""
Extra tests for type_inference.py to improve coverage.
Target: 80% coverage for type_inference.py

Tests for:
- UnionType
- TupleType
- RecordType
- ArrayType
- Unification with complex types
- Type narrowing
- FreshVarGen
"""

import pytest
import sys
from pathlib import Path

src_path = Path(__file__).parent.parent / "src"
if str(src_path) not in sys.path:
    sys.path.insert(0, str(src_path))

from noodle_lang.type_inference import (
    Type,
    TypeKind,
    PrimitiveType,
    TypeVar,
    FunctionType,
    GenericType,
    UnionType,
    TupleType,
    RecordType,
    ArrayType,
    UnknownType,
    FreshVarGen,
    TypeInference,
    UnificationError,
)


class TestPrimitiveType:
    """Tests for PrimitiveType."""
    
    def test_int_type(self):
        t = PrimitiveType("int")
        assert t.kind == TypeKind.PRIMITIVE
        assert t.name == "int"
        assert t.to_string() == "int"
    
    def test_float_type(self):
        t = PrimitiveType("float")
        assert t.name == "float"
        assert t.to_string() == "float"
    
    def test_string_type(self):
        t = PrimitiveType("string")
        assert t.name == "string"
    
    def test_bool_type(self):
        t = PrimitiveType("bool")
        assert t.name == "bool"
    
    def test_none_type(self):
        t = PrimitiveType("none")
        assert t.name == "none"
    
    def test_equality(self):
        t1 = PrimitiveType("int")
        t2 = PrimitiveType("int")
        t3 = PrimitiveType("float")
        assert t1 == t2
        assert t1 != t3
    
    def test_hash(self):
        t = PrimitiveType("int")
        assert hash(t) == hash((TypeKind.PRIMITIVE, "int"))
    
    def test_no_free_vars(self):
        t = PrimitiveType("int")
        assert t.free_vars() == set()
    
    def test_no_contains_var(self):
        t = PrimitiveType("int")
        assert t.contains_var("x") is False
    
    def test_substitute_returns_self(self):
        t = PrimitiveType("int")
        result = t.substitute({"x": PrimitiveType("float")})
        assert result == t


class TestTypeVar:
    """Tests for TypeVar."""
    
    def test_type_var_creation(self):
        t = TypeVar("a")
        assert t.kind == TypeKind.TYPE_VAR
        assert t.name == "a"
        assert t.to_string() == "'a"
    
    def test_type_var_equality(self):
        t1 = TypeVar("a")
        t2 = TypeVar("a")
        t3 = TypeVar("b")
        assert t1 == t2
        assert t1 != t3
    
    def test_type_var_free_vars(self):
        t = TypeVar("a")
        assert t.free_vars() == {"a"}
    
    def test_type_var_contains_var(self):
        t = TypeVar("a")
        assert t.contains_var("a") is True
        assert t.contains_var("b") is False
    
    def test_type_var_substitute_found(self):
        t = TypeVar("a")
        subst = {"a": PrimitiveType("int")}
        result = t.substitute(subst)
        assert result == PrimitiveType("int")
    
    def test_type_var_substitute_not_found(self):
        t = TypeVar("a")
        subst = {"b": PrimitiveType("int")}
        result = t.substitute(subst)
        assert result == t


class TestFunctionType:
    """Tests for FunctionType."""
    
    def test_simple_function(self):
        param = PrimitiveType("int")
        ret = PrimitiveType("bool")
        t = FunctionType([param], ret)
        assert t.kind == TypeKind.FUNCTION
        assert t.to_string() == "(int) -> bool"
    
    def test_multi_param_function(self):
        t = FunctionType(
            [PrimitiveType("int"), PrimitiveType("string")],
            PrimitiveType("bool")
        )
        assert t.to_string() == "(int, string) -> bool"
    
    def test_no_param_function(self):
        t = FunctionType([], PrimitiveType("int"))
        assert t.to_string() == "() -> int"
    
    def test_function_with_type_var(self):
        t = FunctionType([TypeVar("a")], TypeVar("a"))
        assert t.contains_var("a") is True
        assert t.free_vars() == {"a"}
    
    def test_function_substitute(self):
        t = FunctionType([TypeVar("a")], TypeVar("a"))
        subst = {"a": PrimitiveType("int")}
        result = t.substitute(subst)
        assert result.to_string() == "(int) -> int"


class TestGenericType:
    """Tests for GenericType."""
    
    def test_list_type(self):
        t = GenericType("List", [PrimitiveType("int")])
        assert t.kind == TypeKind.GENERIC
        assert t.name == "List"
        assert t.to_string() == "List<int>"
    
    def test_map_type(self):
        t = GenericType("Map", [PrimitiveType("string"), PrimitiveType("int")])
        assert t.to_string() == "Map<string, int>"
    
    def test_nested_generic(self):
        inner = GenericType("List", [PrimitiveType("int")])
        t = GenericType("Option", [inner])
        assert t.to_string() == "Option<List<int>>"
    
    def test_generic_with_type_var(self):
        t = GenericType("List", [TypeVar("T")])
        assert t.free_vars() == {"T"}
        assert t.contains_var("T") is True
    
    def test_generic_substitute(self):
        t = GenericType("List", [TypeVar("T")])
        subst = {"T": PrimitiveType("int")}
        result = t.substitute(subst)
        assert result.to_string() == "List<int>"


class TestUnionType:
    """Tests for UnionType."""
    
    def test_union_creation(self):
        t = UnionType([PrimitiveType("int"), PrimitiveType("string")])
        assert t.kind == TypeKind.UNION
        assert len(t.types) == 2
    
    def test_union_to_string(self):
        t = UnionType([PrimitiveType("int"), PrimitiveType("string")])
        assert "int" in t.to_string()
        assert "string" in t.to_string()
    
    def test_union_with_none(self):
        t = UnionType([PrimitiveType("int"), PrimitiveType("none")])
        assert len(t.types) == 2
    
    def test_union_free_vars(self):
        t = UnionType([TypeVar("a"), TypeVar("b")])
        assert t.free_vars() == {"a", "b"}
    
    def test_union_contains_var(self):
        t = UnionType([TypeVar("a"), PrimitiveType("int")])
        assert t.contains_var("a") is True
        assert t.contains_var("b") is False
    
    def test_union_substitute(self):
        t = UnionType([TypeVar("a"), PrimitiveType("string")])
        subst = {"a": PrimitiveType("int")}
        result = t.substitute(subst)
        assert result.to_string() == "int | string"


class TestTupleType:
    """Tests for TupleType."""
    
    def test_tuple_creation(self):
        t = TupleType([PrimitiveType("int"), PrimitiveType("string")])
        assert t.kind == TypeKind.TUPLE
        assert len(t.element_types) == 2
    
    def test_tuple_to_string(self):
        t = TupleType([PrimitiveType("int"), PrimitiveType("string"), PrimitiveType("bool")])
        assert t.to_string() == "(int, string, bool)"
    
    def test_tuple_free_vars(self):
        t = TupleType([TypeVar("a"), TypeVar("b")])
        assert t.free_vars() == {"a", "b"}
    
    def test_tuple_substitute(self):
        t = TupleType([TypeVar("a"), PrimitiveType("string")])
        subst = {"a": PrimitiveType("int")}
        result = t.substitute(subst)
        assert result.to_string() == "(int, string)"


class TestRecordType:
    """Tests for RecordType."""
    
    def test_record_creation(self):
        t = RecordType({"name": PrimitiveType("string"), "age": PrimitiveType("int")})
        assert t.kind == TypeKind.RECORD
        assert len(t.fields) == 2
    
    def test_record_to_string(self):
        t = RecordType({"name": PrimitiveType("string")})
        assert "name" in t.to_string()
        assert "string" in t.to_string()
    
    def test_record_free_vars(self):
        t = RecordType({"x": TypeVar("a")})
        assert t.free_vars() == {"a"}
    
    def test_record_substitute(self):
        t = RecordType({"x": TypeVar("a")})
        subst = {"a": PrimitiveType("int")}
        result = t.substitute(subst)
        assert "int" in result.to_string()


class TestArrayType:
    """Tests for ArrayType."""
    
    def test_array_creation(self):
        t = ArrayType(PrimitiveType("int"))
        assert t.kind == TypeKind.ARRAY
        assert t.to_string() == "[int]"
    
    def test_array_free_vars(self):
        t = ArrayType(TypeVar("a"))
        assert t.free_vars() == {"a"}
    
    def test_array_substitute(self):
        t = ArrayType(TypeVar("a"))
        subst = {"a": PrimitiveType("string")}
        result = t.substitute(subst)
        assert result.to_string() == "[string]"


class TestUnknownType:
    """Tests for UnknownType."""
    
    def test_unknown_creation(self):
        t = UnknownType()
        assert t.kind == TypeKind.UNKNOWN
        assert t.to_string() == "?"


class TestFreshVarGen:
    """Tests for FreshVarGen."""
    
    def test_fresh_var_gen(self):
        gen = FreshVarGen()
        v1 = gen.fresh()
        v2 = gen.fresh()
        assert v1 != v2
    
    def test_fresh_type_var(self):
        gen = FreshVarGen()
        tv = gen.fresh_type_var()
        assert isinstance(tv, TypeVar)
        assert tv.kind == TypeKind.TYPE_VAR
    
    def test_custom_prefix(self):
        gen = FreshVarGen(prefix="T")
        v = gen.fresh()
        assert v.startswith("T")


class TestTypeInference:
    """Tests for TypeInference."""
    
    def test_fresh_type_var(self):
        ti = TypeInference()
        tv = ti.fresh_type_var()
        assert isinstance(tv, TypeVar)
    
    def test_unify_same_primitives(self):
        ti = TypeInference()
        t1 = PrimitiveType("int")
        t2 = PrimitiveType("int")
        result = ti.unify(t1, t2)
        assert result == {}
    
    def test_unify_different_primitives_fails(self):
        ti = TypeInference()
        t1 = PrimitiveType("int")
        t2 = PrimitiveType("string")
        with pytest.raises(UnificationError):
            ti.unify(t1, t2)
    
    def test_unify_type_var_with_primitive(self):
        ti = TypeInference()
        var = TypeVar("a")
        prim = PrimitiveType("int")
        result = ti.unify(var, prim)
        assert result == {"a": prim}
    
    def test_unify_primitive_with_type_var(self):
        ti = TypeInference()
        var = TypeVar("a")
        prim = PrimitiveType("int")
        result = ti.unify(prim, var)
        assert result == {"a": prim}
    
    def test_unify_functions(self):
        ti = TypeInference()
        f1 = FunctionType([PrimitiveType("int")], PrimitiveType("bool"))
        f2 = FunctionType([PrimitiveType("int")], PrimitiveType("bool"))
        result = ti.unify(f1, f2)
        assert result == {}
    
    def test_unify_functions_with_type_vars(self):
        ti = TypeInference()
        f1 = FunctionType([TypeVar("a")], TypeVar("a"))
        f2 = FunctionType([PrimitiveType("int")], PrimitiveType("int"))
        result = ti.unify(f1, f2)
        assert result == {"a": PrimitiveType("int")}
    
    def test_unify_generics(self):
        ti = TypeInference()
        g1 = GenericType("List", [PrimitiveType("int")])
        g2 = GenericType("List", [PrimitiveType("int")])
        result = ti.unify(g1, g2)
        assert result == {}
    
    def test_unify_generics_with_type_vars(self):
        ti = TypeInference()
        g1 = GenericType("List", [TypeVar("T")])
        g2 = GenericType("List", [PrimitiveType("string")])
        result = ti.unify(g1, g2)
        assert result == {"T": PrimitiveType("string")}
    
    def test_unify_tuples(self):
        ti = TypeInference()
        t1 = TupleType([PrimitiveType("int"), PrimitiveType("string")])
        t2 = TupleType([PrimitiveType("int"), PrimitiveType("string")])
        result = ti.unify(t1, t2)
        assert result == {}
    
    def test_unify_arrays(self):
        ti = TypeInference()
        a1 = ArrayType(PrimitiveType("int"))
        a2 = ArrayType(PrimitiveType("int"))
        result = ti.unify(a1, a2)
        assert result == {}
    
    def test_occurs_check(self):
        ti = TypeInference()
        var = TypeVar("a")
        # Create a type that contains 'a
        nested = GenericType("List", [var])
        with pytest.raises(UnificationError):
            ti.unify(var, nested)


class TestUnificationError:
    """Tests for UnificationError."""
    
    def test_error_message(self):
        t1 = PrimitiveType("int")
        t2 = PrimitiveType("string")
        err = UnificationError(t1, t2, "test message")
        assert err.type1 == t1
        assert err.type2 == t2
        assert "int" in str(err)
        assert "string" in str(err)


class TestTypeParsing:
    """Tests for parse_type_annotation."""
    
    @pytest.fixture
    def ti(self):
        return TypeInference()
    
    def test_parse_primitive(self, ti):
        result = ti.parse_type_annotation("int")
        assert isinstance(result, PrimitiveType)
        assert result.name == "int"
    
    def test_parse_union(self, ti):
        result = ti.parse_type_annotation("int | string")
        assert isinstance(result, UnionType)
        assert len(result.types) == 2
    
    def test_parse_union_with_none(self, ti):
        result = ti.parse_type_annotation("int | none")
        assert isinstance(result, UnionType)
    
    def test_parse_array(self, ti):
        result = ti.parse_type_annotation("[int]")
        assert isinstance(result, ArrayType)
    
    def test_parse_generic_list(self, ti):
        result = ti.parse_type_annotation("List<int>")
        assert isinstance(result, GenericType)
        assert result.name == "List"
    
    def test_parse_generic_map(self, ti):
        result = ti.parse_type_annotation("Map<string, int>")
        assert isinstance(result, GenericType)
        assert result.name == "Map"
    
    def test_parse_function_no_params(self, ti):
        result = ti.parse_type_annotation("() -> int")
        assert isinstance(result, FunctionType)
        assert len(result.param_types) == 0
        assert result.return_type.name == "int"
    
    def test_parse_function_with_params(self, ti):
        result = ti.parse_type_annotation("(int, string) -> bool")
        assert isinstance(result, FunctionType)
        assert len(result.param_types) == 2
        assert result.return_type.name == "bool"
    
    def test_parse_tuple(self, ti):
        result = ti.parse_type_annotation("(int, string, bool)")
        assert isinstance(result, TupleType)
        assert len(result.element_types) == 3


class TestTypeNarrowing:
    """Tests for type narrowing."""
    
    @pytest.fixture
    def ti(self):
        return TypeInference()
    
    def test_narrow_union_positive(self, ti):
        union = UnionType([PrimitiveType("int"), PrimitiveType("string")])
        result = ti.narrow_after_type_check(union, PrimitiveType("int"), is_positive=True)
        # Should narrow to int
        assert isinstance(result, PrimitiveType)
        assert result.name == "int"
    
    def test_narrow_union_negative(self, ti):
        union = UnionType([PrimitiveType("int"), PrimitiveType("string")])
        result = ti.narrow_after_type_check(union, PrimitiveType("int"), is_positive=False)
        # Should narrow to string
        assert isinstance(result, PrimitiveType)
        assert result.name == "string"
    
    def test_narrow_non_union(self, ti):
        prim = PrimitiveType("int")
        result = ti.narrow_after_type_check(prim, PrimitiveType("int"), is_positive=True)
        # Should return same type
        assert result == prim


class TestGenericHelpers:
    """Tests for generic type helpers."""
    
    @pytest.fixture
    def ti(self):
        return TypeInference()
    
    def test_create_generic_type(self, ti):
        result = ti.create_generic_type("List", [PrimitiveType("int")])
        assert isinstance(result, GenericType)
        assert result.name == "List"
    
    def test_instantiate_generic(self, ti):
        generic = GenericType("List", [TypeVar("T")])
        result = ti.instantiate_generic(generic, [PrimitiveType("int")])
        assert isinstance(result, GenericType)
        # The T should be substituted with int


class TestRecordTypeExtra:
    """Extra tests for RecordType."""
    
    def test_record_empty(self):
        t = RecordType({})
        assert len(t.fields) == 0
    
    def test_record_nested(self):
        inner = RecordType({"x": PrimitiveType("int")})
        outer = RecordType({"inner": inner})
        assert "inner" in outer.fields


class TestUnionTypeExtra:
    """Extra tests for UnionType."""
    
    def test_union_single_type(self):
        t = UnionType([PrimitiveType("int")])
        assert len(t.types) == 1
    
    def test_union_three_types(self):
        t = UnionType([PrimitiveType("int"), PrimitiveType("string"), PrimitiveType("none")])
        assert len(t.types) == 3


class TestFunctionTypeExtra:
    """Extra tests for FunctionType."""
    
    def test_higher_order_function(self):
        inner = FunctionType([PrimitiveType("int")], PrimitiveType("bool"))
        outer = FunctionType([inner], PrimitiveType("string"))
        assert outer.contains_var("x") is False
    
    def test_function_equality(self):
        f1 = FunctionType([PrimitiveType("int")], PrimitiveType("bool"))
        f2 = FunctionType([PrimitiveType("int")], PrimitiveType("bool"))
        f3 = FunctionType([PrimitiveType("string")], PrimitiveType("bool"))
        assert f1 == f2
        assert f1 != f3


class TestArrayTypeExtra:
    """Extra tests for ArrayType."""
    
    def test_array_equality(self):
        a1 = ArrayType(PrimitiveType("int"))
        a2 = ArrayType(PrimitiveType("int"))
        a3 = ArrayType(PrimitiveType("string"))
        assert a1 == a2
        assert a1 != a3
    
    def test_array_hash(self):
        a = ArrayType(PrimitiveType("int"))
        assert isinstance(hash(a), int)


class TestTupleTypeExtra:
    """Extra tests for TupleType."""
    
    def test_tuple_equality(self):
        t1 = TupleType([PrimitiveType("int"), PrimitiveType("string")])
        t2 = TupleType([PrimitiveType("int"), PrimitiveType("string")])
        t3 = TupleType([PrimitiveType("string"), PrimitiveType("int")])
        assert t1 == t2
        assert t1 != t3
    
    def test_single_element_tuple(self):
        t = TupleType([PrimitiveType("int")])
        assert len(t.element_types) == 1


class TestGenericTypeExtra:
    """Extra tests for GenericType."""
    
    def test_generic_equality(self):
        g1 = GenericType("List", [PrimitiveType("int")])
        g2 = GenericType("List", [PrimitiveType("int")])
        g3 = GenericType("List", [PrimitiveType("string")])
        assert g1 == g2
        assert g1 != g3
    
    def test_generic_different_names(self):
        g1 = GenericType("List", [PrimitiveType("int")])
        g2 = GenericType("Vector", [PrimitiveType("int")])
        assert g1 != g2


class TestUnificationExtra:
    """Extra unification tests."""
    
    def test_unify_union_with_member(self):
        ti = TypeInference()
        union = UnionType([PrimitiveType("int"), PrimitiveType("string")])
        result = ti.unify(union, PrimitiveType("int"))
        # Should succeed - int is a member of the union
    
    def test_unify_different_length_tuples_fails(self):
        ti = TypeInference()
        t1 = TupleType([PrimitiveType("int")])
        t2 = TupleType([PrimitiveType("int"), PrimitiveType("string")])
        with pytest.raises(UnificationError):
            ti.unify(t1, t2)
    
    def test_unify_different_length_functions_fails(self):
        ti = TypeInference()
        f1 = FunctionType([PrimitiveType("int")], PrimitiveType("bool"))
        f2 = FunctionType([PrimitiveType("int"), PrimitiveType("string")], PrimitiveType("bool"))
        with pytest.raises(UnificationError):
            ti.unify(f1, f2)


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
