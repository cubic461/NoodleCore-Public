/*
 * nc_link_stubs.h — Stub implementaties voor application link test.
 * 
 * Deze file biedt weak symbolen voor alle 107 undefined symbols
 * zodat de 110 .o files kunnen linken naar een .dylib.
 * 
 * Weak betekent: als een echte implementatie bestaat, wordt de stub
 * overschreven. Zo kunnen we later echte implementaties toevoegen
 * zonder deze stubs te verwijderen.
 */

#include <stdint.h>
#include <stdio.h>

/* ===== CAT A: Python builtins (15) ===== */
__attribute__((weak)) int64_t __abs(int64_t x) { return x < 0 ? -x : x; }
__attribute__((weak)) int64_t __chr(int64_t code) { return code; }
__attribute__((weak)) int64_t __max(int64_t a, int64_t b) { return a > b ? a : b; }
__attribute__((weak)) int64_t __min(int64_t a, int64_t b) { return a < b ? a : b; }
__attribute__((weak)) int64_t __pow(int64_t base, int64_t exp) {
    int64_t r = 1;
    while (exp > 0) { if (exp & 1) r *= base; base *= base; exp >>= 1; }
    return r;
}
__attribute__((weak)) int64_t __round(double x) { return (int64_t)(x >= 0 ? x + 0.5 : x - 0.5); }
__attribute__((weak)) int64_t __array_all(int64_t* arr, int64_t len) { return 1; }
__attribute__((weak)) int64_t __array_sum(int64_t* arr, int64_t len) {
    int64_t s = 0; for (int64_t i = 0; i < len; i++) s += arr[i]; return s;
}
__attribute__((weak)) int64_t __nc_string_index_of(const char* haystack, const char* needle) { return -1; }
__attribute__((weak)) int64_t _bytearray() { return 0; }
__attribute__((weak)) int64_t _bytes() { return 0; }
__attribute__((weak)) int64_t _defaultdict() { return 0; }
__attribute__((weak)) int64_t _dict() { return 0; }
__attribute__((weak)) int64_t _iter() { return 0; }
__attribute__((weak)) int64_t _tuple() { return 0; }

/* ===== CAT D: NC runtime (15) ===== */
__attribute__((weak)) void print_int(int64_t x) { printf("%lld\n", (long long)x); }
__attribute__((weak)) void print_str(const char* s) { printf("%s\n", s); }
__attribute__((weak)) void print_nl(void) { printf("\n"); }
__attribute__((weak)) int64_t nc_argc(void) { return 0; }
__attribute__((weak)) const char* nc_argv(int64_t i) { return ""; }
__attribute__((weak)) int64_t ndb_db_sort_hybrid(void) { return 0; }
__attribute__((weak)) void _create_popup(void) {}
__attribute__((weak)) void _log_func(void) {}
__attribute__((weak)) void _on_success_callback(void) {}
__attribute__((weak)) void _run_full_population_process(void) {}
__attribute__((weak)) int64_t _f(void) { return 0; }
__attribute__((weak)) void __extract_menu_items(void) {}
__attribute__((weak)) void __extract_submenu_items(void) {}
__attribute__((weak)) void __get_menus(void) {}
__attribute__((weak)) void __post_menu(void) {}

/* ===== CAT B: External libs (25) ===== */
/* openpyxl */
__attribute__((weak)) int64_t _Workbook() { return 0; }
__attribute__((weak)) int64_t _load_workbook() { return 0; }
__attribute__((weak)) int64_t _get_column_letter() { return 0; }
__attribute__((weak)) int64_t _PatternFill() { return 0; }
__attribute__((weak)) int64_t _Alignment() { return 0; }
__attribute__((weak)) int64_t _Font() { return 0; }
__attribute__((weak)) int64_t _Table() { return 0; }
/* cryptography */
__attribute__((weak)) int64_t _Fernet() { return 0; }
/* threading */
__attribute__((weak)) int64_t _Lock() { return 0; }
__attribute__((weak)) int64_t _Counter() { return 0; }
__attribute__((weak)) int64_t _ThreadPoolExecutor() { return 0; }
__attribute__((weak)) int64_t _as_completed() { return 0; }
/* unittest.mock */
__attribute__((weak)) int64_t _Mock() { return 0; }
/* pathlib */
__attribute__((weak)) int64_t _Path() { return 0; }
/* HTMLParser */
__attribute__((weak)) int64_t _FormParser__feed() { return 0; }
/* urllib */
__attribute__((weak)) int64_t _urlparse() { return 0; }
/* pandas */
__attribute__((weak)) int64_t _dataframe_to_rows() { return 0; }
/* flask/werkzeug auth */
__attribute__((weak)) int64_t _check_password_hash() { return 0; }
__attribute__((weak)) int64_t _generate_password_hash() { return 0; }
__attribute__((weak)) int64_t _jsonify() { return 0; }
__attribute__((weak)) int64_t _make_response() { return 0; }
__attribute__((weak)) int64_t _redirect() { return 0; }
__attribute__((weak)) int64_t _render_template() { return 0; }
__attribute__((weak)) int64_t _url_for() { return 0; }
/* custom */
__attribute__((weak)) int64_t _is_huawei_file() { return 0; }

