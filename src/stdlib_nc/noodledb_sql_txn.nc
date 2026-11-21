// noodledb_sql_txn.nc - NoodleDB Transaction API (NC wrapper)
// Fase 7: ACID transactions via snapshot-based BEGIN/COMMIT/ROLLBACK
// Copyright (c) 2026 Michael van Erp. All rights reserved.

extern fn ndb_txn_begin(db: *SqlDatabase) -> int64
extern fn ndb_txn_commit(db: *SqlDatabase) -> int64
extern fn ndb_txn_rollback(db: *SqlDatabase) -> int64
