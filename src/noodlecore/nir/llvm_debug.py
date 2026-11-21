# -*- coding: utf-8 -*-
"""
LLVM Debug Info Generator - DWARF Debug Metadata

Generates LLVM IR debug metadata for DWARF debugging support.
Enables source-level debugging of compiled NoodleCore code.

Project: NoodleCore
Author: JARVIS (Automated)
Created: 2026-02-28
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from dataclasses import dataclass, field
from typing import Optional, Dict, List


@dataclass
class SourceLocation:
    """Source code location for debug info"""
    file: str
    line: int
    column: int = 0


@dataclass
class DIFile:
    """Debug info file metadata"""
    filename: str
    directory: str
    id: int = 0
    
    def to_llvm(self) -> str:
        return f'!{self.id} = !DIFile(filename: "{self.filename}", directory: "{self.directory}")'


@dataclass
class DISubprogram:
    """Debug info subprogram (function) metadata"""
    name: str
    file: DIFile
    line: int
    scope: Optional['DICompileUnit'] = None
    id: int = 0
    
    def to_llvm(self) -> str:
        scope_ref = f"!{self.scope.id}" if self.scope else "null"
        return (
            f'!{self.id} = distinct !DISubprogram('
            f'name: "{self.name}", '
            f'scope: {scope_ref}, '
            f'file: !{self.file.id}, '
            f'line: {self.line}, '
            f'type: null'  # Type info can be added later
            f')'
        )


@dataclass
class DICompileUnit:
    """Debug info compilation unit metadata"""
    file: DIFile
    language: str = "DW_LANG_C"  # Default to C, can be extended
    producer: str = "NoodleCore Compiler"
    id: int = 0
    
    def to_llvm(self) -> str:
        return (
            f'!{self.id} = distinct !DICompileUnit('
            f'file: !{self.file.id}, '
            f'language: {self.language}, '
            f'producer: "{self.producer}"'
            f')'
        )


@dataclass
class DILocation:
    """Debug info location metadata"""
    line: int
    column: int
    scope: DISubprogram
    id: int = 0
    
    def to_llvm(self) -> str:
        return f'!{self.id} = !DILocation(line: {self.line}, column: {self.column}, scope: !{self.scope.id})'


class LLVMDebugInfoGenerator:
    """
    Generates LLVM IR debug metadata for DWARF debugging.
    
    Usage:
        debug_gen = LLVMDebugInfoGenerator()
        debug_gen.set_source_file("test.nc", "/path/to")
        debug_gen.start_function("main", line=10)
        
        # Add to instruction
        loc_id = debug_gen.get_location_id(line=15, column=4)
        llvm_ir += f", !dbg !{loc_id}"
        
        # Get all metadata
        metadata = debug_gen.generate_metadata()
    """
    
    def __init__(self):
        self.counter = 0
        self.files: Dict[str, DIFile] = {}
        self.functions: Dict[str, DISubprogram] = {}
        self.locations: List[DILocation] = []
        self.compile_unit: Optional[DICompileUnit] = None
        self.current_function: Optional[DISubprogram] = None
    
    def _next_id(self) -> int:
        """Get next metadata ID"""
        self.counter += 1
        return self.counter
    
    def set_source_file(self, filename: str, directory: str) -> DIFile:
        """Set the source file for debugging"""
        key = f"{directory}/{filename}"
        if key not in self.files:
            di_file = DIFile(
                filename=filename,
                directory=directory,
                id=self._next_id()
            )
            self.files[key] = di_file
            
            # Create compile unit for this file
            self.compile_unit = DICompileUnit(
                file=di_file,
                language="DW_LANG_C",  # Could use custom DW_LANG for NoodleCore
                producer="NoodleCore Compiler v1.0",
                id=self._next_id()
            )
        
        return self.files[key]
    
    def start_function(self, name: str, line: int = 1) -> DISubprogram:
        """Start a new function scope"""
        if not self.files:
            raise ValueError("Must set source file before starting function")
        
        # Get first file
        file = list(self.files.values())[0]
        
        subprogram = DISubprogram(
            name=name,
            file=file,
            line=line,
            scope=self.compile_unit,
            id=self._next_id()
        )
        self.functions[name] = subprogram
        self.current_function = subprogram
        return subprogram
    
    def get_location_id(self, line: int, column: int = 0) -> int:
        """Get metadata ID for a source location"""
        if not self.current_function:
            raise ValueError("Must start function before getting location")
        
        loc = DILocation(
            line=line,
            column=column,
            scope=self.current_function,
            id=self._next_id()
        )
        self.locations.append(loc)
        return loc.id
    
    def generate_metadata(self) -> str:
        """Generate all LLVM IR debug metadata"""
        lines = []
        
        # Add compile unit
        if self.compile_unit:
            lines.append(self.compile_unit.to_llvm())
        
        # Add files
        for file in self.files.values():
            lines.append(file.to_llvm())
        
        # Add functions
        for func in self.functions.values():
            lines.append(func.to_llvm())
        
        # Add locations
        for loc in self.locations:
            lines.append(loc.to_llvm())
        
        # Add llvm.dbg.cu and llvm.module.flags
        if self.compile_unit:
            lines.append("")
            lines.append('!llvm.dbg.cu = !{!0}')
            lines.append('!llvm.module.flags = !{!1}')
            lines.append('!1 = !{i32 2, !"Debug Info Version", i32 3}')
        
        return "\n".join(lines)
    
    def get_function_header_flags(self) -> str:
        """Get function header flags for debug info"""
        return '!dbg !0'  # Reference to compile unit


# Convenience function for quick debug info attachment
def attach_debug_info(llvm_ir: str, source_file: str, source_line: int, 
                      source_col: int = 0, debug_gen: Optional[LLVMDebugInfoGenerator] = None) -> str:
    """
    Attach debug info to an LLVM IR instruction.
    
    Args:
        llvm_ir: The LLVM IR instruction
        source_file: Source file path
        source_line: Source line number
        source_col: Source column (default 0)
        debug_gen: Existing debug generator (creates new if None)
    
    Returns:
        LLVM IR with debug metadata attached
    """
    if debug_gen is None:
        debug_gen = LLVMDebugInfoGenerator()
        debug_gen.set_source_file(source_file, "")
        debug_gen.start_function("anonymous", line=source_line)
    
    loc_id = debug_gen.get_location_id(source_line, source_col)
    
    # Attach !dbg metadata to instruction
    if llvm_ir.rstrip().endswith("}"):
        # Block terminator, add before closing brace
        return llvm_ir.rstrip()[:-1] + f", !dbg !{loc_id}\n}}"
    else:
        return f"{llvm_ir.rstrip()}, !dbg !{loc_id}"


# Export for use in llvm_generator.py
__all__ = [
    'LLVMDebugInfoGenerator',
    'SourceLocation',
    'attach_debug_info',
]
