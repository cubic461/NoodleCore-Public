# Threading Module Usage Guide

## Quick Start

```nc
use "thread.nc"

fn worker_task() -> int64 {
    println("Worker thread running")
    return 42
}

fn main() -> int64 {
    // Spawn a thread
    let t = thread_spawn(worker_task)
    
    // Wait for completion
    let result = thread_join(&t)
    
    print("Result: ")
    println(result)  // Output: Result: 42
    
    return 0
}
```

## Synchronization Primitives

### Mutex (Mutual Exclusion)

```nc
use "thread.nc"

let counter: int64 = 0
let lock = mutex_new()

fn increment() -> int64 {
    mutex_lock(&lock)
    counter = counter + 1
    mutex_unlock(&lock)
    return 0
}

fn main() -> int64 {
    // Spawn multiple threads
    let t1 = thread_spawn(increment)
    let t2 = thread_spawn(increment)
    let t3 = thread_spawn(increment)
    
    thread_join(&t1)
    thread_join(&t2)
    thread_join(&t3)
    
    println(counter)  // Output: 3
    return 0
}
```

### RwLock (Reader-Writer Lock)

Meerdere readers OF één writer tegelijk.

```nc
let data: int64 = 100
let rwlock = rwlock_new()

fn reader() -> int64 {
    rwlock_read_lock(&rwlock)
    let value = data
    rwlock_read_unlock(&rwlock)
    return value
}

fn writer() -> int64 {
    rwlock_write_lock(&rwlock)
    data = data * 2
    rwlock_write_unlock(&rwlock)
    return 0
}
```

### Condition Variable

Voor producer-consumer patterns.

```nc
let buffer: int64[10]
let count: int64 = 0
let mutex = mutex_new()
let not_empty = condvar_new()
let not_full = condvar_new()

fn producer() -> int64 {
    let i: int64 = 0
    while i < 100 {
        mutex_lock(&mutex)
        
        while count == 10 {
            condvar_wait(&not_full, &mutex)
        }
        
        buffer[count] = i
        count = count + 1
        condvar_signal(&not_empty)
        
        mutex_unlock(&mutex)
        i = i + 1
    }
    return 0
}

fn consumer() -> int64 {
    let total: int64 = 0
    let i: int64 = 0
    while i < 100 {
        mutex_lock(&mutex)
        
        while count == 0 {
            condvar_wait(&not_empty, &mutex)
        }
        
        count = count - 1
        let value = buffer[count]
        condvar_signal(&not_full)
        
        mutex_unlock(&mutex)
        total = total + value
        i = i + 1
    }
    return total
}
```

## Channel (MPSC)

Multi-Producer Single-Consumer message passing.

```nc
use "thread.nc"

let ch = channel_new()

fn sender() -> int64 {
    let i: int64 = 0
    while i < 10 {
        channel_send(&ch, i)
        i = i + 1
    }
    channel_close(&ch)
    return 0
}

fn receiver() -> int64 {
    let sum: int64 = 0
    while true {
        let value = channel_recv(&ch)
        if value == -1 {
            return sum  // Channel closed
        }
        sum = sum + value
    }
    return 0
}

fn main() -> int64 {
    let t1 = thread_spawn(sender)
    let t2 = thread_spawn(receiver)
    
    thread_join(&t1)
    let result = thread_join(&t2)
    
    println(result)  // Output: 45 (0+1+2+...+9)
    return 0
}
```

### Non-blocking Receive

```nc
let value = channel_try_recv(&ch)
if value == -1 {
    println("Channel empty")
}
```

## Atomic Types

### AtomicI64

```nc
let counter = atomic_i64_new(0)

fn increment() -> int64 {
    atomic_i64_add(&counter, 1)
    return 0
}

fn main() -> int64 {
    let t1 = thread_spawn(increment)
    let t2 = thread_spawn(increment)
    
    thread_join(&t1)
    thread_join(&t2)
    
    println(atomic_i64_load(&counter))  // Output: 2
    return 0
}
```

### Compare-And-Swap (CAS)

```nc
let lock = atomic_i64_new(0)  // 0 = unlocked, 1 = locked

fn try_lock() -> bool {
    return atomic_i64_cas(&lock, 0, 1)
}

fn unlock() -> none {
    atomic_i64_store(&lock, 0)
}
```

