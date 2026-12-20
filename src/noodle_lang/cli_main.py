#!/usr/bin/env python3

# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: MIT

"""
Noodle Lang CLI - Command line interface for the Noodle programming language

Usage:
    noodle                    # Start REPL
    noodle repl               # Start REPL
    noodle --version          # Show version
    noodle version            # Show version
    noodle init               # Create noodle.toml template
"""

import argparse
import sys
import os

from . import __version__


def cmd_init():
    """Create a noodle.toml template in the current directory."""
    template = """# Noodle Project Configuration
# See https://noodle-lang.org/docs/configuration for more options

[project]
name = "my-noodle-project"
version = "0.1.0"
description = "A Noodle project"

[build]
# Entry point for compilation
entry = "main.nc"

# Output directory
output = "dist/"

# Optimization level (0-3)
optimize = 2

[dependencies]
# Add your dependencies here
# example = "1.0.0"
"""
    
    if os.path.exists("noodle.toml"):
        print("Error: noodle.toml already exists")
        return 1
    
    with open("noodle.toml", "w") as f:
        f.write(template)
    
    print("Created noodle.toml")
    return 0


def main():
    parser = argparse.ArgumentParser(
        prog='noodle',
        description='Noodle Programming Language - AI-native language for distributed systems'
    )
    
    parser.add_argument(
        '--version', 
        action='store_true',
        help='Show version and exit'
    )
    
    subparsers = parser.add_subparsers(dest='command', help='Available commands')
    
    # repl command
    subparsers.add_parser('repl', help='Start interactive REPL')
    
    # init command
    subparsers.add_parser('init', help='Create noodle.toml template')
    
    # version command
    subparsers.add_parser('version', help='Show version')
    
    # Parse arguments
    args = parser.parse_args()
    
    # Handle version
    if args.version or args.command == 'version':
        print(f"noodle {__version__}")
        return 0
    
    # Handle init
    if args.command == 'init':
        return cmd_init()
    
    # Handle repl (default)
    if args.command == 'repl' or args.command is None:
        from .repl import main as repl_main
        repl_main()
        return 0
    
    # Unknown command
    parser.print_help()
    return 1


if __name__ == "__main__":
    sys.exit(main())
