// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Linker for NoodleCore Runtime
// Responsible for linking compiled objects into executable code.

// LinkedExecutable struct - represents a linked executable ready for execution
struct LinkedExecutable {
    code: bytes
    symbols: dict
    entry_point: str
    metadata: dict
}

// LinkerError exception
exception LinkerError(message: str)

// JITLinker class - links compiled objects into executable code
class JITLinker {
    // Instance variables
    linked_objects: list = []
    symbol_table: dict = {}
    relocations: list = []

    // Link multiple compiled objects into a single executable
    fn link(objects: list) -> LinkedExecutable {
        if len(objects) == 0 {
            raise LinkerError("Cannot link empty object list")
        }

        // Reset state for new linking session
        this.linked_objects = []
        this.symbol_table = {}
        this.relocations = []

        // Process each object
        for obj in objects {
            this._process_object(obj)
        }

        // Resolve all symbols
        this._resolve_symbols()

        // Apply relocations
        this._apply_relocations()

        // Create final executable
        executable = this._create_executable()

        return executable
    }

    // Process a single object file and extract symbols/relocations
    fn _process_object(obj: any) -> void {
        this.linked_objects.append(obj)

        // Extract symbols from object
        if has_attr(obj, 'symbols') {
            for name, symbol in obj.symbols.items() {
                if name in this.symbol_table {
                    // Symbol already defined - check for conflicts
                    existing = this.symbol_table[name]
                    if not existing.get('weak', false) {
                        if not symbol.get('weak', false) {
                            raise LinkerError("Duplicate symbol: " + name)
                        }
                    }
                } else {
                    this.symbol_table[name] = symbol
                }
            }
        }

        // Extract relocations
        if has_attr(obj, 'relocations') {
            for reloc in obj.relocations {
                this.relocations.append({
                    'object': obj,
                    ...reloc
                })
            }
        }
    }

    // Resolve all symbol references
    fn _resolve_symbols() -> void {
        unresolved = []

        for reloc in this.relocations {
            symbol_name = reloc.get('symbol')
            if symbol_name != null and symbol_name not in this.symbol_table {
                unresolved.append(symbol_name)
            }
        }

        if len(unresolved) > 0 {
            raise LinkerError("Unresolved symbols: " + unresolved.join(', '))
        }
    }

    // Apply all relocations to create final code layout
    fn _apply_relocations() -> void {
        // Placeholder for relocation logic
        // Actual implementation depends on object format
        pass
    }

    // Create the final linked executable
    fn _create_executable() -> LinkedExecutable {
        // Combine code sections from all objects
        combined_code = b''
        for obj in this.linked_objects {
            if has_attr(obj, 'code') {
                combined_code = combined_code + obj.code
            }
        }

        // Determine entry point
        entry_point = this._find_entry_point()

        return LinkedExecutable(
            code: combined_code,
            symbols: this.symbol_table.copy(),
            entry_point: entry_point,
            metadata: {
                'object_count': len(this.linked_objects),
                'symbol_count': len(this.symbol_table)
            }
        )
    }

    // Find the entry point for the executable
    fn _find_entry_point() -> str {
        // Common entry points to look for
        candidates = ['main', '_start', '__main__', 'entry']

        for candidate in candidates {
            if candidate in this.symbol_table {
                return candidate
            }
        }

        // Return first available symbol if no standard entry found
        if len(this.symbol_table) > 0 {
            return this.symbol_table.keys()[0]
        }

        return 'main'
    }

    // Add a library for symbol resolution
    fn add_library(library: any) -> void {
        if has_attr(library, 'symbols') {
            for name, symbol in library.symbols.items() {
                if name not in this.symbol_table {
                    this.symbol_table[name] = symbol
                }
            }
        }
    }

    // Get a symbol from the symbol table
    fn get_symbol(name: str) -> any | null {
        return this.symbol_table.get(name)
    }
}
