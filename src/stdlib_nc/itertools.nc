// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// itertools.nc - Iterator tools and utilities for Noodle
// Python's itertools module equivalent

// Infinite iterators
pub fn count(start = 0, step = 1) {
    // Returns an infinite iterator starting at 'start' with increment 'step'
    let current = start;
    return {
        next: fn() {
            let value = current;
            current = current + step;
            return value;
        },
        __iter__: fn() { return this; }
    };
}

pub fn cycle(iterable) {
    // Cycles through an iterable infinitely
    let items = list(iterable);
    if (len(items) == 0) {
        return null;
    }
    let index = 0;
    return {
        next: fn() {
            let value = items[index];
            index = (index + 1) % len(items);
            return value;
        },
        __iter__: fn() { return this; }
    };
}

pub fn repeat(elem, times = null) {
    // Repeats an element 'times' times, or infinitely if times is null
    if (times == null) {
        return {
            next: fn() { return elem; },
            __iter__: fn() { return this; }
        };
    }
    let count = 0;
    return {
        next: fn() {
            if (count >= times) {
                return null; // StopIteration equivalent
            }
            count = count + 1;
            return elem;
        },
        __iter__: fn() { return this; }
    };
}

// Iterators terminating on shortest input
pub fn accumulate(iterable, func = null) {
    // Accumulates results of binary function
    let it = iter(iterable);
    let total = it.next();
    if (total == null) return [];
    
    let default_func = fn(x, y) { return x + y; };
    let f = func != null ? func : default_func;
    
    let results = [total];
    for (elem in it) {
        total = f(total, elem);
        results.push(total);
    }
    return results;
}

pub fn chain(*iterables) {
    // Chains multiple iterables into one
    let iterators = [];
    for (it in iterables) {
        iterators.push(iter(it));
    }
    let current_idx = 0;
    
    return {
        next: fn() {
            while (current_idx < len(iterators)) {
                let val = iterators[current_idx].next();
                if (val != null) {
                    return val;
                }
                current_idx = current_idx + 1;
            }
            return null;
        },
        __iter__: fn() { return this; }
    };
}

pub fn chain_from_iterable(iterable) {
    // Chain from a single iterable of iterables
    let outer = iter(iterable);
    let inner = null;
    
    return {
        next: fn() {
            while (true) {
                if (inner == null) {
                    let next_iter = outer.next();
                    if (next_iter == null) return null;
                    inner = iter(next_iter);
                }
                let val = inner.next();
                if (val != null) return val;
                inner = null;
            }
        },
        __iter__: fn() { return this; }
    };
}

pub fn compress(data, selectors) {
    // Filters data based on selectors
    let result = [];
    let data_it = iter(data);
    let sel_it = iter(selectors);
    
    for (d in data_it) {
        let s = sel_it.next();
        if (s == null) break;
        if (s) {
            result.push(d);
        }
    }
    return result;
}

pub fn dropwhile(predicate, iterable) {
    // Drops elements while predicate is true
    let it = iter(iterable);
    let dropping = true;
    
    return {
        next: fn() {
            while (dropping) {
                let val = it.next();
                if (val == null) return null;
                if (!predicate(val)) {
                    dropping = false;
                    return val;
                }
            }
            return it.next();
        },
        __iter__: fn() { return this; }
    };
}

pub fn filterfalse(predicate, iterable) {
    // Filters elements where predicate is false
    let it = iter(iterable);
    
    return {
        next: fn() {
            while (true) {
                let val = it.next();
                if (val == null) return null;
                if (!predicate(val)) return val;
            }
        },
        __iter__: fn() { return this; }
    };
}

pub fn groupby(iterable, key = null) {
    // Groups consecutive elements by key
    let it = iter(iterable);
    let current_key = null;
    let current_group = [];
    let exhausted = false;
    let key_func = key != null ? key : fn(x) { return x; };
    
    return {
        next: fn() {
            if (exhausted) return null;
            
            while (true) {
                let val = it.next();
                if (val == null) {
                    exhausted = true;
                    if (len(current_group) > 0) {
                        let result = {key: current_key, group: current_group};
                        current_group = [];
                        return result;
                    }
                    return null;
                }
                
                let k = key_func(val);
                if (current_key == null) {
                    current_key = k;
                    current_group = [val];
                } else if (k == current_key) {
                    current_group.push(val);
                } else {
                    let result = {key: current_key, group: current_group};
                    current_key = k;
                    current_group = [val];
                    return result;
                }
            }
        },
        __iter__: fn() { return this; }
    };
}

