// NOO-4133 mini-repro: kleinste NDB-gebruik via de publieke API.
// Reproduceert de SEGV die noodledb_bench.nc raakt (eerste CREATE TABLE).
use "noodledb_sql_api.nc"

fn _noodle_main() -> int64 {
    let db: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(db)
    let rs: *NdbCursor = ndb_api_execute_simple(cur, "CREATE TABLE t1 (id INTEGER PRIMARY KEY, v INTEGER)", 49)
    ndb_bench_print("CREATE TABLE t1 rc-ptr", 0)
    let rs2: *NdbCursor = ndb_api_execute_simple(cur, "INSERT INTO t1 VALUES (1, 100)", 30)
    ndb_bench_print("INSERT rc-ptr", 0)
    return 0
}
