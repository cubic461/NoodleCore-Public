// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// struct.nc - Binary packing/unpacking module for Noodle
// Provides Python-like struct module functionality

// Format characters:
// b - signed char (1 byte)
// B - unsigned char (1 byte)
// h - signed short (2 bytes, little-endian)
// H - unsigned short (2 bytes, little-endian)
// i - signed int (4 bytes, little-endian)
// I - unsigned int (4 bytes, little-endian)
// l - signed long (4 bytes, little-endian)
// L - unsigned long (4 bytes, little-endian)
// q - signed long long (8 bytes, little-endian)
// Q - unsigned long long (8 bytes, little-endian)
// f - float (4 bytes, little-endian)
// d - double (8 bytes, little-endian)
// c - char (1 byte)
// s - string (fixed length, followed by count)
// x - pad byte (1 byte, ignored)

// Endianness prefixes:
// < - little-endian
// > - big-endian
// @ - native (default)
// = - native standard sizes
// ! - network (= big-endian)

// Calculate the size in bytes for a format string
// Returns: number of bytes needed to pack the format
fn struct_calcsize(format: str) -> int {
    let size = 0;
    let i = 0;
    let len = format.length();
    let endian = "little"; // default little-endian
    
    // Check for endianness prefix
    if (len > 0) {
        let first = format[0];
        if (first == "<") {
            endian = "little";
            i = 1;
        } else if (first == ">") {
            endian = "big";
            i = 1;
        } else if (first == "!") {
            endian = "big";
            i = 1;
        } else if (first == "@") {
            endian = "native";
            i = 1;
        } else if (first == "=") {
            endian = "native";
            i = 1;
        }
    }
    
    while (i < len) {
        let ch = format[i];
        let count = 0;
        
        // Parse repeat count
        while (i < len && ch >= "0" && ch <= "9") {
            count = count * 10 + (ch.toInt() - 48);
            i = i + 1;
            if (i < len) {
                ch = format[i];
            }
        }
        
        if (count == 0) {
            count = 1;
        }
        
        // Calculate size for each format character
        if (ch == "b" || ch == "B" || ch == "c" || ch == "x") {
            size = size + count;
        } else if (ch == "h" || ch == "H") {
            size = size + count * 2;
        } else if (ch == "i" || ch == "I" || ch == "l" || ch == "L" || ch == "f") {
            size = size + count * 4;
        } else if (ch == "q" || ch == "Q" || ch == "d") {
            size = size + count * 8;
        } else if (ch == "s") {
            size = size + count; // count is the string length
        }
        
        i = i + 1;
    }
    
    return size;
}

