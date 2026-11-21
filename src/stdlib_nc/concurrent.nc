// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// concurrent.nc - Concurrency Primitives for Noodle Language
// Standard Library Module: Core concurrency building blocks

namespace stdlib.concurrent {
    
    // ============================================
    // Thread Management
    // ============================================
    
    /// Represents a lightweight thread of execution
    class Thread {
        private var id: int
        private var running: bool
        private var paused: bool
        private var priority: ThreadPriority
        
        /// Creates a new thread with the given function
        fn new(task: fn() -> void, priority: ThreadPriority = ThreadPriority.Normal) -> Thread {
            return Thread {
                id: generate_thread_id(),
                running: false,
                paused: false,
                priority: priority
            }
        }
        
        /// Starts the thread execution
        fn start(self) -> Result<void, ThreadError> {
            if self.running {
                return Err(ThreadError.AlreadyRunning)
            }
            self.running = true
            self.paused = false
            // Native thread spawn
            spawn_thread(self.id, self.priority)
            return Ok(())
        }
        
        /// Pauses the thread (can be resumed)
        fn pause(self) -> Result<void, ThreadError> {
            if !self.running {
                return Err(ThreadError.NotRunning)
            }
            self.paused = true
            return Ok(())
        }
        
        /// Resumes a paused thread
        fn resume(self) -> Result<void, ThreadError> {
            if !self.paused {
                return Err(ThreadError.NotPaused)
            }
            self.paused = false
            return Ok(())
        }
        
        /// Joins the thread (waits for completion)
        fn join(self, timeout: Duration = Duration.Infinite) -> Result<void, ThreadError> {
            if !self.running {
                return Ok(())
            }
            return wait_for_thread(self.id, timeout)
        }
        
        /// Stops the thread immediately (unsafe)
        fn stop(self) -> Result<void, ThreadError> {
            if !self.running {
                return Err(ThreadError.NotRunning)
            }
            self.running = false
            kill_thread(self.id)
            return Ok(())
        }
        
        /// Gets the thread's unique identifier
        fn get_id(self) -> int {
            return self.id
        }
        
        /// Checks if the thread is currently running
        fn is_running(self) -> bool {
            return self.running
        }
        
        /// Checks if the thread is paused
        fn is_paused(self) -> bool {
            return self.paused
        }
    }
    
    /// Thread priority levels
    enum ThreadPriority {
        Low = 0
        BelowNormal = 1
        Normal = 2
        AboveNormal = 3
        High = 4
        RealTime = 5
    }
    
    /// Thread-related errors
    enum ThreadError {
        AlreadyRunning
        NotRunning
        NotPaused
        Timeout
        ResourceExhausted
        PermissionDenied
    }
    
    // ============================================
    // Thread Pool
    // ============================================
    
    /// A pool of worker threads for task execution
    class ThreadPool {
        private var workers: List<Thread>
        private var task_queue: ConcurrentQueue<fn() -> void>
        private var max_workers: int
        private var active: bool
        
        /// Creates a new thread pool with specified worker count
        fn new(max_workers: int = cpu_count()) -> ThreadPool {
            var pool = ThreadPool {
                workers: List::new(),
                task_queue: ConcurrentQueue::new(),
                max_workers: max_workers,
                active: false
            }
            return pool
        }
        
        /// Starts the thread pool
        fn start(self) -> Result<void, PoolError> {
            if self.active {
                return Err(PoolError.AlreadyActive)
            }
            self.active = true
            
            for i in 0..self.max_workers {
                var worker = Thread::new(|| {
                    while self.active {
                        var task = self.task_queue.pop(Duration::from_millis(100))
                        if task.is_some() {
                            task.unwrap()()
                        }
                    }
                })
                worker.start()?
                self.workers.push(worker)
            }
            
            return Ok(())
        }
        
        /// Submits a task to the pool
        fn submit(self, task: fn() -> void) -> Result<void, PoolError> {
            if !self.active {
                return Err(PoolError.NotActive)
            }
            self.task_queue.push(task)
            return Ok(())
        }
        
        /// Submits a task and returns a Future for the result
        fn submit_with_result<T>(self, task: fn() -> T) -> Future<T> {
            var promise = Promise<T>::new()
            var future = promise.get_future()
            
            self.submit(|| {
                var result = task()
                promise.resolve(result)
            })?
            
            return future
        }
        
        /// Shuts down the pool gracefully
        fn shutdown(self, timeout: Duration = Duration::from_secs(30)) -> Result<void, PoolError> {
            if !self.active {
                return Ok(())
            }
            
            self.active = false
            
            for worker in self.workers {
                worker.join(timeout)?
            }
            
            self.workers.clear()
            return Ok(())
        }
        
