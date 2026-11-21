"""
Noodle Lang - AI-native programming language

A modern programming language with built-in support for:
- JSON, HTTP, DateTime, Path operations
- SQL database connectivity
- Redis caching
- WebSocket communication
- Job scheduling
- Async operations
- FFI (Foreign Function Interface)
- Package management
- Type inference and checking

Usage:
    from noodle_lang import (
        # Core modules
        dumps, loads,           # JSON
        get, post,              # HTTP
        now, today,             # DateTime
        exists, join,           # Path
        md5, sha256,            # Crypto
        
        # New modules
        sql_connect,            # SQL
        RedisClient,            # Redis
        WebSocket,              # WebSocket
        every,                  # Schedule
        
        # Async
        async_read_file,
        async_write_file,
        async_sql_connect,
        
        # FFI
        ffi_load,
        
        # Package manager
        NoodlePkg,
    )
"""

# ============================================================================
# CORE MODULES
# ============================================================================

from .json import dumps, loads, dump, load, pretty, compact, safe_loads
from .http import get, post, put, delete, urlencode
from .datetime import now, today, timestamp, format, parse, timedelta, datetime
from .path import exists, join, basename, dirname, split, ext, read, write
from .crypto import md5, sha256, sha512, random_hex, random_bytes, uuid

# ============================================================================
# STRING METHODS
# ============================================================================

from .string import (
    NoodleString,
    str_split,
    str_trim,
    str_upper,
    str_lower,
    str_contains,
    str_starts_with,
    str_ends_with,
    str_replace,
    str_substring,
    call_string_method,
    get_string_methods,
    STRING_METHODS,
)

# ============================================================================
# NEW MODULES
# ============================================================================

# SQL Database
from .sql import (
    SQLConnection,
    SQLConnectionError,
    SQLQueryError,
    connect as sql_connect,
    execute as sql_execute,
    query as sql_query,
    transaction as sql_transaction,
    connection as sql_connection,
    create_table,
    drop_table,
    insert,
    update,
    delete,
)

# Redis Client
from .redis import (
    RedisClient,
    RedisError,
    RedisConnectionError,
    RedisResponseError,
    connect as redis_connect,
)

# WebSocket
from .websocket import (
    WebSocket,
    WebSocketError,
    connect as websocket_connect,
)

# Schedule
from .schedule import (
    ScheduleEngine,
    ScheduleBuilder,
    Job,
    JobType,
    schedule,
    every,
    at,
    once,
    cron,
    cancel,
    start,
    stop,
    run_pending,
    get_jobs,
    clear,
)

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
# PACKAGE MANAGER
# ============================================================================

from .noodlepkg import (
    NoodlePkg,
    PackageInfo,
    InstalledPackage,
    Version,
    RegistryClient,
    DependencyResolver,
    ConfigManager,
    Installer,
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
# GARBAGE COLLECTOR
# ============================================================================

from .gc import (
    NoodleGC,
    GCObject,
    GCStats,
    GCColor,
    Generation,
    Finalizer,
    GCDisabled,
    create_gc,
    track_object,
    get_object,
    add_ref,
    release_ref,
    collect,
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
    
    # Core modules - JSON
    'dumps',
    'loads',
    'dump',
    'load',
    'pretty',
    'compact',
    'safe_loads',
    
    # Core modules - HTTP
    'get',
    'post',
    'put',
    'delete',
    'urlencode',
    
    # Core modules - DateTime
    'now',
    'today',
    'timestamp',
    'format',
    'parse',
    'timedelta',
    'datetime',
    
    # Core modules - Path
    'exists',
    'join',
    'basename',
    'dirname',
    'split',
    'ext',
    'read',
    'write',
    
    # Core modules - Crypto
    'md5',
    'sha256',
    'sha512',
    'random_hex',
    'random_bytes',
    'uuid',
    
    # String methods
    'NoodleString',
    'str_split',
    'str_trim',
    'str_upper',
    'str_lower',
    'str_contains',
    'str_starts_with',
    'str_ends_with',
    'str_replace',
    'str_substring',
    'call_string_method',
    'get_string_methods',
    'STRING_METHODS',
    
    # New modules - SQL
    'SQLConnection',
    'SQLConnectionError',
    'SQLQueryError',
    'sql_connect',
    'sql_execute',
    'sql_query',
    'sql_transaction',
    'sql_connection',
    'create_table',
    'drop_table',
    'insert',
    'update',
    'delete',
    
    # New modules - Redis
    'RedisClient',
    'RedisError',
    'RedisConnectionError',
    'RedisResponseError',
    'redis_connect',
    
    # New modules - WebSocket
    'WebSocket',
    'WebSocketError',
    'websocket_connect',
    
    # New modules - Schedule
    'ScheduleEngine',
    'ScheduleBuilder',
    'Job',
    'JobType',
    'schedule',
    'every',
    'at',
    'once',
    'cron',
    'cancel',
    'start',
    'stop',
    'run_pending',
    'get_jobs',
    'clear',
    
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
    
    # Package Manager
    'NoodlePkg',
    'PackageInfo',
    'InstalledPackage',
    'Version',
    'RegistryClient',
    'DependencyResolver',
    'ConfigManager',
    'Installer',
    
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
    'parse_file_new',
    
    # Garbage Collector
    'NoodleGC',
    'GCObject',
    'GCStats',
    'GCColor',
    'Generation',
    'Finalizer',
    'GCDisabled',
    'create_gc',
    'track_object',
    'get_object',
    'add_ref',
    'release_ref',
    'collect',
]

__version__ = '1.2.0'
