// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// async_await.nc - Async/Await Syntax Support for Noodle Language
// Standard Library Module: Asynchronous programming with async/await

namespace stdlib.async {
    
    // ============================================
    // Async Runtime
    // ============================================
    
    /// The global async runtime executor
    class Runtime {
        private static var instance: Runtime?
        private var executor: Executor
        private var io_driver: IoDriver
        private var timer_driver: TimerDriver
        
        fn new() -> Runtime {
            return Runtime {
                executor: Executor::new(),
                io_driver: IoDriver::new(),
                timer_driver: TimerDriver::new()
            }
        }
        
        /// Gets or creates the global runtime instance
        fn get() -> Runtime {
            if instance == null {
                instance = Runtime::new()
            }
            return instance!
        }
        
        /// Spawns a future onto the executor
        fn spawn<T>(self, future: Future<T>) -> JoinHandle<T> {
            return self.executor.spawn(future)
        }
        
        /// Blocks the current thread until the future completes
        fn block_on<T>(self, future: Future<T>) -> T {
            return self.executor.block_on(future)
        }
        
        /// Runs the runtime event loop
        fn run(self) -> void {
            loop {
                self.io_driver.poll()
                self.timer_driver.poll()
                self.executor.tick()
                
                if self.executor.is_empty() && self.io_driver.is_idle() {
                    break
                }
                
                yield_now()
            }
        }
    }
    
    /// Task executor for async operations
    class Executor {
        private var task_queue: ConcurrentQueue<Task>
        private var active_tasks: AtomicInteger
        private var workers: List<Worker>
        
        fn new() -> Executor {
            return Executor {
                task_queue: ConcurrentQueue::new(),
                active_tasks: AtomicInteger::new(0),
                workers: List::new()
            }
        }
        
        fn spawn<T>(self, future: Future<T>) -> JoinHandle<T> {
            var handle = JoinHandle::new()
            var task = Task::new(future, handle.clone())
            
            self.active_tasks.increment()
            self.task_queue.push(task)
            
            return handle
        }
        
        fn block_on<T>(self, future: Future<T>) -> T {
            var handle = self.spawn(future)
            
            // Process tasks until completion
            while !handle.is_complete() {
                self.tick()
                if !handle.is_complete() {
                    sleep(Duration::from_micros(100))
                }
            }
            
            return handle.result().unwrap()
        }
        
        fn tick(self) -> void {
            var task = self.task_queue.try_pop()
            if task != null {
                task.poll()
                if !task.is_complete() {
                    self.task_queue.push(task)
                } else {
                    self.active_tasks.decrement()
                }
            }
        }
        
        fn is_empty(self) -> bool {
            return self.active_tasks.load() == 0
        }
    }
    
    /// Represents a schedulable task
    class Task {
        private var future: Future<void>
        private var handle: JoinHandle<void>
        private var state: TaskState
        
        fn new(future: Future<void>, handle: JoinHandle<void>) -> Task {
            return Task {
                future: future,
                handle: handle,
                state: TaskState::Pending
            }
        }
        
        fn poll(self) -> void {
            if self.state == TaskState::Complete {
                return
            }
            
            var result = self.future.poll()
            
            if result.is_ready() {
                self.state = TaskState::Complete
                self.handle.set_result(result.value())
            }
        }
        
        fn is_complete(self) -> bool {
            return self.state == TaskState::Complete
        }
    }
    
    enum TaskState {
        Pending
        Running
        Complete
    }
    
    /// Handle to a spawned task
    class JoinHandle<T> {
        private var result: T?
        private var complete: AtomicBool
        private var wakers: List<Waker>
        
        fn new() -> JoinHandle<T> {
            return JoinHandle<T> {
                result: null,
                complete: AtomicBool::new(false),
                wakers: List::new()
            }
        }
        
