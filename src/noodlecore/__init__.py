# -*- coding: utf-8 -*-
"""
NoodleCore - Core Compiler Implementation

This package provides the compiler pipeline for the NoodleCore programming
language:
- NIR (Noodle Intermediate Representation)
- C Code Generator
- Runtime support

The compiler transforms .nc source files into optimized C code, which is
then compiled to a native binary by the system C compiler (clang/gcc).
"""

__version__ = "1.0.0"
