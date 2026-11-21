// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// semaphore.nc - Semaphore Locking for Noodle Language
// Standard Library Module: Concurrency control with semaphores

namespace stdlib.semaphore {
    
    // ============================================
    // Standard Semaphore
    // ============================================
    
    /// A counting semaphore for controlling access to shared resources
    class Semaphore {
        private var permits: AtomicInteger
        private var max_permits: int
        private var mutex: Mutex
        private var condvar: CondVar
        
        /// Creates a new semaphore with the specified number of permits
        fn new(permits: int) -> Semaphore {
            return Semaphore {
                permits: AtomicInteger::new(permits),
                max_permits: permits,
                mutex: Mutex::new(),
                condvar: CondVar::new()
            }
        }
        
        /// Acquires a permit, blocking until one is available
        fn acquire(self) -> void {
            self.mutex.lock()
            
            while self.permits.load() == 0 {
                self.condvar.wait(&self.mutex)
            }
            
            self.permits.decrement()
            self.mutex.unlock()
        }
        
        /// Acquires multiple permits
        fn acquire_many(self, count: int) -> void {
            self.mutex.lock()
            
            while self.permits.load() < count {
                self.condvar.wait(&self.mutex)
            }
            
            self.permits.sub(count)
            self.mutex.unlock()
        }
        
        /// Tries to acquire a permit without blocking
        fn try_acquire(self) -> bool {
            self.mutex.lock()
            
            if self.permits.load() > 0 {
                self.permits.decrement()
                self.mutex.unlock()
                return true
            }
            
            self.mutex.unlock()
            return false
        }
        
        /// Tries to acquire with a timeout
        fn try_acquire_timeout(self, timeout: Duration) -> bool {
            self.mutex.lock()
            
            var start = now()
            
            while self.permits.load() == 0 {
                var elapsed = now() - start
                if elapsed >= timeout {
                    self.mutex.unlock()
                    return false
                }
                
                var remaining = timeout - elapsed
                if !self.condvar.wait_timeout(&self.mutex, remaining) {
                    self.mutex.unlock()
                    return false
                }
            }
            
            self.permits.decrement()
            self.mutex.unlock()
            return true
        }
        
        /// Releases a permit back to the semaphore
        fn release(self) -> void {
            self.mutex.lock()
            
            if self.permits.load() < self.max_permits {
                self.permits.increment()
                self.condvar.signal()
            }
            
            self.mutex.unlock()
        }
        
        /// Releases multiple permits
        fn release_many(self, count: int) -> void {
            self.mutex.lock()
            
            var new_permits = min(self.permits.load() + count, self.max_permits)
            self.permits.store(new_permits)
            
            // Wake up all waiting threads
            self.condvar.broadcast()
            
            self.mutex.unlock()
        }
        
        /// Gets the number of available permits
        fn available_permits(self) -> int {
            return self.permits.load()
        }
        
        /// Drains all available permits and returns the count
        fn drain_permits(self) -> int {
            self.mutex.lock()
            var available = self.permits.load()
            self.permits.store(0)
            self.mutex.unlock()
            return available
        }
        
        /// Reduces the number of permits by the given amount
        fn reduce_permits(self, reduction: int) -> void {
            self.mutex.lock()
            var current = self.permits.load()
            var new_permits = max(0, current - reduction)
            self.permits.store(new_permits)
            self.mutex.unlock()
        }
        
        /// Gets the maximum number of permits
        fn max_permits(self) -> int {
            return self.max_permits
        }
        
        /// Executes a function while holding a permit
        fn with_permit<T>(self, f: fn() -> T) -> T {
            self.acquire()
            defer { self.release() }
            return f()
        }
        
        /// Tries to execute a function with a permit
        fn try_with_permit<T>(self, f: fn() -> T) -> T? {
            if self.try_acquire() {
                defer { self.release() }
                return f()
            }
            return null
        }
    }
    
    // ============================================
    // Async Semaphore
    // ============================================
    
    /// An asynchronous semaphore for async contexts
    class AsyncSemaphore {
        private var permits: AtomicInteger
        private var max_permits: int
        private var waiters: AtomicInteger
        private var mutex: Mutex
        
        fn new(permits: int) -> AsyncSemaphore {
            return AsyncSemaphore {
                permits: AtomicInteger::new(permits),
                max_permits: permits,
                waiters: AtomicInteger::new(0),
                mutex: Mutex::new()
            }
        }
        
