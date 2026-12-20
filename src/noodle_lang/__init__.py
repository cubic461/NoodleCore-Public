"""
Noodle Lang - AI-native programming language

A modern programming language with built-in support for:
- Async operations
- FFI (Foreign Function Interface)
- Type inference and checking

Usage:
    from noodle_lang import (
        # Async
        async_read_file,

        # FFI
        ffi_load,

        # Type system
        TypeChecker,
    )
"""

# ============================================================================
# ASYNC MODULES (Lazy Import - requires aiofiles, aiohttp, aiosqlite, redis)
# ============================================================================

def __getattr__(name):
    """Lazy import for async modules that require optional dependencies."""
    async_exports = {
        # async_stdlib
        'async_read_file': ('.async_stdlib', 'async_read_file'),
        'async_read_file_bytes': ('.async_stdlib', 'async_read_file_bytes'),
        'async_write_file': ('.async_stdlib', 'async_write_file'),
        'async_append_file': ('.async_stdlib', 'async_append_file'),
        'async_file_exists': ('.async_stdlib', 'async_file_exists'),
        'async_delete_file': ('.async_stdlib', 'async_delete_file'),
        'async_read_json': ('.async_stdlib', 'async_read_json'),
        'async_write_json': ('.async_stdlib', 'async_write_json'),
        'async_http_get': ('.async_stdlib', 'async_http_get'),
        'async_http_post': ('.async_stdlib', 'async_http_post'),
        'async_http_put': ('.async_stdlib', 'async_http_put'),
        'async_http_delete': ('.async_stdlib', 'async_http_delete'),
        'async_http_download': ('.async_stdlib', 'async_http_download'),
        'async_sleep': ('.async_stdlib', 'async_sleep'),
        'async_timeout': ('.async_stdlib', 'async_timeout'),
        'async_map': ('.async_stdlib', 'async_map'),
        'async_map_safe': ('.async_stdlib', 'async_map_safe'),
        'async_for_each': ('.async_stdlib', 'async_for_each'),
        'async_filter': ('.async_stdlib', 'async_filter'),
        'async_parallel': ('.async_stdlib', 'async_parallel'),
        'async_parallel_dict': ('.async_stdlib', 'async_parallel_dict'),
        'async_race': ('.async_stdlib', 'async_race'),
        'async_race_with_timeout': ('.async_stdlib', 'async_race_with_timeout'),
        'async_all': ('.async_stdlib', 'async_all'),
        'async_any': ('.async_stdlib', 'async_any'),
        'async_retry': ('.async_stdlib', 'async_retry'),
        'async_throttle': ('.async_stdlib', 'async_throttle'),
        'HttpResponse': ('.async_stdlib', 'HttpResponse'),
        # async_db
        'async_sql_connect': ('.async_db', 'async_sql_connect'),
        'async_redis_connect': ('.async_db', 'async_redis_connect'),
        'AsyncSQLConnection': ('.async_db', 'AsyncSQLConnection'),
        'AsyncRedisClient': ('.async_db', 'AsyncRedisClient'),
        'ConnectionPool': ('.async_db', 'ConnectionPool'),
        'GepooledeDatabase': ('.async_db', 'GepooledeDatabase'),
        'DatabaseFout': ('.async_db', 'DatabaseFout'),
        'VerbindingsFout': ('.async_db', 'VerbindingsFout'),
        'QueryFout': ('.async_db', 'QueryFout'),
        'RedisFout': ('.async_db', 'RedisFout'),
        'PoolFout': ('.async_db', 'PoolFout'),
    }
    
    if name in async_exports:
        module_name, attr_name = async_exports[name]
        import importlib
        module = importlib.import_module(module_name, package='noodle_lang')
        return getattr(module, attr_name)
    
    raise AttributeError(f"module 'noodle_lang' has no attribute '{name}'")


# ============================================================================
# FFI MODULE
# ============================================================================

from .ffi import (
    FFI,
    ffi_load,
    ffi_call,
    ffi_struct,
    ffi_callback,
    get_platform_libext,
    get_platform_libname,
    FoutFFI,
    FoutLibraryNietGevonden,
    FoutFunctieNietGevonden,
    FoutOngeldigType,
    FoutMemory,
    FoutCallback,
)

# ============================================================================
# TYPE SYSTEM
# ============================================================================