        /// Gets the number of active workers
        fn active_count(self) -> int {
            return self.workers.count(|w| w.is_running())
        }
        
        /// Gets the number of pending tasks
        fn pending_tasks(self) -> int {
            return self.task_queue.len()
        }
    }
    
    /// Thread pool errors
    enum PoolError {
        AlreadyActive
        NotActive
        WorkerCreationFailed
        Timeout
    }
    
    // ============================================
    // Atomic Operations
    // ============================================
    
    /// Atomic integer with thread-safe operations
    class AtomicInteger {
        private var value: int
        
        fn new(initial: int = 0) -> AtomicInteger {
            return AtomicInteger { value: initial }
        }
        
        /// Atomically loads the value
        fn load(self) -> int {
            return atomic_load_int(&self.value)
        }
        
        /// Atomically stores a new value
        fn store(self, new_value: int) -> void {
            atomic_store_int(&self.value, new_value)
        }
        
        /// Atomically adds and returns the NEW value
        fn add(self, delta: int) -> int {
            return atomic_add_int(&self.value, delta)
        }
        
        /// Atomically subtracts and returns the NEW value
        fn sub(self, delta: int) -> int {
            return atomic_sub_int(&self.value, delta)
        }
        
        /// Atomically increments by 1
        fn increment(self) -> int {
            return self.add(1)
        }
        
        /// Atomically decrements by 1
        fn decrement(self) -> int {
            return self.sub(1)
        }
        
        /// Compare and swap - returns true if successful
        fn compare_and_swap(self, expected: int, new_value: int) -> bool {
            return atomic_cas_int(&self.value, expected, new_value)
        }
        
        /// Atomically swaps and returns the OLD value
        fn swap(self, new_value: int) -> int {
            return atomic_swap_int(&self.value, new_value)
        }
    }
    
    /// Atomic boolean with thread-safe operations
    class AtomicBool {
        private var value: bool
        
        fn new(initial: bool = false) -> AtomicBool {
            return AtomicBool { value: initial }
        }
        
        fn load(self) -> bool {
            return atomic_load_bool(&self.value)
        }
        
        fn store(self, new_value: bool) -> void {
            atomic_store_bool(&self.value, new_value)
        }
        
        fn compare_and_swap(self, expected: bool, new_value: bool) -> bool {
            return atomic_cas_bool(&self.value, expected, new_value)
        }
        
        fn swap(self, new_value: bool) -> bool {
            return atomic_swap_bool(&self.value, new_value)
        }
    }
    
    /// Atomic reference with thread-safe operations
    class AtomicRef<T> {
        private var value: T?
        
        fn new(initial: T? = null) -> AtomicRef<T> {
            return AtomicRef<T> { value: initial }
        }
        
        fn load(self) -> T? {
            return atomic_load_ref(&self.value)
        }
        
        fn store(self, new_value: T?) -> void {
            atomic_store_ref(&self.value, new_value)
        }
        
        fn compare_and_swap(self, expected: T?, new_value: T?) -> bool {
            return atomic_cas_ref(&self.value, expected, new_value)
        }
        
        fn swap(self, new_value: T?) -> T? {
            return atomic_swap_ref(&self.value, new_value)
        }
    }
    
    // ============================================
    // Synchronization Primitives
    // ============================================
    
    /// A mutual exclusion lock
    class Mutex {
        private var locked: AtomicBool
        private var owner_id: int
        
        fn new() -> Mutex {
            return Mutex {
                locked: AtomicBool::new(false),
                owner_id: 0
            }
        }
        
        /// Acquires the lock, blocking until available
        fn acquire(self) -> void {
            var current_id = get_current_thread_id()
            
            // Spin with exponential backoff
            var backoff = 1
            while !self.locked.compare_and_swap(false, true) {
                sleep(Duration::from_micros(backoff))
                backoff = min(backoff * 2, 1000)
            }
            
            self.owner_id = current_id
        }
        
        /// Tries to acquire the lock without blocking
        fn try_lock(self) -> bool {
            var current_id = get_current_thread_id()
            
            if self.locked.compare_and_swap(false, true) {
                self.owner_id = current_id
                return true
            }
            return false
        }
        
        /// Releases the lock
        fn unlock(self) -> Result<void, MutexError> {
            var current_id = get_current_thread_id()
            
            if !self.locked.load() {
                return Err(MutexError.NotLocked)
            }
            
            if self.owner_id != current_id {
                return Err(MutexError.NotOwner)
            }
            
            self.locked.store(false)
            self.owner_id = 0
            return Ok(())
        }
        
