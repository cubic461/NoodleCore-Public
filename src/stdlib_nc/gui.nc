// Noodle Standard Library - GUI Module
// Web-based GUI server — replaces tkinter
// Copyright (c) 2026 Michael van Erp
//
// Architecture: NC HTTP server + HTML/CSS frontend + WebSocket events.
// The NC program creates widgets, the module renders them as HTML.
// User interactions come back as HTTP POST / WebSocket messages.
//
// This is BETTER than tkinter:
// - Cross-platform (any browser, any OS, mobile)
// - Remote access (GUI runs in browser, logic in NC)
// - No native GUI dependency
// - Hot-reload (refresh browser = updated UI)
// - Modern CSS styling

include "strutils.nc"

// TCP/HTTP builtins are declared by the NC code generator (STANDARD_RUNTIME)
// No need to redeclare here.

// ============================================
// DATA STRUCTURES
// ============================================

struct Widget {
    id: int64,
    wtype: int64,        // 0=button, 1=label, 2=text, 3=textarea, 4=table, 5=progress, 6=checkbox, 7=dropdown
    text: *int8,         // Label/caption
    value: *int8,        // Current value
    x: int64,
    y: int64,
    w: int64,
    h: int64,
    enabled: bool,
    visible: bool,
    onclick: *void,      // Event callback (function pointer)
    parent: int64        // Parent container ID
}

struct Window {
    title: *int8,
    width: int64,
    height: int64,
    widgets: *int64,     // Raw pointer to widget pool (each widget = WIDGET_SIZE int64s)
    n_widgets: int64,
    cap_widgets: int64,
    port: int64,         // HTTP server port
    server_fd: int64,    // Server socket
    running: bool
}

// ============================================
// CONSTANTS
// ============================================

// Widget field offsets (in int64 units within a Widget block)
let WF_ID: int64 = 0
let WF_WTYPE: int64 = 1
let WF_TEXT: int64 = 2
let WF_VALUE: int64 = 3
let WF_X: int64 = 4
let WF_Y: int64 = 5
let WF_W: int64 = 6
let WF_H: int64 = 7
let WF_ENABLED: int64 = 8
let WF_VISIBLE: int64 = 9
let WF_ONCLICK: int64 = 10
let WF_PARENT: int64 = 11

let WIDGET_SIZE: int64 = 12   // Number of int64 fields per Widget

let WIDGET_BUTTON: int64 = 0
let WIDGET_LABEL: int64 = 1
let WIDGET_TEXT: int64 = 2
let WIDGET_TEXTAREA: int64 = 3
let WIDGET_TABLE: int64 = 4
let WIDGET_PROGRESS: int64 = 5
let WIDGET_CHECKBOX: int64 = 6
let WIDGET_DROPDOWN: int64 = 7
let WIDGET_TAB: int64 = 8
let WIDGET_TREEVIEW: int64 = 9

// Global click handler callback (function pointer)
let _click_handler: int64 = 0

// Register a click handler callback: fn handler(win: *Window, id: int64): void
pub fn gui_on_click(handler: int64): void {
    _click_handler = handler
}

// ============================================
// WIDGET POINTER ARITHMETIC HELPERS
// ============================================

// Get a pointer to a specific field of widget at index
fn _widget_ptr(win: *Window, id: int64, field: int64): *int64 {
    let offset: int64 = id * WIDGET_SIZE + field
    let byte_offset: int64 = offset * 8
    let base: *int64 = (win.widgets as int64 + byte_offset) as *int64
    return base
}

// Read a widget field (using array indexing — avoids *p store bug)
fn _widget_get(win: *Window, id: int64, field: int64): int64 {
    return win.widgets[id * WIDGET_SIZE + field]
}

// Write a widget field (using array indexing — avoids *p store bug)
fn _widget_set(win: *Window, id: int64, field: int64, value: int64): void {
    win.widgets[id * WIDGET_SIZE + field] = value
}

// ============================================
// WINDOW MANAGEMENT
// ============================================

// Create a new window. Returns heap-allocated pointer.
pub fn gui_create_window(title: *int8, width: int64, height: int64): *Window {
    let win: *Window = alloc(88) as *Window    // sizeof(Window) = 11 fields * 8 bytes
    win.title = title
    win.width = width
    win.height = height
    win.cap_widgets = 64
    win.n_widgets = 0
    // Allocate widget pool: 64 widgets * 12 fields * 8 bytes
    win.widgets = alloc(win.cap_widgets * WIDGET_SIZE * 8)
    win.port = 8765  // Default port
    win.server_fd = -1
    win.running = false
    return win
}

