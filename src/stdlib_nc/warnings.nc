// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// warnings.nc - Warning system module for Noodle stdlib
// Provides warning generation, filtering, and management

module stdlib.warnings;

/// Warning categories
public enum Category {
    Deprecation,
    Syntax,
    Type,
    Runtime,
    Performance,
    Security,
    Compatibility,
    Style,
    User
}

/// Warning severity
pub enum Severity {
    Low = 1,
    Medium = 2,
    High = 3,
    Critical = 4
}

/// Warning record
pub struct Warning {
    pub id: string;
    pub category: Category;
    pub severity: Severity;
    pub message: string;
    pub file: string;
    pub line: i32;
    pub column: i32;
    pub code: string;
    pub suggestion: string;
    pub count: i32;
}

/// Warning filter rule
pub struct FilterRule {
    pub pattern: string;     // Glob pattern for warning ID
    pub action: FilterAction;
    pub max_count: i32;      // Max times to show (-1 = unlimited)
}

pub enum FilterAction {
    Show,
    Hide,
    Once,      // Show only once
    Error      // Treat as error
}

/// Global state
static mut warnings: []Warning = [];
static mut filters: []FilterRule = [];
static mut warning_count: map<string, i32> = {};
static mut total_count: i32 = 0;
static mut error_count: i32 = 0;
static mut treat_as_error: []string = [];
static mut silence_all: bool = false;

/// Configuration
pub struct Config {
    pub enabled: bool;
    pub max_warnings: i32;
    pub fail_on_error: bool;
    pub show_suggestions: bool;
    pub colorize: bool;
    pub format: string;
}

static mut config: Config = Config {
    enabled: true,
    max_warnings: 100,
    fail_on_error: false,
    show_suggestions: true,
    colorize: true,
    format: "default"
};

/// Initialize warning system
pub fn init(cfg: Config) -> void {
    config = cfg;
    warnings = [];
    warning_count = {};
    total_count = 0;
    error_count = 0;
}

/// Issue a warning
pub fn warn(
    id: string,
    category: Category,
    message: string,
    file: string = "",
    line: i32 = 0,
    column: i32 = 0
) -> void {
    if !config.enabled || silence_all {
        return;
    }
    
    // Check filter rules
    let action = get_action(id);
    if action == FilterAction::Hide {
        return;
    }
    
    // Check max count
    let count = warning_count[id] ?? 0;
    if count > 0 && action == FilterAction::Once {
        return;
    }
    
    // Check if should be error
    let is_error = action == FilterAction::Error || array::contains(treat_as_error, id);
    
    // Create warning
    let w = Warning {
        id: id,
        category: category,
        severity: get_severity(category),
        message: message,
        file: file,
        line: line,
        column: column,
        code: get_code(category),
        suggestion: get_suggestion(id),
        count: count + 1
    };
    
    // Track counts
    warning_count[id] = count + 1;
    total_count += 1;
    if is_error {
        error_count += 1;
    }
    
    // Add to list
    if warnings.len() < config.max_warnings {
        warnings.push(w);
    }
    
    // Output warning
    output_warning(w, is_error);
    
    // Fail if configured
    if is_error && config.fail_on_error {
        sys::exit(1);
    }
}

/// Get filter action for warning ID
fn get_action(id: string) -> FilterAction {
    for rule in filters {
        if glob_match(rule.pattern, id) {
            return rule.action;
        }
    }
    return FilterAction::Show;
}

/// Simple glob matching
fn glob_match(pattern: string, text: string) -> bool {
    // Handle common patterns
    if pattern == "*" {
        return true;
    }
    if pattern == text {
        return true;
    }
    if string::ends_with(pattern, "*") {
        let prefix = nc___slice(pattern, 0, pattern.len() - 1);
        return nc___starts_with(text, prefix);
    }
    if nc___starts_with(pattern, "*") {
        let suffix = nc___slice(pattern, 1, -1);
        return string::ends_with(text, suffix);
    }
    return false;
}

