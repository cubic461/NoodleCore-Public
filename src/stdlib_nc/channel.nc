// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// channel.nc - Channel Communication for Noodle Language
// Standard Library Module: Message-passing concurrency

namespace stdlib.channel {
    
    // ============================================
    // Base Channel Types
    // ============================================
    
    /// Sender end of a channel
    class Sender<T> {
        private var inner: ChannelInner<T>
        private var closed: AtomicBool
        
        fn new(inner: ChannelInner<T>) -> Sender<T> {
            return Sender<T> {
                inner: inner,
                closed: AtomicBool::new(false)
            }
        }
        
        /// Sends a value through the channel
        fn send(self, value: T) -> Result<(), SendError> {
            if self.closed.load() {
                return Err(SendError::Closed)
            }
            return self.inner.send(value)
        }
        
        /// Tries to send without blocking
        fn try_send(self, value: T) -> Result<(), TrySendError> {
            if self.closed.load() {
                return Err(TrySendError::Closed)
            }
            return self.inner.try_send(value)
        }
        
        /// Sends a value with a timeout
        fn send_timeout(self, value: T, timeout: Duration) -> Result<(), SendTimeoutError> {
            if self.closed.load() {
                return Err(SendTimeoutError::Closed)
            }
            return self.inner.send_timeout(value, timeout)
        }
        
        /// Closes the sender
        fn close(self) -> void {
            self.closed.store(true)
            self.inner.close_sender()
        }
        
        /// Checks if the channel is closed
        fn is_closed(self) -> bool {
            return self.closed.load() || self.inner.is_closed()
        }
        
        /// Gets the number of items in the channel
        fn len(self) -> int {
            return self.inner.len()
        }
        
        /// Checks if the channel is empty
        fn is_empty(self) -> bool {
            return self.inner.is_empty()
        }
        
        /// Clones the sender (for multi-producer channels)
        fn clone(self) -> Sender<T> {
            return Sender<T> {
                inner: self.inner.clone(),
                closed: AtomicBool::new(self.closed.load())
            }
        }
    }
    
    /// Receiver end of a channel
    class Receiver<T> {
        private var inner: ChannelInner<T>
        private var closed: AtomicBool
        
        fn new(inner: ChannelInner<T>) -> Receiver<T> {
            return Receiver<T> {
                inner: inner,
                closed: AtomicBool::new(false)
            }
        }
        
        /// Receives a value, blocking until available
        fn recv(self) -> Result<T, RecvError> {
            if self.closed.load() {
                return Err(RecvError::Closed)
            }
            return self.inner.recv()
        }
        
        /// Tries to receive without blocking
        fn try_recv(self) -> Result<T, TryRecvError> {
            if self.closed.load() {
                return Err(TryRecvError::Closed)
            }
            return self.inner.try_recv()
        }
        
        /// Receives with a timeout
        fn recv_timeout(self, timeout: Duration) -> Result<T, RecvTimeoutError> {
            if self.closed.load() {
                return Err(RecvTimeoutError::Closed)
            }
            return self.inner.recv_timeout(timeout)
        }
        
        /// Receives asynchronously
        fn recv_async(self) -> Future<Result<T, RecvError>> {
            return Future::from_async(|| self.recv())
        }
        
        /// Closes the receiver
        fn close(self) -> void {
            self.closed.store(true)
            self.inner.close_receiver()
        }
        
        /// Checks if the channel is closed
        fn is_closed(self) -> bool {
            return self.closed.load() || self.inner.is_closed()
        }
        
        /// Gets the number of items available
        fn len(self) -> int {
            return self.inner.len()
        }
        
        /// Checks if the channel is empty
        fn is_empty(self) -> bool {
            return self.inner.is_empty()
        }
        
        /// Converts receiver into an iterator
        fn into_iter(self) -> ChannelIterator<T> {
            return ChannelIterator::new(self)
        }
    }
    
    // ============================================
    // Unbounded Channel (MPSC)
    // ============================================
    
    /// Creates an unbounded multi-producer, single-consumer channel
    fn unbounded<T>() -> (Sender<T>, Receiver<T>) {
        var inner = UnboundedInner::new()
        return (
            Sender::new(ChannelInner::Unbounded(inner.clone())),
            Receiver::new(ChannelInner::Unbounded(inner))
        )
    }
    
