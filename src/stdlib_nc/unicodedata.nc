// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// unicodedata.nc - Unicode character database utilities
// Provides access to Unicode character properties and names

module unicodedata;

// Unicode general categories
pub enum Category {
    Lu,  // Letter, uppercase
    Ll,  // Letter, lowercase
    Lt,  // Letter, titlecase
    Lm,  // Letter, modifier
    Lo,  // Letter, other
    Mn,  // Mark, nonspacing
    Mc,  // Mark, spacing combining
    Me,  // Mark, enclosing
    Nd,  // Number, decimal digit
    Nl,  // Number, letter
    No,  // Number, other
    Pc,  // Punctuation, connector
    Pd,  // Punctuation, dash
    Ps,  // Punctuation, open
    Pe,  // Punctuation, close
    Pi,  // Punctuation, initial quote
    Pf,  // Punctuation, final quote
    Po,  // Punctuation, other
    Sm,  // Symbol, math
    Sc,  // Symbol, currency
    Sk,  // Symbol, modifier
    So,  // Symbol, other
    Zs,  // Separator, space
    Zl,  // Separator, line
    Zp,  // Separator, paragraph
    Cc,  // Other, control
    Cf,  // Other, format
    Cs,  // Other, surrogate
    Co,  // Other, private use
    Cn,  // Other, not assigned
}

// Get the Unicode name of a character
pub fn name(ch: char): string {
    return lookup_name(ch as int);
}

