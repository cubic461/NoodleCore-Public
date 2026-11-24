#!/usr/bin/env python3
"""
Noodle Lang::Type Inference - type_inference.py
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Advanced type inference system with:
- Hindley-Milner type inference (Algorithm W)
- Generic type support (parametric polymorphism)
- Union types (int | string | None)
- Type narrowing (control flow based type refinement)
"""

from dataclasses import dataclass, field
from typing import Dict, List, Optional, Set, Tuple, Any, Union
from enum import Enum, auto
from copy import deepcopy


class TypeKind(Enum):
    """Type categories"""
    PRIMITIVE = auto()      # int, float, string, bool, none
    TYPE_VAR = auto()       # 'a, 'b, etc. (unification variables)
    FUNCTION = auto()       # (int, string) -> bool
    GENERIC = auto()        # List<'T>, Map<'K, 'V>
    UNION = auto()          # int | string | None
    TUPLE = auto()          # (int, string, bool)
    ARRAY = auto()          # [int]
    RECORD = auto()         # { name: string, age: int }
    UNKNOWN = auto()        # Not yet inferred


@dataclass
class Type:
    """Base type representation"""
    kind: TypeKind
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, Type):
            return False
        return self.kind == other.kind
    
    def __hash__(self) -> int:
        return hash(self.kind)
    
    def __str__(self) -> str:
        return self.to_string()
    
    def to_string(self) -> str:
        raise NotImplementedError
    
    def contains_var(self, var_name: str) -> bool:
        """Check if this type contains a specific type variable"""
        return False
    
    def free_vars(self) -> Set[str]:
        """Get all free type variables in this type"""
        return set()
    
    def substitute(self, subst: Dict[str, 'Type']) -> 'Type':
        """Apply substitution to this type"""
        return self
    
    def copy(self) -> 'Type':
        """Create a deep copy of this type"""
        return deepcopy(self)


@dataclass
class PrimitiveType(Type):
    """Primitive types: int, float, string, bool, none"""
    name: str
    
    def __init__(self, name: str):
        super().__init__(TypeKind.PRIMITIVE)
        self.name = name
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, PrimitiveType):
            return False
        return self.name == other.name
    
    def __hash__(self) -> int:
        return hash((self.kind, self.name))
    
    def to_string(self) -> str:
        return self.name


@dataclass
class TypeVar(Type):
    """Type variable for unification: 'a, 'b, 'T, etc."""
    name: str
    
    def __init__(self, name: str):
        super().__init__(TypeKind.TYPE_VAR)
        self.name = name
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, TypeVar):
            return False
        return self.name == other.name
    
    def __hash__(self) -> int:
        return hash((self.kind, self.name))
    
    def to_string(self) -> str:
        return f"'{self.name}"
    
    def contains_var(self, var_name: str) -> bool:
        return self.name == var_name
    
    def free_vars(self) -> Set[str]:
        return {self.name}
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return subst.get(self.name, self)


@dataclass
class FunctionType(Type):
    """Function type: (param_types) -> return_type"""
    param_types: List[Type]
    return_type: Type
    
    def __init__(self, param_types: List[Type], return_type: Type):
        super().__init__(TypeKind.FUNCTION)
        self.param_types = param_types
        self.return_type = return_type
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, FunctionType):
            return False
        return (self.param_types == other.param_types and 
                self.return_type == other.return_type)
    
    def __hash__(self) -> int:
        return hash((self.kind, tuple(self.param_types), self.return_type))
    
    def to_string(self) -> str:
        params = ", ".join(str(p) for p in self.param_types)
        return f"({params}) -> {self.return_type}"
    
    def contains_var(self, var_name: str) -> bool:
        return (any(p.contains_var(var_name) for p in self.param_types) or
                self.return_type.contains_var(var_name))
    
    def free_vars(self) -> Set[str]:
        result = set()
        for p in self.param_types:
            result.update(p.free_vars())
        result.update(self.return_type.free_vars())
        return result
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return FunctionType(
            [p.substitute(subst) for p in self.param_types],
            self.return_type.substitute(subst)
        )


@dataclass
class GenericType(Type):
    """Generic type with parameters: List<'T>, Map<'K, 'V>"""
    name: str
    type_params: List[Type]
    
    def __init__(self, name: str, type_params: List[Type]):
        super().__init__(TypeKind.GENERIC)
        self.name = name
        self.type_params = type_params
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, GenericType):
            return False
        return (self.name == other.name and 
                self.type_params == other.type_params)
    
    def __hash__(self) -> int:
        return hash((self.kind, self.name, tuple(self.type_params)))
    
    def to_string(self) -> str:
        params = ", ".join(str(p) for p in self.type_params)
        return f"{self.name}<{params}>"
    
    def contains_var(self, var_name: str) -> bool:
        return any(p.contains_var(var_name) for p in self.type_params)
    
    def free_vars(self) -> Set[str]:
        result = set()
        for p in self.type_params:
            result.update(p.free_vars())
        return result
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return GenericType(
            self.name,
            [p.substitute(subst) for p in self.type_params]
        )


@dataclass
class UnionType(Type):
    """Union type: int | string | None"""
    types: List[Type]
    
    def __init__(self, types: List[Type]):
        super().__init__(TypeKind.UNION)
        # Normalize: sort and deduplicate
        self.types = self._normalize(types)
    
    def _normalize(self, types: List[Type]) -> List[Type]:
        """Normalize union type by flattening nested unions and removing duplicates"""
        result: List[Type] = []
        for t in types:
            if t.kind == TypeKind.UNION:
                # Flatten nested unions
                result.extend(t.types)  # type: ignore
            else:
                # Check for duplicates
                is_dup = False
                for existing in result:
                    if existing == t:
                        is_dup = True
                        break
                if not is_dup:
                    result.append(t)
        # Sort by string representation for consistency
        return sorted(result, key=lambda x: str(x))
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, UnionType):
            return False
        return self.types == other.types
    
    def __hash__(self) -> int:
        return hash((self.kind, tuple(self.types)))
    
    def to_string(self) -> str:
        return " | ".join(str(t) for t in self.types)
    
    def contains_var(self, var_name: str) -> bool:
        return any(t.contains_var(var_name) for t in self.types)
    
    def free_vars(self) -> Set[str]:
        result = set()
        for t in self.types:
            result.update(t.free_vars())
        return result
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return UnionType([t.substitute(subst) for t in self.types])
    
    def narrow_to(self, target: Type) -> Optional[Type]:
        """Try to narrow this union to a specific type"""
        for t in self.types:
            if t == target:
                return target
        return None