// ============================================
// WIDGET MANAGEMENT
// ============================================

// Add a widget to the window. Returns widget ID.
fn gui_add_widget(win: *Window, wtype: int64, text: *int8, x: int64, y: int64, w: int64, h: int64): int64 {
    let id: int64 = win.n_widgets

    // Initialize widget fields via pointer arithmetic
    _widget_set(win, id, WF_ID, id)
    _widget_set(win, id, WF_WTYPE, wtype)
    _widget_set(win, id, WF_TEXT, text as int64)
    _widget_set(win, id, WF_VALUE, "" as int64)
    _widget_set(win, id, WF_X, x)
    _widget_set(win, id, WF_Y, y)
    _widget_set(win, id, WF_W, w)
    _widget_set(win, id, WF_H, h)
    _widget_set(win, id, WF_ENABLED, 1)   // true
    _widget_set(win, id, WF_VISIBLE, 1)   // true
    _widget_set(win, id, WF_ONCLICK, 0)   // null
    _widget_set(win, id, WF_PARENT, -1)

    win.n_widgets = win.n_widgets + 1
    return id
}

// Convenience: add button
pub fn gui_button(win: *Window, text: *int8, x: int64, y: int64): int64 {
    return gui_add_widget(win, WIDGET_BUTTON, text, x, y, 100, 30)
}

// Convenience: add label
pub fn gui_label(win: *Window, text: *int8, x: int64, y: int64): int64 {
    return gui_add_widget(win, WIDGET_LABEL, text, x, y, 200, 20)
}

// Convenience: add text input
pub fn gui_text_input(win: *Window, text: *int8, x: int64, y: int64, w: int64): int64 {
    return gui_add_widget(win, WIDGET_TEXT, text, x, y, w, 25)
}

// Convenience: add textarea
fn gui_textarea(win: *Window, text: *int8, x: int64, y: int64, w: int64, h: int64): int64 {
    return gui_add_widget(win, WIDGET_TEXTAREA, text, x, y, w, h)
}

// Convenience: add progress bar
pub fn gui_progress(win: *Window, x: int64, y: int64, w: int64): int64 {
    return gui_add_widget(win, WIDGET_PROGRESS, "", x, y, w, 20)
}

// Convenience: add checkbox
fn gui_checkbox(win: *Window, text: *int8, x: int64, y: int64): int64 {
    return gui_add_widget(win, WIDGET_CHECKBOX, text, x, y, 200, 25)
}

// Convenience: add dropdown (options = pipe-separated string)
fn gui_dropdown(win: *Window, options: *int8, x: int64, y: int64): int64 {
    let id: int64 = gui_add_widget(win, WIDGET_DROPDOWN, "Dropdown", x, y, 150, 25)
    _widget_set(win, id, WF_VALUE, options as int64)
    return id
}

// Convenience: add table (header = tab-separated, data = newline+tab separated)
pub fn gui_table(win: *Window, header: *int8, data: *int8, x: int64, y: int64): int64 {
    let id: int64 = gui_add_widget(win, WIDGET_TABLE, header, x, y, 400, 200)
    _widget_set(win, id, WF_VALUE, data as int64)
    return id
}

// Convenience: add tab control (labels = pipe-separated, content = pipe-separated)
fn gui_tabs(win: *Window, labels: *int8, content: *int8, x: int64, y: int64): int64 {
    let id: int64 = gui_add_widget(win, WIDGET_TAB, labels, x, y, 500, 300)
    _widget_set(win, id, WF_VALUE, content as int64)
    return id
}

// Convenience: add treeview (root_label, items = newline-separated)
fn gui_treeview(win: *Window, root_label: *int8, items: *int8, x: int64, y: int64): int64 {
    let id: int64 = gui_add_widget(win, WIDGET_TREEVIEW, root_label, x, y, 300, 200)
    _widget_set(win, id, WF_VALUE, items as int64)
    return id
}

// ============================================
// WIDGET PROPERTY ACCESSORS
// ============================================

// Set widget text/label
pub fn gui_set_text(win: *Window, id: int64, text: *int8): void {
    if id < 0 || id >= win.n_widgets {
        return
    }
    _widget_set(win, id, WF_TEXT, text as int64)
}

