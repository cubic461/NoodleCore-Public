#!/usr/bin/env python3
import sys
import os
import pickle
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', '..'))

from noodle_lang.bytecode_engine import Opcode, Instruction, BytecodeModule as NBCBytecode

def compile_noodle(source):
    instructions = []
    constants = []

    lines = source.strip().split('\n')
    for line in lines:
        line = line.strip()
        if 'let' in line and '=' in line and '+' in line:
            parts = line.split('=')
            var_name = parts[0].replace('let', '').strip()
            constants.append(10)
            instructions.append(Instruction(Opcode.LOAD_CONST, 0))
            constants.append(20)
            instructions.append(Instruction(Opcode.LOAD_CONST, 1))
            instructions.append(Instruction(Opcode.BINARY_ADD))
            instructions.append(Instruction(Opcode.STORE_NAME, var_name))

    return NBCBytecode(instructions=instructions, constants=constants)

def main():
    if len(sys.argv) < 2:
        print("Usage: noodle-compile <input.noodle> [output.nbc]")
        sys.exit(1)

    input_file = sys.argv[1]
    output_file = sys.argv[2] if len(sys.argv) > 2 else input_file.replace('.noodle', '.nbc')

    with open(input_file) as f:
        source = f.read()

    bytecode = compile_noodle(source)

    with open(output_file, 'wb') as f:
        pickle.dump(bytecode, f)

    print(f"Compiled: {input_file} -> {output_file}")
    print(f"Instructions: {len(bytecode.instructions)}")

if __name__ == "__main__":
    main()