@dataclass
class ArrayType(Type):
    """Array type: [int]"""
    element_type: Type
    
    def __init__(self, element_type: Type):
        super().__init__(TypeKind.ARRAY)
        self.element_type = element_type
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, ArrayType):
            return False
        return self.element_type == other.element_type
    
    def __hash__(self) -> int:
        return hash((self.kind, self.element_type))
    
    def to_string(self) -> str:
        return f"[{self.element_type}]"
    
    def contains_var(self, var_name: str) -> bool:
        return self.element_type.contains_var(var_name)
    
    def free_vars(self) -> Set[str]:
        return self.element_type.free_vars()
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return ArrayType(self.element_type.substitute(subst))


@dataclass
class TupleType(Type):
    """Tuple type: (int, string, bool)"""
    element_types: List[Type]
    
    def __init__(self, element_types: List[Type]):
        super().__init__(TypeKind.TUPLE)
        self.element_types = element_types
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, TupleType):
            return False
        return self.element_types == other.element_types
    
    def __hash__(self) -> int:
        return hash((self.kind, tuple(self.element_types)))
    
    def to_string(self) -> str:
        return f"({', '.join(str(t) for t in self.element_types)})"
    
    def contains_var(self, var_name: str) -> bool:
        return any(t.contains_var(var_name) for t in self.element_types)
    
    def free_vars(self) -> Set[str]:
        result = set()
        for t in self.element_types:
            result.update(t.free_vars())
        return result
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return TupleType([t.substitute(subst) for t in self.element_types])


@dataclass
class RecordType(Type):
    """Record type: { name: string, age: int }"""
    fields: Dict[str, Type]
    
    def __init__(self, fields: Dict[str, Type]):
        super().__init__(TypeKind.RECORD)
        self.fields = fields
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, RecordType):
            return False
        return self.fields == other.fields
    
    def __hash__(self) -> int:
        return hash((self.kind, tuple(sorted(self.fields.items()))))
    
    def to_string(self) -> str:
        fields = ", ".join(f"{k}: {v}" for k, v in sorted(self.fields.items()))
        return f"{{{fields}}}"
    
    def contains_var(self, var_name: str) -> bool:
        return any(t.contains_var(var_name) for t in self.fields.values())
    
    def free_vars(self) -> Set[str]:
        result = set()
        for t in self.fields.values():
            result.update(t.free_vars())
        return result
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return RecordType({k: v.substitute(subst) for k, v in self.fields.items()})


@dataclass
class DictType(Type):
    """Dictionary type: {string: int} - maps keys of one type to values of another"""
    key_type: Type
    value_type: Type
    
    def __init__(self, key_type: Type, value_type: Type):
        super().__init__(TypeKind.DICT)
        self.key_type = key_type
        self.value_type = value_type
    
    def __eq__(self, other: object) -> bool:
        if not isinstance(other, DictType):
            return False
        return self.key_type == other.key_type and self.value_type == other.value_type
    
    def __hash__(self) -> int:
        return hash((self.kind, self.key_type, self.value_type))
    
    def to_string(self) -> str:
        return f"{{{self.key_type}: {self.value_type}}}"
    
    def contains_var(self, var_name: str) -> bool:
        return self.key_type.contains_var(var_name) or self.value_type.contains_var(var_name)
    
    def free_vars(self) -> Set[str]:
        result = self.key_type.free_vars()
        result.update(self.value_type.free_vars())
        return result
    
    def substitute(self, subst: Dict[str, Type]) -> Type:
        return DictType(
            self.key_type.substitute(subst),
            self.value_type.substitute(subst)
        )


@dataclass
class UnknownType(Type):
    """Unknown type - needs to be inferred"""
    def __init__(self):
        super().__init__(TypeKind.UNKNOWN)
    
    def to_string(self) -> str:
        return "?"


# Common type constants
INT_TYPE = PrimitiveType("int")
FLOAT_TYPE = PrimitiveType("float")
STRING_TYPE = PrimitiveType("string")
BOOL_TYPE = PrimitiveType("bool")
NONE_TYPE = PrimitiveType("none")
UNKNOWN_TYPE = UnknownType()


class TypeEnv:
    """Type environment for tracking variable types in scope"""
    
    def __init__(self, parent: Optional['TypeEnv'] = None):
        self.parent = parent
        self.bindings: Dict[str, Type] = {}
        self.type_schemes: Dict[str, 'TypeScheme'] = {}  # For polymorphism
    
    def lookup(self, name: str) -> Optional[Type]:
        """Look up a variable's type"""
        if name in self.bindings:
            return self.bindings[name]
        if self.parent:
            return self.parent.lookup(name)
        return None
    
    def lookup_scheme(self, name: str) -> Optional['TypeScheme']:
        """Look up a type scheme for polymorphic values"""
        if name in self.type_schemes:
            return self.type_schemes[name]
        if self.parent:
            return self.parent.lookup_scheme(name)
        return None
    
    def bind(self, name: str, type_: Type) -> None:
        """Bind a variable to a type"""
        self.bindings[name] = type_
    
    def bind_scheme(self, name: str, scheme: 'TypeScheme') -> None:
        """Bind a variable to a type scheme (for let-polymorphism)"""
        self.type_schemes[name] = scheme
        self.bindings[name] = scheme.type_
    
    def extend(self) -> 'TypeEnv':
        """Create a child environment"""
        return TypeEnv(self)
    
    def copy(self) -> 'TypeEnv':
        """Create a copy of this environment"""
        env = TypeEnv(self.parent.copy() if self.parent else None)
        env.bindings = dict(self.bindings)
        env.type_schemes = dict(self.type_schemes)
        return env