// Pack values into a binary buffer according to format string
// format: struct format string
// values: array of values to pack
// Returns: buffer with packed binary data
fn struct_pack(format: str, values: arr) -> buf {
    let size = struct_calcsize(format);
    let result = buffer(size);
    let val_idx = 0;
    let i = 0;
    let len = format.length();
    let endian = "little";
    
    // Check for endianness prefix
    if (len > 0) {
        let first = format[0];
        if (first == "<") {
            endian = "little";
            i = 1;
        } else if (first == ">" || first == "!") {
            endian = "big";
            i = 1;
        } else if (first == "@" || first == "=") {
            endian = "native";
            i = 1;
        }
    }
    
    let offset = 0;
    
    while (i < len) {
        let ch = format[i];
        let count = 0;
        
        // Parse repeat count
        while (i < len && ch >= "0" && ch <= "9") {
            count = count * 10 + (ch.toInt() - 48);
            i = i + 1;
            if (i < len) {
                ch = format[i];
            }
        }
        
        if (count == 0) {
            count = 1;
        }
        
        // Pack each value type
        if (ch == "b") {
            // signed char
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx].toInt();
                result[offset] = val & 0xFF;
                offset = offset + 1;
                val_idx = val_idx + 1;
            }
        } else if (ch == "B") {
            // unsigned char
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx].toInt();
                result[offset] = val & 0xFF;
                offset = offset + 1;
                val_idx = val_idx + 1;
            }
        } else if (ch == "c") {
            // char
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx];
                result[offset] = val[0].toInt();
                offset = offset + 1;
                val_idx = val_idx + 1;
            }
        } else if (ch == "x") {
            // pad byte
            for (let j = 0; j < count; j = j + 1) {
                result[offset] = 0;
                offset = offset + 1;
            }
        } else if (ch == "h" || ch == "H") {
            // short (2 bytes)
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx].toInt();
                if (endian == "little") {
                    result[offset] = val & 0xFF;
                    result[offset + 1] = (val >> 8) & 0xFF;
                } else {
                    result[offset] = (val >> 8) & 0xFF;
                    result[offset + 1] = val & 0xFF;
                }
                offset = offset + 2;
                val_idx = val_idx + 1;
            }
        } else if (ch == "i" || ch == "I" || ch == "l" || ch == "L") {
            // int/long (4 bytes)
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx].toInt();
                if (endian == "little") {
                    result[offset] = val & 0xFF;
                    result[offset + 1] = (val >> 8) & 0xFF;
                    result[offset + 2] = (val >> 16) & 0xFF;
                    result[offset + 3] = (val >> 24) & 0xFF;
                } else {
                    result[offset] = (val >> 24) & 0xFF;
                    result[offset + 1] = (val >> 16) & 0xFF;
                    result[offset + 2] = (val >> 8) & 0xFF;
                    result[offset + 3] = val & 0xFF;
                }
                offset = offset + 4;
                val_idx = val_idx + 1;
            }
        } else if (ch == "q" || ch == "Q") {
            // long long (8 bytes)
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx].toInt();
                if (endian == "little") {
                    result[offset] = val & 0xFF;
                    result[offset + 1] = (val >> 8) & 0xFF;
                    result[offset + 2] = (val >> 16) & 0xFF;
                    result[offset + 3] = (val >> 24) & 0xFF;
                    result[offset + 4] = (val >> 32) & 0xFF;
                    result[offset + 5] = (val >> 40) & 0xFF;
                    result[offset + 6] = (val >> 48) & 0xFF;
                    result[offset + 7] = (val >> 56) & 0xFF;
                } else {
                    result[offset] = (val >> 56) & 0xFF;
                    result[offset + 1] = (val >> 48) & 0xFF;
                    result[offset + 2] = (val >> 40) & 0xFF;
                    result[offset + 3] = (val >> 32) & 0xFF;
                    result[offset + 4] = (val >> 24) & 0xFF;
                    result[offset + 5] = (val >> 16) & 0xFF;
                    result[offset + 6] = (val >> 8) & 0xFF;
                    result[offset + 7] = val & 0xFF;
                }
                offset = offset + 8;
                val_idx = val_idx + 1;
            }
        } else if (ch == "f") {
            // float (4 bytes) - IEEE 754
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx].toFloat();
                let bits = float_to_bits(val);
                if (endian == "little") {
                    result[offset] = bits & 0xFF;
                    result[offset + 1] = (bits >> 8) & 0xFF;
                    result[offset + 2] = (bits >> 16) & 0xFF;
                    result[offset + 3] = (bits >> 24) & 0xFF;
                } else {
                    result[offset] = (bits >> 24) & 0xFF;
                    result[offset + 1] = (bits >> 16) & 0xFF;
                    result[offset + 2] = (bits >> 8) & 0xFF;
                    result[offset + 3] = bits & 0xFF;
                }
                offset = offset + 4;
                val_idx = val_idx + 1;
            }
        } else if (ch == "d") {
            // double (8 bytes) - IEEE 754
            for (let j = 0; j < count; j = j + 1) {
                let val = values[val_idx].toFloat();
                let bits = double_to_bits(val);
                if (endian == "little") {
                    result[offset] = bits & 0xFF;
                    result[offset + 1] = (bits >> 8) & 0xFF;
                    result[offset + 2] = (bits >> 16) & 0xFF;
                    result[offset + 3] = (bits >> 24) & 0xFF;
                    result[offset + 4] = (bits >> 32) & 0xFF;
                    result[offset + 5] = (bits >> 40) & 0xFF;
                    result[offset + 6] = (bits >> 48) & 0xFF;
                    result[offset + 7] = (bits >> 56) & 0xFF;
                } else {
                    result[offset] = (bits >> 56) & 0xFF;
                    result[offset + 1] = (bits >> 48) & 0xFF;
                    result[offset + 2] = (bits >> 40) & 0xFF;
                    result[offset + 3] = (bits >> 32) & 0xFF;
                    result[offset + 4] = (bits >> 24) & 0xFF;
                    result[offset + 5] = (bits >> 16) & 0xFF;
                    result[offset + 6] = (bits >> 8) & 0xFF;
                    result[offset + 7] = bits & 0xFF;
                }
                offset = offset + 8;
                val_idx = val_idx + 1;
            }
        } else if (ch == "s") {
            // fixed-length string
            let str_val = values[val_idx].toString();
            for (let j = 0; j < count; j = j + 1) {
                if (j < str_val.length()) {
                    result[offset] = str_val[j].toInt();
                } else {
                    result[offset] = 0;
                }
                offset = offset + 1;
            }
            val_idx = val_idx + 1;
        }
        
        i = i + 1;
    }
    
    return result;
}