        /// Executes a function while holding the lock
        fn with_lock<T>(self, f: fn() -> T) -> T {
            self.acquire()
            defer { self.unlock() }
            return f()
        }
    }
    
    /// Mutex-related errors
    enum MutexError {
        NotLocked
        NotOwner
        Deadlock
    }
    
    /// A read-write lock allowing concurrent reads or exclusive writes
    class RwLock {
        private var readers: AtomicInteger
        private var writer: AtomicBool
        private var write_mutex: Mutex
        
        fn new() -> RwLock {
            return RwLock {
                readers: AtomicInteger::new(0),
                writer: AtomicBool::new(false),
                write_mutex: Mutex::new()
            }
        }
        
        /// Acquires a read lock (multiple readers allowed)
        fn read(self) -> void {
            while true {
                // Wait until no writer
                while self.writer.load() {
                    sleep(Duration::from_micros(10))
                }
                
                // Try to increment reader count
                var current = self.readers.load()
                if !self.writer.load() {
                    if self.readers.compare_and_swap(current, current + 1) {
                        return
                    }
                }
            }
        }
        
        /// Releases a read lock
        fn read_unlock(self) -> void {
            self.readers.sub(1)
        }
        
        /// Acquires a write lock (exclusive)
        fn write(self) -> void {
            self.write_mutex.acquire()
            
            // Wait for all readers to finish
            while self.writer.swap(true) {
                sleep(Duration::from_micros(10))
            }
            
            while self.readers.load() > 0 {
                sleep(Duration::from_micros(10))
            }
        }
        
        /// Releases a write lock
        fn write_unlock(self) -> void {
            self.writer.store(false)
            self.write_mutex.unlock()
        }
        
        /// Executes a function with a read lock
        fn with_read<T>(self, f: fn() -> T) -> T {
            self.read()
            defer { self.read_unlock() }
            return f()
        }
        
        /// Executes a function with a write lock
        fn with_write<T>(self, f: fn() -> T) -> T {
            self.write()
            defer { self.write_unlock() }
            return f()
        }
    }
    
    /// A barrier that threads must all reach before proceeding
    class Barrier {
        private var count: AtomicInteger
        private var target: int
        private var generation: AtomicInteger
        private var mutex: Mutex
        
        fn new(num_threads: int) -> Barrier {
            return Barrier {
                count: AtomicInteger::new(0),
                target: num_threads,
                generation: AtomicInteger::new(0),
                mutex: Mutex::new()
            }
        }
        
        /// Waits until all threads have reached the barrier
        fn wait(self) -> void {
            var gen = self.generation.load()
            
            if self.count.add(1) == self.target {
                // Last thread - reset and release all
                self.count.store(0)
                self.generation.add(1)
            } else {
                // Wait for generation to change
                while self.generation.load() == gen {
                    sleep(Duration::from_micros(100))
                }
            }
        }
    }
    
    /// A condition variable for thread synchronization
    class CondVar {
        private var mutex: Mutex
        private var waiting: AtomicInteger
        private var signal_count: AtomicInteger
        
        fn new() -> CondVar {
            return CondVar {
                mutex: Mutex::new(),
                waiting: AtomicInteger::new(0),
                signal_count: AtomicInteger::new(0)
            }
        }
        
        /// Waits for a signal (must hold the associated mutex)
        fn wait(self, lock: &Mutex) -> void {
            self.waiting.increment()
            lock.unlock()
            
            // Wait for signal
            var my_signal = self.signal_count.load()
            while self.signal_count.load() == my_signal {
                sleep(Duration::from_micros(100))
            }
            
            self.waiting.decrement()
            lock.acquire()
        }
        
        /// Waits with a timeout
        fn wait_timeout(self, lock: &Mutex, timeout: Duration) -> bool {
            self.waiting.increment()
            lock.unlock()
            
            var start = now()
            var my_signal = self.signal_count.load()
            var timed_out = false
            
            while self.signal_count.load() == my_signal {
                if now() - start >= timeout {
                    timed_out = true
                    break
                }
                sleep(Duration::from_micros(100))
            }
            
            self.waiting.decrement()
            lock.acquire()
            return !timed_out
        }
        
        /// Wakes one waiting thread
        fn signal(self) -> void {
            if self.waiting.load() > 0 {
                self.signal_count.increment()
            }
        }
        
        /// Wakes all waiting threads
        fn broadcast(self) -> void {
            var count = self.waiting.load()
            if count > 0 {
                self.signal_count.add(count)
            }
        }
    }
    
    // ============================================
    // Concurrent Collections
    // ============================================
    