    /// Internal state for unbounded channel
    class UnboundedInner<T> {
        private var queue: List<T>
        private var mutex: Mutex
        private var condvar: CondVar
        private var senders: AtomicInteger
        private var receivers: AtomicInteger
        private var closed: AtomicBool
        
        fn new() -> UnboundedInner<T> {
            return UnboundedInner<T> {
                queue: List::new(),
                mutex: Mutex::new(),
                condvar: CondVar::new(),
                senders: AtomicInteger::new(1),
                receivers: AtomicInteger::new(1),
                closed: AtomicBool::new(false)
            }
        }
        
        fn clone(self) -> UnboundedInner<T> {
            self.senders.increment()
            return self
        }
        
        fn send(self, value: T) -> Result<(), SendError> {
            self.mutex.lock()
            
            if self.closed.load() {
                self.mutex.unlock()
                return Err(SendError::Closed)
            }
            
            self.queue.push(value)
            self.condvar.signal()
            self.mutex.unlock()
            return Ok(())
        }
        
        fn try_send(self, value: T) -> Result<(), TrySendError> {
            return self.send(value).map_err(|e| match e {
                SendError::Closed => TrySendError::Closed,
                SendError::Full => TrySendError::Full
            })
        }
        
        fn send_timeout(self, value: T, timeout: Duration) -> Result<(), SendTimeoutError> {
            return self.send(value).map_err(|e| match e {
                SendError::Closed => SendTimeoutError::Closed,
                SendError::Full => SendTimeoutError::Timeout
            })
        }
        
        fn recv(self) -> Result<T, RecvError> {
            self.mutex.lock()
            
            while self.queue.is_empty() && !self.closed.load() && self.senders.load() > 0 {
                self.condvar.wait(&self.mutex)
            }
            
            if !self.queue.is_empty() {
                var value = self.queue.remove(0)
                self.mutex.unlock()
                return Ok(value)
            }
            
            self.mutex.unlock()
            return Err(RecvError::Closed)
        }
        
        fn try_recv(self) -> Result<T, TryRecvError> {
            self.mutex.lock()
            
            if !self.queue.is_empty() {
                var value = self.queue.remove(0)
                self.mutex.unlock()
                return Ok(value)
            }
            
            self.mutex.unlock()
            
            if self.closed.load() || self.senders.load() == 0 {
                return Err(TryRecvError::Closed)
            }
            return Err(TryRecvError::Empty)
        }
        
        fn recv_timeout(self, timeout: Duration) -> Result<T, RecvTimeoutError> {
            self.mutex.lock()
            
            var start = now()
            
            while self.queue.is_empty() && !self.closed.load() && self.senders.load() > 0 {
                var elapsed = now() - start
                if elapsed >= timeout {
                    self.mutex.unlock()
                    return Err(RecvTimeoutError::Timeout)
                }
                
                var remaining = timeout - elapsed
                if !self.condvar.wait_timeout(&self.mutex, remaining) {
                    self.mutex.unlock()
                    return Err(RecvTimeoutError::Timeout)
                }
            }
            
            if !self.queue.is_empty() {
                var value = self.queue.remove(0)
                self.mutex.unlock()
                return Ok(value)
            }
            
            self.mutex.unlock()
            
            if self.closed.load() || self.senders.load() == 0 {
                return Err(RecvTimeoutError::Closed)
            }
            return Err(RecvTimeoutError::Timeout)
        }
        
        fn len(self) -> int {
            return self.mutex.with_lock(|| self.queue.len())
        }
        
        fn is_empty(self) -> bool {
            return self.mutex.with_lock(|| self.queue.is_empty())
        }
        
        fn close_sender(self) -> void {
            self.senders.decrement()
            if self.senders.load() == 0 {
                self.condvar.broadcast()
            }
        }
        
        fn close_receiver(self) -> void {
            self.receivers.decrement()
            self.closed.store(true)
        }
        
        fn is_closed(self) -> bool {
            return self.closed.load() || self.senders.load() == 0
        }
    }
    
    // ============================================
    // Bounded Channel
    // ============================================
    
