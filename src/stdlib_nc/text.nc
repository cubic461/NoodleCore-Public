// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// text.nc - Text processing utilities
// Provides wcwidth and strwidth for measuring terminal display width

module text;

// Unicode character width categories
// Width 0: Non-printing (control, combining)
// Width 1: Normal width (ASCII, most chars)
// Width 2: Wide/fullwidth (CJK, emojis)

// Get display width of a single Unicode character
// Returns: 0 (non-printing), 1 (normal), or 2 (wide)
pub fn wcwidth(ch: char): int {
    let code = ch as int;
    
    // Control characters and null
    if (code < 32) or (code >= 0x7F and code < 0xA0) {
        return 0;
    }
    
    // Combining characters (diacritics, etc.)
    if is_combining_char(code) {
        return 0;
    }
    
    // Zero-width characters
    if is_zero_width(code) {
        return 0;
    }
    
    // Wide/fullwidth characters
    if is_wide_char(code) {
        return 2;
    }
    
    // Default: normal width
    return 1;
}

// Check if character is a combining character
fn is_combining_char(code: int): bool {
    // Combining Diacritical Marks
    if code >= 0x0300 and code <= 0x036F {
        return true;
    }
    // Combining Diacritical Marks Extended
    if code >= 0x1AB0 and code <= 0x1AFF {
        return true;
    }
    // Combining Diacritical Marks Supplement
    if code >= 0x1DC0 and code <= 0x1DFF {
        return true;
    }
    // Combining Diacritical Marks for Symbols
    if code >= 0x20D0 and code <= 0x20FF {
        return true;
    }
    // Combining Half Marks
    if code >= 0xFE20 and code <= 0xFE2F {
        return true;
    }
    return false;
}

// Check if character is zero-width
fn is_zero_width(code: int): bool {
    // Zero-width space, non-joiner, joiner
    if code == 0x200B or code == 0x200C or code == 0x200D {
        return true;
    }
    // Left-to-right/right-to-left marks
    if code == 0x200E or code == 0x200F {
        return true;
    }
    // Word joiner
    if code == 0x2060 {
        return true;
    }
    // Zero-width no-break space (BOM)
    if code == 0xFEFF {
        return true;
    }
    return false;
}

// Check if character is wide/fullwidth (CJK, emojis, etc.)
fn is_wide_char(code: int): bool {
    // CJK Radicals Supplement, Kangxi Radicals, etc.
    if code >= 0x2E80 and code <= 0x2FDF {
        return true;
    }
    // CJK Symbols and Punctuation, Hiragana, Katakana, Bopomofo
    if code >= 0x3000 and code <= 0x312F {
        return true;
    }
    // Bopomofo Extended
    if code >= 0x31A0 and code <= 0x31BF {
        return true;
    }
    // CJK Unified Ideographs Extension A
    if code >= 0x3400 and code <= 0x4DBF {
        return true;
    }
    // CJK Unified Ideographs
    if code >= 0x4E00 and code <= 0x9FFF {
        return true;
    }
    // Hangul Syllables
    if code >= 0xAC00 and code <= 0xD7AF {
        return true;
    }
    // CJK Compatibility Ideographs
    if code >= 0xF900 and code <= 0xFAFF {
        return true;
    }
    // Halfwidth and Fullwidth Forms (fullwidth chars)
    if code >= 0xFF01 and code <= 0xFF60 {
        return true;
    }
    // CJK Unified Ideographs Extension B through I
    if code >= 0x20000 and code <= 0x323AF {
        return true;
    }
    // Many emojis (selected ranges)
    if code >= 0x1F300 and code <= 0x1F9FF {
        return true;
    }
    // Dingbats
    if code >= 0x2700 and code <= 0x27BF {
        return true;
    }
    return false;
}

// Calculate the display width of a string
// Accounts for wide characters and zero-width characters
pub fn strwidth(s: string): int {
    let width = 0;
    let chars = s.chars();
    
    for i in 0..chars.len() {
        width += wcwidth(chars[i]);
    }
    
    return width;
}

// Pad string on the right to fit display width
pub fn pad_right(s: string, width: int, pad_char: char = ' '): string {
    let current_width = strwidth(s);
    if current_width >= width {
        return s;
    }
    
    let pad_width = wcwidth(pad_char);
    let needed = width - current_width;
    let pad_count = needed / pad_width;
    
    let result = s;
    for _ in 0..pad_count {
        result += pad_char;
    }
    return result;
}

// Pad string on the left to fit display width
pub fn pad_left(s: string, width: int, pad_char: char = ' '): string {
    let current_width = strwidth(s);
    if current_width >= width {
        return s;
    }
    
    let pad_width = wcwidth(pad_char);
    let needed = width - current_width;
    let pad_count = needed / pad_width;
    
    let result = "";
    for _ in 0..pad_count {
        result += pad_char;
    }
    result += s;
    return result;
}

// Center string within display width
pub fn center(s: string, width: int, pad_char: char = ' '): string {
    let current_width = strwidth(s);
    if current_width >= width {
        return s;
    }
    
    let pad_width = wcwidth(pad_char);
    let total_pad = width - current_width;
    let left_pad = total_pad / 2;
    let right_pad = total_pad - left_pad;
    
    let result = "";
    for _ in 0..(left_pad / pad_width) {
        result += pad_char;
    }
    result += s;
    for _ in 0..(right_pad / pad_width) {
        result += pad_char;
    }
    return result;
}

// Truncate string to fit within display width
pub fn truncate(s: string, max_width: int, ellipsis: string = "..."): string {
    let ellipsis_width = strwidth(ellipsis);
    if strwidth(s) <= max_width {
        return s;
    }
    
    let target_width = max_width - ellipsis_width;
    let chars = s.chars();
    let result = "";
    let current_width = 0;
    
    for i in 0..chars.len() {
        let char_w = wcwidth(chars[i]);
        if current_width + char_w > target_width {
            break;
        }
        result += chars[i];
        current_width += char_w;
    }
    
    return result + ellipsis;
}

// Wrap text to fit within max_width columns
pub fn wrap(s: string, max_width: int): list<string> {
    let words = s.split(" ");
    let lines: list<string> = [];
    let current_line = "";
    let current_width = 0;
    
    for word in words {
        let word_width = strwidth(word);
        let space_width = 0;
        if current_line.len() > 0 {
            space_width = 1;
        }
        
        if current_width + space_width + word_width <= max_width {
            if current_line.len() > 0 {
                current_line += " ";
                current_width += 1;
            }
            current_line += word;
            current_width += word_width;
        } else {
            if current_line.len() > 0 {
                lines.push(current_line);
            }
            current_line = word;
            current_width = word_width;
        }
    }
    
    if current_line.len() > 0 {
        lines.push(current_line);
    }
    
    return lines;
}
