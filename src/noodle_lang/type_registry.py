#!/usr/bin/env python3
"""
Noodle Lang::Type Registry - type_registry.py
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Type Registry for tracking and managing types during compilation.
"""

from dataclasses import dataclass, field
from typing import Dict, List, Optional, Set, Any
from .type_inference import (
    Type, TypeVar, FunctionType, GenericType, UnionType,
    ArrayType, TupleType, RecordType, PrimitiveType,
    TypeEnv, TypeScheme, FreshVarGen
)


@dataclass
class TypeInfo:
    """Complete information about a type"""
    name: str
    type_obj: Type
    is_mutable: bool = True
    is_exported: bool = False
    source_location: Optional[Any] = None
    documentation: Optional[str] = None
    dependencies: Set[str] = field(default_factory=set)
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert to dictionary for serialization"""
        return {
            "name": self.name,
            "type": str(self.type_obj),
            "mutable": self.is_mutable,
            "exported": self.is_exported,
            "location": str(self.source_location) if self.source_location else None,
            "documentation": self.documentation,
            "dependencies": list(self.dependencies)
        }


@dataclass
class FunctionInfo:
    """Complete information about a function"""
    name: str
    type_obj: FunctionType
    parameters: List[str]
    is_mutable: bool = False
    is_exported: bool = False
    source_location: Optional[Any] = None
    documentation: Optional[str] = None
    is_generic: bool = False
    generic_params: List[str] = field(default_factory=list)
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert to dictionary for serialization"""
        return {
            "name": self.name,
            "type": str(self.type_obj),
            "parameters": self.parameters,
            "mutable": self.is_mutable,
            "exported": self.is_exported,
            "location": str(self.source_location) if self.source_location else None,
            "documentation": self.documentation,
            "is_generic": self.is_generic,
            "generic_params": self.generic_params
        }