@dataclass
class TypeScheme:
    """Type scheme for let-polymorphism: forall 'a. 'a -> 'a"""
    quantified_vars: List[str]  # Bound type variables
    type_: Type
    
    @property
    def quantified(self):
        """Backward-compat alias for quantified_vars."""
        return self.quantified_vars

    @property
    def type(self):
        """Backward-compat alias for type_."""
        return self.type_

    def instantiate(self, fresh_var_gen: 'FreshVarGen') -> Type:
        """Instantiate with fresh type variables"""
        subst = {var: TypeVar(fresh_var_gen.fresh()) for var in self.quantified_vars}
        return self.type_.substitute(subst)
    
    def generalize(self, env: TypeEnv, type_: Type) -> 'TypeScheme':
        """Generalize a type into a type scheme"""
        env_vars = self._free_vars_in_env(env)
        type_vars = type_.free_vars()
        quantified = list(type_vars - env_vars)
        return TypeScheme(sorted(quantified), type_)
    
    def _free_vars_in_env(self, env: TypeEnv) -> Set[str]:
        """Get all free type variables in the environment"""
        result: Set[str] = set()
        current = env
        while current:
            for t in current.bindings.values():
                result.update(t.free_vars())
            current = current.parent  # type: ignore
        return result


class FreshVarGen:
    """Generate fresh type variables"""
    
    def __init__(self, prefix: str = "t"):
        self.prefix = prefix
        self.counter = 0
    
    def fresh(self) -> str:
        """Get a fresh type variable name"""
        var = f"{self.prefix}{self.counter}"
        self.counter += 1
        return var
    
    def fresh_type_var(self) -> TypeVar:
        """Get a fresh TypeVar instance"""
        return TypeVar(self.fresh())


class UnificationError(Exception):
    """Error during type unification"""
    def __init__(self, type1: Type, type2: Type, message: str = ""):
        self.type1 = type1
        self.type2 = type2
        self.message = message
        super().__init__(f"Cannot unify {type1} with {type2}: {message}")


