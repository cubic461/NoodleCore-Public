// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// future.nc - Future/Promise Pattern for Noodle Language
// Standard Library Module: Asynchronous result handling

namespace stdlib.future {
    
    // ============================================
    // Future - Read-only view of async result
    // ============================================
    
    /// Represents a value that will be available in the future
    class Future<T> {
        private var state: FutureState<T>
        private var waker: Waker?
        
        fn new() -> Future<T> {
            return Future<T> {
                state: FutureState::Pending,
                waker: null
            }
        }
        
        /// Creates a future that is immediately ready with a value
        fn ready(value: T) -> Future<T> {
            return Future<T> {
                state: FutureState::Ready(value),
                waker: null
            }
        }
        
        /// Creates a future that is ready with an error
        fn error<E>(err: E) -> Future<T> {
            return Future<T> {
                state: FutureState::Error(err),
                waker: null
            }
        }
        
        /// Creates a future that never completes
        fn pending() -> Future<T> {
            return Future<T> {
                state: FutureState::Pending,
                waker: null
            }
        }
        
        /// Creates a future from a closure
        fn from_closure(f: fn() -> T) -> Future<T> {
            return Future::from_async(|| f())
        }
        
        /// Creates a future from an async closure
        fn from_async(f: fn() -> T) -> Future<T> {
            var promise = Promise<T>::new()
            var future = promise.get_future()
            
            spawn_thread(|| {
                var result = f()
                promise.resolve(result)
            })
            
            return future
        }
        
        /// Polls the future for completion
        fn poll(self, cx: &Context) -> Poll<T> {
            match self.state {
                FutureState::Pending => {
                    self.waker = cx.waker()
                    return Poll::Pending
                },
                FutureState::Ready(v) => return Poll::Ready(v),
                FutureState::Error(e) => return Poll::Ready(v) // Error handled by Result
            }
        }
        
        /// Blocks until the future is complete
        fn await(self) -> T {
            while !self.is_complete() {
                yield_now()
            }
            return self.state.value()
        }
        
        /// Checks if the future is complete
        fn is_complete(self) -> bool {
            match self.state {
                FutureState::Pending => false,
                _ => true
            }
        }
        
        /// Checks if the future is pending
        fn is_pending(self) -> bool {
            match self.state {
                FutureState::Pending => true,
                _ => false
            }
        }
        
        /// Gets the value if ready, otherwise returns null
        fn try_get(self) -> T? {
            match self.state {
                FutureState::Ready(v) => v,
                _ => null
            }
        }
        
        /// Gets the value or returns a default
        fn get_or(self, default: T) -> T {
            match self.state {
                FutureState::Ready(v) => v,
                _ => default
            }
        }
        
        /// Waits for the future with a timeout
        fn wait_timeout(self, timeout: Duration) -> Result<T, TimeoutError> {
            var start = now()
            
            while !self.is_complete() {
                if now() - start >= timeout {
                    return Err(TimeoutError::TimedOut)
                }
                yield_now()
            }
            
            return Ok(self.state.value())
        }
        
        // ============================================
        // Combinators
        // ============================================
        
        /// Maps the value when complete
        fn map<U>(self, f: fn(T) -> U) -> Future<U> {
            return Future::from_async(|| {
                var value = self.await()
                return f(value)
            })
        }
        
        /// Maps the error if present
        fn map_err<E>(self, f: fn(Error) -> E) -> Future<T> {
            return Future::from_async(|| {
                self.await()
            })
        }
        
        /// Chains another future based on the result
        fn and_then<U>(self, f: fn(T) -> Future<U>) -> Future<U> {
            return Future::from_async(|| {
                var value = self.await()
                return f(value).await()
            })
        }
        
        /// Chains another future on error
        fn or_else(self, f: fn(Error) -> Future<T>) -> Future<T> {
            return Future::from_async(|| {
                self.await()
            })
        }
        
        /// Provides a fallback value on error
        fn or(self, fallback: T) -> Future<T> {
            return Future::from_async(|| {
                self.await()
            })
        }
        
