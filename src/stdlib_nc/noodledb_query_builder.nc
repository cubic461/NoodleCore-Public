// noodledb_query_builder.nc - internal-ref: NC Native Query API
// Query builder zonder SQL strings - directe AST constructie + executor calls
// Copyright (c) 2026 Michael van Erp. All rights reserved.

// Imports from other modules (all resolved at link time)
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn ndb_arena_push() -> void
extern fn ndb_arena_pop_free() -> void

// Helper: read int64 from raw address at byte offset (ResultSet-velden)
fn qb_read_i64(base: int64, byte_off: int64) -> int64 {
    let p: *int64 = ndb_ptr_add_bytes(base, byte_off) as *int64
    return p[0]
}

// Helper: read pointer from raw address at byte offset, then dereference (ResultSet)
fn qb_read_ptr_val(base: int64, byte_off: int64) -> int64 {
    let pp: *int64 = ndb_ptr_add_bytes(base, byte_off) as *int64
    let data_ptr: int64 = pp[0]
    if data_ptr == 0 { return 0 - 1 }
    let dp: *int64 = data_ptr as *int64
    return dp[0]
}

// ========================================
// QUERY BUILDER STRUCT
// ========================================

type NdbQuery = struct {
    db: int64,                // *SqlDatabase handle (raw int64 for cross-module safety)
    table_name: *int8,
    table_name_len: int64,
    where_col: *int8,
    where_col_len: int64,
    where_op: int64,
    where_val: int64,
    has_where: int64,
    order_col: *int8,
    order_col_len: int64,
    order_desc: int64,
    has_order: int64,
    limit_val: int64,
    has_limit: int64,
    select_all: int64,
}

// ========================================
// CONSTANTS (must match parser/executor exactly)
// ========================================

// AST node types (from noodledb_sql_parser.nc)
let QB_AST_SELECT: int64 = 100
let QB_AST_EXPR_COLUMN: int64 = 200
let QB_AST_EXPR_INT: int64 = 201
let QB_AST_EXPR_BINARY: int64 = 205
let QB_AST_EXPR_STAR: int64 = 211

// Operators (from noodledb_sql_parser.nc TK_OP_*)
let QB_TK_OP_EQ: int64 = 14
let QB_TK_OP_NE: int64 = 15
let QB_TK_OP_LT: int64 = 16
let QB_TK_OP_GT: int64 = 17
let QB_TK_OP_LE: int64 = 18
let QB_TK_OP_GE: int64 = 19

// ========================================
// BUILDER FUNCTIONS
// ========================================

// Create a new query builder for a table
// db is a *SqlDatabase raw handle (int64 for cross-module safety)
pub fn ndb_query(db: int64, table: *int8) -> *NdbQuery {
    let q: *NdbQuery = noodle_alloc(sizeof(NdbQuery)) as *NdbQuery
    q.db = db
    q.table_name = table
    q.table_name_len = nc_strlen(table)
    q.has_where = 0
    q.has_order = 0
    q.has_limit = 0
    q.select_all = 1
    q.where_col = null_ptr()
    q.order_col = null_ptr()
    return q
}

// Add WHERE col = value (integer)
pub fn ndb_query_where_eq(q: *NdbQuery, col: *int8, val: int64) -> *NdbQuery {
    q.where_col = col
    q.where_col_len = nc_strlen(col)
    q.where_op = QB_TK_OP_EQ
    q.where_val = val
    q.has_where = 1
    return q
}

// Add WHERE col > value
pub fn ndb_query_where_gt(q: *NdbQuery, col: *int8, val: int64) -> *NdbQuery {
    q.where_col = col
    q.where_col_len = nc_strlen(col)
    q.where_op = QB_TK_OP_GT
    q.where_val = val
    q.has_where = 1
    return q
}

// Add WHERE col < value
pub fn ndb_query_where_lt(q: *NdbQuery, col: *int8, val: int64) -> *NdbQuery {
    q.where_col = col
    q.where_col_len = nc_strlen(col)
    q.where_op = QB_TK_OP_LT
    q.where_val = val
    q.has_where = 1
    return q
}