class TypeInference:
    """
    Hindley-Milner type inference engine.
    
    Implements Algorithm W for type inference with:
    - Parametric polymorphism (generics)
    - Union types
    - Type narrowing
    """
    
    def __init__(self):
        self.fresh_var_gen = FreshVarGen()
        self.substitution: Dict[str, Type] = {}
        
        # Type narrowing state
        self.narrowing_context: Dict[str, Type] = {}
    
    def fresh_type_var(self) -> TypeVar:
        """Generate a fresh type variable"""
        return self.fresh_var_gen.fresh_type_var()
    
    def unify(self, type1: Type, type2: Type) -> Dict[str, Type]:
        """
        Unify two types, returning a substitution that makes them equal.
        
        This is the heart of Hindley-Milner type inference.
        """
        # Apply current substitution first
        t1 = type1.substitute(self.substitution)
        t2 = type2.substitute(self.substitution)
        
        # Same type - trivial
        if t1 == t2:
            return {}
        
        # Type variable unification (occurs check)
        if t1.kind == TypeKind.TYPE_VAR:
            return self._unify_var(t1, t2)  # type: ignore
        if t2.kind == TypeKind.TYPE_VAR:
            return self._unify_var(t2, t1)  # type: ignore
        
        # Union type unification
        if t1.kind == TypeKind.UNION or t2.kind == TypeKind.UNION:
            return self._unify_union(t1, t2)
        
        # Function type unification
        if t1.kind == TypeKind.FUNCTION and t2.kind == TypeKind.FUNCTION:
            return self._unify_function(t1, t2)  # type: ignore
        
        # Array type unification
        if t1.kind == TypeKind.ARRAY and t2.kind == TypeKind.ARRAY:
            return self._unify_array(t1, t2)  # type: ignore
        
        # Generic type unification
        if t1.kind == TypeKind.GENERIC and t2.kind == TypeKind.GENERIC:
            return self._unify_generic(t1, t2)  # type: ignore
        
        # Tuple type unification
        if t1.kind == TypeKind.TUPLE and t2.kind == TypeKind.TUPLE:
            return self._unify_tuple(t1, t2)  # type: ignore
        
        # Record type unification
        if t1.kind == TypeKind.RECORD and t2.kind == TypeKind.RECORD:
            return self._unify_record(t1, t2)  # type: ignore
        
        # Cannot unify
        raise UnificationError(t1, t2, "incompatible types")
    
    def _unify_var(self, var: TypeVar, type_: Type) -> Dict[str, Type]:
        """Unify a type variable with a type"""
        # Occurs check: prevent infinite types
        if type_.contains_var(var.name):
            raise UnificationError(var, type_, "occurs check failed")
        
        # Bind the variable and store in substitution
        self.substitution[var.name] = type_
        return {var.name: type_}
    
    def _unify_union(self, t1: Type, t2: Type) -> Dict[str, Type]:
        """Unify union types"""
        # Extract union members
        types1 = t1.types if t1.kind == TypeKind.UNION else [t1]
        types2 = t2.types if t2.kind == TypeKind.UNION else [t2]
        
        # Find common types (intersection)
        common: List[Type] = []
        for type1 in types1:
            for type2 in types2:
                if type1 == type2:
                    if type1 not in common:
                        common.append(type1)
                else:
                    # Try to unify members
                    try:
                        self.unify(type1, type2)
                        if type1 not in common:
                            common.append(type1)
                    except UnificationError:
                        pass
        
        if not common:
            raise UnificationError(t1, t2, "no common types in union")
        
        # Return empty substitution if we found common ground
        return {}
    
    def _unify_function(self, t1: FunctionType, t2: FunctionType) -> Dict[str, Type]:
        """Unify function types"""
        if len(t1.param_types) != len(t2.param_types):
            raise UnificationError(t1, t2, "different number of parameters")
        
        result: Dict[str, Type] = {}
        
        # Unify parameter types
        for p1, p2 in zip(t1.param_types, t2.param_types):
            result.update(self.unify(p1, p2))
        
        # Unify return types
        result.update(self.unify(t1.return_type, t2.return_type))
        
        return result
    
    def _unify_array(self, t1: ArrayType, t2: ArrayType) -> Dict[str, Type]:
        """Unify array types"""
        return self.unify(t1.element_type, t2.element_type)
    
    def _unify_generic(self, t1: GenericType, t2: GenericType) -> Dict[str, Type]:
        """Unify generic types"""
        if t1.name != t2.name:
            raise UnificationError(t1, t2, f"different generic types: {t1.name} vs {t2.name}")
        
        if len(t1.type_params) != len(t2.type_params):
            raise UnificationError(t1, t2, "different number of type parameters")
        
        result: Dict[str, Type] = {}
        for p1, p2 in zip(t1.type_params, t2.type_params):
            result.update(self.unify(p1, p2))
        
        return result
    
    def _unify_tuple(self, t1: TupleType, t2: TupleType) -> Dict[str, Type]:
        """Unify tuple types"""
        if len(t1.element_types) != len(t2.element_types):
            raise UnificationError(t1, t2, "tuples have different lengths")
        
        result: Dict[str, Type] = {}
        for e1, e2 in zip(t1.element_types, t2.element_types):
            result.update(self.unify(e1, e2))
        
        return result
    
    def _unify_record(self, t1: RecordType, t2: RecordType) -> Dict[str, Type]:
        """Unify record types"""
        # Check for common fields
        common_fields = set(t1.fields.keys()) & set(t2.fields.keys())
        
        if not common_fields:
            raise UnificationError(t1, t2, "records have no common fields")
        
        result: Dict[str, Type] = {}
        for field in common_fields:
            result.update(self.unify(t1.fields[field], t2.fields[field]))
        
        return result
    
    def apply_subst(self, type_: Type) -> Type:
        """Apply current substitution to a type"""
        return type_.substitute(self.substitution)
    
    def infer_literal(self, value: Any) -> Type:
        """Infer type of a literal value"""
        if isinstance(value, bool):
            return BOOL_TYPE
        elif isinstance(value, int):
            return INT_TYPE
        elif isinstance(value, float):
            return FLOAT_TYPE
        elif isinstance(value, str):
            return STRING_TYPE
        elif value is None:
            return NONE_TYPE
        else:
            return self.fresh_type_var()
    
    def infer_binary_op(self, op: str, left: Type, right: Type) -> Type:
        """Infer type of binary operation"""
        # Arithmetic operators
        if op in ['+', '-', '*', '/', '%']:
            self.unify(left, right)
            return left
        
        # Comparison operators
        if op in ['<', '>', '<=', '>=']:
            self.unify(left, right)
            return BOOL_TYPE
        
        # Equality operators (can compare any types)
        if op in ['==', '!=']:
            return BOOL_TYPE
        
        # Logical operators
        if op in ['&&', '||']:
            self.unify(left, BOOL_TYPE)
            self.unify(right, BOOL_TYPE)
            return BOOL_TYPE
        
        # Unknown operator
        return self.fresh_type_var()
    
    def infer_unary_op(self, op: str, operand: Type) -> Type:
        """Infer type of unary operation"""
        if op == '-':
            return operand  # Numeric negation
        elif op == '!':
            self.unify(operand, BOOL_TYPE)
            return BOOL_TYPE
        else:
            return self.fresh_type_var()
    
    # ==================== TYPE NARROWING ====================
    
    def narrow_type(self, type_: Type, condition: Any, env: TypeEnv) -> Type:
        """
        Narrow a type based on a condition.
        
        Examples:
        - x: int | string, condition: x > 0  -> x: int
        - x: int | None, condition: x != None -> x: int
        """
        if type_.kind != TypeKind.UNION:
            return type_
        
        union_type = type_  # type: ignore
        narrowed_types: List[Type] = []
        
        for member in union_type.types:
            if self._type_matches_condition(member, condition, env):
                narrowed_types.append(member)
        
        if not narrowed_types:
            return type_  # No narrowing possible
        
        if len(narrowed_types) == 1:
            return narrowed_types[0]
        
        return UnionType(narrowed_types)
    
    def _type_matches_condition(self, type_: Type, condition: Any, env: TypeEnv) -> bool:
        """Check if a type could possibly match a condition"""
        # This is a simplified version - full implementation would analyze AST
        condition_str = str(condition).lower()
        
        # None checks
        if 'none' in condition_str and type_.kind == TypeKind.PRIMITIVE:
            if type_ == NONE_TYPE:
                return '!=' in condition_str or 'not' in condition_str
            return '==' in condition_str or 'is' in condition_str
        
        # Numeric comparisons
        if type_ == INT_TYPE or type_ == FLOAT_TYPE:
            if any(op in condition_str for op in ['>', '<', '>=', '<=', '+', '-', '*', '/']):
                return True
        
        # String operations
        if type_ == STRING_TYPE:
            if any(op in condition_str for op in ['startswith', 'endswith', 'in', 'len']):
                return True
        
        # Boolean checks
        if type_ == BOOL_TYPE:
            return True
        
        return True  # Conservative: assume it could match
    
    def narrow_after_type_check(self, type_: Type, checked_type: Type, is_positive: bool) -> Type:
        """
        Narrow a type after a type check.
        
        Example:
        - x: int | string, typeof x == int  -> x: int (is_positive=True)
        - x: int | string, typeof x != int  -> x: string (is_positive=False)
        """
        if type_.kind != TypeKind.UNION:
            return type_
        
        union_type = type_  # type: ignore
        narrowed_types: List[Type] = []
        
        for member in union_type.types:
            matches = self._types_compatible(member, checked_type)
            if is_positive and matches:
                narrowed_types.append(member)
            elif not is_positive and not matches:
                narrowed_types.append(member)
        
        if not narrowed_types:
            return type_
        
        if len(narrowed_types) == 1:
            return narrowed_types[0]
        
        return UnionType(narrowed_types)
    
    def _types_compatible(self, t1: Type, t2: Type) -> bool:
        """Check if two types are compatible (without unification side effects)"""
        try:
            test_inf = TypeInference()
            test_inf.unify(t1, t2)
            return True
        except UnificationError:
            return False
    
    # ==================== GENERIC TYPE HELPERS ====================
    
    def create_generic_type(self, name: str, type_params: List[Type]) -> GenericType:
        """Create a generic type with parameters"""
        return GenericType(name, type_params)
    
    def instantiate_generic(self, generic: GenericType, type_args: List[Type]) -> Type:
        """Instantiate a generic type with concrete type arguments"""
        if len(generic.type_params) != len(type_args):
            raise ValueError(f"Expected {len(generic.type_params)} type arguments, got {len(type_args)}")
        
        subst = {}
        for param, arg in zip(generic.type_params, type_args):
            if param.kind == TypeKind.TYPE_VAR:
                subst[param.name] = arg  # type: ignore
        
        return generic.substitute(subst)
    
    # ==================== TYPE PARSING ====================
    
    def parse_type_annotation(self, annotation: str) -> Type:
        """Parse a type annotation string into a Type object"""
        annotation = annotation.strip()
        
        # Union types: int | string | None
        if '|' in annotation:
            parts = [p.strip() for p in annotation.split('|')]
            types = [self.parse_type_annotation(p) for p in parts]
            return UnionType(types)
        
        # Function types: (int, string) -> bool
        if '->' in annotation:
            parts = annotation.split('->')
            params_str = parts[0].strip()
            return_type = self.parse_type_annotation('->'.join(parts[1:]).strip())
            
            # Parse parameters
            if params_str.startswith('(') and params_str.endswith(')'):
                params_str = params_str[1:-1]
            
            if params_str:
                param_types = [self.parse_type_annotation(p.strip()) 
                              for p in params_str.split(',')]
            else:
                param_types = []
            
            return FunctionType(param_types, return_type)
        
        # Array types: [int]
        if annotation.startswith('[') and annotation.endswith(']'):
            element_type = self.parse_type_annotation(annotation[1:-1])
            return ArrayType(element_type)
        
        # Generic types: List<int>, Map<string, int>
        if '<' in annotation and '>' in annotation:
            name_end = annotation.index('<')
            name = annotation[:name_end].strip()
            params_str = annotation[name_end+1:-1]
            
            # Handle nested generics and commas
            param_types = self._split_type_params(params_str)
            type_params = [self.parse_type_annotation(p.strip()) for p in param_types]
            
            return GenericType(name, type_params)
        
        # Tuple types: (int, string, bool) - but not function type
        if annotation.startswith('(') and annotation.endswith(')') and '->' not in annotation:
            inner = annotation[1:-1]
            if inner:
                element_types = [self.parse_type_annotation(p.strip()) 
                               for p in inner.split(',')]
            else:
                element_types = []
            return TupleType(element_types)
        
        # Record types: { name: string, age: int }
        if annotation.startswith('{') and annotation.endswith('}'):
            inner = annotation[1:-1].strip()
            fields: Dict[str, Type] = {}
            
            if inner:
                for field_str in inner.split(','):
                    if ':' in field_str:
                        field_name, field_type = field_str.split(':', 1)
                        fields[field_name.strip()] = self.parse_type_annotation(field_type.strip())
            
            return RecordType(fields)
        
        # Primitive types
        primitive_map = {
            'int': INT_TYPE,
            'float': FLOAT_TYPE,
            'string': STRING_TYPE,
            'bool': BOOL_TYPE,
            'none': NONE_TYPE,
            'null': NONE_TYPE,
            'void': NONE_TYPE,
        }
        
        if annotation.lower() in primitive_map:
            return primitive_map[annotation.lower()]
        
        # Type variable: 'a, 'T, T
        if annotation.startswith("'"):
            return TypeVar(annotation[1:])
        
        # Unknown type - might be defined later
        return PrimitiveType(annotation)
    
    def _split_type_params(self, params_str: str) -> List[str]:
        """Split type parameters respecting nested brackets"""
        result: List[str] = []
        current = ""
        depth = 0
        
        for char in params_str:
            if char == '<' or char == '[' or char == '{' or char == '(':
                depth += 1
                current += char
            elif char == '>' or char == ']' or char == '}' or char == ')':
                depth -= 1
                current += char
            elif char == ',' and depth == 0:
                result.append(current.strip())
                current = ""
            else:
                current += char
        
        if current.strip():
            result.append(current.strip())
        
        return result