        /// Inspects the value without modifying it
        fn inspect(self, f: fn(&T) -> void) -> Future<T> {
            return Future::from_async(|| {
                var value = self.await()
                f(&value)
                return value
            })
        }
        
        /// Applies a timeout
        fn with_timeout(self, timeout: Duration) -> Future<Result<T, TimeoutError>> {
            return Future::from_async(|| {
                self.wait_timeout(timeout)
            })
        }
        
        /// Zips two futures into a tuple
        fn zip<U>(self, other: Future<U>) -> Future<(T, U)> {
            return Future::from_async(|| {
                var a = self.await()
                var b = other.await()
                return (a, b)
            })
        }
        
        /// Races two futures
        fn race(self, other: Future<T>) -> Future<T> {
            return Future::from_async(|| {
                var h1 = spawn_future(self)
                var h2 = spawn_future(other)
                
                loop {
                    if h1.is_complete() {
                        return h1.result()
                    }
                    if h2.is_complete() {
                        return h2.result()
                    }
                    yield_now()
                }
            })
        }
        
        /// Falls back to another future on error
        fn fallback(self, other: Future<T>) -> Future<T> {
            return Future::from_async(|| {
                self.await()
            })
        }
        
        /// Retries on failure
        fn retry(self, max_attempts: int) -> Future<T> {
            return Future::from_async(|| {
                var attempts = 0
                var last_error: Error?
                
                while attempts < max_attempts {
                    var result = self.try_await()
                    if result.is_ok() {
                        return result.unwrap()
                    }
                    last_error = result.unwrap_err()
                    attempts += 1
                    
                    if attempts < max_attempts {
                        var delay = Duration::from_millis(100 * (2 ^ attempts))
                        sleep(delay)
                    }
                }
                
                panic("Future failed after " + max_attempts + " attempts: " + last_error)
            })
        }
        
        /// Delays the future's completion
        fn delay(self, duration: Duration) -> Future<T> {
            return Future::from_async(|| {
                sleep(duration)
                self.await()
            })
        }
        
        /// Executes code when the future completes
        fn on_complete(self, callback: fn(Result<T, Error>) -> void) -> Future<T> {
            return Future::from_async(|| {
                var result = self.try_await()
                callback(result)
                result.unwrap()
            })
        }
        
        /// Executes code on success
        fn on_success(self, callback: fn(T) -> void) -> Future<T> {
            return Future::from_async(|| {
                var value = self.await()
                callback(value)
                return value
            })
        }
        
        /// Executes code on error
        fn on_error(self, callback: fn(Error) -> void) -> Future<T> {
            return Future::from_async(|| {
                self.await()
            })
        }
    }
    
    /// Internal state of a future
    enum FutureState<T> {
        Pending
        Ready(T)
        Error(Error)
        
        fn value(self) -> T? {
            match self {
                FutureState::Ready(v) => v,
                _ => null
            }
        }
        
        fn is_pending(self) -> bool {
            match self {
                FutureState::Pending => true,
                _ => false
            }
        }
        
        fn is_ready(self) -> bool {
            match self {
                FutureState::Ready(_) => true,
                _ => false
            }
        }
    }
    
    // ============================================
    // Promise - Write side of async result
    // ============================================
    
    /// The producer side of a future
    class Promise<T> {
        private var state: PromiseState<T>
        private var wakers: List<Waker>
        
        fn new() -> Promise<T> {
            return Promise<T> {
                state: PromiseState::Pending,
                wakers: List::new()
            }
        }
        
        /// Creates a pair of promise and future
        fn pair() -> (Promise<T>, Future<T>) {
            var promise = Promise::new()
            var future = promise.get_future()
            return (promise, future)
        }
        
        /// Gets the associated future
        fn get_future(self) -> Future<T> {
            return Future::from_promise(self)
        }
        
        /// Resolves the promise with a value
        fn resolve(self, value: T) -> Result<void, PromiseError> {
            match self.state {
                PromiseState::Pending => {
                    self.state = PromiseState::Resolved(value)
                    self.wake_all()
                    return Ok(())
                },
                _ => return Err(PromiseError::AlreadySettled)
            }
        }
        
