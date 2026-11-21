#!/usr/bin/env python3
import sys
import os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', '..'))

from noodle_lang.nbc_vm import NBCVM
import pickle

def main():
    if len(sys.argv) < 2:
        print("Usage: noodle-run <input.nbc>")
        sys.exit(1)

    input_file = sys.argv[1]

    with open(input_file, 'rb') as f:
        bytecode = pickle.load(f)

    vm = NBCVM()
    vm.load(bytecode)
    result = vm.run()

    if result is not None:
        print(f"Result: {result}")

if __name__ == "__main__":
    main()
