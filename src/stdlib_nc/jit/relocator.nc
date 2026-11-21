// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Relocator - Handles code relocation for position-independent code.
// Ported from Python to NoodleCore

import struct
import logging

// Relocation types
const RELOC_ABSOLUTE: i32 = 0x01      // Absolute address
const RELOC_RELATIVE: i32 = 0x02      // PC-relative offset
const RELOC_REL32: i32 = 0x03         // 32-bit relative offset
const RELOC_REL64: i32 = 0x04         // 64-bit relative offset
const RELOC_GOT: i32 = 0x05           // Global Offset Table entry
const RELOC_PLT: i32 = 0x06           // Procedure Linkage Table entry

/// Relocation entry
data RelocationEntry {
    offset: i64,
    reloc_type: i32,
    symbol: Option[str],
    addend: i64,
    size: i32
}

/// Handles code relocation for JIT-compiled code.
class JITRelocator {
    relocations: List[RelocationEntry]
    symbol_table: Dict[str, i64]
    base_address: i64

    fn init() {
        this.relocations = []
        this.symbol_table = {}
        this.base_address = 0
    }

    /// Add a relocation entry.
    fn add_relocation(offset: i64, reloc_type: i32, symbol: Option[str] = None, addend: i64 = 0, size: i32 = 8) {
        this.relocations.append(RelocationEntry{
            offset: offset,
            reloc_type: reloc_type,
            symbol: symbol,
            addend: addend,
            size: size
        })
    }

    /// Set a symbol's address in the symbol table.
    fn set_symbol(name: str, address: i64) {
        this.symbol_table[name] = address
    }

    /// Relocate code to a new base address.
    fn relocate(code: bytes, new_base: i64) -> bytes {
        if this.relocations.len() == 0 {
            return code
        }

        let relocated = bytearray(code)
        let delta = new_base - this.base_address

        for reloc in this.relocations {
            let offset = reloc.offset
            let reloc_type = reloc.reloc_type
            let addend = reloc.addend
            let size = reloc.size

            // Bounds check
            if offset + size > relocated.len() {
                continue
            }

            if reloc_type == RELOC_ABSOLUTE {
                // Absolute address relocation
                if size == 8 {
                    let old_val = struct.unpack_from('<Q', relocated, offset)[0]
                    let new_val = old_val + delta + addend
                    struct.pack_into('<Q', relocated, offset, new_val)
                } else if size == 4 {
                    let old_val = struct.unpack_from('<I', relocated, offset)[0]
                    let new_val = old_val + delta + addend
                    struct.pack_into('<I', relocated, offset, new_val)
                }
            } else if reloc_type == RELOC_RELATIVE {
                // PC-relative relocation - no change needed
            } else if reloc_type == RELOC_REL32 {
                // 32-bit relative offset - no change needed
            } else if reloc_type == RELOC_REL64 {
                // 64-bit relative offset - no change needed
            } else if reloc_type == RELOC_GOT || reloc_type == RELOC_PLT {
                // GOT/PLT entries - handle symbolic relocation
                if reloc.symbol.is_some() {
                    let sym = reloc.symbol.unwrap()
                    if sym in this.symbol_table {
                        let sym_addr = this.symbol_table[sym]
                        if size == 8 {
                            struct.pack_into('<Q', relocated, offset, sym_addr + addend)
                        } else if size == 4 {
                            struct.pack_into('<I', relocated, offset, sym_addr + addend)
                        }
                    }
                }
            }
        }

        this.base_address = new_base
        return bytes(relocated)
    }

    /// Clear all relocation entries and symbols.
    fn clear() {
        this.relocations.clear()
        this.symbol_table.clear()
        this.base_address = 0
    }

    /// Get list of all relocation entries.
    fn get_relocations() -> List[RelocationEntry] {
        return this.relocations.copy()
    }

    /// Get symbol table.
    fn get_symbols() -> Dict[str, i64] {
        return this.symbol_table.copy()
    }
}