// Set widget value
fn gui_set_value(win: *Window, id: int64, value: *int8): void {
    if id < 0 || id >= win.n_widgets {
        return
    }
    _widget_set(win, id, WF_VALUE, value as int64)
}

// Get widget value
pub fn gui_get_value(win: *Window, id: int64): *int8 {
    if id < 0 || id >= win.n_widgets {
        return ""
    }
    return _widget_get(win, id, WF_VALUE) as *int8
}

// Set widget enabled state
fn gui_set_enabled(win: *Window, id: int64, enabled: bool): void {
    if id < 0 || id >= win.n_widgets {
        return
    }
    if enabled {
        _widget_set(win, id, WF_ENABLED, 1)
    } else {
        _widget_set(win, id, WF_ENABLED, 0)
    }
}

// Set progress value (0-100)
pub fn gui_set_progress(win: *Window, id: int64, percent: int64): void {
    if id < 0 || id >= win.n_widgets {
        return
    }
    let pct_str: *int8 = __nc_int_to_string(percent)
    _widget_set(win, id, WF_VALUE, pct_str as int64)
}

// ============================================
// HTML RENDERING
// ============================================

// Render the window as HTML page
fn gui_render_html(win: *Window): *int8 {
    // Build HTML string
    let buf: *int8 = alloc(65536) as *int8
    __nc_strcpy(buf, "<!DOCTYPE html><html><head><meta charset='utf-8'>")
    __nc_strcat(buf, "<title>")
    __nc_strcat(buf, win.title)
    __nc_strcat(buf, "</title>")
    __nc_strcat(buf, "<style>")
    __nc_strcat(buf, "* { font-family: -apple-system, sans-serif; box-sizing: border-box; }")
    __nc_strcat(buf, "body { margin: 0; padding: 20px; background: #1e1e1e; color: #e0e0e0; }")
    __nc_strcat(buf, ".widget { position: absolute; }")
    __nc_strcat(buf, ".btn { background: #0a84ff; color: white; border: none; border-radius: 6px; padding: 6px 16px; cursor: pointer; font-size: 13px; }")
    __nc_strcat(buf, ".btn:hover { background: #0070ee; }")
    __nc_strcat(buf, ".btn:disabled { background: #555; cursor: default; }")
    __nc_strcat(buf, ".label { color: #ccc; font-size: 13px; }")
    __nc_strcat(buf, ".input { background: #2d2d2d; color: #fff; border: 1px solid #555; border-radius: 4px; padding: 4px 8px; font-size: 13px; }")
    __nc_strcat(buf, ".textarea { background: #2d2d2d; color: #fff; border: 1px solid #555; border-radius: 4px; padding: 4px; font-family: monospace; font-size: 12px; }")
    __nc_strcat(buf, ".progress { background: #2d2d2d; border-radius: 4px; overflow: hidden; }")
    __nc_strcat(buf, ".progress-bar { background: #0a84ff; height: 100%; transition: width 0.3s; }")
    __nc_strcat(buf, ".checkbox { color: #ccc; }")
    __nc_strcat(buf, ".select { background: #2d2d2d; color: #fff; border: 1px solid #555; border-radius: 4px; padding: 4px 8px; font-size: 13px; }")
    __nc_strcat(buf, ".select option { background: #1e1e1e; }")
    __nc_strcat(buf, "table { border-collapse: collapse; font-size: 12px; }")
    __nc_strcat(buf, "th { background: #333; color: #fff; padding: 4px 8px; text-align: left; border: 1px solid #555; }")
    __nc_strcat(buf, "td { padding: 3px 8px; border: 1px solid #444; color: #ccc; }")
    __nc_strcat(buf, "tr:nth-child(even) { background: #252525; }")
    __nc_strcat(buf, ".tabs { display: flex; flex-direction: column; }")
    __nc_strcat(buf, ".tab-buttons { display: flex; gap: 2px; border-bottom: 2px solid #0a84ff; }")
    __nc_strcat(buf, ".tab-btn { background: #333; color: #aaa; border: none; border-radius: 4px 4px 0 0; padding: 4px 12px; cursor: pointer; font-size: 12px; }")
    __nc_strcat(buf, ".tab-btn.active { background: #0a84ff; color: #fff; }")
    __nc_strcat(buf, ".tab-page { display: none; padding-top: 4px; }")
    __nc_strcat(buf, ".tab-page.active { display: block; }")
    __nc_strcat(buf, ".treeview { font-size: 12px; color: #ccc; }")
    __nc_strcat(buf, ".treeview ul { list-style: none; padding-left: 16px; }")
    __nc_strcat(buf, ".treeview li { padding: 2px 0; }")
    __nc_strcat(buf, ".treeview .leaf::before { content: '\\\\1F50D '; }")
    __nc_strcat(buf, ".hr { border-top: 1px solid #444; margin: 4px 0; }")
    __nc_strcat(buf, ".badge { display: inline-block; background: #0a84ff; color: white; border-radius: 10px; padding: 1px 8px; font-size: 11px; }")
    __nc_strcat(buf, "</style></head><body>")

    // Render each widget
    let i: int64 = 0
    while i < win.n_widgets {
        let visible: int64 = _widget_get(win, i, WF_VISIBLE)
        if visible == 0 {
            i = i + 1
            continue
        }

        let wtype: int64 = _widget_get(win, i, WF_WTYPE)
        let w_text: *int8 = _widget_get(win, i, WF_TEXT) as *int8
        let w_val: *int8 = _widget_get(win, i, WF_VALUE) as *int8
        let wx: int64 = _widget_get(win, i, WF_X)
        let wy: int64 = _widget_get(win, i, WF_Y)
        let ww: int64 = _widget_get(win, i, WF_W)
        let wh: int64 = _widget_get(win, i, WF_H)

        // Position style
        let pos: *int8 = alloc(256) as *int8
        __nc_strcpy(pos, "<div class='widget' style='left:")
        __nc_strcat(pos, __nc_int_to_string(wx))
        __nc_strcat(pos, "px;top:")
        __nc_strcat(pos, __nc_int_to_string(wy))
        __nc_strcat(pos, "px;width:")
        __nc_strcat(pos, __nc_int_to_string(ww))
        __nc_strcat(pos, "px;height:")
        __nc_strcat(pos, __nc_int_to_string(wh))
        __nc_strcat(pos, "px;'>")

        __nc_strcat(buf, pos)

        // Widget-specific HTML
        if wtype == WIDGET_BUTTON {
            __nc_strcat(buf, "<button class='btn' id='w")
            __nc_strcat(buf, __nc_int_to_string(i))
            __nc_strcat(buf, "' onclick=\"nc_click(")
            __nc_strcat(buf, __nc_int_to_string(i))
            __nc_strcat(buf, ")\">")
            __nc_strcat(buf, w_text)
            __nc_strcat(buf, "</button>")
        }
        if wtype == WIDGET_LABEL {
            __nc_strcat(buf, "<span class='label'>")
            __nc_strcat(buf, w_text)
            __nc_strcat(buf, "</span>")
        }
        if wtype == WIDGET_TEXT {
            __nc_strcat(buf, "<input class='input' type='text' id='w")
            __nc_strcat(buf, __nc_int_to_string(i))
            __nc_strcat(buf, "' value='")
            __nc_strcat(buf, w_text)
            __nc_strcat(buf, "'>")
        }
        if wtype == WIDGET_TEXTAREA {
            __nc_strcat(buf, "<textarea class='textarea' id='w")
            __nc_strcat(buf, __nc_int_to_string(i))
            __nc_strcat(buf, "' style='width:")
            __nc_strcat(buf, __nc_int_to_string(ww))
            __nc_strcat(buf, "px;height:")
            __nc_strcat(buf, __nc_int_to_string(wh))
            __nc_strcat(buf, "px;'>")
            __nc_strcat(buf, w_text)
            __nc_strcat(buf, "</textarea>")
        }
        if wtype == WIDGET_PROGRESS {
            __nc_strcat(buf, "<div class='progress' style='width:")
            __nc_strcat(buf, __nc_int_to_string(ww))
            __nc_strcat(buf, "px;height:")
            __nc_strcat(buf, __nc_int_to_string(wh))
            __nc_strcat(buf, "px;'><div class='progress-bar' style='width:")
            __nc_strcat(buf, w_val)
            __nc_strcat(buf, "%'></div></div>")
        }
        if wtype == WIDGET_CHECKBOX {
            __nc_strcat(buf, "<label class='checkbox'><input type='checkbox'>")
            __nc_strcat(buf, w_text)
            __nc_strcat(buf, "</label>")
        }
        if wtype == WIDGET_DROPDOWN {
            // Dropdown: value contains the options as pipe-separated string
            // e.g. "Option1|Option2|Option3"
            __nc_strcat(buf, "<select class='select' id='w")
            __nc_strcat(buf, __nc_int_to_string(i))
            __nc_strcat(buf, "' onchange=\\\"fetch('/change/")
            __nc_strcat(buf, __nc_int_to_string(i))
            __nc_strcat(buf, "?val='+this.value)\\\">")
            // Parse pipe-separated options from value field
            if w_val != 0 {
                let opt_buf: *int8 = alloc(256) as *int8
                let opt_pos: int64 = 0
                let val_pos: int64 = 0
                let ch: int64 = __nc_str_get_char(w_val, val_pos)
                while ch != 0 {
                    if ch == 124 {  // '|' pipe character
                        __nc_str_set_char(opt_buf, opt_pos, 0)
                        __nc_strcat(buf, "<option>")
                        __nc_strcat(buf, opt_buf)
                        __nc_strcat(buf, "</option>")
                        opt_pos = 0
                    } else {
                        __nc_str_set_char(opt_buf, opt_pos, ch)
                        opt_pos = opt_pos + 1
                    }
                    val_pos = val_pos + 1
                    ch = __nc_str_get_char(w_val, val_pos)
                }
                // Last option (no trailing pipe)
                if opt_pos > 0 {
                    __nc_str_set_char(opt_buf, opt_pos, 0)
                    __nc_strcat(buf, "<option>")
                    __nc_strcat(buf, opt_buf)
                    __nc_strcat(buf, "</option>")
                }
            }
            __nc_strcat(buf, "</select>")
        }
        if wtype == WIDGET_TABLE {
            // Table: value contains rows as newline-separated, columns as tab-separated
            // Header row is first line
            __nc_strcat(buf, "<table><thead><tr>")
            // Parse header from text field (tab-separated)
            let hdr_buf: *int8 = alloc(256) as *int8
            let hdr_pos: int64 = 0
            let hdr_bpos: int64 = 0  // separate buffer index
            let hdr_ch: int64 = __nc_str_get_char(w_text, hdr_pos)
            while hdr_ch != 0 {
                if hdr_ch == 9 {  // tab
                    __nc_str_set_char(hdr_buf, hdr_bpos, 0)
                    __nc_strcat(buf, "<th>")
                    __nc_strcat(buf, hdr_buf)
                    __nc_strcat(buf, "</th>")
                    hdr_bpos = 0
                } else {
                    __nc_str_set_char(hdr_buf, hdr_bpos, hdr_ch)
                    hdr_bpos = hdr_bpos + 1
                }
                hdr_pos = hdr_pos + 1
                hdr_ch = __nc_str_get_char(w_text, hdr_pos)
            }
            // Last header column
            if hdr_bpos > 0 {
                __nc_str_set_char(hdr_buf, hdr_bpos, 0)
                __nc_strcat(buf, "<th>")
                __nc_strcat(buf, hdr_buf)
                __nc_strcat(buf, "</th>")
            }
            __nc_strcat(buf, "</tr></thead><tbody>")
            // Parse data rows from value field (newline=row, tab=column)
            if w_val != 0 {
                let row_buf: *int8 = alloc(256) as *int8
                let row_pos: int64 = 0
                let dval_pos: int64 = 0
                let dch: int64 = __nc_str_get_char(w_val, dval_pos)
                let in_cell: bool = false
                while dch != 0 {
                    if dch == 10 {  // newline = end of row
                        __nc_str_set_char(row_buf, row_pos, 0)
                        __nc_strcat(buf, "<td>")
                        __nc_strcat(buf, row_buf)
                        __nc_strcat(buf, "</td></tr><tr>")
                        row_pos = 0
                    } else if dch == 9 {  // tab = column separator
                        __nc_str_set_char(row_buf, row_pos, 0)
                        __nc_strcat(buf, "<td>")
                        __nc_strcat(buf, row_buf)
                        __nc_strcat(buf, "</td>")
                        row_pos = 0
                    } else {
                        __nc_str_set_char(row_buf, row_pos, dch)
                        row_pos = row_pos + 1
                    }
                    dval_pos = dval_pos + 1
                    dch = __nc_str_get_char(w_val, dval_pos)
                }
                // Last cell
                if row_pos > 0 {
                    __nc_str_set_char(row_buf, row_pos, 0)
                    __nc_strcat(buf, "<td>")
                    __nc_strcat(buf, row_buf)
                    __nc_strcat(buf, "</td>")
                }
            }
            __nc_strcat(buf, "</tbody></table>")
        }
        if wtype == WIDGET_TAB {
            // Tab control: text field contains tab labels (pipe-separated)
            // value field contains tab content (pipe-separated)
            // First tab is active by default
            __nc_strcat(buf, "<div class='tabs' id='w")
            __nc_strcat(buf, __nc_int_to_string(i))
            __nc_strcat(buf, "'><div class='tab-buttons'>")
            // Parse tab labels from text (pipe-separated)
            let tab_lbl_buf: *int8 = alloc(128) as *int8
            let lbl_pos: int64 = 0
            let lbl_bpos: int64 = 0
            let lbl_idx: int64 = 0
            let lbl_ch: int64 = __nc_str_get_char(w_text, lbl_pos)
            while lbl_ch != 0 {
                if lbl_ch == 124 {  // pipe
                    __nc_str_set_char(tab_lbl_buf, lbl_bpos, 0)
                    if lbl_idx == 0 {
                        __nc_strcat(buf, "<button class='tab-btn active' onclick=\\\"document.querySelectorAll('#w")
                        __nc_strcat(buf, __nc_int_to_string(i))
                        __nc_strcat(buf, " .tab-btn').forEach(b=>b.classList.remove('active'));document.querySelectorAll('#w")
                        __nc_strcat(buf, __nc_int_to_string(i))
                        __nc_strcat(buf, " .tab-page').forEach(p=>p.classList.remove('active'));this.classList.add('active');document.querySelectorAll('#w")
                        __nc_strcat(buf, __nc_int_to_string(i))
                        __nc_strcat(buf, " .tab-page')[")
                        __nc_strcat(buf, __nc_int_to_string(lbl_idx))
                        __nc_strcat(buf, "].classList.add('active')\\\">")
                    } else {
                        __nc_strcat(buf, "<button class='tab-btn' onclick=\\\"document.querySelectorAll('#w")
                        __nc_strcat(buf, __nc_int_to_string(i))
                        __nc_strcat(buf, " .tab-btn').forEach(b=>b.classList.remove('active'));document.querySelectorAll('#w")
                        __nc_strcat(buf, __nc_int_to_string(i))
                        __nc_strcat(buf, " .tab-page').forEach(p=>p.classList.remove('active'));this.classList.add('active');document.querySelectorAll('#w")
                        __nc_strcat(buf, __nc_int_to_string(i))
                        __nc_strcat(buf, " .tab-page')[")
                        __nc_strcat(buf, __nc_int_to_string(lbl_idx))
                        __nc_strcat(buf, "].classList.add('active')\\\">")
                    }
                    __nc_strcat(buf, tab_lbl_buf)
                    __nc_strcat(buf, "</button>")
                    lbl_bpos = 0
                    lbl_idx = lbl_idx + 1
                } else {
                    __nc_str_set_char(tab_lbl_buf, lbl_bpos, lbl_ch)
                    lbl_bpos = lbl_bpos + 1
                }
                lbl_pos = lbl_pos + 1
                lbl_ch = __nc_str_get_char(w_text, lbl_pos)
            }
            // Last label
            if lbl_bpos > 0 {
                __nc_str_set_char(tab_lbl_buf, lbl_bpos, 0)
                __nc_strcat(buf, "<button class='tab-btn' onclick=\\\"document.querySelectorAll('#w")
                __nc_strcat(buf, __nc_int_to_string(i))
                __nc_strcat(buf, " .tab-btn').forEach(b=>b.classList.remove('active'));document.querySelectorAll('#w")
                __nc_strcat(buf, __nc_int_to_string(i))
                __nc_strcat(buf, " .tab-page').forEach(p=>p.classList.remove('active'));this.classList.add('active');document.querySelectorAll('#w")
                __nc_strcat(buf, __nc_int_to_string(i))
                __nc_strcat(buf, " .tab-page')[")
                __nc_strcat(buf, __nc_int_to_string(lbl_idx))
                __nc_strcat(buf, "].classList.add('active')\\\">")
                __nc_strcat(buf, tab_lbl_buf)
                __nc_strcat(buf, "</button>")
            }
            __nc_strcat(buf, "</div>")
            // Parse tab content pages from value (pipe-separated)
            let pg_buf: *int8 = alloc(512) as *int8
            let pg_pos: int64 = 0
            let pg_bpos: int64 = 0
            let pg_idx: int64 = 0
            let pg_ch: int64 = __nc_str_get_char(w_val, pg_pos)
            while pg_ch != 0 {
                if pg_ch == 124 {  // pipe
                    __nc_str_set_char(pg_buf, pg_bpos, 0)
                    if pg_idx == 0 {
                        __nc_strcat(buf, "<div class='tab-page active'>")
                    } else {
                        __nc_strcat(buf, "<div class='tab-page'>")
                    }
                    __nc_strcat(buf, pg_buf)
                    __nc_strcat(buf, "</div>")
                    pg_bpos = 0
                    pg_idx = pg_idx + 1
                } else {
                    __nc_str_set_char(pg_buf, pg_bpos, pg_ch)
                    pg_bpos = pg_bpos + 1
                }
                pg_pos = pg_pos + 1
                pg_ch = __nc_str_get_char(w_val, pg_pos)
            }
            // Last page
            if pg_bpos > 0 {
                __nc_str_set_char(pg_buf, pg_bpos, 0)
                if pg_idx == 0 {
                    __nc_strcat(buf, "<div class='tab-page active'>")
                } else {
                    __nc_strcat(buf, "<div class='tab-page'>")
                }
                __nc_strcat(buf, pg_buf)
                __nc_strcat(buf, "</div>")
            }
            __nc_strcat(buf, "</div>")
        }
        if wtype == WIDGET_TREEVIEW {
            // TreeView: value contains nested list as indentation format
            // Each line = one node, indentation level = number of leading spaces/2
            // w_text = root node label
            __nc_strcat(buf, "<div class='treeview'><strong>")
            __nc_strcat(buf, w_text)
            __nc_strcat(buf, "</strong><ul>")
            if w_val != 0 {
                let tv_buf: *int8 = alloc(256) as *int8
                let tv_pos: int64 = 0
                let tv_bpos: int64 = 0
                let tv_ch: int64 = __nc_str_get_char(w_val, tv_pos)
                while tv_ch != 0 {
                    if tv_ch == 10 {  // newline
                        __nc_str_set_char(tv_buf, tv_bpos, 0)
                        __nc_strcat(buf, "<li class='leaf'>")
                        __nc_strcat(buf, tv_buf)
                        __nc_strcat(buf, "</li>")
                        tv_bpos = 0
                    } else {
                        __nc_str_set_char(tv_buf, tv_bpos, tv_ch)
                        tv_bpos = tv_bpos + 1
                    }
                    tv_pos = tv_pos + 1
                    tv_ch = __nc_str_get_char(w_val, tv_pos)
                }
                if tv_bpos > 0 {
                    __nc_str_set_char(tv_buf, tv_bpos, 0)
                    __nc_strcat(buf, "<li class='leaf'>")
                    __nc_strcat(buf, tv_buf)
                    __nc_strcat(buf, "</li>")
                }
            }
            __nc_strcat(buf, "</ul></div>")
        }

        __nc_strcat(buf, "</div>")
        i = i + 1
    }

    // Auto-refresh script + nc_click function
    __nc_strcat(buf, "<script>function nc_click(id){let qs='';document.querySelectorAll('input[type=text]').forEach(e=>{qs+='&'+e.id+'='+encodeURIComponent(e.value)});document.querySelectorAll('textarea').forEach(e=>{qs+='&'+e.id+'='+encodeURIComponent(e.value)});fetch('/click/'+id+'?'+qs).then(()=>fetch('/state').then(r=>r.text()).then(h=>{document.body.innerHTML=h}))}setInterval(()=>fetch('/state').then(r=>r.text()).then(h=>{document.body.innerHTML=h}),2000)</script>")
    __nc_strcat(buf, "</body></html>")

    return buf
}

