#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Python Dict Performance Benchmark for Comparison with NoodleDB

This provides baseline numbers for Python dict operations:
1. Insert 1000 records
2. Query by key
3. Update records
4. Delete records
"""

import time
import statistics

NUM_RECORDS = 1000
NUM_ITERATIONS = 10


def generate_key(index: int) -> str:
    """Generate key like 'tensor_0001'"""
    return f"tensor_{index:04d}"


def generate_data(size: int = 100) -> list:
    """Generate list of float values"""
    return [i * 0.001 for i in range(size)]


# =============================================================================
# BENCHMARKS
# =============================================================================

def benchmark_insert_python() -> float:
    """Benchmark inserting 1000 records into Python dict"""
    data = generate_data(100)
    db = {}
    
    start = time.perf_counter()
    
    for i in range(NUM_RECORDS):
        key = generate_key(i)
        db[key] = {
            'id': key,
            'shape': [10, 10],
            'data': data.copy()
        }
    
    end = time.perf_counter()
    return (end - start) * 1000  # Convert to ms


def benchmark_query_python() -> float:
    """Benchmark querying 1000 records from Python dict"""
    data = generate_data(100)
    db = {}
    
    # Pre-populate
    for i in range(NUM_RECORDS):
        key = generate_key(i)
        db[key] = {
            'id': key,
            'shape': [10, 10],
            'data': data.copy()
        }
    
    # Benchmark queries
    start = time.perf_counter()
    
    for i in range(NUM_RECORDS):
        key = generate_key(i)
        _ = db.get(key)
    
    end = time.perf_counter()
    return (end - start) * 1000


def benchmark_update_python() -> float:
    """Benchmark updating 1000 records in Python dict"""
    data = generate_data(100)
    updated_data = generate_data(200)
    db = {}
    
    # Pre-populate
    for i in range(NUM_RECORDS):
        key = generate_key(i)
        db[key] = {
            'id': key,
            'shape': [10, 10],
            'data': data.copy()
        }
    
    # Benchmark updates
    start = time.perf_counter()
    
    for i in range(NUM_RECORDS):
        key = generate_key(i)
        db[key]['data'] = updated_data.copy()
    
    end = time.perf_counter()
    return (end - start) * 1000


def benchmark_delete_python() -> float:
    """Benchmark deleting 1000 records from Python dict"""
    data = generate_data(100)
    db = {}
    
    # Pre-populate
    for i in range(NUM_RECORDS):
        key = generate_key(i)
        db[key] = {
            'id': key,
            'shape': [10, 10],
            'data': data.copy()
        }
    
    # Benchmark deletes
    start = time.perf_counter()
    
    for i in range(NUM_RECORDS):
        key = generate_key(i)
        del db[key]
    
    end = time.perf_counter()
    return (end - start) * 1000


def run_benchmarks():
    """Run all benchmarks and print results"""
    print("=" * 50)
    print("PYTHON DICT PERFORMANCE BENCHMARK")
    print("=" * 50)
    print()
    print(f"Records: {NUM_RECORDS}")
    print(f"Iterations: {NUM_ITERATIONS}")
    print()
    
    # Run each benchmark multiple times
    insert_times = [benchmark_insert_python() for _ in range(NUM_ITERATIONS)]
    query_times = [benchmark_query_python() for _ in range(NUM_ITERATIONS)]
    update_times = [benchmark_update_python() for _ in range(NUM_ITERATIONS)]
    delete_times = [benchmark_delete_python() for _ in range(NUM_ITERATIONS)]
    
    # Calculate averages
    insert_avg = statistics.mean(insert_times)
    query_avg = statistics.mean(query_times)
    update_avg = statistics.mean(update_times)
    delete_avg = statistics.mean(delete_times)
    
    # Print results
    print("BENCHMARK RESULTS")
    print("-" * 50)
    print()
    
    print(f"[1] INSERT {NUM_RECORDS} RECORDS")
    print(f"    Python dict: {insert_avg:.2f}ms")
    print()
    
    print(f"[2] QUERY BY KEY ({NUM_RECORDS} lookups)")
    print(f"    Python dict: {query_avg:.2f}ms")
    print()
    
    print(f"[3] UPDATE RECORDS ({NUM_RECORDS} updates)")
    print(f"    Python dict: {update_avg:.2f}ms")
    print()
    
    print(f"[4] DELETE RECORDS ({NUM_RECORDS} deletes)")
    print(f"    Python dict: {delete_avg:.2f}ms")
    print()
    
    total = insert_avg + query_avg + update_avg + delete_avg
    print("=" * 50)
    print(f"TOTAL TIME: {total:.2f}ms")
    print("=" * 50)
    
    # Return results for comparison
    return {
        'insert_avg': insert_avg,
        'query_avg': query_avg,
        'update_avg': update_avg,
        'delete_avg': delete_avg,
        'total': total
    }


if __name__ == "__main__":
    results = run_benchmarks()