    /// Creates a bounded channel with a fixed capacity
    fn bounded<T>(capacity: int) -> (Sender<T>, Receiver<T>) {
        var inner = BoundedInner::new(capacity)
        return (
            Sender::new(ChannelInner::Bounded(inner.clone())),
            Receiver::new(ChannelInner::Bounded(inner))
        )
    }
    
    /// Internal state for bounded channel
    class BoundedInner<T> {
        private var queue: RingBuffer<T>
        private var mutex: Mutex
        private var not_empty: CondVar
        private var not_full: CondVar
        private var senders: AtomicInteger
        private var receivers: AtomicInteger
        private var closed: AtomicBool
        private var capacity: int
        
        fn new(capacity: int) -> BoundedInner<T> {
            return BoundedInner<T> {
                queue: RingBuffer::new(capacity),
                mutex: Mutex::new(),
                not_empty: CondVar::new(),
                not_full: CondVar::new(),
                senders: AtomicInteger::new(1),
                receivers: AtomicInteger::new(1),
                closed: AtomicBool::new(false),
                capacity: capacity
            }
        }
        
        fn clone(self) -> BoundedInner<T> {
            self.senders.increment()
            return self
        }
        
        fn send(self, value: T) -> Result<(), SendError> {
            self.mutex.lock()
            
            while self.queue.is_full() && !self.closed.load() && self.receivers.load() > 0 {
                self.not_full.wait(&self.mutex)
            }
            
            if self.closed.load() || self.receivers.load() == 0 {
                self.mutex.unlock()
                return Err(SendError::Closed)
            }
            
            self.queue.push(value)
            self.not_empty.signal()
            self.mutex.unlock()
            return Ok(())
        }
        
        fn try_send(self, value: T) -> Result<(), TrySendError> {
            self.mutex.lock()
            
            if self.closed.load() || self.receivers.load() == 0 {
                self.mutex.unlock()
                return Err(TrySendError::Closed)
            }
            
            if self.queue.is_full() {
                self.mutex.unlock()
                return Err(TrySendError::Full)
            }
            
            self.queue.push(value)
            self.not_empty.signal()
            self.mutex.unlock()
            return Ok(())
        }
        
        fn send_timeout(self, value: T, timeout: Duration) -> Result<(), SendTimeoutError> {
            self.mutex.lock()
            
            var start = now()
            
            while self.queue.is_full() && !self.closed.load() && self.receivers.load() > 0 {
                var elapsed = now() - start
                if elapsed >= timeout {
                    self.mutex.unlock()
                    return Err(SendTimeoutError::Timeout)
                }
                
                var remaining = timeout - elapsed
                if !self.not_full.wait_timeout(&self.mutex, remaining) {
                    self.mutex.unlock()
                    return Err(SendTimeoutError::Timeout)
                }
            }
            
            if self.closed.load() || self.receivers.load() == 0 {
                self.mutex.unlock()
                return Err(SendTimeoutError::Closed)
            }
            
            self.queue.push(value)
            self.not_empty.signal()
            self.mutex.unlock()
            return Ok(())
        }
        
        fn recv(self) -> Result<T, RecvError> {
            self.mutex.lock()
            
            while self.queue.is_empty() && !self.closed.load() && self.senders.load() > 0 {
                self.not_empty.wait(&self.mutex)
            }
            
            if !self.queue.is_empty() {
                var value = self.queue.pop()
                self.not_full.signal()
                self.mutex.unlock()
                return Ok(value)
            }
            
            self.mutex.unlock()
            return Err(RecvError::Closed)
        }
        
        fn try_recv(self) -> Result<T, TryRecvError> {
            self.mutex.lock()
            
            if !self.queue.is_empty() {
                var value = self.queue.pop()
                self.not_full.signal()
                self.mutex.unlock()
                return Ok(value)
            }
            
            self.mutex.unlock()
            
            if self.closed.load() || self.senders.load() == 0 {
                return Err(TryRecvError::Closed)
            }
            return Err(TryRecvError::Empty)
        }
        