from .type_inference import (
    Type, TypeVar, FunctionType, GenericType, UnionType,
    ArrayType, TupleType, RecordType, PrimitiveType, UnknownType,
    INT_TYPE, FLOAT_TYPE, STRING_TYPE, BOOL_TYPE, NONE_TYPE, UNKNOWN_TYPE,
    TypeInference, TypeKind, UnificationError, TypeEnv, TypeScheme,
    parse_type, unify_types, create_union_type, create_function_type
)

from .type_registry import (
    TypeRegistry, TypeInfo, FunctionInfo, create_type_registry
)

from .typecheck import (
    TypeChecker, TypeCheckResult, typecheck_program
)

from .type_system import (
    NoodleTypeSystem, TypeCheckReport, check_types,
    infer_type_of_expression, integrate_with_compiler
)

# ============================================================================
# PARSER NODES (for struct support)
# ============================================================================

from .parser_new import (
    StructDefinitionNode,
    StructInstantiationNode,
    StructFieldNode,
    FieldAccessNode,
    FieldAssignmentNode,
    NodeType,
    ASTNode,
    ProgramNode,
    parse_source_new,
    parse_file_new,
)

# Alias for backwards compatibility
parse_source = parse_source_new
parse_file = parse_file_new

# ============================================================================
# EXPORTS
# ============================================================================

__all__ = [
    # Version
    '__version__',
    
    # Async - File operations
    'async_read_file',
    'async_read_file_bytes',
    'async_write_file',
    'async_append_file',
    'async_file_exists',
    'async_delete_file',
    'async_read_json',
    'async_write_json',
    
    # Async - HTTP operations
    'async_http_get',
    'async_http_post',
    'async_http_put',
    'async_http_delete',
    'async_http_download',
    'HttpResponse',
    
    # Async - Timing
    'async_sleep',
    'async_timeout',
    
    # Async - Map/ForEach
    'async_map',
    'async_map_safe',
    'async_for_each',
    'async_filter',
    
    # Async - Parallel
    'async_parallel',
    'async_parallel_dict',
    'async_race',
    'async_race_with_timeout',
    'async_all',
    'async_any',
    
    # Async - Utilities
    'async_retry',
    'async_throttle',
    
    # Async - Database
    'async_sql_connect',
    'async_redis_connect',
    'AsyncSQLConnection',
    'AsyncRedisClient',
    'ConnectionPool',
    'GepooledeDatabase',
    'DatabaseFout',
    'VerbindingsFout',
    'QueryFout',
    'RedisFout',
    'PoolFout',
    
    # FFI
    'FFI',
    'ffi_load',
    'ffi_call',
    'ffi_struct',
    'ffi_callback',
    'get_platform_libext',
    'get_platform_libname',
    'FoutFFI',
    'FoutLibraryNietGevonden',
    'FoutFunctieNietGevonden',
    'FoutOngeldigType',
    'FoutMemory',
    'FoutCallback',
    
    # Type classes
    'Type',
    'TypeVar',
    'FunctionType',
    'GenericType',
    'UnionType',
    'ArrayType',
    'TupleType',
    'RecordType',
    'PrimitiveType',
    'UnknownType',
    
    # Type constants
    'INT_TYPE',
    'FLOAT_TYPE',
    'STRING_TYPE',
    'BOOL_TYPE',
    'NONE_TYPE',
    'UNKNOWN_TYPE',
    'TypeKind',
    
    # Type utilities
    'TypeInference',
    'TypeRegistry',
    'TypeChecker',
    'TypeEnv',
    'TypeScheme',
    'UnificationError',
    
    # Type checking API
    'NoodleTypeSystem',
    'TypeCheckReport',
    'TypeCheckResult',
    'check_types',
    'typecheck_program',
    'infer_type_of_expression',
    'integrate_with_compiler',
    
    # Type utilities
    'parse_type',
    'unify_types',
    'create_union_type',
    'create_function_type',
    'create_type_registry',
    
    # Parser nodes (struct support)
    'StructDefinitionNode',
    'StructInstantiationNode',
    'StructFieldNode',
    'FieldAccessNode',
    'FieldAssignmentNode',
    'NodeType',
    'ASTNode',
    'ProgramNode',
    'parse_source_new',
    'parse_source',  # alias
    'parse_file_new',
    'parse_file',  # alias
]

__version__ = '1.2.0'