        fn clone(self) -> JoinHandle<T> {
            return JoinHandle<T> {
                result: self.result,
                complete: AtomicBool::new(self.complete.load()),
                wakers: self.wakers.clone()
            }
        }
        
        fn set_result(self, value: T) -> void {
            self.result = value
            self.complete.store(true)
            
            for waker in self.wakers {
                waker.wake()
            }
        }
        
        fn is_complete(self) -> bool {
            return self.complete.load()
        }
        
        fn result(self) -> T? {
            return self.result
        }
        
        /// Waits for the task to complete and returns the result
        fn await(self) -> T {
            while !self.complete.load() {
                yield_now()
            }
            return self.result!
        }
    }
    
    // ============================================
    // Waker - For waking suspended tasks
    // ============================================
    
    class Waker {
        private var task_id: int
        private var runtime: Runtime
        
        fn new(task_id: int, runtime: Runtime) -> Waker {
            return Waker {
                task_id: task_id,
                runtime: runtime
            }
        }
        
        fn wake(self) -> void {
            self.runtime.executor.wake_task(self.task_id)
        }
        
        fn wake_by_ref(self) -> void {
            self.wake()
        }
    }
    
    // ============================================
    // Poll Types
    // ============================================
    
    /// Result of polling a future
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
                Poll::Ready(_) => false,
                Poll::Pending => true
            }
        }
        
        fn value(self) -> T? {
            match self {
                Poll::Ready(v) => v,
                Poll::Pending => null
            }
        }
    }
    
    /// Context passed to poll operations
    class Context {
        private var waker: Waker
        
        fn new(waker: Waker) -> Context {
            return Context { waker: waker }
        }
        
        fn waker(self) -> Waker {
            return self.waker
        }
        
        fn wake(self) -> void {
            self.waker.wake()
        }
    }
    
    // ============================================
    // Async Functions
    // ============================================
    
    /// Spawns a future on the runtime
    fn spawn<T>(future: Future<T>) -> JoinHandle<T> {
        return Runtime::get().spawn(future)
    }
    
    /// Runs a future to completion
    fn block_on<T>(future: Future<T>) -> T {
        return Runtime::get().block_on(future)
    }
    
    /// Creates an async block that returns a future
    fn async_block<T>(block: fn() -> T) -> Future<T> {
        return Future::from_closure(block)
    }
    
    // ============================================
    // Async Utilities
    // ============================================
    
    /// A future that completes after a duration
    class Sleep {
        private var deadline: Duration
        private var started: bool
        
        fn new(duration: Duration) -> Sleep {
            return Sleep {
                deadline: duration,
                started: false
            }
        }
        
        fn poll(self, cx: &Context) -> Poll<void> {
            if !self.started {
                self.started = true
                // Register with timer driver
                Runtime::get().timer_driver.register(self.deadline, cx.waker())
                return Poll::Pending
            }
            
            // Check if time has elapsed
            if Runtime::get().timer_driver.is_elapsed(self.deadline) {
                return Poll::Ready(())
            }
            
            return Poll::Pending
        }
    }
    
    /// Sleeps asynchronously for the specified duration
    fn sleep(duration: Duration) -> Future<void> {
        return Future::from_async(|| {
            var sleeper = Sleep::new(duration)
            sleeper.await
        })
    }
    
    /// A future that yields control to the executor
    class YieldNow {
        private var yielded: bool
        
        fn new() -> YieldNow {
            return YieldNow { yielded: false }
        }
        
        fn poll(self, cx: &Context) -> Poll<void> {
            if self.yielded {
                return Poll::Ready(())
            }
            
            self.yielded = true
            cx.wake()
            return Poll::Pending
        }
    }
    
    /// Yields execution to other tasks
    fn yield_now() -> Future<void> {
        return Future::from_async(|| {
            var y = YieldNow::new()
            y.await
        })
    }
    
    // ============================================
    // Async Combinators
    // ============================================
    
    /// Runs multiple futures concurrently and waits for all
    fn join_all<T>(futures: List<Future<T>>) -> Future<List<T>> {
        return Future::from_async(|| {
            var handles = List<JoinHandle<T>>::new()
            
            for future in futures {
                handles.push(spawn(future))
            }
            
            var results = List<T>::with_capacity(handles.len())
            for handle in handles {
                results.push(handle.await())
            }
            
            return results
        })
    }
    
    /// Runs multiple futures concurrently and returns the first result
    fn select<T>(futures: List<Future<T>>) -> Future<T> {
        return Future::from_async(|| {
            var handles = List<JoinHandle<T>>::new()
            
            for future in futures {
                handles.push(spawn(future))
            }
            
            loop {
                for handle in handles {
                    if handle.is_complete() {
                        return handle.result()!
                    }
                }
                yield_now()
            }
        })
    }
    
    /// Races two futures, returning the first to complete
    fn race<T>(a: Future<T>, b: Future<T>) -> Future<T> {
        return select(List::from([a, b]))
    }
    
    /// Runs a future with a timeout
    fn timeout<T>(future: Future<T>, duration: Duration) -> Future<Result<T, TimeoutError>> {
        return Future::from_async(|| {
            var handle = spawn(future)
            var sleep_handle = spawn(sleep(duration))
            
            loop {
                if handle.is_complete() {
                    return Ok(handle.result()!)
                }
                
                if sleep_handle.is_complete() {
                    return Err(TimeoutError)
                }
                
                yield_now()
            }
        })
    }
    
    enum TimeoutError {
        TimedOut
    }
    
    /// Retries a future-producing function
    fn retry<T, E>(f: fn() -> Future<Result<T, E>>, max_attempts: int) -> Future<Result<T, E>> {
        return Future::from_async(|| {
            var attempts = 0
            
            while attempts < max_attempts {
                var result = f().await
                
                if result.is_ok() {
                    return result
                }
                
                attempts += 1
                
                if attempts < max_attempts {
                    // Exponential backoff
                    var delay = Duration::from_millis(100 * (2 ^ attempts))
                    sleep(delay).await
                }
            }
            
            return Err(E::MaxRetriesExceeded)
        })
    }
    
    // ============================================
    // Async Streams
    // ============================================
    
    /// An asynchronous iterator
    trait AsyncStream<T> {
        fn poll_next(self, cx: &Context) -> Poll<Option<T>>
    }
    
    /// A stream that produces values at intervals
    class Interval {
        private var duration: Duration
        private var next_time: Duration
        private var started: bool
        
        fn new(duration: Duration) -> Interval {
            return Interval {
                duration: duration,
                next_time: Duration::ZERO,
                started: false
            }
        }
        
        fn poll_next(self, cx: &Context) -> Poll<Option<Duration>> {
            if !self.started {
                self.started = true
                self.next_time = now() + self.duration
            }
            
            var current = now()
            
            if current >= self.next_time {
                self.next_time = current + self.duration
                return Poll::Ready(Some(self.next_time))
            }
            
            // Register wake-up
            Runtime::get().timer_driver.register(self.next_time, cx.waker())
            return Poll::Pending
        }
    }
    
    /// Creates an interval stream
    fn interval(duration: Duration) -> Interval {
        return Interval::new(duration)
    }
    
    // ============================================
    // Async I/O Operations
    // ============================================
    
    /// Asynchronous file operations
    class AsyncFile {
        private var handle: FileHandle
        private var path: string
        
        fn open(path: string) -> Future<Result<AsyncFile, IoError>> {
            return Future::from_async(|| {
                var handle = Runtime::get().io_driver.open_async(path)
                if handle.is_err() {
                    return Err(handle.unwrap_err())
                }
                
                return Ok(AsyncFile {
                    handle: handle.unwrap(),
                    path: path
                })
            })
        }
        
        fn read(self, buffer: &mut [u8]) -> Future<Result<int, IoError>> {
            return Future::from_async(|| {
                return Runtime::get().io_driver.read_async(self.handle, buffer)
            })
        }
        
        fn write(self, data: &[u8]) -> Future<Result<int, IoError>> {
            return Future::from_async(|| {
                return Runtime::get().io_driver.write_async(self.handle, data)
            })
        }
        
        fn close(self) -> Future<Result<void, IoError>> {
            return Future::from_async(|| {
                return Runtime::get().io_driver.close_async(self.handle)
            })
        }
    }
    
    /// Asynchronous network operations
    class AsyncTcpStream {
        private var handle: SocketHandle
        
        fn connect(addr: string) -> Future<Result<AsyncTcpStream, IoError>> {
            return Future::from_async(|| {
                var handle = Runtime::get().io_driver.tcp_connect_async(addr)
                if handle.is_err() {
                    return Err(handle.unwrap_err())
                }
                
                return Ok(AsyncTcpStream { handle: handle.unwrap() })
            })
        }
        
        fn read(self, buffer: &mut [u8]) -> Future<Result<int, IoError>> {
            return Future::from_async(|| {
                return Runtime::get().io_driver.tcp_read_async(self.handle, buffer)
            })
        }
        
        fn write(self, data: &[u8]) -> Future<Result<int, IoError>> {
            return Future::from_async(|| {
                return Runtime::get().io_driver.tcp_write_async(self.handle, data)
            })
        }
        
        fn close(self) -> Future<Result<void, IoError>> {
            return Future::from_async(|| {
                return Runtime::get().io_driver.tcp_close_async(self.handle)
            })
        }
    }
    
    /// Asynchronous TCP listener
    class AsyncTcpListener {
        private var handle: SocketHandle
        
        fn bind(addr: string) -> Future<Result<AsyncTcpListener, IoError>> {
            return Future::from_async(|| {
                var handle = Runtime::get().io_driver.tcp_bind_async(addr)
                if handle.is_err() {
                    return Err(handle.unwrap_err())
                }
                
                return Ok(AsyncTcpListener { handle: handle.unwrap() })
            })
        }
        
        fn accept(self) -> Future<Result<AsyncTcpStream, IoError>> {
            return Future::from_async(|| {
                var stream = Runtime::get().io_driver.tcp_accept_async(self.handle)
                if stream.is_err() {
                    return Err(stream.unwrap_err())
                }
                
                return Ok(AsyncTcpStream { handle: stream.unwrap() })
            })
        }
    }
    
    // ============================================
    // Async Macros / Syntax Sugar
    // ============================================
    
    /// Creates a future from a closure
    macro async($body) {
        Future::from_async(|| $body)
    }
    
    /// Awaits a future
    macro await($future) {
        $future.await()
    }
    
    /// Wraps a value in a ready future
    fn ready<T>(value: T) -> Future<T> {
        return Future::ready(value)
    }
    
    /// Creates a pending future that never completes
    fn pending<T>() -> Future<T> {
        return Future::pending()
    }
    
    // ============================================
    // Error Types
    // ============================================
    
    enum IoError {
        NotFound
        PermissionDenied
        ConnectionRefused
        ConnectionReset
        BrokenPipe
        TimedOut
        Interrupted
        InvalidData
        Other(string)
    }
    
    // ============================================
    // I/O and Timer Drivers (Internal)
    // ============================================
    
    class IoDriver {
        private var pending_ops: Map<int, IoOp>
        
        fn new() -> IoDriver {
            return IoDriver {
                pending_ops: Map::new()
            }
        }
        
        fn poll(self) -> void {
            // Poll all pending I/O operations
            for (id, op) in self.pending_ops {
                if op.is_ready() {
                    op.complete()
                    self.pending_ops.remove(id)
                }
            }
        }
        
        fn is_idle(self) -> bool {
            return self.pending_ops.is_empty()