// Internal name lookup
fn lookup_name(code: int): string {
    // Basic Latin
    if code >= 32 and code <= 126 {
        let names: map<int, string> = {
            32: "SPACE",
            33: "EXCLAMATION MARK",
            34: "QUOTATION MARK",
            35: "NUMBER SIGN",
            36: "DOLLAR SIGN",
            37: "PERCENT SIGN",
            38: "AMPERSAND",
            39: "APOSTROPHE",
            40: "LEFT PARENTHESIS",
            41: "RIGHT PARENTHESIS",
            42: "ASTERISK",
            43: "PLUS SIGN",
            44: "COMMA",
            45: "HYPHEN-MINUS",
            46: "FULL STOP",
            47: "SOLIDUS",
        };
        if names.has(code) {
            return names[code];
        }
        if code >= 48 and code <= 57 {
            return "DIGIT " + char(code);
        }
        if code >= 65 and code <= 90 {
            return "LATIN CAPITAL LETTER " + char(code);
        }
        if code >= 97 and code <= 122 {
            return "LATIN SMALL LETTER " + char(code).to_upper();
        }
        if code >= 91 and code <= 96 {
            let bracket_names = {
                91: "LEFT SQUARE BRACKET",
                92: "REVERSE SOLIDUS",
                93: "RIGHT SQUARE BRACKET",
                94: "CIRCUMFLEX ACCENT",
                95: "LOW LINE",
                96: "GRAVE ACCENT",
            };
            return bracket_names[code];
        }
        if code >= 123 and code <= 126 {
            let other_names = {
                123: "LEFT CURLY BRACKET",
                124: "VERTICAL LINE",
                125: "RIGHT CURLY BRACKET",
                126: "TILDE",
            };
            return other_names[code];
        }
    }
    
    // Control characters
    if code >= 0 and code <= 31 {
        let control_names: map<int, string> = {
            0: "NULL",
            1: "START OF HEADING",
            2: "START OF TEXT",
            3: "END OF TEXT",
            4: "END OF TRANSMISSION",
            5: "ENQUIRY",
            6: "ACKNOWLEDGE",
            7: "BEL",
            8: "BACKSPACE",
            9: "CHARACTER TABULATION",
            10: "LINE FEED",
            11: "LINE TABULATION",
            12: "FORM FEED",
            13: "CARRIAGE RETURN",
            14: "SHIFT OUT",
            15: "SHIFT IN",
            16: "DATA LINK ESCAPE",
            17: "DEVICE CONTROL ONE",
            18: "DEVICE CONTROL TWO",
            19: "DEVICE CONTROL THREE",
            20: "DEVICE CONTROL FOUR",
            21: "NEGATIVE ACKNOWLEDGE",
            22: "SYNCHRONOUS IDLE",
            23: "END OF TRANSMISSION BLOCK",
            24: "CANCEL",
            25: "END OF MEDIUM",
            26: "SUBSTITUTE",
            27: "ESCAPE",
            28: "INFORMATION SEPARATOR FOUR",
            29: "INFORMATION SEPARATOR THREE",
            30: "INFORMATION SEPARATOR TWO",
            31: "INFORMATION SEPARATOR ONE",
        };
        return control_names[code];
    }
    
    if code == 127 {
        return "DELETE";
    }
    
    // Common Unicode characters
    let common: map<int, string> = {
        0x00A0: "NO-BREAK SPACE",
        0x00A1: "INVERTED EXCLAMATION MARK",
        0x00A2: "CENT SIGN",
        0x00A3: "POUND SIGN",
        0x00A4: "CURRENCY SIGN",
        0x00A5: "YEN SIGN",
        0x00A6: "BROKEN BAR",
        0x00A7: "SECTION SIGN",
        0x00A8: "DIAERESIS",
        0x00A9: "COPYRIGHT SIGN",
        0x00AA: "FEMININE ORDINAL INDICATOR",
        0x00AB: "LEFT-POINTING DOUBLE ANGLE QUOTATION MARK",
        0x00AC: "NOT SIGN",
        0x00AD: "SOFT HYPHEN",
        0x00AE: "REGISTERED SIGN",
        0x00AF: "MACRON",
        0x00B0: "DEGREE SIGN",
        0x00B1: "PLUS-MINUS SIGN",
        0x00B2: "SUPERSCRIPT TWO",
        0x00B3: "SUPERSCRIPT THREE",
        0x00B4: "ACUTE ACCENT",
        0x00B5: "MICRO SIGN",
        0x00B6: "PILCROW SIGN",
        0x00B7: "MIDDLE DOT",
        0x00B8: "CEDILLA",
        0x00B9: "SUPERSCRIPT ONE",
        0x00BA: "MASCULINE ORDINAL INDICATOR",
        0x00BB: "RIGHT-POINTING DOUBLE ANGLE QUOTATION MARK",
        0x00BC: "VULGAR FRACTION ONE QUARTER",
        0x00BD: "VULGAR FRACTION ONE HALF",
        0x00BE: "VULGAR FRACTION THREE QUARTERS",
        0x00BF: "INVERTED QUESTION MARK",
        0x20AC: "EURO SIGN",
        0x2014: "EM DASH",
        0x2013: "EN DASH",
        0x201C: "LEFT DOUBLE QUOTATION MARK",
        0x201D: "RIGHT DOUBLE QUOTATION MARK",
        0x2018: "LEFT SINGLE QUOTATION MARK",
        0x2019: "RIGHT SINGLE QUOTATION MARK",
        0x2022: "BULLET",
        0x2026: "HORIZONTAL ELLIPSIS",
        0x2192: "RIGHTWARDS ARROW",
        0x2190: "LEFTWARDS ARROW",
        0x2191: "UPWARDS ARROW",
        0x2193: "DOWNWARDS ARROW",
        0x2713: "CHECK MARK",
        0x2717: "BALLOT X",
        0x2665: "BLACK HEART SUIT",
        0x2666: "BLACK DIAMOND SUIT",
        0x2663: "BLACK CLUB SUIT",
        0x2660: "BLACK SPADE SUIT",
        0x2605: "BLACK STAR",
        0x2606: "WHITE STAR",
    };
    
    if common.has(code) {
        return common[code];
    }
    
    // Fallback
    return "<character " + code.to_hex() + ">";
}

// Get the decimal value of a decimal digit character
pub fn decimal(ch: char): int {
    let code = ch as int;
    if code >= 48 and code <= 57 {  // '0' to '9'
        return code - 48;
    }
    if code >= 0x0660 and code <= 0x0669 {  // Arabic-Indic digits
        return code - 0x0660;
    }
    if code >= 0x06F0 and code <= 0x06F9 {  // Extended Arabic-Indic digits
        return code - 0x06F0;
    }
    if code >= 0x0966 and code <= 0x096F {  // Devanagari digits
        return code - 0x0966;
    }
    if code >= 0xFF10 and code <= 0xFF19 {  // Fullwidth digits
        return code - 0xFF10;
    }
    return -1;  // Not a decimal digit
}