        /// Acquires a permit asynchronously
        fn acquire(self) -> Future<void> {
            return Future::from_async(|| {
                self.waiters.increment()
                
                loop {
                    var current = self.permits.load()
                    if current > 0 {
                        if self.permits.compare_and_swap(current, current - 1) {
                            self.waiters.decrement()
                            return
                        }
                    }
                    yield_now()
                }
            })
        }
        
        /// Acquires multiple permits asynchronously
        fn acquire_many(self, count: int) -> Future<void> {
            return Future::from_async(|| {
                self.waiters.increment()
                
                loop {
                    var current = self.permits.load()
                    if current >= count {
                        if self.permits.compare_and_swap(current, current - count) {
                            self.waiters.decrement()
                            return
                        }
                    }
                    yield_now()
                }
            })
        }
        
        /// Tries to acquire without blocking
        fn try_acquire(self) -> bool {
            loop {
                var current = self.permits.load()
                if current == 0 {
                    return false
                }
                if self.permits.compare_and_swap(current, current - 1) {
                    return true
                }
            }
        }
        
        /// Tries to acquire with a timeout
        fn try_acquire_timeout(self, timeout: Duration) -> Future<bool> {
            return Future::from_async(|| {
                var start = now()
                
                self.waiters.increment()
                
                loop {
                    var current = self.permits.load()
                    if current > 0 {
                        if self.permits.compare_and_swap(current, current - 1) {
                            self.waiters.decrement()
                            return true
                        }
                    }
                    
                    if now() - start >= timeout {
                        self.waiters.decrement()
                        return false
                    }
                    
                    yield_now()
                }
            })
        }
        
        /// Releases a permit
        fn release(self) -> void {
            loop {
                var current = self.permits.load()
                if current >= self.max_permits {
                    return
                }
                if self.permits.compare_and_swap(current, current + 1) {
                    return
                }
            }
        }
        
        /// Releases multiple permits
        fn release_many(self, count: int) -> void {
            self.mutex.lock()
            var current = self.permits.load()
            var new_permits = min(current + count, self.max_permits)
            self.permits.store(new_permits)
            self.mutex.unlock()
        }
        
        /// Gets the number of available permits
        fn available_permits(self) -> int {
            return self.permits.load()
        }
        
        /// Gets the number of waiters
        fn waiting_count(self) -> int {
            return self.waiters.load()
        }
        
        /// Executes an async function while holding a permit
        fn with_permit<T>(self, f: fn() -> Future<T>) -> Future<T> {
            return Future::from_async(|| {
                self.acquire().await()
                defer { self.release() }
                return f().await()
            })
        }
    }
    
    // ============================================
    // Binary Semaphore (Like a non-reentrant Mutex)
    // ============================================
    
    /// A binary semaphore with only 0 or 1 permits
    class BinarySemaphore {
        private var available: AtomicBool
        private var mutex: Mutex
        private var condvar: CondVar
        
        fn new(initial: bool = true) -> BinarySemaphore {
            return BinarySemaphore {
                available: AtomicBool::new(initial),
                mutex: Mutex::new(),
                condvar: CondVar::new()
            }
        }
        
        /// Acquires the semaphore
        fn acquire(self) -> void {
            self.mutex.lock()
            
            while !self.available.load() {
                self.condvar.wait(&self.mutex)
            }
            
            self.available.store(false)
            self.mutex.unlock()
        }
        
        /// Tries to acquire without blocking
        fn try_acquire(self) -> bool {
            self.mutex.lock()
            
            if self.available.load() {
                self.available.store(false)
                self.mutex.unlock()
                return true
            }
            
            self.mutex.unlock()
            return false
        }
        
        /// Tries to acquire with a timeout
        fn try_acquire_timeout(self, timeout: Duration) -> bool {
            self.mutex.lock()
            
            var start = now()
            
            while !self.available.load() {
                var elapsed = now() - start
                if elapsed >= timeout {
                    self.mutex.unlock()
                    return false
                }
                
                var remaining = timeout - elapsed
                if !self.condvar.wait_timeout(&self.mutex, remaining) {
                    self.mutex.unlock()
                    return false
                }
            }
            
            self.available.store(false)
            self.mutex.unlock()
            return true
        }
        
        /// Releases the semaphore
        fn release(self) -> void {
            self.mutex.lock()
            self.available.store(true)
            self.condvar.signal()
            self.mutex.unlock()
        }
        
        /// Checks if the semaphore is available
        fn is_available(self) -> bool {
            return self.available.load()
        }
        
        /// Executes a function while holding the semaphore
        fn with_lock<T>(self, f: fn() -> T) -> T {
            self.acquire()
            defer { self.release() }
            return f()
        }
    }
    
    // ============================================
    // Fair Semaphore (FIFO ordering)
    // ============================================
    