    /// A thread-safe queue
    class ConcurrentQueue<T> {
        private var queue: List<T>
        private var mutex: Mutex
        private var not_empty: CondVar
        
        fn new() -> ConcurrentQueue<T> {
            return ConcurrentQueue<T> {
                queue: List::new(),
                mutex: Mutex::new(),
                not_empty: CondVar::new()
            }
        }
        
        /// Adds an item to the queue
        fn push(self, item: T) -> void {
            self.mutex.acquire()
            self.queue.push(item)
            self.not_empty.signal()
            self.mutex.unlock()
        }
        
        /// Removes and returns an item, blocking if empty
        fn pop(self, timeout: Duration = Duration::Infinite) -> T? {
            self.mutex.acquire()
            
            while self.queue.is_empty() {
                if timeout == Duration::Infinite {
                    self.not_empty.wait(&self.mutex)
                } else {
                    var success = self.not_empty.wait_timeout(&self.mutex, timeout)
                    if !success || self.queue.is_empty() {
                        self.mutex.unlock()
                        return null
                    }
                }
            }
            
            var item = self.queue.remove(0)
            self.mutex.unlock()
            return item
        }
        
        /// Tries to pop without blocking
        fn try_pop(self) -> T? {
            self.mutex.acquire()
            if self.queue.is_empty() {
                self.mutex.unlock()
                return null
            }
            var item = self.queue.remove(0)
            self.mutex.unlock()
            return item
        }
        
        /// Returns the number of items
        fn len(self) -> int {
            return self.mutex.with_lock(|| self.queue.len())
        }
        
        /// Checks if the queue is empty
        fn is_empty(self) -> bool {
            return self.mutex.with_lock(|| self.queue.is_empty())
        }
    }
    
    /// A thread-safe hash map
    class ConcurrentMap<K, V> {
        private var map: Map<K, V>
        private var rw_lock: RwLock
        
        fn new() -> ConcurrentMap<K, V> {
            return ConcurrentMap<K, V> {
                map: Map::new(),
                rw_lock: RwLock::new()
            }
        }
        
        /// Inserts a key-value pair
        fn insert(self, key: K, value: V) -> V? {
            return self.rw_lock.with_write(|| {
                var old = self.map.get(key)
                self.map.insert(key, value)
                return old
            })
        }
        
        /// Gets a value by key
        fn get(self, key: K) -> V? {
            return self.rw_lock.with_read(|| self.map.get(key))
        }
        
        /// Removes a key-value pair
        fn remove(self, key: K) -> V? {
            return self.rw_lock.with_write(|| self.map.remove(key))
        }
        
        /// Checks if a key exists
        fn contains(self, key: K) -> bool {
            return self.rw_lock.with_read(|| self.map.contains(key))
        }
        
        /// Returns the number of entries
        fn len(self) -> int {
            return self.rw_lock.with_read(|| self.map.len())
        }
    }
    
    // ============================================
    // Utility Functions
    // ============================================
    
    /// Gets the number of CPU cores
    fn cpu_count() -> int {
        return get_system_cpu_count()
    }
    
    /// Gets the current thread's ID
    fn current_thread_id() -> int {
        return get_current_thread_id()
    }
    
    /// Spawns a new thread with the given function
    fn spawn(task: fn() -> void) -> Thread {
        var thread = Thread::new(task)
        thread.start()
        return thread
    }
    
    /// Spawns a thread and returns a future for its result
    fn spawn_async<T>(task: fn() -> T) -> Future<T> {
        var promise = Promise<T>::new()
        var future = promise.get_future()
        
        spawn(|| {
            var result = task()
            promise.resolve(result)
        })
        
        return future
    }
    
    /// Sleeps for the specified duration
    fn sleep(duration: Duration) -> void {
        native_sleep(duration)
    }
    
    /// Yields execution to another thread
    fn yield_now() -> void {
        native_yield()
    }
    
    /// Runs tasks in parallel and waits for all to complete
    fn parallel(tasks: List<fn() -> void>) -> void {
        var threads = List<Thread>::new()
        
        for task in tasks {
            var thread = spawn(task)
            threads.push(thread)
        }
        
        for thread in threads {
            thread.join()
        }
    }
    
    /// Runs tasks in parallel and collects results
    fn parallel_map<T, U>(items: List<T>, mapper: fn(T) -> U) -> List<U> {
        var results = List<U>::with_capacity(items.len())
        var futures = List<Future<U>>::new()
        
        for item in items {
            var future = spawn_async(|| mapper(item))
            futures.push(future)
        }
        
        for future in futures {
            results.push(future.await())
        }
        
        return results
    }
}