### AtomicBool

```nc
let flag = atomic_bool_new(false)

fn set_flag() -> int64 {
    atomic_bool_store(&flag, true)
    return 0
}

fn wait_for_flag() -> int64 {
    while atomic_bool_load(&flag) == false {
        thread_yield()
    }
    return 0
}
```

## Thread Pool

```nc
let pool = threadpool_new(4)  // 4 worker threads

fn task1() -> int64 {
    println("Task 1 running")
    return 1
}

fn task2() -> int64 {
    println("Task 2 running")
    return 2
}

fn main() -> int64 {
    threadpool_submit(&pool, task1)
    threadpool_submit(&pool, task2)
    
    threadpool_wait(&pool)    // Wait for all tasks
    threadpool_shutdown(&pool)
    
    return 0
}
```

## Parallel Patterns

### Parallel Sum

```nc
fn parallel_sum(items: *int64, count: int64) -> int64 {
    // For now: sequential
    // Future: split across threads
    let sum: int64 = 0
    let i: int64 = 0
    while i < count {
        sum = sum + items[i]
        i = i + 1
    }
    return sum
}
```

### Parallel Map

```nc
fn square(x: int64) -> int64 {
    return x * x
}

fn parallel_square(items: *int64, count: int64) -> *int64 {
    return parallel_map(square, items, count)
}
```

## Performance Tips

### 1. Minimize Lock Contention

```nc
// BAD: Lock held during expensive operation
mutex_lock(&lock)
let result = expensive_computation(data)
mutex_unlock(&lock)

// GOOD: Copy data, then compute
mutex_lock(&lock)
let data_copy = data
mutex_unlock(&lock)
let result = expensive_computation(data_copy)
```

### 2. Use RwLock for Read-Heavy Workloads

```nc
// Many readers, few writers → RwLock
// Equal readers/writers → Mutex
```

### 3. Batch Channel Sends

```nc
// BAD: Send one item at a time
channel_send(&ch, items[0])
channel_send(&ch, items[1])

// GOOD: Send in batches (reduces context switches)
```

### 4. Use Atomics for Simple Flags

```nc
// Simple flag → AtomicBool
let done = atomic_bool_new(false)

// Complex state → Mutex
let state = mutex_new()
```

## Common Pitfalls

### Deadlock

```nc
// BAD: Lock in different order
fn thread1() -> int64 {
    mutex_lock(&lock_a)
    mutex_lock(&lock_b)  // DEADLOCK if thread2 holds lock_b
    return 0
}

fn thread2() -> int64 {
    mutex_lock(&lock_b)
    mutex_lock(&lock_a)  // DEADLOCK
    return 0
}

// GOOD: Always lock in same order
```

### Race Condition

```nc
// BAD: Read-modify-write without lock
counter = counter + 1  // NOT atomic!

// GOOD: Use atomic or lock
atomic_i64_add(&counter, 1)
```

### Spurious Wakeup

```nc
// BAD: Assume one signal = one wakeup
condvar_wait(&cv, &mutex)

// GOOD: Check condition in loop
while condition == false {
    condvar_wait(&cv, &mutex)
}
```

## Testing

```nc
fn test_threading() -> int64 {
    // Test mutex
    let m = mutex_new()
    let ok = mutex_try_lock(&m)
    if ok == false {
        println("[FAIL] Mutex test")
        return 1
    }
    mutex_unlock(&m)
    
    // Test channel
    let ch = channel_new()
    channel_send(&ch, 42)
    let val = channel_recv(&ch)
    if val != 42 {
        println("[FAIL] Channel test")
        return 1
    }
    
    // Test atomic
    let a = atomic_i64_new(10)
    atomic_i64_add(&a, 5)
    if atomic_i64_load(&a) != 15 {
        println("[FAIL] Atomic test")
        return 1
    }
    
    println("[OK] All threading tests passed")
    return 0
}
```

## When to Use FFI Instead

Use `thread_ffi.nc` when:
- Running in Python interpreter mode
- Need Python threading compatibility
- Want to use Python threading features

Use native `thread.nc` when:
- Compiling to native binary
- Want maximum performance
- Need portable code

---

*See also: `simd.nc` for SIMD parallelism*