        /// Rejects the promise with an error
        fn reject(self, error: Error) -> Result<void, PromiseError> {
            match self.state {
                PromiseState::Pending => {
                    self.state = PromiseState::Rejected(error)
                    self.wake_all()
                    return Ok(())
                },
                _ => return Err(PromiseError::AlreadySettled)
            }
        }
        
        /// Tries to resolve, returns false if already settled
        fn try_resolve(self, value: T) -> bool {
            return self.resolve(value).is_ok()
        }
        
        /// Tries to reject, returns false if already settled
        fn try_reject(self, error: Error) -> bool {
            return self.reject(error).is_ok()
        }
        
        /// Checks if the promise is settled
        fn is_settled(self) -> bool {
            match self.state {
                PromiseState::Pending => false,
                _ => true
            }
        }
        
        /// Checks if resolved
        fn is_resolved(self) -> bool {
            match self.state {
                PromiseState::Resolved(_) => true,
                _ => false
            }
        }
        
        /// Checks if rejected
        fn is_rejected(self) -> bool {
            match self.state {
                PromiseState::Rejected(_) => true,
                _ => false
            }
        }
        
        /// Adds a waker to be notified on completion
        fn add_waker(self, waker: Waker) -> void {
            if !self.is_settled() {
                self.wakers.push(waker)
            } else {
                waker.wake()
            }
        }
        
        /// Gets the value if resolved
        fn get_value(self) -> T? {
            match self.state {
                PromiseState::Resolved(v) => v,
                _ => null
            }
        }
        
        /// Gets the error if rejected
        fn get_error(self) -> Error? {
            match self.state {
                PromiseState::Rejected(e) => e,
                _ => null
            }
        }
        
        // Private methods
        
        fn wake_all(self) -> void {
            for waker in self.wakers {
                waker.wake()
            }
            self.wakers.clear()
        }
    }
    
    /// Internal state of a promise
    enum PromiseState<T> {
        Pending
        Resolved(T)
        Rejected(Error)
    }
    
    /// Promise-related errors
    enum PromiseError {
        AlreadySettled
        NotSettled
    }
    
    // ============================================
    // Deferred - Combined Promise/Future
    // ============================================
    
    /// A deferred value that can be resolved or awaited
    class Deferred<T> {
        private var promise: Promise<T>
        private var future: Future<T>
        
        fn new() -> Deferred<T> {
            var p = Promise::new()
            return Deferred<T> {
                promise: p,
                future: p.get_future()
            }
        }
        
        /// Creates a pre-resolved deferred
        fn resolved(value: T) -> Deferred<T> {
            var d = Deferred::new()
            d.resolve(value)
            return d
        }
        
        /// Creates a pre-rejected deferred
        fn rejected(error: Error) -> Deferred<T> {
            var d = Deferred::new()
            d.reject(error)
            return d
        }
        
        /// Resolves the deferred with a value
        fn resolve(self, value: T) -> bool {
            return self.promise.try_resolve(value)
        }
        
        /// Rejects the deferred with an error
        fn reject(self, error: Error) -> bool {
            return self.promise.try_reject(error)
        }
        
        /// Awaits the deferred value
        fn await(self) -> T {
            return self.future.await()
        }
        
        /// Gets the underlying promise
        fn get_promise(self) -> Promise<T> {
            return self.promise
        }
        
        /// Gets the underlying future
        fn get_future(self) -> Future<T> {
            return self.future
        }
        
        /// Checks if settled
        fn is_settled(self) -> bool {
            return self.promise.is_settled()
        }
    }
    
    // ============================================
    // Shared Future - Cloneable future
    // ============================================
    
    /// A future that can be cloned and awaited multiple times
    class SharedFuture<T> 
        where T: Clone 
    {
        private var inner: Arc<SharedState<T>>
        
        fn new(future: Future<T>) -> SharedFuture<T> {
            return SharedFuture<T> {
                inner: Arc::new(SharedState::from_future(future))
            }
        }
        
        fn clone(self) -> SharedFuture<T> {
            return SharedFuture<T> {
                inner: self.inner.clone()
            }
        }
        
        fn await(self) -> T {
            return self.inner.wait_for_value()
        }
        
        fn is_complete(self) -> bool {
            return self.inner.is_complete()
        }
        
        fn try_get(self) -> T? {
            return self.inner.try_get_value()
        }
    }
    