// Add WHERE col >= value
pub fn ndb_query_where_ge(q: *NdbQuery, col: *int8, val: int64) -> *NdbQuery {
    q.where_col = col
    q.where_col_len = nc_strlen(col)
    q.where_op = QB_TK_OP_GE
    q.where_val = val
    q.has_where = 1
    return q
}

// Add WHERE col <= value
pub fn ndb_query_where_le(q: *NdbQuery, col: *int8, val: int64) -> *NdbQuery {
    q.where_col = col
    q.where_col_len = nc_strlen(col)
    q.where_op = QB_TK_OP_LE
    q.where_val = val
    q.has_where = 1
    return q
}

// Add WHERE col != value
pub fn ndb_query_where_ne(q: *NdbQuery, col: *int8, val: int64) -> *NdbQuery {
    q.where_col = col
    q.where_col_len = nc_strlen(col)
    q.where_op = QB_TK_OP_NE
    q.where_val = val
    q.has_where = 1
    return q
}

// Add ORDER BY col ASC
pub fn ndb_query_order(q: *NdbQuery, col: *int8) -> *NdbQuery {
    q.order_col = col
    q.order_col_len = nc_strlen(col)
    q.order_desc = 0
    q.has_order = 1
    return q
}

// Add ORDER BY col DESC
pub fn ndb_query_order_desc(q: *NdbQuery, col: *int8) -> *NdbQuery {
    q.order_col = col
    q.order_col_len = nc_strlen(col)
    q.order_desc = 1
    q.has_order = 1
    return q
}

// Add LIMIT
pub fn ndb_query_limit(q: *NdbQuery, n: int64) -> *NdbQuery {
    q.limit_val = n
    q.has_limit = 1
    return q
}

// ========================================
// AST CONSTRUCTION (raw byte offsets for cross-module safety)
// ========================================

extern fn sql_ast_alloc(node_type: int64) -> int64
extern fn ndb_arena_alloc_for_qb(size: int64) -> int64

// Build a SELECT AST from the query builder state.
// Uses raw byte offsets because NC codegen cannot resolve AstNode
// field layout across module boundaries.
fn ndb_query_build_ast(q: *NdbQuery) -> int64 {
    // internal-ref: echte field access op *AstNode — de gedeelde struct
    // registry resolveert de layout nu cross-module. De oude
    // qb_ast_set_i64 + AST_OFF_* byte-offset workaround is verwijderd.
    let ast_n: *AstNode = sql_ast_alloc(QB_AST_SELECT) as *AstNode

    // from_table = q.table_name
    ast_n.from_table = q.table_name
    // from_table_len = q.table_name_len
    ast_n.from_table_len = q.table_name_len

    // SELECT *: allocate one AST_EXPR_STAR child
    let star: int64 = sql_ast_alloc(QB_AST_EXPR_STAR)
    ast_n.children = star as *AstNode
    ast_n.num_children = 1

    // WHERE clause: col OP int
    if q.has_where == 1 {
        let col_node: *AstNode = sql_ast_alloc(QB_AST_EXPR_COLUMN) as *AstNode
        col_node.name = q.where_col
        col_node.name_len = q.where_col_len

        let val_node: *AstNode = sql_ast_alloc(QB_AST_EXPR_INT) as *AstNode
        val_node.int_val = q.where_val

        let where_node: *AstNode = sql_ast_alloc(QB_AST_EXPR_BINARY) as *AstNode
        where_node.op = q.where_op
        where_node.left = col_node
        where_node.right = val_node

        ast_n.where_expr = where_node
    }

    // ORDER BY: allocate OrderItem {expr, is_desc, nulls_mode} and set ast.order_by pointer
    // The executor reads ast.order_by (field 17) + ast.num_order_by (field 18).
    // internal-ref: OrderItem layout: {expr: *AstNode (8), is_desc: int64 (8),
    // nulls_mode: int64 (8)} = 24 bytes. nulls_mode = 0 (default PG-semantiek;
    // de query_builder API heeft geen NULLS-optie).
    if q.has_order == 1 {
        // Allocate OrderItem (24 bytes) — internal-ref: via arena (scope-lifetime
        // van ndb_query_execute), niet noodle_alloc (leak bij oude flow).
        // internal-ref: echte field access op *OrderItem.
        let ob_item: *OrderItem = ndb_arena_alloc_for_qb(24) as *OrderItem
        // expr = a COLUMN AstNode for the sort column
        let sort_expr: *AstNode = sql_ast_alloc(QB_AST_EXPR_COLUMN) as *AstNode
        sort_expr.name = q.order_col
        sort_expr.name_len = q.order_col_len
        // OrderItem.expr at offset 0
        ob_item.expr = sort_expr
        // OrderItem.is_desc at offset 8
        ob_item.is_desc = q.order_desc
        // internal-ref: nulls_mode at offset 16 — expliciet 0 zetten (arena
        // hergebruikt geheugen zonder zeroing; internal-ref-les).
        ob_item.nulls_mode = 0
        // Set ast.order_by = &OrderItem
        ast_n.order_by = ob_item as *int64
        ast_n.num_order_by = 1
        // Also set sort_col_name for window/UNION compatibility
        ast_n.sort_col_name = q.order_col
        ast_n.sort_col_name_len = q.order_col_len
        ast_n.sort_desc = q.order_desc
    }

    // LIMIT
    if q.has_limit == 1 {
        ast_n.limit_val = q.limit_val
        ast_n.has_limit = 1
    }

    return ast_n as int64
}