        fn recv_timeout(self, timeout: Duration) -> Result<T, RecvTimeoutError> {
            self.mutex.lock()
            
            var start = now()
            
            while self.queue.is_empty() && !self.closed.load() && self.senders.load() > 0 {
                var elapsed = now() - start
                if elapsed >= timeout {
                    self.mutex.unlock()
                    return Err(RecvTimeoutError::Timeout)
                }
                
                var remaining = timeout - elapsed
                if !self.not_empty.wait_timeout(&self.mutex, remaining) {
                    self.mutex.unlock()
                    return Err(RecvTimeoutError::Timeout)
                }
            }
            
            if !self.queue.is_empty() {
                var value = self.queue.pop()
                self.not_full.signal()
                self.mutex.unlock()
                return Ok(value)
            }
            
            self.mutex.unlock()
            
            if self.closed.load() || self.senders.load() == 0 {
                return Err(RecvTimeoutError::Closed)
            }
            return Err(RecvTimeoutError::Timeout)
        }
        
        fn len(self) -> int {
            return self.mutex.with_lock(|| self.queue.len())
        }
        
        fn is_empty(self) -> bool {
            return self.mutex.with_lock(|| self.queue.is_empty())
        }
        
        fn close_sender(self) -> void {
            self.senders.decrement()
            if self.senders.load() == 0 {
                self.not_empty.broadcast()
            }
        }
        
        fn close_receiver(self) -> void {
            self.receivers.decrement()
            self.closed.store(true)
            self.not_full.broadcast()
        }
        
        fn is_closed(self) -> bool {
            return self.closed.load() || self.senders.load() == 0
        }
    }
    
    // ============================================
    // Channel Inner Enum
    // ============================================
    
    enum ChannelInner<T> {
        Unbounded(UnboundedInner<T>)
        Bounded(BoundedInner<T>)
        
        fn send(self, value: T) -> Result<(), SendError> {
            match self {
                ChannelInner::Unbounded(inner) => inner.send(value),
                ChannelInner::Bounded(inner) => inner.send(value)
            }
        }
        
        fn try_send(self, value: T) -> Result<(), TrySendError> {
            match self {
                ChannelInner::Unbounded(inner) => inner.try_send(value),
                ChannelInner::Bounded(inner) => inner.try_send(value)
            }
        }
        
        fn send_timeout(self, value: T, timeout: Duration) -> Result<(), SendTimeoutError> {
            match self {
                ChannelInner::Unbounded(inner) => inner.send_timeout(value, timeout),
                ChannelInner::Bounded(inner) => inner.send_timeout(value, timeout)
            }
        }
        
        fn recv(self) -> Result<T, RecvError> {
            match self {
                ChannelInner::Unbounded(inner) => inner.recv(),
                ChannelInner::Bounded(inner) => inner.recv()
            }
        }
        
        fn try_recv(self) -> Result<T, TryRecvError> {
            match self {
                ChannelInner::Unbounded(inner) => inner.try_recv(),
                ChannelInner::Bounded(inner) => inner.try_recv()
            }
        }
        
        fn recv_timeout(self, timeout: Duration) -> Result<T, RecvTimeoutError> {
            match self {
                ChannelInner::Unbounded(inner) => inner.recv_timeout(timeout),
                ChannelInner::Bounded(inner) => inner.recv_timeout(timeout)
            }
        }
        
        fn len(self) -> int {
            match self {
                ChannelInner::Unbounded(inner) => inner.len(),
                ChannelInner::Bounded(inner) => inner.len()
            }
        }
        
        fn is_empty(self) -> bool {
            match self {
                ChannelInner::Unbounded(inner) => inner.is_empty(),
                ChannelInner::Bounded(inner) => inner.is_empty()
            }
        }
        
        fn close_sender(self) -> void {
            match self {
                ChannelInner::Unbounded(inner) => inner.close_sender(),
                ChannelInner::Bounded(inner) => inner.close_sender()
            }
        }
        
        fn close_receiver(self) -> void {
            match self {
                ChannelInner::Unbounded(inner) => inner.close_receiver(),
                ChannelInner::Bounded(inner) => inner.close_receiver()
            }
        }
        
        fn is_closed(self) -> bool {
            match self {
                ChannelInner::Unbounded(inner) => inner.is_closed(),
                ChannelInner::Bounded(inner) => inner.is_closed()
            }
        }
        
        fn clone(self) -> ChannelInner<T> {
            match self {
                ChannelInner::Unbounded(inner) => ChannelInner::Unbounded(inner.clone()),
                ChannelInner::Bounded(inner) => ChannelInner::Bounded(inner.clone())
            }
        }
    }
    