/// Get severity based on category
fn get_severity(category: Category) -> Severity {
    match category {
        Category::Security => return Severity::Critical,
        Category::Deprecation => return Severity::Medium,
        Category::Runtime => return Severity::High,
        Category::Performance => return Severity::Low,
        Category::Compatibility => return Severity::Medium,
        _ => return Severity::Medium
    }
}

/// Get warning code prefix
fn get_code(category: Category) -> string {
    match category {
        Category::Deprecation => return "WDEP",
        Category::Syntax => return "WSYN",
        Category::Type => return "WTYP",
        Category::Runtime => return "WRTN",
        Category::Performance => return "WPER",
        Category::Security => return "WSEC",
        Category::Compatibility => return "WCOM",
        Category::Style => return "WSTY",
        Category::User => return "WUSR",
        _ => return "W???"
    }
}

/// Get suggestion for warning ID
fn get_suggestion(id: string) -> string {
    // Common suggestions based on ID
    match id {
        "deprecated-function" => return "Use the newer alternative function.",
        "unused-variable" => return "Remove unused variable or prefix with _ if intentional.",
        "shadowed-variable" => return "Rename variable to avoid shadowing outer scope.",
        "implicit-conversion" => return "Add explicit cast for clarity.",
        "division-by-zero" => return "Add check for zero divisor.",
        "null-dereference" => return "Add null check before dereferencing.",
        "buffer-overflow" => return "Use bounds-checked array access.",
        "uninitialized-variable" => return "Initialize variable before use.",
        "memory-leak" => return "Free allocated memory.",
        "infinite-loop" => return "Add loop termination condition.",
        _ => return ""
    }
}

/// Output warning to console
fn output_warning(w: Warning, is_error: bool) -> void {
    let mut parts: []string = [];
    
    // Location
    if w.file != "" {
        parts.push(w.file);
        if w.line > 0 {
            parts.push(":" + string::from_i32(w.line));
            if w.column > 0 {
                parts.push(":" + string::from_i32(w.column));
            }
        }
        parts.push(": ");
    }
    
    // Type
    if is_error {
        parts.push("error");
    } else {
        parts.push("warning");
    }
    
    // Code
    parts.push("[" + w.code + "-" + w.id + "]");
    
    // Message
    parts.push(w.message);
    
    // Suggestion
    if config.show_suggestions && w.suggestion != "" {
        parts.push("\n  Suggestion: " + w.suggestion);
    }
    
    let output = string::join(parts, "");
    
    if config.colorize {
        let color = if is_error {
            "\x1b[31m"  // Red
        } else {
            "\x1b[33m"  // Yellow
        };
        io::println(color + output + "\x1b[0m");
    } else {
        io::println(output);
    }
}

/// Convenience functions for common warning types
pub fn deprecation(message: string, file: string = "", line: i32 = 0) -> void {
    warn("deprecated", Category::Deprecation, message, file, line);
}

pub fn syntax(message: string, file: string, line: i32, column: i32 = 0) -> void {
    warn("syntax", Category::Syntax, message, file, line, column);
}

pub fn type_error(message: string, file: string = "", line: i32 = 0) -> void {
    warn("type", Category::Type, message, file, line);
}

pub fn runtime(message: string, file: string = "", line: i32 = 0) -> void {
    warn("runtime", Category::Runtime, message, file, line);
}

pub fn performance(message: string, file: string = "", line: i32 = 0) -> void {
    warn("performance", Category::Performance, message, file, line);
}

pub fn security(message: string, file: string = "", line: i32 = 0) -> void {
    warn("security", Category::Security, message, file, line);
}

pub fn compatibility(message: string, file: string = "", line: i32 = 0) -> void {
    warn("compatibility", Category::Compatibility, message, file, line);
}

pub fn style(message: string, file: string = "", line: i32 = 0) -> void {
    warn("style", Category::Style, message, file, line);
}

pub fn user_warning(message: string, file: string = "", line: i32 = 0) -> void {
    warn("user", Category::User, message, file, line);
}