// Get the numeric value of a character (as float)
pub fn numeric(ch: char): float {
    let code = ch as int;
    
    // Decimal digits
    let d = decimal(ch);
    if d >= 0 {
        return d as float;
    }
    
    // Fractions and special numeric characters
    let numerics: map<int, float> = {
        0x00BC: 0.25,  // 1/4
        0x00BD: 0.5,   // 1/2
        0x00BE: 0.75,  // 3/4
        0x2150: 0.1666,  // 1/6
        0x2151: 0.0833,  // 1/7
        0x2152: 0.125,   // 1/8
        0x2153: 0.3333,  // 1/3
        0x2154: 0.6666,  // 2/3
        0x2155: 0.2,     // 1/5
        0x2156: 0.4,     // 2/5
        0x2157: 0.6,     // 3/5
        0x2158: 0.8,     // 4/5
        0x2159: 0.1666,  // 1/6
        0x215A: 0.8333,  // 5/6
        0x215B: 0.125,   // 1/8
        0x215C: 0.375,   // 3/8
        0x215D: 0.625,   // 5/8
        0x215E: 0.875,   // 7/8
    };
    
    if numerics.has(code) {
        return numerics[code];
    }
    
    return -1.0;  // Not numeric
}

// Get the general category of a character
pub fn category(ch: char): string {
    let code = ch as int;
    
    // Control characters
    if code < 32 or code == 127 or (code >= 0x80 and code < 0xA0) {
        return "Cc";
    }
    
    // ASCII uppercase
    if code >= 65 and code <= 90 {
        return "Lu";
    }
    
    // ASCII lowercase
    if code >= 97 and code <= 122 {
        return "Ll";
    }
    
    // ASCII digits
    if code >= 48 and code <= 57 {
        return "Nd";
    }
    
    // Space
    if code == 32 or code == 0x00A0 {
        return "Zs";
    }
    
    // Line separators
    if code == 10 or code == 13 or code == 0x2028 {
        return "Zl";
    }
    if code == 0x2029 {
        return "Zp";
    }
    
    // Punctuation
    if code == 95 or code == 0x203F or code == 0x2040 or code == 0x2054 or 
       (code >= 0xFE33 and code <= 0xFE34) or code == 0xFE4D or 
       code == 0xFE4E or code == 0xFE4F or code == 0xFF3F {
        return "Pc";
    }
    
    // Common punctuation
    let dash_chars = [45, 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2015, 0x2212];
    if dash_chars.contains(code) {
        return "Pd";
    }
    
    // Open punctuation
    let open_chars = [40, 91, 123, 0x2018, 0x201C, 0x3008, 0x300A, 0x300C, 0x300E];
    if open_chars.contains(code) {
        return "Ps";
    }
    
    // Close punctuation
    let close_chars = [41, 93, 125, 0x2019, 0x201D, 0x3009, 0x300B, 0x300D, 0x300F];
    if close_chars.contains(code) {
        return "Pe";
    }
    
    // Currency symbols
    if code == 36 or code == 0x00A2 or code == 0x00A3 or code == 0x00A4 or 
       code == 0x00A5 or code == 0x20AC or code == 0x20B9 or code == 0x20BA {
        return "Sc";
    }
    
    // Math symbols
    let math_chars = [43, 60, 61, 62, 94, 0x00B1, 0x00D7, 0x00F7, 0x221A, 0x221E, 0x2248, 0x2260, 0x2264, 0x2265];
    if math_chars.contains(code) {
        return "Sm";
    }
    
    // Combining marks
    if (code >= 0x0300 and code <= 0x036F) or 
       (code >= 0x1AB0 and code <= 0x1AFF) or
       (code >= 0x20D0 and code <= 0x20FF) {
        return "Mn";
    }
    
    // Other letters (CJK, etc.)
    if (code >= 0x4E00 and code <= 0x9FFF) or
       (code >= 0x3040 and code <= 0x309F) or
       (code >= 0x30A0 and code <= 0x30FF) or
       (code >= 0xAC00 and code <= 0xD7AF) {
        return "Lo";
    }
    
    return "Cn";  // Unknown/unassigned
}