// ============================================
// EVENT LOOP
// ============================================

// Start the GUI server. Blocks until window is closed.
pub fn gui_main_loop(win: *Window): void {
    win.running = true
    win.server_fd = nc_tcp_listen_impl(2, win.port)  // AF_INET=2

    if win.server_fd < 0 {
        print_str("ERROR: Could not start GUI server")
        print_nl()
        return
    }

    print_str("GUI server running at http://localhost:")
    print(win.port)
    print_nl()

    while win.running {
        let client_fd: int64 = nc_tcp_accept_impl(win.server_fd)
        if client_fd < 0 {
            win.running = false
            break
        }

        // Read HTTP request
        let req: *int8 = nc_tcp_recv_impl(client_fd, 4096)

        // Parse request path
        let path: *int8 = nc_http_path(req)

        // Route
        if __nc_strstr(path, "/click/") {
            // Button click event
            let id_str: *int8 = path + 7  // skip "/click/"
            
            // Parse query parameters (input values from browser)
            // Format: /click/13?w6=hostname&w8=admin
            let qmark: int64 = str_find_char(id_str, 63)  // '?'
            if qmark >= 0 {
                // Extract widget ID (before '?')
                __nc_str_set_char(id_str, qmark, 0)  // null-terminate
                _gui_parse_query(win, id_str + qmark + 1)
            }
            
            let id: int64 = __nc_parse_int(id_str, __nc_strlen(id_str))
            gui_handle_click(win, id)

            // Send 204 No Content
            nc_tcp_send_impl(client_fd, "HTTP/1.1 204 No Content\r\n\r\n")
        }
        if __nc_strstr(path, "/change/") {
            // Dropdown/table change event
            let id_str: *int8 = path + 8  // skip "/change/"
            let id: int64 = __nc_parse_int(id_str, __nc_strlen(id_str))
            gui_handle_click(win, id)

            nc_tcp_send_impl(client_fd, "HTTP/1.1 204 No Content\r\n\r\n")
        }
        if path[0] == '/' && path[1] == 0 {
            // Root: serve HTML
            let html: *int8 = gui_render_html(win)
            let response: *int8 = alloc(70000) as *int8
            __nc_strcpy(response, "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n")
            __nc_strcat(response, html)
            nc_tcp_send_impl(client_fd, response)
        }
        if __nc_strstr(path, "/state") {
            // Return updated body HTML
            let html: *int8 = gui_render_html(win)
            nc_tcp_send_impl(client_fd, html)
        }

        nc_tcp_close_impl(client_fd)
    }

    if win.server_fd >= 0 {
        nc_tcp_close_impl(win.server_fd)
    }
}