    // ============================================
    // Ring Buffer for Bounded Channel
    // ============================================
    
    /// Circular buffer for efficient bounded queue
    class RingBuffer<T> {
        private var buffer: List<T?>
        private var head: int
        private var tail: int
        private var count: int
        private var capacity: int
        
        fn new(capacity: int) -> RingBuffer<T> {
            return RingBuffer<T> {
                buffer: List::with_capacity(capacity),
                head: 0,
                tail: 0,
                count: 0,
                capacity: capacity
            }
        }
        
        fn push(self, value: T) -> void {
            if self.is_full() {
                panic("RingBuffer is full")
            }
            
            self.buffer[self.tail] = value
            self.tail = (self.tail + 1) % self.capacity
            self.count += 1
        }
        
        fn pop(self) -> T {
            if self.is_empty() {
                panic("RingBuffer is empty")
            }
            
            var value = self.buffer[self.head]!
            self.buffer[self.head] = null
            self.head = (self.head + 1) % self.capacity
            self.count -= 1
            return value
        }
        
        fn peek(self) -> T? {
            if self.is_empty() {
                return null
            }
            return self.buffer[self.head]
        }
        
        fn is_empty(self) -> bool {
            return self.count == 0
        }
        
        fn is_full(self) -> bool {
            return self.count == self.capacity
        }
        
        fn len(self) -> int {
            return self.count
        }
        
        fn clear(self) -> void {
            self.buffer.clear()
            self.head = 0
            self.tail = 0
            self.count = 0
        }
    }
    
    // ============================================
    // Channel Iterator
    // ============================================
    
    /// Iterator over received channel messages
    class ChannelIterator<T> {
        private var receiver: Receiver<T>
        
        fn new(receiver: Receiver<T>) -> ChannelIterator<T> {
            return ChannelIterator<T> { receiver: receiver }
        }
        
        fn next(self) -> Option<T> {
            match self.receiver.recv() {
                Ok(value) => Some(value),
                Err(_) => None
            }
        }
        
        fn has_next(self) -> bool {
            return !self.receiver.is_closed() || !self.receiver.is_empty()
        }
    }
    
    // ============================================
    // Select Operation
    // ============================================
    
    /// Selects from multiple channel operations
    class Select {
        private var cases: List<SelectCase>
        private var default_case: Option<fn() -> void>
        
        fn new() -> Select {
            return Select {
                cases: List::new(),
                default_case: None
            }
        }
        
        /// Adds a receive case
        fn recv<T>(mut self, rx: &Receiver<T>, handler: fn(T) -> void) -> Select {
            self.cases.push(SelectCase::Recv(rx as void, |v| handler(v as T)))
            return self
        }
        
        /// Adds a send case
        fn send<T>(mut self, tx: &Sender<T>, value: T, handler: fn() -> void) -> Select {
            self.cases.push(SelectCase::Send(tx as void, value as void, handler))
            return self
        }
        
        /// Adds a default case (non-blocking)
        fn default(mut self, handler: fn() -> void) -> Select {
            self.default_case = Some(handler)
            return self
        }
        
        /// Executes the select (blocks until one case is ready)
        fn select(self) -> bool {
            // Check all cases for immediate readiness
            for case in self.cases {
                if case.is_ready() {
                    case.execute()
                    return true
                }
            }
            
            // If default case exists, execute it
            if self.default_case.is_some() {
                self.default_case.unwrap()()
                return false
            }
            
            // Wait for any case to become ready
            loop {
                for case in self.cases {
                    if case.is_ready() {
                        case.execute()
                        return true
                    }
                }
                yield_now()
            }
        }
    }
    
    /// A single case in a select statement
    enum SelectCase {
        Recv(*void, fn(void) -> void)
        Send(*void, void, fn() -> void)
        
        fn is_ready(self) -> bool {
            match self {
                SelectCase::Recv(rx, _) => {
                    var receiver = rx as Receiver<void>
                    return !receiver.is_empty() || receiver.is_closed()
                },
                SelectCase::Send(tx, _, _) => {
                    var sender = tx as Sender<void>
                    return !sender.is_closed()
                }
            }
        }
        