// Get the bidirectional class of a character
pub fn bidirectional(ch: char): string {
    let code = ch as int;
    
    // Left-to-right
    if (code >= 65 and code <= 90) or (code >= 97 and code <= 122) or
       (code >= 48 and code <= 57) {
        return "L";
    }
    
    // Right-to-left (Arabic, Hebrew)
    if (code >= 0x0590 and code <= 0x05FF) or (code >= 0x0600 and code <= 0x06FF) {
        return "R";
    }
    
    // Arabic letters
    if code >= 0x0600 and code <= 0x06FF {
        return "AL";
    }
    
    // European number
    if code >= 48 and code <= 57 {
        return "EN";
    }
    
    // European number terminator
    let ent = [43, 45, 0x00B0, 0x00B2, 0x00B3, 0x2070, 0x2074, 0x2075, 0x2076, 0x2077, 0x2078, 0x2079];
    if ent.contains(code) {
        return "ET";
    }
    
    // White space
    if code == 32 or code == 9 {
        return "WS";
    }
    
    // Paragraph separator
    if code == 10 or code == 13 or code == 0x2029 {
        return "B";
    }
    
    return "ON";  // Other neutral
}

// Get the combining class of a character
pub fn combining(ch: char): int {
    let code = ch as int;
    
    // Non-combining
    if code < 0x0300 {
        return 0;
    }
    
    // Combining Diacritical Marks
    if code >= 0x0300 and code <= 0x036F {
        // Basic combining class mapping
        if code >= 0x0300 and code <= 0x0314 {
            return 230;  // Above
        }
        if code >= 0x0315 and code <= 0x031A {
            return 232;  // Above right
        }
        if code == 0x0321 or code == 0x0322 {
            return 202;  // Below left
        }
        if code >= 0x0323 and code <= 0x032F {
            return 220;  // Below
        }
        if code >= 0x0330 and code <= 0x033F {
            return 220;  // Below
        }
    }
    
    return 0;  // Not combining
}

// Check if character is a letter
pub fn is_letter(ch: char): bool {
    let cat = category(ch);
    return cat.starts_with("L");
}

// Check if character is a digit
pub fn is_digit(ch: char): bool {
    let cat = category(ch);
    return cat == "Nd";
}

// Check if character is a number (including fractions, etc.)
pub fn is_number(ch: char): bool {
    let cat = category(ch);
    return cat.starts_with("N");
}

// Check if character is a space
pub fn is_space(ch: char): bool {
    let cat = category(ch);
    return cat.starts_with("Z");
}

// Check if character is a punctuation
pub fn is_punctuation(ch: char): bool {
    let cat = category(ch);
    return cat.starts_with("P");
}

// Check if character is a symbol
pub fn is_symbol(ch: char): bool {
    let cat = category(ch);
    return cat.starts_with("S");
}

// Check if character is uppercase
pub fn is_upper(ch: char): bool {
    return category(ch) == "Lu";
}

// Check if character is lowercase
pub fn is_lower(ch: char): bool {
    return category(ch) == "Ll";
}

// Convert character to uppercase
pub fn to_upper(ch: char): char {
    let code = ch as int;
    
    // ASCII lowercase to uppercase
    if code >= 97 and code <= 122 {
        return char(code - 32);
    }
    
    // Common Latin extended
    let lower_to_upper: map<int, int> = {
        0x00E0: 0x00C0, 0x00E1: 0x00C1, 0x00E2: 0x00C2, 0x00E3: 0x00C3,
        0x00E4: 0x00C4, 0x00E5: 0x00C5, 0x00E6: 0x00C6, 0x00E7: 0x00C7,
        0x00E8: 0x00C8, 0x00E9: 0x00C9, 0x00EA: 0x00CA, 0x00EB: 0x00CB,
        0x00EC: 0x00CC, 0x00ED: 0x00CD, 0x00EE: 0x00CE, 0x00EF: 0x00CF,
        0x00F0: 0x00D0, 0x00F1: 0x00D1, 0x00F2: 0x00D2, 0x00F3: 0x00D3,
        0x00F4: 0x00D4, 0x00F5: 0x00D5, 0x00F6: 0x00D6, 0x00F8: 0x00D8,
        0x00F9: 0x00D9, 0x00FA: 0x00DA, 0x00FB: 0x00DB, 0x00FC: 0x00DC,
        0x00FD: 0x00DD, 0x00FE: 0x00DE, 0x00FF: 0x0178,
    };
    
    if lower_to_upper.has(code) {
        return char(lower_to_upper[code]);
    }
    
    return ch;
}