// ========================================
// EXECUTE
// ========================================

extern fn ndb_execute_ast(db: int64, ast: int64,
                          params: int64, num_params: int64) -> int64

// Execute the query and return the result set directly
// No SQL string parsing, no tokenization — direct AST to executor
// internal-ref: build+exec draait in een eigen arena-scope; na exec wordt de
// scope (AST + OrderItem) als geheel vrijgegeven — de ResultSet is een
// aparte alloc en overleeft de scope.
fn ndb_query_execute(q: *NdbQuery) -> int64 {
    ndb_arena_push()
    let ast: int64 = ndb_query_build_ast(q)
    let rs: int64 = ndb_execute_ast(q.db, ast, null_ptr() as int64, 0)
    ndb_arena_pop_free()
    noodle_free(q)
    return rs
}

// Execute and return row count (convenience)
pub fn ndb_query_count(q: *NdbQuery) -> int64 {
    let rs: int64 = ndb_query_execute(q)
    if rs == 0 { return 0 - 1 }
    // ResultSet layout: data(0), num_rows(8), num_cols(16), ..., error(56)
    let err: int64 = qb_read_i64(rs, 56)
    if err != 0 { return 0 - 1 }
    let nrows: int64 = qb_read_i64(rs, 8)
    noodle_free(rs)
    return nrows
}

// Execute and return first value (row 0, col 0)
pub fn ndb_query_first(q: *NdbQuery) -> int64 {
    let rs: int64 = ndb_query_execute(q)
    if rs == 0 { return 0 - 1 }
    let err: int64 = qb_read_i64(rs, 56)
    if err != 0 { return 0 - 1 }
    let nrows: int64 = qb_read_i64(rs, 8)
    if nrows == 0 { return 0 - 1 }
    // ResultSet.data is at offset 0 (pointer to int64 array)
    let val: int64 = qb_read_ptr_val(rs, 0)
    noodle_free(rs)
    return val
}

// ========================================
// DIRECT API (shortcut functions without builder)
// ========================================

// SELECT * FROM table WHERE col = val -> row count
pub fn ndb_count_eq(db: int64, table: *int8, col: *int8, val: int64) -> int64 {
    let q: *NdbQuery = ndb_query(db, table)
    ndb_query_where_eq(q, col, val)
    return ndb_query_count(q)
}

// SELECT * FROM table -> row count
pub fn ndb_count_all(db: int64, table: *int8) -> int64 {
    let q: *NdbQuery = ndb_query(db, table)
    return ndb_query_count(q)
}

// SELECT col FROM table WHERE pk = val -> first value
pub fn ndb_lookup(db: int64, table: *int8, where_col: *int8, val: int64) -> int64 {
    let q: *NdbQuery = ndb_query(db, table)
    ndb_query_where_eq(q, where_col, val)
    return ndb_query_first(q)
}