class TypeRegistry:
    """
    Central registry for all types in a Noodle program.
    
    Features:
    - Track variable types
    - Track function signatures
    - Track custom type definitions
    - Manage type scopes
    - Support for generics
    - Type dependency tracking
    """
    
    def __init__(self):
        self.type_env = TypeEnv()
        self.fresh_var_gen = FreshVarGen()
        
        # Type storage
        self.variables: Dict[str, TypeInfo] = {}
        self.functions: Dict[str, FunctionInfo] = {}
        self.custom_types: Dict[str, TypeInfo] = {}
        self.type_aliases: Dict[str, Type] = {}
        
        # Scope management
        self.scope_stack: List[Dict[str, TypeInfo]] = [{}]
        self.current_scope: int = 0
        
        # Generic type tracking
        self.generic_instances: Dict[str, List[Type]] = {}
        
        # Import tracking
        self.imported_types: Dict[str, str] = {}  # type_name -> module
    
    # ==================== SCOPE MANAGEMENT ====================
    
    def push_scope(self) -> None:
        """Create a new scope"""
        self.current_scope += 1
        self.scope_stack.append({})
        self.type_env = self.type_env.extend()
    
    def pop_scope(self) -> None:
        """Exit current scope"""
        if self.current_scope > 0:
            # Remove scoped variables from global registry before popping
            scoped_vars = self.scope_stack[self.current_scope]
            for name in scoped_vars:
                # Only remove if not in a parent scope
                in_parent = any(name in self.scope_stack[i] for i in range(self.current_scope))
                if not in_parent:
                    self.variables.pop(name, None)
            self.scope_stack.pop()
            self.current_scope -= 1
            if self.type_env.parent:
                self.type_env = self.type_env.parent
    
    def get_current_scope_vars(self) -> Dict[str, TypeInfo]:
        """Get variables in current scope"""
        return self.scope_stack[self.current_scope].copy()
    
    # ==================== VARIABLE REGISTRATION ====================
    
    def register_variable(
        self,
        name: str,
        type_obj: Type,
        is_mutable: bool = True,
        is_exported: bool = False,
        location: Optional[Any] = None,
        documentation: Optional[str] = None
    ) -> TypeInfo:
        """
        Register a variable in the type registry.
        
        Args:
            name: Variable name
            type_obj: Variable type
            is_mutable: Can the variable be reassigned?
            is_exported: Is the variable exported?
            location: Source location
            documentation: Docstring
        
        Returns:
            TypeInfo object for the variable
        """
        # Find dependencies
        dependencies = self._find_type_dependencies(type_obj)
        
        info = TypeInfo(
            name=name,
            type_obj=type_obj,
            is_mutable=is_mutable,
            is_exported=is_exported,
            source_location=location,
            documentation=documentation,
            dependencies=dependencies
        )
        
        # Register in all storage locations
        self.variables[name] = info
        self.scope_stack[self.current_scope][name] = info
        self.type_env.bind(name, type_obj)
        
        return info
    
    def lookup_variable(self, name: str) -> Optional[TypeInfo]:
        """Look up a variable's type information"""
        # Check current scope first, then parent scopes
        for i in range(self.current_scope, -1, -1):
            if name in self.scope_stack[i]:
                return self.scope_stack[i][name]
        
        # Check global registry
        return self.variables.get(name)
    
    def update_variable_type(self, name: str, new_type: Type) -> bool:
        """Update the type of an existing variable (for type inference)"""
        if name in self.variables:
            self.variables[name].type_obj = new_type
            self.type_env.bind(name, new_type)
            
            # Update in all scopes
            for scope in self.scope_stack:
                if name in scope:
                    scope[name].type_obj = new_type
            
            return True
        return False
    
    # ==================== FUNCTION REGISTRATION ====================
    
    def register_function(
        self,
        name: str,
        type_obj: FunctionType,
        parameters: List[str],
        is_exported: bool = False,
        location: Optional[Any] = None,
        documentation: Optional[str] = None,
        generic_params: Optional[List[str]] = None
    ) -> FunctionInfo:
        """
        Register a function in the type registry.
        
        Args:
            name: Function name
            type_obj: Function type signature
            parameters: Parameter names
            is_exported: Is the function exported?
            location: Source location
            documentation: Docstring
            generic_params: Generic type parameters (e.g., ['T', 'U'])
        
        Returns:
            FunctionInfo object for the function
        """
        is_generic = bool(generic_params)
        
        info = FunctionInfo(
            name=name,
            type_obj=type_obj,
            parameters=parameters,
            is_exported=is_exported,
            source_location=location,
            documentation=documentation,
            is_generic=is_generic,
            generic_params=generic_params or []
        )
        
        self.functions[name] = info
        self.type_env.bind(name, type_obj)
        
        return info
    
    def lookup_function(self, name: str) -> Optional[FunctionInfo]:
        """Look up a function's type information"""
        return self.functions.get(name)
    
    def get_function_signature(self, name: str) -> Optional[FunctionType]:
        """Get just the function signature"""
        info = self.functions.get(name)
        return info.type_obj if info else None

    # Backward-compat aliases
    def get_variable(self, name: str) -> Optional[TypeInfo]:
        """Alias for lookup_variable"""
        return self.lookup_variable(name)

    def get_function(self, name: str) -> Optional[FunctionInfo]:
        """Alias for lookup_function"""
        return self.lookup_function(name)
    
    # ==================== CUSTOM TYPE REGISTRATION ====================
    
    def register_custom_type(
        self,
        name: str,
        type_obj: Type,
        is_exported: bool = False,
        location: Optional[Any] = None,
        documentation: Optional[str] = None
    ) -> TypeInfo:
        """
        Register a custom type definition.
        
        Args:
            name: Type name
            type_obj: Type definition
            is_exported: Is the type exported?
            location: Source location
            documentation: Docstring
        
        Returns:
            TypeInfo object for the custom type
        """
        dependencies = self._find_type_dependencies(type_obj)
        
        info = TypeInfo(
            name=name,
            type_obj=type_obj,
            is_mutable=False,  # Types are immutable
            is_exported=is_exported,
            source_location=location,
            documentation=documentation,
            dependencies=dependencies
        )
        
        self.custom_types[name] = info
        self.type_env.bind(name, type_obj)
        
        return info
    
    def lookup_custom_type(self, name: str) -> Optional[TypeInfo]:
        """Look up a custom type definition"""
        return self.custom_types.get(name)
    
    # ==================== TYPE ALIASES ====================
    
    def register_type_alias(self, name: str, target_type: Type) -> None:
        """
        Register a type alias.
        
        Example:
            type StringList = List<string>
        """
        self.type_aliases[name] = target_type
        self.type_env.bind(name, target_type)
    
    def resolve_type_alias(self, name: str) -> Optional[Type]:
        """Resolve a type alias to its target type"""
        return self.type_aliases.get(name)
    
    # ==================== GENERICS ====================
    
    def register_generic_instance(self, generic_name: str, instance_type: Type) -> None:
        """Register an instance of a generic type"""
        if generic_name not in self.generic_instances:
            self.generic_instances[generic_name] = []
        
        self.generic_instances[generic_name].append(instance_type)
    
    def get_generic_instances(self, generic_name: str) -> List[Type]:
        """Get all instances of a generic type"""
        return self.generic_instances.get(generic_name, [])
    
    def create_fresh_type_var(self) -> TypeVar:
        """Create a fresh type variable for inference"""
        return self.fresh_var_gen.fresh_type_var()
    
    # ==================== IMPORTS ====================
    
    def register_imported_type(self, type_name: str, module: str) -> None:
        """Register a type imported from another module"""
        self.imported_types[type_name] = module
    
    def is_imported_type(self, type_name: str) -> bool:
        """Check if a type is imported"""
        return type_name in self.imported_types
    
    # ==================== TYPE DEPENDENCIES ====================
    
    def _find_type_dependencies(self, type_obj: Type) -> Set[str]:
        """Find all type names referenced in a type"""
        dependencies = set()
        
        def walk(t: Type):
            if isinstance(t, PrimitiveType):
                dependencies.add(t.name)
            elif isinstance(t, TypeVar):
                dependencies.add(f"'{t.name}")
            elif isinstance(t, FunctionType):
                for p in t.param_types:
                    walk(p)
                walk(t.return_type)
            elif isinstance(t, GenericType):
                dependencies.add(t.name)
                for p in t.type_params:
                    walk(p)
            elif isinstance(t, UnionType):
                for member in t.types:
                    walk(member)
            elif isinstance(t, ArrayType):
                walk(t.element_type)
            elif isinstance(t, TupleType):
                for e in t.element_types:
                    walk(e)
            elif isinstance(t, RecordType):
                for field_type in t.fields.values():
                    walk(field_type)
        
        walk(type_obj)
        return dependencies
    
    def get_type_dependencies(self, name: str) -> Set[str]:
        """Get all types that a variable/function depends on"""
        if name in self.variables:
            return self.variables[name].dependencies
        if name in self.functions:
            return set()  # Functions don't have dependencies field currently
        if name in self.custom_types:
            return self.custom_types[name].dependencies
        return set()
    
    def get_dependents(self, type_name: str) -> Set[str]:
        """Get all variables/functions that depend on a type"""
        dependents = set()
        
        # Check variables
        for name, info in self.variables.items():
            if type_name in info.dependencies:
                dependents.add(name)
        
        # Check custom types
        for name, info in self.custom_types.items():
            if type_name in info.dependencies:
                dependents.add(name)
        
        return dependents
    
    # ==================== EXPORTS ====================
    
    def get_all_exports(self) -> Dict[str, Any]:
        """Get all exported types, functions, and variables"""
        exports = {
            "types": {},
            "functions": {},
            "variables": {}
        }
        
        for name, info in self.custom_types.items():
            if info.is_exported:
                exports["types"][name] = info.to_dict()
        
        for name, info in self.functions.items():
            if info.is_exported:
                exports["functions"][name] = info.to_dict()
        
        for name, info in self.variables.items():
            if info.is_exported:
                exports["variables"][name] = info.to_dict()
        
        return exports
    
    # ==================== SERIALIZATION ====================
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert entire registry to dictionary"""
        return {
            "variables": {name: info.to_dict() for name, info in self.variables.items()},
            "functions": {name: info.to_dict() for name, info in self.functions.items()},
            "custom_types": {name: info.to_dict() for name, info in self.custom_types.items()},
            "type_aliases": {name: str(t) for name, t in self.type_aliases.items()},
            "scope_depth": self.current_scope,
            "imported_types": self.imported_types
        }
    
    def to_json(self) -> str:
        """Convert to JSON string"""
        import json
        return json.dumps(self.to_dict(), indent=2)
    
    # ==================== UTILITIES ====================
    
    def get_type_at_location(self, location: Any) -> Optional[TypeInfo]:
        """Find the type at a specific source location"""
        # Check variables
        for info in self.variables.values():
            if info.source_location == location:
                return info
        
        # Check functions
        for info in self.functions.values():
            if info.source_location == location:
                # Convert FunctionInfo to TypeInfo
                return TypeInfo(
                    name=info.name,
                    type_obj=info.type_obj,
                    is_mutable=info.is_mutable,
                    is_exported=info.is_exported,
                    source_location=info.source_location,
                    documentation=info.documentation
                )
        
        return None
    
    def clear(self) -> None:
        """Clear the entire registry"""
        self.variables.clear()
        self.functions.clear()
        self.custom_types.clear()
        self.type_aliases.clear()
        self.scope_stack = [{}]
        self.current_scope = 0
        self.generic_instances.clear()
        self.imported_types.clear()
        self.type_env = TypeEnv()
        self.fresh_var_gen = FreshVarGen()
    
    def copy(self) -> 'TypeRegistry':
        """Create a deep copy of the registry"""
        from copy import deepcopy
        new_registry = TypeRegistry()
        
        new_registry.variables = deepcopy(self.variables)
        new_registry.functions = deepcopy(self.functions)
        new_registry.custom_types = deepcopy(self.custom_types)
        new_registry.type_aliases = deepcopy(self.type_aliases)
        new_registry.scope_stack = deepcopy(self.scope_stack)
        new_registry.current_scope = self.current_scope
        new_registry.generic_instances = deepcopy(self.generic_instances)
        new_registry.imported_types = self.imported_types.copy()
        new_registry.type_env = deepcopy(self.type_env)
        
        return new_registry
    
    def merge(self, other: 'TypeRegistry') -> None:
        """Merge another registry into this one"""
        self.variables.update(other.variables)
        self.functions.update(other.functions)
        self.custom_types.update(other.custom_types)
        self.type_aliases.update(other.type_aliases)
        self.imported_types.update(other.imported_types)
    
    # ==================== STATISTICS ====================
    
    def get_statistics(self) -> Dict[str, int]:
        """Get statistics about the registry"""
        return {
            "total_variables": len(self.variables),
            "total_functions": len(self.functions),
            "total_custom_types": len(self.custom_types),
            "total_type_aliases": len(self.type_aliases),
            "scope_depth": self.current_scope,
            "generic_instances": sum(len(instances) for instances in self.generic_instances.values()),
            "imported_types": len(self.imported_types)
        }


# ==================== CONVENIENCE FUNCTIONS ====================

def create_type_registry() -> TypeRegistry:
    """Create a new type registry"""
    return TypeRegistry()


# ==================== TEST CODE ====================

if __name__ == "__main__":
    from type_inference import INT_TYPE, STRING_TYPE, BOOL_TYPE, FunctionType
    
    print("Type Registry Test")
    print("=" * 50)
    
    registry = TypeRegistry()
    
    # Test variable registration
    print("\n[TEST 1] Variable Registration")
    var_info = registry.register_variable(
        name="x",
        type_obj=INT_TYPE,
        is_mutable=True,
        location="test.nc:10:5"
    )
    print(f"  Registered: {var_info.name}: {var_info.type_obj}")
    
    # Test function registration
    print("\n[TEST 2] Function Registration")
    fn_type = FunctionType([INT_TYPE, STRING_TYPE], BOOL_TYPE)
    fn_info = registry.register_function(
        name="process",
        type_obj=fn_type,
        parameters=["count", "name"],
        is_exported=True
    )
    print(f"  Registered: {fn_info.name}: {fn_info.type_obj}")
    print(f"  Parameters: {fn_info.parameters}")
    
    # Test scope management
    print("\n[TEST 3] Scope Management")
    registry.push_scope()
    inner_var = registry.register_variable("y", STRING_TYPE)
    print(f"  Inner scope variable: {inner_var.name}")
    
    lookup = registry.lookup_variable("y")
    print(f"  Lookup 'y' in inner scope: {lookup.name if lookup else 'NOT FOUND'}")
    
    lookup_x = registry.lookup_variable("x")
    print(f"  Lookup 'x' from outer scope: {lookup_x.name if lookup_x else 'NOT FOUND'}")
    
    registry.pop_scope()
    lookup_after_pop = registry.lookup_variable("y")
    print(f"  Lookup 'y' after pop: {lookup_after_pop.name if lookup_after_pop else 'NOT FOUND'}")
    
    # Test statistics
    print("\n[TEST 4] Statistics")
    stats = registry.get_statistics()
    print(f"  Variables: {stats['total_variables']}")
    print(f"  Functions: {stats['total_functions']}")
    
    print("\n" + "=" * 50)
    print("All tests completed!")