# ==================== AST TYPE INFERENCE ====================

class ASTTypeInference:
    """Type inference for AST nodes"""
    
    def __init__(self):
        self.inference = TypeInference()
        self.env = TypeEnv()
    
    def infer_node(self, node: Any) -> Type:
        """Infer the type of an AST node"""
        if not hasattr(node, 'type'):
            return UNKNOWN_TYPE
        
        node_type = node.type.value if hasattr(node.type, 'value') else str(node.type)
        
        # Literals
        if node_type == 'number_literal':
            if hasattr(node, 'value') and isinstance(node.value, float):
                return FLOAT_TYPE
            return INT_TYPE
        
        if node_type == 'string_literal':
            return STRING_TYPE
        
        if node_type == 'boolean_literal':
            return BOOL_TYPE
        
        if node_type == 'none_literal':
            return NONE_TYPE
        
        # Identifier
        if node_type == 'identifier':
            if hasattr(node, 'name'):
                var_type = self.env.lookup(node.name)
                if var_type:
                    # Check for type narrowing
                    if node.name in self.inference.narrowing_context:
                        return self.inference.narrowing_context[node.name]
                    
                    # Check for polymorphic type scheme
                    scheme = self.env.lookup_scheme(node.name)
                    if scheme:
                        return scheme.instantiate(self.inference.fresh_var_gen)
                    
                    return var_type
            return UNKNOWN_TYPE
        
        # Binary expression
        if node_type == 'binary_expression':
            return self._infer_binary(node)
        
        # Unary expression
        if node_type == 'unary_expression':
            return self._infer_unary(node)
        
        # Function call
        if node_type == 'function_call':
            return self._infer_call(node)
        
        # Array literal
        if node_type == 'array_literal':
            return self._infer_array(node)
        
        # Object literal
        if node_type == 'object_literal':
            return self._infer_object(node)
        
        # Let statement
        if node_type == 'let_statement':
            return self._infer_let(node)
        
        # Function definition
        if node_type == 'function_definition':
            return self._infer_function(node)
        
        # If statement
        if node_type == 'if_statement':
            return self._infer_if(node)
        
        return UNKNOWN_TYPE
    
    def _infer_binary(self, node: Any) -> Type:
        """Infer binary expression type"""
        left_type = self.infer_node(node.left) if hasattr(node, 'left') else UNKNOWN_TYPE
        right_type = self.infer_node(node.right) if hasattr(node, 'right') else UNKNOWN_TYPE
        
        if hasattr(node, 'operator') and node.operator is not None:
            return self.inference.infer_binary_op(node.operator, left_type, right_type)
        
        return UNKNOWN_TYPE
    
    def _infer_unary(self, node: Any) -> Type:
        """Infer unary expression type"""
        operand_type = self.infer_node(node.operand) if hasattr(node, 'operand') else UNKNOWN_TYPE
        
        if hasattr(node, 'operator') and node.operator is not None:
            return self.inference.infer_unary_op(node.operator, operand_type)
        
        return UNKNOWN_TYPE
    
    def _infer_call(self, node: Any) -> Type:
        """Infer function call type"""
        if not hasattr(node, 'callee'):
            return UNKNOWN_TYPE
        
        callee_type = self.infer_node(node.callee)
        
        # Get argument types
        arg_types = []
        if hasattr(node, 'arguments') and node.arguments is not None:
            for arg in node.arguments:
                arg_types.append(self.infer_node(arg))
        
        # If callee is a function type, return its return type
        if callee_type.kind == TypeKind.FUNCTION:
            func_type = callee_type  # type: ignore
            
            # Unify argument types with parameter types
            if len(arg_types) == len(func_type.param_types):
                for arg_t, param_t in zip(arg_types, func_type.param_types):
                    try:
                        self.inference.unify(arg_t, param_t)
                    except UnificationError:
                        pass  # Continue with best effort
            
            return func_type.return_type
        
        return UNKNOWN_TYPE
    
    def _infer_array(self, node: Any) -> Type:
        """Infer array literal type"""
        if not hasattr(node, 'elements') or not node.elements:
            return ArrayType(self.inference.fresh_type_var())
        
        element_types = [self.infer_node(elem) for elem in node.elements]
        
        # Unify all element types
        unified_type = element_types[0]
        for et in element_types[1:]:
            try:
                self.inference.unify(unified_type, et)
            except UnificationError:
                # Create union type if elements don't unify
                unified_type = UnionType([unified_type, et])
        
        return ArrayType(unified_type)
    
    def _infer_object(self, node: Any) -> Type:
        """Infer object literal type"""
        fields: Dict[str, Type] = {}
        
        if hasattr(node, 'properties'):
            for prop in node.properties:
                if hasattr(prop, 'key') and hasattr(prop, 'value'):
                    key = prop.key.name if hasattr(prop.key, 'name') else str(prop.key)
                    fields[key] = self.infer_node(prop.value)
        
        return RecordType(fields)
    
    def _infer_let(self, node: Any) -> Type:
        """Infer let statement type"""
        name = node.name if hasattr(node, 'name') else None
        
        # Check for explicit type annotation
        if hasattr(node, 'type_annotation') and node.type_annotation:
            annotated_type = self.inference.parse_type_annotation(node.type_annotation)
            
            # If there's an initializer, verify it matches
            if hasattr(node, 'initializer') and node.initializer:
                init_type = self.infer_node(node.initializer)
                try:
                    self.inference.unify(annotated_type, init_type)
                except UnificationError:
                    pass  # Type mismatch - could report error
            
            # Bind the variable
            if name:
                self.env.bind(name, annotated_type)
            
            return annotated_type
        
        # No annotation - infer from initializer
        if hasattr(node, 'initializer') and node.initializer:
            init_type = self.infer_node(node.initializer)
            
            # Generalize for let-polymorphism
            if name:
                scheme = TypeScheme([], init_type).generalize(self.env, init_type)
                self.env.bind_scheme(name, scheme)
            
            return init_type
        
        # No annotation, no initializer
        if name:
            self.env.bind(name, self.inference.fresh_type_var())
        
        return NONE_TYPE
    
    def _infer_function(self, node: Any) -> Type:
        """Infer function definition type"""
        # Create new scope
        old_env = self.env
        self.env = self.env.extend()
        
        param_types: List[Type] = []
        
        # Process parameters
        if hasattr(node, 'parameters'):
            for param in node.parameters:
                if hasattr(param, 'type_annotation') and param.type_annotation:
                    param_type = self.inference.parse_type_annotation(param.type_annotation)
                else:
                    param_type = self.inference.fresh_type_var()
                
                param_types.append(param_type)
                
                if hasattr(param, 'name'):
                    self.env.bind(param.name, param_type)
        
        # Infer return type from body
        return_type: Type = NONE_TYPE
        if hasattr(node, 'body'):
            for stmt in node.body:
                stmt_type = self.infer_node(stmt)
                # Last expression/statement determines return type
                return_type = stmt_type
        
        # Check explicit return type annotation
        if hasattr(node, 'return_type') and node.return_type:
            annotated_return = self.inference.parse_type_annotation(node.return_type)
            try:
                self.inference.unify(return_type, annotated_return)
                return_type = annotated_return
            except UnificationError:
                pass  # Type mismatch
        
        # Restore environment
        self.env = old_env
        
        return FunctionType(param_types, return_type)
    
    def _infer_if(self, node: Any) -> Type:
        """Infer if statement type"""
        # Infer condition type
        if hasattr(node, 'condition'):
            cond_type = self.infer_node(node.condition)
            try:
                self.inference.unify(cond_type, BOOL_TYPE)
            except UnificationError:
                pass  # Non-boolean condition
        
        # Apply type narrowing for then branch
        if hasattr(node, 'condition'):
            # Save current narrowing context
            old_narrowing = dict(self.inference.narrowing_context)
            
            # Apply narrowing based on condition
            self._apply_narrowing_from_condition(node.condition)
        
        # Infer then branch type
        then_type: Type = NONE_TYPE
        if hasattr(node, 'then_branch'):
            for stmt in node.then_branch:
                then_type = self.infer_node(stmt)
        
        # Restore narrowing context
        self.inference.narrowing_context = old_narrowing
        
        # Apply opposite narrowing for else branch
        if hasattr(node, 'condition'):
            self._apply_narrowing_from_condition(node.condition, invert=True)
        
        # Infer else branch type
        else_type: Type = NONE_TYPE
        if hasattr(node, 'else_branch') and node.else_branch:
            if isinstance(node.else_branch, list):
                for stmt in node.else_branch:
                    else_type = self.infer_node(stmt)
            else:
                else_type = self.infer_node(node.else_branch)
        
        # Restore narrowing context
        self.inference.narrowing_context = old_narrowing
        
        # If both branches return, the if expression has a union type
        if then_type != NONE_TYPE and else_type != NONE_TYPE:
            try:
                self.inference.unify(then_type, else_type)
                return then_type
            except UnificationError:
                return UnionType([then_type, else_type])
        
        return then_type if then_type != NONE_TYPE else else_type
    
    def _apply_narrowing_from_condition(self, condition: Any, invert: bool = False) -> None:
        """Apply type narrowing based on a condition"""
        if not hasattr(condition, 'type'):
            return
        
        cond_type = condition.type.value if hasattr(condition.type, 'value') else str(condition.type)
        
        # Binary conditions
        if cond_type == 'binary_expression' and hasattr(condition, 'operator'):
            op = condition.operator
            
            # Equality checks
            if op in ['==', '!=']:
                is_positive = (op == '==') != invert
                
                if hasattr(condition, 'left') and hasattr(condition, 'right'):
                    # Check for None
                    right_type = condition.right.type.value if hasattr(condition.right, 'type') else None
                    
                    if right_type == 'none_literal':
                        if hasattr(condition.left, 'name'):
                            var_name = condition.left.name
                            var_type = self.env.lookup(var_name)
                            
                            if var_type and var_type.kind == TypeKind.UNION:
                                narrowed = self.inference.narrow_after_type_check(
                                    var_type, NONE_TYPE, not is_positive
                                )
                                self.inference.narrowing_context[var_name] = narrowed
            
            # Type checks (typeof x == "int")
            elif op in ['isinstance', 'typeof']:
                pass  # Would need runtime type check support
        
        # Identifier (truthy check)
        elif cond_type == 'identifier' and hasattr(condition, 'name'):
            var_name = condition.name
            var_type = self.env.lookup(var_name)
            
            if var_type and var_type.kind == TypeKind.UNION:
                # Narrow to non-None types
                narrowed_types = [t for t in var_type.types if t != NONE_TYPE]  # type: ignore
                if narrowed_types:
                    if len(narrowed_types) == 1:
                        self.inference.narrowing_context[var_name] = narrowed_types[0]
                    else:
                        self.inference.narrowing_context[var_name] = UnionType(narrowed_types)