// Convert character to lowercase
pub fn to_lower(ch: char): char {
    let code = ch as int;
    
    // ASCII uppercase to lowercase
    if code >= 65 and code <= 90 {
        return char(code + 32);
    }
    
    // Common Latin extended
    let upper_to_lower: map<int, int> = {
        0x00C0: 0x00E0, 0x00C1: 0x00E1, 0x00C2: 0x00E2, 0x00C3: 0x00E3,
        0x00C4: 0x00E4, 0x00C5: 0x00E5, 0x00C6: 0x00E6, 0x00C7: 0x00E7,
        0x00C8: 0x00E8, 0x00C9: 0x00E9, 0x00CA: 0x00EA, 0x00CB: 0x00EB,
        0x00CC: 0x00EC, 0x00CD: 0x00ED, 0x00CE: 0x00EE, 0x00CF: 0x00EF,
        0x00D0: 0x00F0, 0x00D1: 0x00F1, 0x00D2: 0x00F2, 0x00D3: 0x00F3,
        0x00D4: 0x00F4, 0x00D5: 0x00F5, 0x00D6: 0x00F6, 0x00D8: 0x00F8,
        0x00D9: 0x00F9, 0x00DA: 0x00FA, 0x00DB: 0x00FB, 0x00DC: 0x00FC,
        0x00DD: 0x00FD, 0x00DE: 0x00FE, 0x0178: 0x00FF,
    };
    
    if upper_to_lower.has(code) {
        return char(upper_to_lower[code]);
    }
    
    return ch;
}

// Normalize a string (NFC normalization)
pub fn normalize(s: string, form: string = "NFC"): string {
    // Basic implementation - just return the string
    // Full normalization would require extensive character decomposition data
    return s;
}

// Lookup a character by name
pub fn lookup(name: string): char {
    // Common character lookups
    let name_to_char: map<string, int> = {
        "SPACE": 32,
        "EXCLAMATION MARK": 33,
        "QUOTATION MARK": 34,
        "NUMBER SIGN": 35,
        "DOLLAR SIGN": 36,
        "PERCENT SIGN": 37,
        "AMPERSAND": 38,
        "APOSTROPHE": 39,
        "LEFT PARENTHESIS": 40,
        "RIGHT PARENTHESIS": 41,
        "ASTERISK": 42,
        "PLUS SIGN": 43,
        "COMMA": 44,
        "HYPHEN-MINUS": 45,
        "FULL STOP": 46,
        "SOLIDUS": 47,
        "NO-BREAK SPACE": 0x00A0,
        "COPYRIGHT SIGN": 0x00A9,
        "REGISTERED SIGN": 0x00AE,
        "DEGREE SIGN": 0x00B0,
        "PLUS-MINUS SIGN": 0x00B1,
        "EURO SIGN": 0x20AC,
        "EM DASH": 0x2014,
        "EN DASH": 0x2013,
        "CHECK MARK": 0x2713,
        "BULLET": 0x2022,
        "HORIZONTAL ELLIPSIS": 0x2026,
    };
    
    let upper_name = name.to_upper();
    if name_to_char.has(upper_name) {
        return char(name_to_char[upper_name]);
    }
    
    // Try LATIN letters
    if upper_name.starts_with("LATIN CAPITAL LETTER ") {
        let letter = upper_name.slice(21, 1);
        if letter.len() == 1 {
            let ch = letter.chars()[0];
            if ch >= 'A' and ch <= 'Z' {
                return ch;
            }
        }
    }
    if upper_name.starts_with("LATIN SMALL LETTER ") {
        let letter = upper_name.slice(19, 1);
        if letter.len() == 1 {
            let ch = letter.chars()[0];
            if ch >= 'A' and ch <= 'Z' {
                return char((ch as int) + 32);
            }
        }
    }
    
    // Try DIGIT
    if upper_name.starts_with("DIGIT ") {
        let digit = upper_name.slice(6, 1);
        if digit.len() == 1 {
            let ch = digit.chars()[0];
            if ch >= '0' and ch <= '9' {
                return ch;
            }
        }
    }
    
    return '\0';  // Not found
}