pub fn islice(iterable, start, stop = null, step = 1) {
    // Slices an iterable
    if (stop == null) {
        stop = start;
        start = 0;
    }
    
    let it = iter(iterable);
    let index = 0;
    
    // Skip to start
    while (index < start) {
        it.next();
        index = index + 1;
    }
    
    let next_index = start;
    
    return {
        next: fn() {
            if (next_index >= stop) return null;
            
            while (index < next_index) {
                it.next();
                index = index + 1;
            }
            
            let val = it.next();
            index = index + 1;
            next_index = next_index + step;
            return val;
        },
        __iter__: fn() { return this; }
    };
}

pub fn pairwise(iterable) {
    // Returns successive overlapping pairs
    let it = iter(iterable);
    let prev = it.next();
    if (prev == null) return [];
    
    let result = [];
    for (curr in it) {
        result.push([prev, curr]);
        prev = curr;
    }
    return result;
}

pub fn starmap(func, iterable) {
    // Applies function to unpacked arguments
    let it = iter(iterable);
    
    return {
        next: fn() {
            let args = it.next();
            if (args == null) return null;
            return func(*args);
        },
        __iter__: fn() { return this; }
    };
}

pub fn takewhile(predicate, iterable) {
    // Takes elements while predicate is true
    let it = iter(iterable);
    
    return {
        next: fn() {
            let val = it.next();
            if (val == null) return null;
            if (predicate(val)) return val;
            return null;
        },
        __iter__: fn() { return this; }
    };
}

pub fn tee(iterable, n = 2) {
    // Returns n independent iterators from a single iterable
    // Note: This is a simplified implementation
    let items = list(iterable);
    let result = [];
    for (let i = 0; i < n; i = i + 1) {
        let idx = 0;
        result.push({
            next: fn() {
                if (idx >= len(items)) return null;
                let val = items[idx];
                idx = idx + 1;
                return val;
            },
            __iter__: fn() { return this; }
        });
    }
    return result;
}

pub fn zip_longest(*iterables, fillvalue = null) {
    // Zips iterables, filling missing values with fillvalue
    let iterators = [];
    for (it in iterables) {
        iterators.push(iter(it));
    }
    
    return {
        next: fn() {
            let result = [];
            let any_valid = false;
            for (it in iterators) {
                let val = it.next();
                if (val != null) {
                    any_valid = true;
                    result.push(val);
                } else {
                    result.push(fillvalue);
                }
            }
            if (!any_valid) return null;
            return result;
        },
        __iter__: fn() { return this; }
    };
}

// Combinatoric iterators
pub fn product(*iterables, repeat = 1) {
    // Cartesian product of input iterables
    let pools = [];
    for (it in iterables) {
        pools.push(list(it));
    }
    
    if (repeat > 1) {
        let original = pools.slice();
        for (let r = 1; r < repeat; r = r + 1) {
            for (p in original) {
                pools.push(p);
            }
        }
    }
    
    if (len(pools) == 0) {
        return {next: fn() { return []; }, __iter__: fn() { return this; }};
    }
    
    let indices = [];
    for (let i = 0; i < len(pools); i = i + 1) {
        indices.push(0);
    }
    let first = true;
    
    return {
        next: fn() {
            if (first) {
                first = false;
            } else {
                // Increment indices
                let carry = true;
                for (let i = len(pools) - 1; i >= 0; i = i - 1) {
                    if (carry) {
                        indices[i] = indices[i] + 1;
                        if (indices[i] >= len(pools[i])) {
                            indices[i] = 0;
                        } else {
                            carry = false;
                        }
                    }
                }
                if (carry) return null; // All combinations exhausted
            }
            
            let result = [];
            for (let i = 0; i < len(pools); i = i + 1) {
                result.push(pools[i][indices[i]]);
            }
            return result;
        },
        __iter__: fn() { return this; }
    };
}

