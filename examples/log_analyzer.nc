// ============================================================
// NC Standalone Demo: Log Analyzer
// Geschreven in pure NC — geen Python, geen @accelerate.
// Demonstrates: structs, methods, file I/O, datetime, try/except
// ============================================================

struct LogEntry {
    timestamp: i64
    level: i64
    message: string
}

struct LogAnalyzer {
    total: i64
    errors: i64
    warnings: i64
}

fn LogAnalyzer__init(self: LogAnalyzer) {
    self.total = 0
    self.errors = 0
    self.warnings = 0
    return 0
}

fn LogAnalyzer__process(self: LogAnalyzer, level: i64) {
    self.total = self.total + 1
    if level == 2 {
        self.errors = self.errors + 1
    }
    if level == 1 {
        self.warnings = self.warnings + 1
    }
    return 0
}

fn LogAnalyzer__summary(self: LogAnalyzer) -> i64 {
    // Returns error count
    return self.errors
}

fn main() -> i64 {
    // Write a log file
    let f = __nc_file_open("app.log", "w")
    __nc_file_write(f, "INFO Starting application\n")
    __nc_file_write(f, "WARN Disk space low\n")
    __nc_file_write(f, "ERROR Connection failed\n")
    __nc_file_write(f, "INFO Retrying\n")
    __nc_file_write(f, "ERROR Timeout\n")
    __nc_file_close(f)
    
    // Analyze
    let analyzer = LogAnalyzer { total: 0, errors: 0, warnings: 0 }
    LogAnalyzer__init(analyzer)
    
    // Simulate processing log entries
    LogAnalyzer__process(analyzer, 0)  // INFO
    LogAnalyzer__process(analyzer, 1)  // WARN
    LogAnalyzer__process(analyzer, 2)  // ERROR
    LogAnalyzer__process(analyzer, 0)  // INFO
    LogAnalyzer__process(analyzer, 2)  // ERROR
    
    // Get current time
    let ts = __nc_time_now()
    let year = __nc_time_year(ts)
    
    // Output report
    let errors = LogAnalyzer__summary(analyzer)
    
    // Try/except demonstration
    let safe_result = 0
    if __nc_try() == 0 {
        safe_result = 100 // 0
        __nc_try_end()
    } else {
        safe_result = 999
    }
    
    // Print report
    print_str("=== Log Analysis Report ===")
    print_nl()
    print_str("Year: ")
    print_int(year)
    print_nl()
    print_str("Total entries: ")
    print_int(analyzer.total)
    print_nl()
    print_str("Warnings: ")
    print_int(analyzer.warnings)
    print_nl()
    print_str("Errors: ")
    print_int(errors)
    print_nl()
    print_str("Safe div result: ")
    print_int(safe_result)
    print_nl()
    
    return errors
}