// Handle button click — dispatches to registered callback
fn gui_handle_click(win: *Window, id: int64): void {
    if _click_handler != 0 {
        // Call the registered handler via function pointer
        let handler: int64 = _click_handler
        handler(win as int64, id)
    }
}

// Parse query parameters from click URL: wN=value&wM=value2
// Updates widget text fields so gui_get_value returns browser-entered text
fn _gui_parse_query(win: *Window, qs: *int8): void {
    let pos: int64 = 0
    let ch: int64 = __nc_str_get_char(qs, pos)
    while ch != 0 {
        // Skip leading '&' if any
        if ch == 38 {
            pos = pos + 1
            ch = __nc_str_get_char(qs, pos)
        }

        // Parse widget ID: wN
        if ch == 119 {
            pos = pos + 1
            let id_start: int64 = pos
            ch = __nc_str_get_char(qs, pos)
            while ch >= 48 && ch <= 57 {
                pos = pos + 1
                ch = __nc_str_get_char(qs, pos)
            }
            let id_str: *int8 = qs + id_start
            let saved: int64 = __nc_str_get_char(qs, pos)
            __nc_str_set_char(qs, pos, 0)
            let wid: int64 = __nc_parse_int(id_str, __nc_strlen(id_str))
            __nc_str_set_char(qs, pos, saved)

            if ch == 61 {
                pos = pos + 1
                let val_start: int64 = pos
                ch = __nc_str_get_char(qs, pos)
                while ch != 0 && ch != 38 {
                    pos = pos + 1
                    ch = __nc_str_get_char(qs, pos)
                }
                let val_end: int64 = pos
                let saved2: int64 = __nc_str_get_char(qs, val_end)
                __nc_str_set_char(qs, val_end, 0)
                _widget_set(win, wid, WF_TEXT, (qs + val_start) as int64)
                __nc_str_set_char(qs, val_end, saved2)
            }
        } else {
            pos = pos + 1
            ch = __nc_str_get_char(qs, pos)
        }
    }
}

// Stop the GUI
pub fn gui_quit(win: *Window): void {
    win.running = false
}