pub fn permutations(iterable, r = null) {
    // Returns successive r-length permutations
    let pool = list(iterable);
    let n = len(pool);
    let actual_r = r != null ? r : n;
    
    if (actual_r > n) return {next: fn() { return null; }, __iter__: fn() { return this; }};
    
    let indices = [];
    for (let i = 0; i < n; i = i + 1) {
        indices.push(i);
    }
    
    let cycles = [];
    for (let i = n; i > n - actual_r; i = i - 1) {
        cycles.push(i);
    }
    
    let first = true;
    
    return {
        next: fn() {
            if (first) {
                first = false;
                let result = [];
                for (let i = 0; i < actual_r; i = i + 1) {
                    result.push(pool[indices[i]]);
                }
                return result;
            }
            
            for (let i = actual_r - 1; i >= 0; i = i - 1) {
                cycles[i] = cycles[i] - 1;
                if (cycles[i] == 0) {
                    // Rotate indices[i:] 
                    let temp = indices[i];
                    for (let j = i; j < n - 1; j = j + 1) {
                        indices[j] = indices[j + 1];
                    }
                    indices[n - 1] = temp;
                    cycles[i] = n - i;
                } else {
                    let j = cycles[i];
                    let temp = indices[i];
                    indices[i] = indices[n - j];
                    indices[n - j] = temp;
                    
                    let result = [];
                    for (let k = 0; k < actual_r; k = k + 1) {
                        result.push(pool[indices[k]]);
                    }
                    return result;
                }
            }
            return null;
        },
        __iter__: fn() { return this; }
    };
}

pub fn combinations(iterable, r) {
    // Returns r-length subsequences from iterable
    let pool = list(iterable);
    let n = len(pool);
    
    if (r > n) return {next: fn() { return null; }, __iter__: fn() { return this; }};
    
    let indices = [];
    for (let i = 0; i < r; i = i + 1) {
        indices.push(i);
    }
    
    let first = true;
    
    return {
        next: fn() {
            if (first) {
                first = false;
                let result = [];
                for (let i = 0; i < r; i = i + 1) {
                    result.push(pool[indices[i]]);
                }
                return result;
            }
            
            // Find rightmost index that can be incremented
            for (let i = r - 1; i >= 0; i = i - 1) {
                if (indices[i] != i + n - r) {
                    break;
                }
                if (i == 0) return null;
            }
            
            // Actually increment
            for (let i = r - 1; i >= 0; i = i - 1) {
                if (indices[i] != i + n - r) {
                    indices[i] = indices[i] + 1;
                    for (let j = i + 1; j < r; j = j + 1) {
                        indices[j] = indices[j - 1] + 1;
                    }
                    let result = [];
                    for (let k = 0; k < r; k = k + 1) {
                        result.push(pool[indices[k]]);
                    }
                    return result;
                }
            }
            return null;
        },
        __iter__: fn() { return this; }
    };
}

pub fn combinations_with_replacement(iterable, r) {
    // Combinations with replacement
    let pool = list(iterable);
    let n = len(pool);
    
    if (n == 0 && r == 0) return {next: fn() { return []; }, __iter__: fn() { return this; }};
    if (n == 0) return {next: fn() { return null; }, __iter__: fn() { return this; }};
    
    let indices = [];
    for (let i = 0; i < r; i = i + 1) {
        indices.push(0);
    }
    
    let first = true;
    
    return {
        next: fn() {
            if (first) {
                first = false;
                let result = [];
                for (let i = 0; i < r; i = i + 1) {
                    result.push(pool[indices[i]]);
                }
                return result;
            }
            
            // Find rightmost index that can be incremented
            for (let i = r - 1; i >= 0; i = i - 1) {
                if (indices[i] != n - 1) {
                    break;
                }
                if (i == 0) return null;
            }
            
            for (let i = r - 1; i >= 0; i = i - 1) {
                if (indices[i] != n - 1) {
                    indices[i] = indices[i] + 1;
                    for (let j = i + 1; j < r; j = j + 1) {
                        indices[j] = indices[i];
                    }
                    let result = [];
                    for (let k = 0; k < r; k = k + 1) {
                        result.push(pool[indices[k]]);
                    }
                    return result;
                }
            }
            return null;
        },
        __iter__: fn() { return this; }
    };
}

// Utility functions
pub fn batched(iterable, n) {
    // Batches iterable into chunks of size n
    let it = iter(iterable);
    
    return {
        next: fn() {
            let batch = [];
            for (let i = 0; i < n; i = i + 1) {
                let val = it.next();
                if (val == null) {
                    if (len(batch) == 0) return null;
                    break;
                }
                batch.push(val);
            }
            return batch;
        },
        __iter__: fn() { return this; }
    };
}
