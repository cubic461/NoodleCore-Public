// noodledb_wal_runner.nc - Test runner for WAL tests
// internal-ref: Links against NDB dylib and runs WAL crash recovery tests
// Copyright (c) 2026 Michael van Erp. All rights reserved.

use "noodledb_test_wal.nc"

fn _noodle_main() -> int64 {
    let failures: int64 = ndb_test_wal_run()
    return failures
}