    /// A semaphore that guarantees FIFO ordering for waiters
    class FairSemaphore {
        private var permits: int
        private var max_permits: int
        private var mutex: Mutex
        private var queue: List<CondVar>
        
        fn new(permits: int) -> FairSemaphore {
            return FairSemaphore {
                permits: permits,
                max_permits: permits,
                mutex: Mutex::new(),
                queue: List::new()
            }
        }
        
        /// Acquires a permit with FIFO ordering
        fn acquire(self) -> void {
            self.mutex.lock()
            
            if self.permits > 0 && self.queue.is_empty() {
                self.permits -= 1
                self.mutex.unlock()
                return
            }
            
            // Add ourselves to the queue
            var condvar = CondVar::new()
            self.queue.push(condvar)
            
            // Wait for our turn
            condvar.wait(&self.mutex)
            
            self.mutex.unlock()
        }
        
        /// Tries to acquire without blocking
        fn try_acquire(self) -> bool {
            self.mutex.lock()
            
            if self.permits > 0 && self.queue.is_empty() {
                self.permits -= 1
                self.mutex.unlock()
                return true
            }
            
            self.mutex.unlock()
            return false
        }
        
        /// Tries to acquire with a timeout
        fn try_acquire_timeout(self, timeout: Duration) -> bool {
            self.mutex.lock()
            
            if self.permits > 0 && self.queue.is_empty() {
                self.permits -= 1
                self.mutex.unlock()
                return true
            }
            
            // Add ourselves to the queue
            var condvar = CondVar::new()
            self.queue.push(condvar)
            
            var success = condvar.wait_timeout(&self.mutex, timeout)
            
            if !success {
                // Remove ourselves from the queue
                var index = self.queue.find(|cv| cv == condvar)
                if index >= 0 {
                    self.queue.remove(index)
                }
            }
            
            self.mutex.unlock()
            return success
        }
        
        /// Releases a permit
        fn release(self) -> void {
            self.mutex.lock()
            
            if !self.queue.is_empty() {
                // Wake up the next waiter
                var next = self.queue.remove(0)
                next.signal()
            } else {
                if self.permits < self.max_permits {
                    self.permits += 1
                }
            }
            
            self.mutex.unlock()
        }
        
        /// Gets the number of available permits
        fn available_permits(self) -> int {
            return self.mutex.with_lock(|| self.permits)
        }
        
        /// Gets the number of waiting threads
        fn waiting_count(self) -> int {
            return self.mutex.with_lock(|| self.queue.len())
        }
    }
    
    // ============================================
    // Rate Limiting Semaphore
    // ============================================
    
    /// A semaphore that replenishes permits over time
    class RateLimiter {
        private var permits: AtomicInteger
        private var max_permits: int
        private var refill_rate: Duration
        private var last_refill: AtomicInteger  // Timestamp
        private var mutex: Mutex
        
        fn new(max_permits: int, refill_rate: Duration) -> RateLimiter {
            var now_ts = current_timestamp()
            return RateLimiter {
                permits: AtomicInteger::new(max_permits),
                max_permits: max_permits,
                refill_rate: refill_rate,
                last_refill: AtomicInteger::new(now_ts),
                mutex: Mutex::new()
            }
        }
        
        /// Tries to acquire a permit
        fn try_acquire(self) -> bool {
            self.refill()
            
            loop {
                var current = self.permits.load()
                if current == 0 {
                    return false
                }
                if self.permits.compare_and_swap(current, current - 1) {
                    return true
                }
            }
        }
        
        /// Acquires a permit, waiting if necessary
        fn acquire(self) -> void {
            while !self.try_acquire() {
                sleep(self.refill_rate)
            }
        }
        
        /// Tries to acquire with a timeout
        fn try_acquire_timeout(self, timeout: Duration) -> bool {
            var start = now()
            
            while now() - start < timeout {
                if self.try_acquire() {
                    return true
                }
                sleep(Duration::from_millis(10))
            }
            
            return false
        }
        
        /// Refills permits based on elapsed time
        fn refill(self) -> void {
            var now_ts = current_timestamp()
            var last = self.last_refill.load()
            
            if now_ts <= last {
                return
            }
            
            var elapsed = now_ts - last
            var refill_intervals = elapsed / self.refill_rate.as_millis()
            
            if refill_intervals > 0 {
                self.mutex.lock()
                
                // Double-check after acquiring lock
                var current_last = self.last_refill.load()
                if now_ts > current_last {
                    var current_permits = self.permits.load()
                    var new_permits = min(current_permits + refill_intervals, self.max_permits)
                    self.permits.store(new_permits)
                    self.last_refill.store(now_ts)
                }
                
                self.mutex.unlock()
            }
        }
        