/* ===== CAT C: Application classes/methods (52) ===== */
/* These are tkinter framework methods and Python class constructors */
/* that don't exist as C functions. All return 0 (no-op stubs). */

__attribute__((weak)) int64_t _DatabaseManager() { return 0; }
__attribute__((weak)) int64_t _DatabaseWriter() { return 0; }
__attribute__((weak)) int64_t _FirewallConfigTab() { return 0; }
__attribute__((weak)) int64_t _FirewallConfigTabCallbacks() { return 0; }
__attribute__((weak)) int64_t _FirewallCredentials() { return 0; }
__attribute__((weak)) int64_t _FirewallExcelHandler() { return 0; }
__attribute__((weak)) int64_t _FirewallFileHandler() { return 0; }
__attribute__((weak)) int64_t _FirewallIntegration() { return 0; }
__attribute__((weak)) int64_t _FirewallManager() { return 0; }
__attribute__((weak)) int64_t _FirewallPingHandler() { return 0; }
__attribute__((weak)) int64_t _FirewallRuleProcessor() { return 0; }
__attribute__((weak)) int64_t _IntercomScraper() { return 0; }
__attribute__((weak)) int64_t _ProgressCallback() { return 0; }
__attribute__((weak)) int64_t _ProgressQueue() { return 0; }
__attribute__((weak)) int64_t _StatusCallback() { return 0; }
__attribute__((weak)) int64_t _OperationCallback() { return 0; }
__attribute__((weak)) int64_t _TableStyleInfo() { return 0; }
__attribute__((weak)) int64_t _UIElements() { return 0; }

/* Tkinter methods on tab classes */
__attribute__((weak)) int64_t _BrowseTab__after() { return 0; }
__attribute__((weak)) int64_t _BrowseTab__after_cancel() { return 0; }
__attribute__((weak)) int64_t _BrowseTab__compare_function() { return 0; }
__attribute__((weak)) int64_t _ConfigManagementTab__after() { return 0; }
__attribute__((weak)) int64_t _ExcelViewerTab___run_ping() { return 0; }
__attribute__((weak)) int64_t _ExcelViewerTab___update_stats_bar() { return 0; }
__attribute__((weak)) int64_t _ExcelViewerTab__adjust_column_widths() { return 0; }
__attribute__((weak)) int64_t _ExcelViewerTab__create_column_filters() { return 0; }
__attribute__((weak)) int64_t _ExcelViewerTab__perform_search() { return 0; }
__attribute__((weak)) int64_t _ExcelViewerTab__reset_search() { return 0; }
__attribute__((weak)) int64_t _FirewallBackupTab__after() { return 0; }
__attribute__((weak)) int64_t _FirewallConfigTab___on_tree_right_click() { return 0; }
__attribute__((weak)) int64_t _FirewallConfigTab__create_widgets() { return 0; }
__attribute__((weak)) int64_t _FirewallManager___update_progress() { return 0; }
__attribute__((weak)) int64_t _FirewallManager___update_status() { return 0; }
__attribute__((weak)) int64_t _FirewallScraper__log() { return 0; }
__attribute__((weak)) int64_t _IntercomRebootTab__after() { return 0; }
__attribute__((weak)) int64_t _MapTab__after() { return 0; }
__attribute__((weak)) int64_t _MapTab__bind() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__after() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__clipboard_append() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__clipboard_clear() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__create_column_filters() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__perform_general_search() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__update() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__update_idletasks() { return 0; }
__attribute__((weak)) int64_t _NetworkInventoryTab__winfo_toplevel() { return 0; }
__attribute__((weak)) int64_t _OperationCallback___on_error() { return 0; }
__attribute__((weak)) int64_t _OperationCallback___on_success() { return 0; }
__attribute__((weak)) int64_t _SwitchBackupTab__after() { return 0; }
__attribute__((weak)) int64_t _XLSXReaderTab__clipboard_append() { return 0; }
__attribute__((weak)) int64_t _XLSXReaderTab__clipboard_clear() { return 0; }
__attribute__((weak)) int64_t _XLSXReaderTab__update() { return 0; }
__attribute__((weak)) int64_t _XLSXReaderTab__update_idletasks() { return 0; }