# ==================== TYPE CHECKER CLASS ====================

class TypeChecker:
    """
    Main type checker that combines inference with error reporting.
    """
    
    def __init__(self):
        self.ast_inference = ASTTypeInference()
        self.errors: List[Tuple[str, Type, Type]] = []
    
    def check(self, node: Any) -> Type:
        """Type check an AST node and return its type"""
        return self.ast_inference.infer_node(node)

    def check_literal(self, value):
        """Type check a literal value. Returns a result object."""
        from collections import namedtuple
        TypeCheckResult = namedtuple("TypeCheckResult", ["type_obj", "is_valid", "errors"])
        if isinstance(value, bool):
            return TypeCheckResult(BOOL_TYPE, True, [])
        elif isinstance(value, int):
            return TypeCheckResult(INT_TYPE, True, [])
        elif isinstance(value, float):
            return TypeCheckResult(FLOAT_TYPE, True, [])
        elif isinstance(value, str):
            return TypeCheckResult(STRING_TYPE, True, [])
        else:
            return TypeCheckResult(None, False, [f"Unknown literal type: {type(value)}"])
    
    def check_program(self, statements: List[Any]) -> Dict[str, Type]:
        """Type check a program and return all variable types"""
        result: Dict[str, Type] = {}
        
        for stmt in statements:
            self.check(stmt)
        
        # Collect all bindings
        env = self.ast_inference.env
        while env:
            for name, type_ in env.bindings.items():
                if name not in result:
                    result[name] = self.ast_inference.inference.apply_subst(type_)
            env = env.parent  # type: ignore
        
        return result
    
    def get_type(self, name: str) -> Optional[Type]:
        """Get the inferred type of a variable"""
        type_ = self.ast_inference.env.lookup(name)
        if type_:
            return self.ast_inference.inference.apply_subst(type_)
        return None