// Unpack values from a binary buffer according to format string
// format: struct format string
// data: buffer with binary data
// Returns: array of unpacked values
fn struct_unpack(format: str, data: buf) -> arr {
    let result = [];
    let i = 0;
    let len = format.length();
    let endian = "little";
    
    // Check for endianness prefix
    if (len > 0) {
        let first = format[0];
        if (first == "<") {
            endian = "little";
            i = 1;
        } else if (first == ">" || first == "!") {
            endian = "big";
            i = 1;
        } else if (first == "@" || first == "=") {
            endian = "native";
            i = 1;
        }
    }
    
    let offset = 0;
    
    while (i < len) {
        let ch = format[i];
        let count = 0;
        
        // Parse repeat count
        while (i < len && ch >= "0" && ch <= "9") {
            count = count * 10 + (ch.toInt() - 48);
            i = i + 1;
            if (i < len) {
                ch = format[i];
            }
        }
        
        if (count == 0) {
            count = 1;
        }
        
        // Unpack each value type
        if (ch == "b") {
            // signed char
            for (let j = 0; j < count; j = j + 1) {
                let val = data[offset];
                if (val > 127) {
                    val = val - 256;
                }
                result.push(val);
                offset = offset + 1;
            }
        } else if (ch == "B") {
            // unsigned char
            for (let j = 0; j < count; j = j + 1) {
                result.push(data[offset]);
                offset = offset + 1;
            }
        } else if (ch == "c") {
            // char
            for (let j = 0; j < count; j = j + 1) {
                result.push(char(data[offset]));
                offset = offset + 1;
            }
        } else if (ch == "x") {
            // pad byte (skip)
            offset = offset + count;
        } else if (ch == "h") {
            // signed short
            for (let j = 0; j < count; j = j + 1) {
                let val;
                if (endian == "little") {
                    val = data[offset] | (data[offset + 1] << 8);
                } else {
                    val = (data[offset] << 8) | data[offset + 1];
                }
                if (val > 32767) {
                    val = val - 65536;
                }
                result.push(val);
                offset = offset + 2;
            }
        } else if (ch == "H") {
            // unsigned short
            for (let j = 0; j < count; j = j + 1) {
                let val;
                if (endian == "little") {
                    val = data[offset] | (data[offset + 1] << 8);
                } else {
                    val = (data[offset] << 8) | data[offset + 1];
                }
                result.push(val);
                offset = offset + 2;
            }
        } else if (ch == "i" || ch == "l") {
            // signed int/long
            for (let j = 0; j < count; j = j + 1) {
                let val;
                if (endian == "little") {
                    val = data[offset] | 
                          (data[offset + 1] << 8) | 
                          (data[offset + 2] << 16) | 
                          (data[offset + 3] << 24);
                } else {
                    val = (data[offset] << 24) | 
                          (data[offset + 1] << 16) | 
                          (data[offset + 2] << 8) | 
                          data[offset + 3];
                }
                result.push(val);
                offset = offset + 4;
            }
        } else if (ch == "I" || ch == "L") {
            // unsigned int/long
            for (let j = 0; j < count; j = j + 1) {
                let val;
                if (endian == "little") {
                    val = data[offset] | 
                          (data[offset + 1] << 8) | 
                          (data[offset + 2] << 16) | 
                          (data[offset + 3] << 24);
                } else {
                    val = (data[offset] << 24) | 
                          (data[offset + 1] << 16) | 
                          (data[offset + 2] << 8) | 
                          data[offset + 3];
                }
                result.push(val);
                offset = offset + 4;
            }
        } else if (ch == "q" || ch == "Q") {
            // long long (8 bytes)
            for (let j = 0; j < count; j = j + 1) {
                let val;
                if (endian == "little") {
                    val = data[offset] | 
                          (data[offset + 1] << 8) | 
                          (data[offset + 2] << 16) | 
                          (data[offset + 3] << 24) |
                          (data[offset + 4] << 32) |
                          (data[offset + 5] << 40) |
                          (data[offset + 6] << 48) |
                          (data[offset + 7] << 56);
                } else {
                    val = (data[offset] << 56) | 
                          (data[offset + 1] << 48) | 
                          (data[offset + 2] << 40) | 
                          (data[offset + 3] << 32) |
                          (data[offset + 4] << 24) |
                          (data[offset + 5] << 16) |
                          (data[offset + 6] << 8) |
                          data[offset + 7];
                }
                result.push(val);
                offset = offset + 8;
            }
        } else if (ch == "f") {
            // float (4 bytes)
            for (let j = 0; j < count; j = j + 1) {
                let bits;
                if (endian == "little") {
                    bits = data[offset] | 
                           (data[offset + 1] << 8) | 
                           (data[offset + 2] << 16) | 
                           (data[offset + 3] << 24);
                } else {
                    bits = (data[offset] << 24) | 
                           (data[offset + 1] << 16) | 
                           (data[offset + 2] << 8) | 
                           data[offset + 3];
                }
                result.push(bits_to_float(bits));
                offset = offset + 4;
            }
        } else if (ch == "d") {
            // double (8 bytes)
            for (let j = 0; j < count; j = j + 1) {
                let bits;
                if (endian == "little") {
                    bits = data[offset] | 
                           (data[offset + 1] << 8) | 
                           (data[offset + 2] << 16) | 
                           (data[offset + 3] << 24) |
                           (data[offset + 4] << 32) |
                           (data[offset + 5] << 40) |
                           (data[offset + 6] << 48) |
                           (data[offset + 7] << 56);
                } else {
                    bits = (data[offset] << 56) | 
                           (data[offset + 1] << 48) | 
                           (data[offset + 2] << 40) | 
                           (data[offset + 3] << 32) |
                           (data[offset + 4] << 24) |
                           (data[offset + 5] << 16) |
                           (data[offset + 6] << 8) |
                           data[offset + 7];
                }
                result.push(bits_to_double(bits));
                offset = offset + 8;
            }
        } else if (ch == "s") {
            // fixed-length string
            let str_val = "";
            for (let j = 0; j < count; j = j + 1) {
                if (data[offset] != 0) {
                    str_val = str_val + char(data[offset]);
                }
                offset = offset + 1;
            }
            result.push(str_val);
        }
        
        i = i + 1;
    }
    
    return result;
}

// Helper: Convert float to bits (IEEE 754)
fn float_to_bits(f: float) -> int {
    // Built-in or intrinsic function in real implementation
    return f.toBits32();
}

// Helper: Convert bits to float (IEEE 754)
fn bits_to_float(bits: int) -> float {
    // Built-in or intrinsic function in real implementation
    return bits.toFloat32();
}

// Helper: Convert double to bits (IEEE 754)
fn double_to_bits(d: float) -> int {
    // Built-in or intrinsic function in real implementation
    return d.toBits64();
}

// Helper: Convert bits to double (IEEE 754)
fn bits_to_double(bits: int) -> float {
    // Built-in or intrinsic function in real implementation
    return bits.toFloat64();
}
