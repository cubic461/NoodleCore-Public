// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// parallel.nc - Parallel execution for NoodleCore
// Ported from parallel.py 2026-03-11

// Parallel execution result
type ParallelResult = struct {
    results: list,
    errors: list,
    duration_ms: int
}

// Execute function in parallel over list
pub fn map(fn: function, items: list, max_workers: int = 4) -> list {
    let results = []
    let chunk_size = (items.length() + max_workers - 1) / max_workers
    
    // Simple parallel execution using threads
    let threads = []
    for i in range(0, max_workers) {
        let start = i * chunk_size
        let end = min(start + chunk_size, items.length())
        
        if start < items.length() {
            let chunk = items[start:end]
            threads.append(thread.spawn(fn() {
                let r = []
                for item in chunk {
                    r.append(fn(item))
                }
                return r
            }))
        }
    }
    
    // Collect results
    for t in threads {
        let chunk_result = thread.join(t)
        for item in chunk_result {
            results.append(item)
        }
    }
    
    return results
}

// Execute with index
pub fn map_with_index(fn: function, items: list, max_workers: int = 4) -> list {
    let indexed = []
    for i in range(0, items.length()) {
        indexed.append([i, items[i]])
    }
    return map(fn(pair: list) -> any { return fn(pair[0], pair[1]) }, indexed, max_workers)
}

// Filter in parallel
pub fn filter(predicate: function, items: list, max_workers: int = 4) -> list {
    let results = map(fn(item: any) -> list {
        if predicate(item) {
            return [item]
        }
        return []
    }, items, max_workers)
    
    let flat = []
    for r in results {
        for item in r {
            flat.append(item)
        }
    }
    return flat
}

// Reduce in parallel (tree reduction)
pub fn reduce(fn: function, items: list, initial: any, max_workers: int = 4) -> any {
    if items.length() == 0 {
        return initial
    }
    
    if items.length() == 1 {
        return fn(initial, items[0])
    }
    
    // Split and reduce in parallel
    let mid = items.length() / 2
    let left = items[:mid]
    let right = items[mid:]
    
    let left_thread = thread.spawn(fn() {
        return reduce(fn, left, initial, max_workers)
    })
    let right_thread = thread.spawn(fn() {
        return reduce(fn, right, initial, max_workers)
    })
    
    let left_result = thread.join(left_thread)
    let right_result = thread.join(right_thread)
    
    return fn(left_result, right_result)
}

// Execute multiple functions in parallel
pub fn run_all(functions: list) -> list {
    let threads = []
    for f in functions {
        threads.append(thread.spawn(f))
    }
    
    let results = []
    for t in threads {
        results.append(thread.join(t))
    }
    return results
}

// Race - first to complete wins
pub fn race(functions: list) -> any {
    let result = none
    let result_chan = channel.new()
    
    let threads = []
    for f in functions {
        threads.append(thread.spawn(fn() {
            let r = f()
            result_chan.send(r)
        }))
    }
    
    result = result_chan.recv()
    
    // Cancel other threads
    for t in threads {
        thread.cancel(t)
    }
    
    return result
}

// Any - first success or all failures
pub fn any(functions: list) -> any {
    let success_chan = channel.new()
    let error_count = 0
    let errors = []
    
    let threads = []
    for f in functions {
        threads.append(thread.spawn(fn() {
            try {
                let r = f()
                success_chan.send(["ok", r])
            } catch e {
                success_chan.send(["error", e])
            }
        }))
    }
    
    for i in range(0, functions.length()) {
        let msg = success_chan.recv()
        if msg[0] == "ok" {
            // Cancel remaining
            for t in threads {
                thread.cancel(t)
            }
            return msg[1]
        }
        errors.append(msg[1])
    }
    
    return none
}

// All - all must succeed
pub fn all(functions: list) -> list {
    let results = []
    let threads = []
    
    for f in functions {
        threads.append(thread.spawn(f))
    }
    
    for t in threads {
        results.append(thread.join(t))
    }
    
    return results
}

// Batch process
pub fn batch(items: list, batch_size: int, process_fn: function) -> list {
    let results = []
    
    for i in range(0, items.length(), batch_size) {
        let batch_items = items[i:min(i+batch_size, items.length())]
        let batch_result = map(process_fn, batch_items)
        for r in batch_result {
            results.append(r)
        }
    }
    
    return results
}

// Parallel for loop
pub fn for_range(start: int, end: int, fn: function, max_workers: int = 4) -> list {
    let items = []
    for i in range(start, end) {
        items.append(i)
    }
    return map(fn, items, max_workers)
}

// Chunk items for parallel processing
pub fn chunk(items: list, num_chunks: int) -> list {
    let chunk_size = (items.length() + num_chunks - 1) / num_chunks
    let chunks = []
    
    for i in range(0, items.length(), chunk_size) {
        chunks.append(items[i:min(i+chunk_size, items.length())])
    }
    
    return chunks
}

// Test function
pub fn test() -> int {
    // Test parallel map
    let nums = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    let doubled = map(fn(x: int) -> int { return x * 2 }, nums, max_workers=2)
    
    assert(doubled.length() == 10, "parallel.map length failed")
    assert(doubled[0] == 2, "parallel.map first failed")
    assert(doubled[9] == 20, "parallel.map last failed")
    
    // Test parallel filter
    let evens = filter(fn(x: int) -> bool { return x % 2 == 0 }, nums, max_workers=2)
    assert(evens.length() == 5, "parallel.filter failed")
    
    // Test chunking
    let chunks = chunk(nums, 3)
    assert(chunks.length() == 4, "parallel.chunk count failed")
    
    print("[OK] parallel.nc tests passed")
    return 8
}