# ==================== CONVENIENCE FUNCTIONS ====================

def infer_type(node: Any) -> Type:
    """Infer the type of an AST node"""
    inference = ASTTypeInference()
    return inference.infer_node(node)


def parse_type(type_str: str) -> Type:
    """Parse a type string into a Type object"""
    inf = TypeInference()
    return inf.parse_type_annotation(type_str)


def unify_types(type1: Type, type2: Type) -> Dict[str, Type]:
    """Unify two types and return the substitution"""
    inf = TypeInference()
    return inf.unify(type1, type2)


def create_union_type(*types: Type) -> UnionType:
    """Create a union type from multiple types"""
    return UnionType(list(types))


def create_function_type(param_types: List[Type], return_type: Type) -> FunctionType:
    """Create a function type"""
    return FunctionType(param_types, return_type)


def create_generic_type(name: str, type_params: List[Type]) -> GenericType:
    """Create a generic type"""
    return GenericType(name, type_params)


def create_array_type(element_type: Type) -> ArrayType:
    """Create an array type"""
    return ArrayType(element_type)


# ==================== EXPORTS ====================

__all__ = [
    # Type classes
    'Type',
    'PrimitiveType',
    'TypeVar',
    'FunctionType',
    'GenericType',
    'UnionType',
    'ArrayType',
    'TupleType',
    'RecordType',
    'UnknownType',
    
    # Type constants
    'INT_TYPE',
    'FLOAT_TYPE',
    'STRING_TYPE',
    'BOOL_TYPE',
    'NONE_TYPE',
    'UNKNOWN_TYPE',
    
    # Enums
    'TypeKind',
    
    # Environment
    'TypeEnv',
    'TypeScheme',
    
    # Inference
    'TypeInference',
    'ASTTypeInference',
    'TypeChecker',
    'FreshVarGen',
    
    # Exceptions
    'UnificationError',
    
    # Convenience functions
    'infer_type',
    'parse_type',
    'unify_types',
    'create_union_type',
    'create_function_type',
    'create_generic_type',
    'create_array_type',
]