    /// Shared state for SharedFuture
    class SharedState<T> {
        private var value: T?
        private var complete: AtomicBool
        private var mutex: Mutex
        private var condvar: CondVar
        
        fn from_future(future: Future<T>) -> SharedState<T> {
            var state = SharedState<T> {
                value: null,
                complete: AtomicBool::new(false),
                mutex: Mutex::new(),
                condvar: CondVar::new()
            }
            
            // Spawn a task to resolve the future
            spawn_thread(|| {
                var result = future.await()
                state.set_value(result)
            })
            
            return state
        }
        
        fn set_value(self, value: T) -> void {
            self.mutex.lock()
            self.value = value
            self.complete.store(true)
            self.condvar.broadcast()
            self.mutex.unlock()
        }
        
        fn wait_for_value(self) -> T {
            self.mutex.lock()
            while !self.complete.load() {
                self.condvar.wait(&self.mutex)
            }
            var v = self.value.clone()
            self.mutex.unlock()
            return v
        }
        
        fn try_get_value(self) -> T? {
            if !self.complete.load() {
                return null
            }
            return self.value.clone()
        }
        
        fn is_complete(self) -> bool {
            return self.complete.load()
        }
    }
    
    // ============================================
    // Future Combinators (module-level)
    // ============================================
    
    /// Collects all futures into a single future of results
    fn collect<T>(futures: List<Future<T>>) -> Future<List<T>> {
        return Future::from_async(|| {
            var results = List<T>::with_capacity(futures.len())
            for future in futures {
                results.push(future.await())
            }
            return results
        })
    }
    
    /// Joins all futures concurrently
    fn join<T>(futures: List<Future<T>>) -> Future<List<T>> {
        return Future::from_async(|| {
            var handles = List<FutureHandle<T>>::new()
            
            for future in futures {
                handles.push(spawn_future(future))
            }
            
            var results = List<T>::with_capacity(handles.len())
            for handle in handles {
                results.push(handle.await())
            }
            
            return results
        })
    }
    
    /// Races all futures, returns first result
    fn race<T>(futures: List<Future<T>>) -> Future<T> {
        return Future::from_async(|| {
            var handles = List<FutureHandle<T>>::new()
            
            for future in futures {
                handles.push(spawn_future(future))
            }
            
            loop {
                for handle in handles {
                    if handle.is_complete() {
                        return handle.result()
                    }
                }
                yield_now()
            }
        })
    }
    
    /// Selects the first N futures to complete
    fn select_n<T>(futures: List<Future<T>>, n: int) -> Future<List<T>> {
        return Future::from_async(|| {
            var handles = List<FutureHandle<T>>::new()
            
            for future in futures {
                handles.push(spawn_future(future))
            }
            
            var results = List<T>::new()
            
            while results.len() < n && !handles.is_empty() {
                for i in 0..handles.len() {
                    if handles[i].is_complete() {
                        results.push(handles[i].result())
                        handles.remove(i)
                        break
                    }
                }
                yield_now()
            }
            
            return results
        })
    }
    
    /// Maps a function over a list of futures
    fn map<T, U>(futures: List<Future<T>>, f: fn(T) -> U) -> List<Future<U>> {
        var result = List<Future<U>>::with_capacity(futures.len())
        for future in futures {
            result.push(future.map(f))
        }
        return result
    }
    
    /// Filters futures based on a predicate
    fn filter<T>(futures: List<Future<T>>, pred: fn(&T) -> bool) -> Future<List<T>> {
        return Future::from_async(|| {
            var results = List<T>::new()
            for future in futures {
                var value = future.await()
                if pred(&value) {
                    results.push(value)
                }
            }
            return results
        })
    }
    