/// Add filter rule
pub fn add_filter(pattern: string, action: FilterAction, max_count: i32 = -1) -> void {
    filters.push(FilterRule {
        pattern: pattern,
        action: action,
        max_count: max_count
    });
}

/// Clear all filters
pub fn clear_filters() -> void {
    filters = [];
}

/// Treat warning as error
pub fn treat_as_error_add(id: string) -> void {
    treat_as_error.push(id);
}

/// Don't treat warning as error
pub fn treat_as_error_remove(id: string) -> void {
    treat_as_error = array::filter(treat_as_error, fn(x: string) -> bool {
        return x != id;
    });
}

/// Silence all warnings
pub fn silence(enabled: bool = true) -> void {
    silence_all = enabled;
}

/// Get all warnings
pub fn get_warnings() -> []Warning {
    return warnings;
}

/// Get warning count
pub fn count() -> i32 {
    return total_count;
}

/// Get error count
pub fn error_count() -> i32 {
    return error_count;
}

/// Get count for specific warning ID
pub fn count_id(id: string) -> i32 {
    return warning_count[id] ?? 0;
}

/// Check if any warnings occurred
pub fn has_warnings() -> bool {
    return total_count > 0;
}

/// Check if any errors occurred
pub fn has_errors() -> bool {
    return error_count > 0;
}

/// Clear all warnings
pub fn clear() -> void {
    warnings = [];
    warning_count = {};
    total_count = 0;
    error_count = 0;
}

/// Print summary
pub fn summary() -> void {
    if total_count == 0 {
        io::println("No warnings.");
        return;
    }
    
    io::println(__format(
        "Total warnings: {}, errors: {}",
        total_count,
        error_count
    ));
    
    // Group by ID
    let mut grouped: map<string, i32> = {};
    for w in warnings {
        let count = grouped[w.id] ?? 0;
        grouped[w.id] = count + 1;
    }
    
    io::println("By type:");
    for (id, count) in grouped {
        io::println(__format("  {}: {}", id, count));
    }
}

/// Export warnings to file
pub fn export(path: string, format: string = "text") -> bool {
    let content = match format {
        "json" => export_json(),
        "csv" => export_csv(),
        _ => export_text()
    };
    
    return fs::write_text(path, content);
}

fn export_text() -> string {
    let mut lines: []string = [];
    for w in warnings {
        lines.push(__format(
            "{}:{}: {} [{}] {}",
            w.file,
            w.line,
            w.severity,
            w.id,
            w.message
        ));
    }
    return string::join(lines, "\n");
}

fn export_json() -> string {
    let mut lines: []string = ["["];
    for (i, w) in warnings.iter().enumerate() {
        let comma = if i < warnings.len() - 1 { "," } else { "" };
        lines.push(__format(
            "  {{\"id\": \"{}\", \"file\": \"{}\", \"line\": {}, \"message\": \"{}\"}}{}",
            w.id,
            w.file,
            w.line,
            w.message,
            comma
        ));
    }
    lines.push("]");
    return string::join(lines, "\n");
}

fn export_csv() -> string {
    let mut lines: []string = ["id,category,file,line,column,message"];
    for w in warnings {
        lines.push(__format(
            "{},{},{},{},{},{}",
            w.id,
            w.category,
            w.file,
            w.line,
            w.column,
            w.message
        ));
    }
    return string::join(lines, "\n");
}

/// Context manager for temporarily suppressing warnings
pub fn suppress_scope(ids: []string) -> SuppressGuard {
    // Save current filters
    let guard = SuppressGuard {
        saved_filters: filters.clone(),
        saved_ids: ids
    };
    
    // Add hide rules
    for id in ids {
        add_filter(id, FilterAction::Hide);
    }
    
    return guard;
}

pub struct SuppressGuard {
    saved_filters: []FilterRule;
    saved_ids: []string;
}

impl SuppressGuard {
    pub fn drop(self) -> void {
        // Restore filters
        filters = self.saved_filters;
    }
}