# ==================== TEST CODE ====================

if __name__ == "__main__":
    print("Noodle Type Inference System Test")
    print("=" * 50)
    
    # Test 1: Parse types
    print("\n[TEST 1] Parse Type Annotations")
    inf = TypeInference()
    
    types_to_parse = [
        "int",
        "string",
        "int | string",
        "int | string | None",
        "(int, string) -> bool",
        "[int]",
        "List<int>",
        "Map<string, int>",
        "{ name: string, age: int }",
    ]
    
    for type_str in types_to_parse:
        try:
            parsed = inf.parse_type_annotation(type_str)
            print(f"  {type_str} -> {parsed}")
        except Exception as e:
            print(f"  {type_str} -> ERROR: {e}")
    
    # Test 2: Unification
    print("\n[TEST 2] Type Unification")
    
    test_cases = [
        (INT_TYPE, INT_TYPE, "int ~ int"),
        (INT_TYPE, FLOAT_TYPE, "int ~ float"),
        (TypeVar("a"), INT_TYPE, "'a ~ int"),
        (ArrayType(INT_TYPE), ArrayType(TypeVar("a")), "[int] ~ ['a]"),
        (FunctionType([INT_TYPE], STRING_TYPE), 
         FunctionType([TypeVar("a")], STRING_TYPE), 
         "(int) -> string ~ ('a) -> string"),
    ]
    
    for t1, t2, desc in test_cases:
        try:
            test_inf = TypeInference()
            subst = test_inf.unify(t1, t2)
            print(f"  {desc} -> OK")
            if subst:
                print(f"    Substitution: {subst}")
        except UnificationError as e:
            print(f"  {desc} -> FAIL: {e}")
    
    # Test 3: Union types
    print("\n[TEST 3] Union Types")
    
    union1 = UnionType([INT_TYPE, STRING_TYPE])
    union2 = UnionType([INT_TYPE, STRING_TYPE, NONE_TYPE])
    
    print(f"  {union1}")
    print(f"  {union2}")
    
    # Test narrowing
    narrowed = inf.narrow_after_type_check(union2, NONE_TYPE, is_positive=False)
    print(f"  {union2} (not None) -> {narrowed}")
    
    # Test 4: Generic types
    print("\n[TEST 4] Generic Types")
    
    list_int = GenericType("List", [INT_TYPE])
    list_var = GenericType("List", [TypeVar("T")])
    
    print(f"  {list_int}")
    print(f"  {list_var}")
    
    # Test 5: Type environment
    print("\n[TEST 5] Type Environment")
    
    env = TypeEnv()
    env.bind("x", INT_TYPE)
    env.bind("y", STRING_TYPE)
    
    child_env = env.extend()
    child_env.bind("z", FLOAT_TYPE)
    
    print(f"  x in parent: {env.lookup('x')}")
    print(f"  z in child: {child_env.lookup('z')}")
    print(f"  x in child (inherited): {child_env.lookup('x')}")
    
    # Test 6: Function types
    print("\n[TEST 6] Function Types")
    
    fn_type = FunctionType([INT_TYPE, STRING_TYPE], BOOL_TYPE)
    print(f"  {fn_type}")
    print(f"  Free vars: {fn_type.free_vars()}")
    
    generic_fn = FunctionType([TypeVar("a"), TypeVar("a")], TypeVar("a"))
    print(f"  {generic_fn}")
    print(f"  Free vars: {generic_fn.free_vars()}")
    
    print("\n" + "=" * 50)
    print("All tests completed!")