        /// Gets the number of available permits
        fn available_permits(self) -> int {
            self.refill()
            return self.permits.load()
        }
        
        /// Gets the time until the next permit is available
        fn time_to_next_permit(self) -> Duration {
            if self.permits.load() > 0 {
                return Duration::ZERO
            }
            
            var now_ts = current_timestamp()
            var last = self.last_refill.load()
            var elapsed = now_ts - last
            var remaining = self.refill_rate.as_millis() - (elapsed % self.refill_rate.as_millis())
            
            return Duration::from_millis(remaining)
        }
    }
    
    // ============================================
    // Permit Guard (RAII pattern)
    // ============================================
    
    /// A guard that automatically releases a permit when dropped
    class PermitGuard {
        private var semaphore: Semaphore
        private var count: int
        private var released: bool
        
        fn new(semaphore: Semaphore, count: int = 1) -> PermitGuard {
            return PermitGuard {
                semaphore: semaphore,
                count: count,
                released: false
            }
        }
        
        /// Releases the permit early
        fn release(mut self) -> void {
            if !self.released {
                self.semaphore.release_many(self.count)
                self.released = true
            }
        }
        
        /// Called when the guard is dropped
        fn drop(mut self) -> void {
            self.release()
        }
        
        /// Gets the number of permits held
        fn permit_count(self) -> int {
            return self.count
        }
        
        /// Checks if the permits have been released
        fn is_released(self) -> bool {
            return self.released
        }
    }
    
    // ============================================
    // Semaphore Pool
    // ============================================
    
    /// A pool of semaphores identified by keys
    class SemaphorePool<K> {
        private var semaphores: ConcurrentMap<K, Semaphore>
        private var default_permits: int
        
        fn new(default_permits: int = 1) -> SemaphorePool<K> {
            return SemaphorePool<K> {
                semaphores: ConcurrentMap::new(),
                default_permits: default_permits
            }
        }
        
        /// Gets or creates a semaphore for the given key
        fn get(self, key: K) -> Semaphore {
            var sem = self.semaphores.get(key)
            if sem != null {
                return sem
            }
            
            var new_sem = Semaphore::new(self.default_permits)
            var existing = self.semaphores.insert(key, new_sem)
            
            if existing != null {
                return existing
            }
            
            return new_sem
        }
        
        /// Gets or creates a semaphore with custom permits
        fn get_with_permits(self, key: K, permits: int) -> Semaphore {
            var sem = self.semaphores.get(key)
            if sem != null {
                return sem
            }
            
            var new_sem = Semaphore::new(permits)
            var existing = self.semaphores.insert(key, new_sem)
            
            if existing != null {
                return existing
            }
            
            return new_sem
        }
        
        /// Acquires a permit for the given key
        fn acquire(self, key: K) -> void {
            self.get(key).acquire()
        }
        
        /// Releases a permit for the given key
        fn release(self, key: K) -> void {
            var sem = self.semaphores.get(key)
            if sem != null {
                sem.release()
            }
        }
        
        /// Executes a function with a permit for the given key
        fn with_permit<T>(self, key: K, f: fn() -> T) -> T {
            var sem = self.get(key)
            return sem.with_permit(f)
        }
        
        /// Removes a semaphore from the pool
        fn remove(self, key: K) -> void {
            self.semaphores.remove(key)
        }
        
        /// Gets the number of semaphores in the pool
        fn len(self) -> int {
            return self.semaphores.len()
        }
    }
    
    // ============================================
    // Utility Functions
    // ============================================
    
    /// Creates a new semaphore
    fn semaphore(permits: int) -> Semaphore {
        return Semaphore::new(permits)
    }
    
    /// Creates a binary semaphore
    fn binary_semaphore(initial: bool = true) -> BinarySemaphore {
        return BinarySemaphore::new(initial)
    }
    
    /// Creates a rate limiter
    fn rate_limiter(max_permits: int, refill_rate: Duration) -> RateLimiter {
        return RateLimiter::new(max_permits, refill_rate)
    }
    
    /// Creates a fair semaphore
    fn fair_semaphore(permits: int) -> FairSemaphore {
        return FairSemaphore::new(permits)
    }
    
    /// Creates an async semaphore
    fn async_semaphore(permits: int) -> AsyncSemaphore {
        return AsyncSemaphore::new(permits)
    }
    
    // ============================================
    // Helper: Current Timestamp
    // ============================================
    
    fn current_timestamp() -> int {
        return system_time_as_millis()
    }
}