        fn execute(self) -> void {
            match self {
                SelectCase::Recv(rx, handler) => {
                    var receiver = rx as Receiver<void>
                    match receiver.try_recv() {
                        Ok(v) => handler(v),
                        Err(_) => {}
                    }
                },
                SelectCase::Send(tx, value, handler) => {
                    var sender = tx as Sender<void>
                    sender.try_send(value)
                    handler()
                }
            }
        }
    }
    
    // ============================================
    // Broadcast Channel
    // ============================================
    
    /// A channel that broadcasts to multiple receivers
    class BroadcastSender<T> where T: Clone {
        private var inner: BroadcastInner<T>
        
        fn new(inner: BroadcastInner<T>) -> BroadcastSender<T> {
            return BroadcastSender<T> { inner: inner }
        }
        
        /// Broadcasts a value to all receivers
        fn send(self, value: T) -> Result<(), SendError> {
            return self.inner.send(value)
        }
        
        /// Gets the number of active receivers
        fn receiver_count(self) -> int {
            return self.inner.receiver_count()
        }
    }
    
    class BroadcastReceiver<T> {
        private var inner: BroadcastInner<T>
        private var position: int
        
        fn new(inner: BroadcastInner<T>) -> BroadcastReceiver<T> {
            return BroadcastReceiver<T> {
                inner: inner,
                position: 0
            }
        }
        
        /// Receives the next broadcast value
        fn recv(self) -> Result<T, RecvError> {
            return self.inner.recv(&self.position)
        }
        
        /// Tries to receive without blocking
        fn try_recv(self) -> Result<T, TryRecvError> {
            return self.inner.try_recv(&self.position)
        }
    }
    
    /// Internal state for broadcast channel
    class BroadcastInner<T> {
        private var messages: RingBuffer<T>
        private var mutex: Mutex
        private var condvar: CondVar
        private var head: int
        private var receivers: AtomicInteger
        private var capacity: int
        private var closed: AtomicBool
        
        fn new(capacity: int) -> BroadcastInner<T> {
            return BroadcastInner<T> {
                messages: RingBuffer::new(capacity),
                mutex: Mutex::new(),
                condvar: CondVar::new(),
                head: 0,
                receivers: AtomicInteger::new(0),
                capacity: capacity,
                closed: AtomicBool::new(false)
            }
        }
        
        fn subscribe(self) -> BroadcastReceiver<T> {
            self.receivers.increment()
            return BroadcastReceiver::new(self)
        }
        
        fn send(self, value: T) -> Result<(), SendError> {
            self.mutex.lock()
            
            if self.closed.load() {
                self.mutex.unlock()
                return Err(SendError::Closed)
            }
            
            if self.messages.is_full() {
                self.messages.pop()
                self.head += 1
            }
            
            self.messages.push(value.clone())
            self.condvar.broadcast()
            self.mutex.unlock()
            return Ok(())
        }
        
        fn recv(self, position: &int) -> Result<T, RecvError> {
            self.mutex.lock()
            
            while *position >= self.head + self.messages.len() && !self.closed.load() {
                self.condvar.wait(&self.mutex)
            }
            
            if *position >= self.head + self.messages.len() {
                self.mutex.unlock()
                return Err(RecvError::Closed)
            }
            
            var index = *position - self.head
            var value = self.messages.buffer[index].clone()
            *position += 1
            self.mutex.unlock()
            return Ok(value)
        }
        
        fn try_recv(self, position: &int) -> Result<T, TryRecvError> {
            self.mutex.lock()
            
            if *position >= self.head + self.messages.len() {
                self.mutex.unlock()
                if self.closed.load() {
                    return Err(TryRecvError::Closed)
                }
                return Err(TryRecvError::Empty)
            }
            
            var index = *position - self.head
            var value = self.messages.buffer[index].clone()
            *position += 1
            self.mutex.unlock()
            return Ok(value)
        }
        
        fn receiver_count(self) -> int {
            return self.receivers.load()
        }
    }
    
    /// Creates a broadcast channel
    fn broadcast<T>(capacity: int) -> (BroadcastSender<T>, BroadcastReceiver<T>) where T: Clone {
        var inner = BroadcastInner::new(capacity)
        var receiver = inner.subscribe()
        return (BroadcastSender::new(inner), receiver)
    }
    