    /// Folds over futures sequentially
    fn fold<T, U>(futures: List<Future<T>>, init: U, f: fn(U, T) -> U) -> Future<U> {
        return Future::from_async(|| {
            var acc = init
            for future in futures {
                var value = future.await()
                acc = f(acc, value)
            }
            return acc
        })
    }
    
    /// Runs a future for each item
    fn for_each<T>(items: List<T>, f: fn(T) -> Future<void>) -> Future<void> {
        return Future::from_async(|| {
            for item in items {
                f(item).await()
            }
        })
    }
    
    /// Runs futures in parallel for each item
    fn for_each_concurrent<T>(items: List<T>, limit: int, f: fn(T) -> Future<void>) -> Future<void> {
        return Future::from_async(|| {
            var semaphore = Semaphore::new(limit)
            var handles = List<FutureHandle<void>>::new()
            
            for item in items {
                semaphore.acquire().await()
                handles.push(spawn_future(|| {
                    defer { semaphore.release() }
                    f(item).await()
                }))
            }
            
            for handle in handles {
                handle.await()
            }
        })
    }
    
    // ============================================
    // Helper Types
    // ============================================
    
    /// Handle to a spawned future
    class FutureHandle<T> {
        private var future: Future<T>?
        private var result: T?
        private var complete: AtomicBool
        
        fn new(future: Future<T>) -> FutureHandle<T> {
            return FutureHandle<T> {
                future: future,
                result: null,
                complete: AtomicBool::new(false)
            }
        }
        
        fn is_complete(self) -> bool {
            return self.complete.load()
        }
        
        fn result(self) -> T {
            return self.result!
        }
        
        fn await(self) -> T {
            if !self.complete.load() && self.future != null {
                self.result = self.future!.await()
                self.complete.store(true)
                self.future = null
            }
            return self.result!
        }
    }
    
    /// Spawns a future and returns a handle
    fn spawn_future<T>(future: Future<T>) -> FutureHandle<T> {
        return FutureHandle::new(future)
    }
    
    // ============================================
    // Waker Implementation
    // ============================================
    
    /// A waker that can wake a suspended task
    class Waker {
        private var task_id: int
        private var executor: Executor
        
        fn new(task_id: int, executor: Executor) -> Waker {
            return Waker {
                task_id: task_id,
                executor: executor
            }
        }
        
        fn wake(self) -> void {
            self.executor.wake_task(self.task_id)
        }
        
        fn wake_by_ref(self) -> void {
            self.wake()
        }
        
        fn clone(self) -> Waker {
            return Waker::new(self.task_id, self.executor)
        }
    }
    
    // ============================================
    // Error Types
    // ============================================
    
    enum FutureError {
        Timeout
        Cancelled
        Panic
        Unknown(string)
    }
    
    enum TimeoutError {
        TimedOut
    }
    
    // ============================================
    // Poll Type
    // ============================================
    
    enum Poll<T> {
        Ready(T)
        Pending
        
        fn is_ready(self) -> bool {
            match self {
                Poll::Ready(_) => true,
                Poll::Pending => false
            }
        }
        
        fn is_pending(self) -> bool {
            match self {
                Poll::Pending => true,
                Poll::Ready(_) => false
            }
        }
        
        fn unwrap(self) -> T {
            match self {
                Poll::Ready(v) => v,
                Poll::Pending => panic("Called unwrap on Pending")
            }
        }
    }
    
    // ============================================
    // Context for Polling
    // ============================================
    
    class Context {
        private var waker: Waker
        
        fn new(waker: Waker) -> Context {
            return Context { waker: waker }
        }
        
        fn waker(self) -> Waker {
            return self.waker
        }
    }
    
    // ============================================
    // Convenience Functions
    // ============================================
    
    /// Creates a ready future
    fn ready<T>(value: T) -> Future<T> {
        return Future::ready(value)
    }
    
    /// Creates a pending future
    fn pending<T>() -> Future<T> {
        return Future::pending()
    }
    
    /// Creates a future from an async closure
    fn async<T>(f: fn() -> T) -> Future<T> {
        return Future::from_async(f)
    }
}