    // ============================================
    // Oneshot Channel
    // ============================================
    
    /// A channel for sending a single value
    class OneshotSender<T> {
        private var inner: OneshotInner<T>
        
        fn new(inner: OneshotInner<T>) -> OneshotSender<T> {
            return OneshotSender<T> { inner: inner }
        }
        
        /// Sends the value (can only be called once)
        fn send(self, value: T) -> Result<(), SendError> {
            return self.inner.send(value)
        }
        
        /// Checks if the receiver has been dropped
        fn is_closed(self) -> bool {
            return self.inner.is_closed()
        }
    }
    
    class OneshotReceiver<T> {
        private var inner: OneshotInner<T>
        
        fn new(inner: OneshotInner<T>) -> OneshotReceiver<T> {
            return OneshotReceiver<T> { inner: inner }
        }
        
        /// Receives the value
        fn recv(self) -> Result<T, RecvError> {
            return self.inner.recv()
        }
        
        /// Tries to receive without blocking
        fn try_recv(self) -> Result<T, TryRecvError> {
            return self.inner.try_recv()
        }
        
        /// Converts to a future
        fn into_future(self) -> Future<T> {
            return Future::from_async(|| self.recv().unwrap())
        }
    }
    
    class OneshotInner<T> {
        private var value: T?
        private var complete: AtomicBool
        private var mutex: Mutex
        private var condvar: CondVar
        private var sender_closed: AtomicBool
        private var receiver_closed: AtomicBool
        
        fn new() -> OneshotInner<T> {
            return OneshotInner<T> {
                value: null,
                complete: AtomicBool::new(false),
                mutex: Mutex::new(),
                condvar: CondVar::new(),
                sender_closed: AtomicBool::new(false),
                receiver_closed: AtomicBool::new(false)
            }
        }
        
        fn send(self, value: T) -> Result<(), SendError> {
            self.mutex.lock()
            
            if self.complete.load() || self.receiver_closed.load() {
                self.mutex.unlock()
                return Err(SendError::Closed)
            }
            
            self.value = value
            self.complete.store(true)
            self.sender_closed.store(true)
            self.condvar.signal()
            self.mutex.unlock()
            return Ok(())
        }
        
        fn recv(self) -> Result<T, RecvError> {
            self.mutex.lock()
            
            while !self.complete.load() && !self.sender_closed.load() {
                self.condvar.wait(&self.mutex)
            }
            
            if self.complete.load() {
                var value = self.value!
                self.receiver_closed.store(true)
                self.mutex.unlock()
                return Ok(value)
            }
            
            self.mutex.unlock()
            return Err(RecvError::Closed)
        }
        
        fn try_recv(self) -> Result<T, TryRecvError> {
            if self.complete.load() {
                return Ok(self.value!)
            }
            
            if self.sender_closed.load() {
                return Err(TryRecvError::Closed)
            }
            
            return Err(TryRecvError::Empty)
        }
        
        fn is_closed(self) -> bool {
            return self.receiver_closed.load()
        }
    }
    
    /// Creates a oneshot channel
    fn oneshot<T>() -> (OneshotSender<T>, OneshotReceiver<T>) {
        var inner = OneshotInner::new()
        return (OneshotSender::new(inner), OneshotReceiver::new(inner))
    }
    
    // ============================================
    // Error Types
    // ============================================
    
    enum SendError {
        Closed
        Full
    }
    
    enum TrySendError {
        Closed
        Full
    }
    
    enum SendTimeoutError {
        Closed
        Timeout
    }
    
    enum RecvError {
        Closed
    }
    
    enum TryRecvError {
        Closed
        Empty
    }
    
    enum RecvTimeoutError {
        Closed
        Timeout
    }
    
    // ============================================
    // Utility Functions
    // ============================================
    
    /// Creates an MPSC channel (alias for unbounded)
    fn mpsc<T>() -> (Sender<T>, Receiver<T>) {
        return unbounded()
    }
    
    /// Creates a SPSC channel (single producer, single consumer)
    fn spsc<T>(capacity: int) -> (Sender<T>, Receiver<T>) {
        return bounded(capacity)
    }
}
