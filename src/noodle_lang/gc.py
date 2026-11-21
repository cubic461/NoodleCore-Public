"""
Noodle Lang Garbage Collector - gc.py
Copyright 2025 Michael van Erp. All rights reserved.

Hybrid Garbage Collector for NoodleCore

Implements:
1. Reference counting (fast, deterministic)
2. Mark-sweep for cycles (handles circular references)
3. Finalizers (cleanup callbacks)
4. Generational hints (optimize for young/old objects)

Architecture:
- Incremental GC (low latency)
- Cycle detection (mark-sweep)
- Write barrier (track cross-generational references)
- Finalizer queue (deferred cleanup)

Author: Noodle Runtime Team
Date: 2026-02-22
Version: 1.0.0
"""

import time
import weakref
import threading
from typing import Any, Optional, Callable, Set, Dict, List, Tuple
from dataclasses import dataclass, field
from enum import Enum, auto
from collections import deque
import gc as python_gc


class GCColor(Enum):
    """Tri-color marking for mark-sweep phase."""
    WHITE = auto()  # Not visited yet (potential garbage)
    GRAY = auto()   # Visited, children not yet scanned
    BLACK = auto()  # Visited, all children scanned


class Generation(Enum):
    """Generational GC hints."""
    YOUNG = 0  # New objects (collected frequently)
    OLD = 1    # Survived multiple collections
    PERMANENT = 2  # Never collected (globals, builtins)


@dataclass
class Finalizer:
    """Finalizer callback for cleanup."""
    callback: Callable[[Any], None]
    priority: int = 0  # Higher priority = run first
    
    def __call__(self, obj: Any):
        """Execute finalizer."""
        try:
            self.callback(obj)
        except Exception as e:
            # Don't let finalizer errors crash GC
            pass


@dataclass
class GCObject:
    """
    GC-tracked object wrapper.
    
    Tracks:
    - Reference count
    - Generation
    - Mark color
    - References to other objects
    - Finalizer
    """
    value: Any
    refcount: int = 1
    generation: Generation = Generation.YOUNG
    color: GCColor = GCColor.WHITE
    finalizer: Optional[Finalizer] = None
    references: Set[int] = field(default_factory=set)  # IDs of referenced objects
    referenced_by: Set[int] = field(default_factory=set)  # IDs of objects referencing this
    created_at: float = field(default_factory=time.time)
    last_access: float = field(default_factory=time.time)
    size_bytes: int = 0
    id: int = field(default_factory=lambda: id(time.time()))
    
    # Generational tracking
    survived_collections: int = 0
    write_barrier_triggered: bool = False


@dataclass
class GCStats:
    """Garbage collector statistics."""
    total_objects: int = 0
    total_bytes: int = 0
    young_objects: int = 0
    old_objects: int = 0
    permanent_objects: int = 0
    
    collections_young: int = 0
    collections_old: int = 0
    collections_full: int = 0
    
    objects_freed: int = 0
    bytes_freed: int = 0
    cycles_found: int = 0
    
    finalizers_run: int = 0
    finalizers_pending: int = 0
    
    time_in_gc: float = 0.0
    time_in_mark: float = 0.0
    time_in_sweep: float = 0.0
    
    # Incremental GC state
    incremental_steps: int = 0
    incremental_work: int = 0


class NoodleGC:
    """
    Hybrid Garbage Collector for NoodleCore.
    
    Combines:
    1. Reference counting (primary)
    2. Mark-sweep for cycles (secondary)
    3. Generational hints (optimization)
    4. Finalizers (cleanup)
    
    Thread-safe and incremental for low latency.
    """
    
    # Generation promotion thresholds
    YOUNG_SURVIVOR_THRESHOLD = 2  # Promote after surviving 2 young collections
    OLD_SURVIVOR_THRESHOLD = 5    # Promote after surviving 5 old collections
    
    # Collection triggers
    YOUNG_COLLECTION_THRESHOLD = 1000  # Objects
    OLD_COLLECTION_THRESHOLD = 10000   # Objects
    MEMORY_PRESSURE_THRESHOLD = 0.8    # 80% of max memory
    
    # Incremental GC settings
    INCREMENTAL_STEP_SIZE = 100  # Objects to process per step
    INCREMENTAL_TIME_BUDGET_MS = 5  # Max time per incremental step
    
    def __init__(self, max_memory_mb: int = 1024):
        """
        Initialize Garbage Collector.
        
        Args:
            max_memory_mb: Maximum memory in MB before forcing collection
        """
        # Object storage
        self._objects: Dict[int, GCObject] = {}  # id -> GCObject
        self._id_map: Dict[Any, int] = {}  # value -> id (weak ref friendly)
        
        # Generation sets (for fast iteration)
        self._young: Set[int] = set()
        self._old: Set[int] = set()
        self._permanent: Set[int] = set()
        
        # Mark-sweep state
        self._gray_set: Set[int] = set()
        self._black_set: Set[int] = set()
        self._white_set: Set[int] = set()
        
        # Finalizers
        self._finalizers: Dict[int, Finalizer] = {}
        self._finalizer_queue: deque = deque()
        
        # Write barrier tracking
        self._remembered_set: Set[int] = set()  # Old objects pointing to young
        
        # Incremental GC state
        self._incremental_active: bool = False
        self._incremental_phase: str = 'none'  # none, mark, sweep
        self._incremental_work_remaining: int = 0
        
        # Roots (objects that should never be collected)
        self._roots: Set[int] = set()
        
        # Configuration
        self._max_memory_bytes: int = max_memory_mb * 1024 * 1024
        self._enabled: bool = True
        self._debug: bool = False
        
        # Statistics
        self._stats = GCStats()
        
        # Thread safety
        self._lock = threading.RLock()
        
        # Cyclic reference detector state
        self._cycle_scan_active: bool = False
        self._potential_cycles: List[Set[int]] = []
        
    # ========================================
    # ALLOCATION AND REFERENCE COUNTING
    # ========================================
    
    def allocate(self, value: Any, 
                 finalizer: Optional[Callable[[Any], None]] = None,
                 permanent: bool = False) -> int:
        """
        Allocate a new GC-tracked object.
        
        Args:
            value: The value to track
            finalizer: Optional cleanup callback
            permanent: If True, never collect this object
            
        Returns:
            obj_id: Unique object identifier
        """
        with self._lock:
            # Check for existing allocation
            value_id = id(value)
            if value_id in self._objects:
                # Already tracked - increment refcount
                self._objects[value_id].refcount += 1
                self._objects[value_id].last_access = time.time()
                return value_id
            
            # Determine generation
            generation = Generation.PERMANENT if permanent else Generation.YOUNG
            
            # Compute size
            size_bytes = self._compute_size(value)
            
            # Create GC object
            gc_obj = GCObject(
                value=value,
                refcount=1,
                generation=generation,
                size_bytes=size_bytes,
                id=value_id
            )
            
            # Set finalizer if provided
            if finalizer:
                gc_obj.finalizer = Finalizer(callback=finalizer)
                self._finalizers[value_id] = gc_obj.finalizer
            
            # Track references within this object
            self._track_references(gc_obj)
            
            # Store
            self._objects[value_id] = gc_obj
            # Only store in id_map for hashable values
            try:
                self._id_map[value] = value_id
            except TypeError:
                pass  # Unhashable type, skip id_map
            
            # Add to generation set
            if generation == Generation.YOUNG:
                self._young.add(value_id)
                self._stats.young_objects += 1
            elif generation == Generation.OLD:
                self._old.add(value_id)
                self._stats.old_objects += 1
            else:
                self._permanent.add(value_id)
                self._stats.permanent_objects += 1
            
            # Update stats
            self._stats.total_objects += 1
            self._stats.total_bytes += size_bytes
            
            # Add to roots if permanent
            if permanent:
                self._roots.add(value_id)
            
            # Check if we need collection
            self._maybe_trigger_collection()
            
            return value_id
    
    def add_reference(self, obj_id: int, from_obj_id: Optional[int] = None):
        """
        Add a reference to an object (increment refcount).
        
        Args:
            obj_id: Object to reference
            from_obj_id: Object holding the reference (for cycle detection)
        """
        with self._lock:
            if obj_id not in self._objects:
                return
            
            gc_obj = self._objects[obj_id]
            gc_obj.refcount += 1
            gc_obj.last_access = time.time()
            
            # Track reference source for cycle detection
            if from_obj_id is not None and from_obj_id in self._objects:
                gc_obj.referenced_by.add(from_obj_id)
                self._objects[from_obj_id].references.add(obj_id)
                
                # Write barrier: track old->young references
                self._write_barrier(from_obj_id, obj_id)
    
    def release_reference(self, obj_id: int, from_obj_id: Optional[int] = None):
        """
        Release a reference (decrement refcount).
        
        Args:
            obj_id: Object to release
            from_obj_id: Object that held the reference
            
        Returns:
            remaining: Remaining reference count (0 if collected)
        """
        with self._lock:
            if obj_id not in self._objects:
                return 0
            
            gc_obj = self._objects[obj_id]
            gc_obj.refcount -= 1
            
            # Remove source tracking
            if from_obj_id is not None:
                gc_obj.referenced_by.discard(from_obj_id)
                if from_obj_id in self._objects:
                    self._objects[from_obj_id].references.discard(obj_id)
            
            # Check if collectable
            if gc_obj.refcount <= 0:
                # Don't collect permanent objects
                if gc_obj.generation == Generation.PERMANENT:
                    gc_obj.refcount = 1
                    return 1
                
                # Queue for collection
                self._queue_for_collection(obj_id)
                return 0
            
            return gc_obj.refcount

    # Backward compat aliases (intern)
    def add_ref(self, obj_id, from_obj_id=None):
        return self.add_reference(obj_id, from_obj_id)

    def release_ref(self, obj_id, from_obj_id=None):
        return self.release_reference(obj_id, from_obj_id)
    
    def get_refcount(self, obj_id: int) -> int:
        """Get current reference count for object."""
        with self._lock:
            if obj_id in self._objects:
                return self._objects[obj_id].refcount
            return 0
    
    # ========================================
    # CYCLE DETECTION (MARK-SWEEP)
    # ========================================
    
    def detect_cycles(self) -> List[Set[int]]:
        """
        Detect reference cycles using mark-sweep.
        
        Returns:
            cycles: List of cycles found (each cycle is a set of object IDs)
        """
        with self._lock:
            start_time = time.time()
            self._cycle_scan_active = True
            
            try:
                # Phase 1: Mark all as WHITE
                self._mark_all_white()
                
                # Phase 2: Mark from roots (reachability)
                self._mark_from_roots()
                
                # Phase 3: Find WHITE objects (potential garbage)
                white_objects = self._find_white_objects()
                
                # Phase 4: Among WHITE objects, find actual cycles
                cycles = self._find_cycles_in_white(white_objects)
                
                # Update stats
                self._stats.time_in_mark += time.time() - start_time
                self._stats.cycles_found += len(cycles)
                
                return cycles
                
            finally:
                self._cycle_scan_active = False
    
    def _mark_all_white(self):
        """Mark all objects as WHITE (unvisited)."""
        for gc_obj in self._objects.values():
            gc_obj.color = GCColor.WHITE
            self._white_set.add(gc_obj.id)
        
        self._gray_set.clear()
        self._black_set.clear()
    
    def _mark_from_roots(self):
        """Mark all reachable objects from roots."""
        # Add roots to gray set
        for root_id in self._roots:
            if root_id in self._objects:
                self._gray_set.add(root_id)
                self._objects[root_id].color = GCColor.GRAY
        
        # Process gray objects until none remain
        while self._gray_set:
            obj_id = self._gray_set.pop()
            gc_obj = self._objects.get(obj_id)
            
            if not gc_obj or gc_obj.color == GCColor.BLACK:
                continue
            
            # Mark as BLACK (fully scanned)
            gc_obj.color = GCColor.BLACK
            self._black_set.add(obj_id)
            self._white_set.discard(obj_id)
            
            # Add children to gray set
            for child_id in gc_obj.references:
                if child_id in self._objects:
                    child = self._objects[child_id]
                    if child.color == GCColor.WHITE:
                        child.color = GCColor.GRAY
                        self._gray_set.add(child_id)
    
    def _find_white_objects(self) -> Set[int]:
        """Find all WHITE objects (unreachable from roots)."""
        return {obj_id for obj_id in self._white_set 
                if obj_id in self._objects}
    
    def _find_cycles_in_white(self, white_objects: Set[int]) -> List[Set[int]]:
        """
        Find actual cycles among WHITE objects.
        
        Not all unreachable objects form cycles - some are just
        isolated objects with no external references.
        """
        cycles = []
        visited = set()
        
        for obj_id in white_objects:
            if obj_id in visited:
                continue
            
            # Find connected component
            component = self._find_connected_component(obj_id, white_objects)
            
            # Check if it's a cycle (has internal references)
            # A single object with self-reference is also a cycle
            has_self_ref = (len(component) == 1 and 
                           obj_id in self._objects and 
                           obj_id in self._objects[obj_id].references)
            if (len(component) > 1 and self._has_internal_references(component)) or has_self_ref:
                cycles.append(component)
            
            visited.update(component)
        
        return cycles
    
    def _find_connected_component(self, start_id: int, 
                                   white_objects: Set[int]) -> Set[int]:
        """Find connected component starting from object."""
        component = set()
        stack = [start_id]
        
        while stack:
            obj_id = stack.pop()
            if obj_id in component or obj_id not in self._objects:
                continue
            
            component.add(obj_id)
            gc_obj = self._objects[obj_id]
            
            # Add connected objects
            for ref_id in gc_obj.references:
                if ref_id in white_objects and ref_id not in component:
                    stack.append(ref_id)
            
            for ref_by_id in gc_obj.referenced_by:
                if ref_by_id in white_objects and ref_by_id not in component:
                    stack.append(ref_by_id)
        
        return component
    
    def _has_internal_references(self, component: Set[int]) -> bool:
        """Check if component has internal references (forms a cycle)."""
        for obj_id in component:
            if obj_id not in self._objects:
                continue
            gc_obj = self._objects[obj_id]
            
            # Check if any reference points to another object in component
            for ref_id in gc_obj.references:
                if ref_id in component:
                    return True
        
        return False
    
    def collect_cycles(self) -> int:
        """
        Collect reference cycles.
        
        Returns:
            collected: Number of objects freed
        """
        cycles = self.detect_cycles()
        collected = 0
        
        for cycle in cycles:
            for obj_id in cycle:
                if self._collect_object(obj_id):
                    collected += 1
        
        self._stats.objects_freed += collected
        return collected
    
    # ========================================
    # GENERATIONAL GC
    # ========================================
    
    def collect_young(self) -> int:
        """
        Collect young generation.
        
        Fast collection of recently allocated objects.
        Uses write barrier to track old->young references.
        
        Returns:
            collected: Number of objects freed
        """
        with self._lock:
            start_time = time.time()
            collected = 0
            self._stats.collections_young += 1
            
            # Mark phase for young generation
            # Young objects are collectable if not referenced by:
            # 1. Roots
            # 2. Old objects (tracked via remembered set)
            
            # Build set of live young objects
            live_young = set()
            
            # Add young objects referenced by roots
            for root_id in self._roots:
                if root_id in self._objects:
                    self._mark_young_reachable(root_id, live_young)
            
            # Add young objects referenced by old objects (via remembered set)
            for old_id in self._remembered_set:
                if old_id in self._objects:
                    self._mark_young_reachable(old_id, live_young)
            
            # Collect unreachable young objects
            dead_young = self._young - live_young - self._roots
            
            for obj_id in list(dead_young):
                gc_obj = self._objects.get(obj_id)
                if gc_obj and gc_obj.refcount <= 0:
                    if self._collect_object(obj_id):
                        collected += 1
                elif gc_obj:
                    # Survived - check for promotion
                    gc_obj.survived_collections += 1
                    if gc_obj.survived_collections >= self.YOUNG_SURVIVOR_THRESHOLD:
                        self._promote_to_old(obj_id)
            
            # Clear remembered set
            self._remembered_set.clear()
            
            # Update stats
            self._stats.time_in_gc += time.time() - start_time
            
            return collected
    
    def collect_old(self) -> int:
        """
        Collect old generation.
        
        Full mark-sweep of old generation.
        
        Returns:
            collected: Number of objects freed
        """
        with self._lock:
            start_time = time.time()
            collected = 0
            self._stats.collections_old += 1
            
            # Mark from roots
            marked = set()
            for root_id in self._roots:
                if root_id in self._objects:
                    self._mark_all_reachable(root_id, marked)
            
            # Collect unmarked old objects
            dead_old = self._old - marked - self._roots
            
            for obj_id in list(dead_old):
                gc_obj = self._objects.get(obj_id)
                if gc_obj and gc_obj.refcount <= 0:
                    if self._collect_object(obj_id):
                        collected += 1
                elif gc_obj:
                    # Survived - increment counter
                    gc_obj.survived_collections += 1
            
            # Update stats
            self._stats.time_in_gc += time.time() - start_time
            
            return collected
    
    def collect_full(self) -> int:
        """
        Full collection of all generations.
        
        Returns:
            collected: Total objects freed
        """
        with self._lock:
            start_time = time.time()
            self._stats.collections_full += 1
            
            collected = 0
            collected += self.collect_young()
            collected += self.collect_old()
            collected += self.collect_cycles()
            
            self._stats.time_in_gc += time.time() - start_time
            self._stats.objects_freed += collected
            
            return collected
    
    def _mark_young_reachable(self, from_id: int, marked: Set[int]):
        """Mark young objects reachable from given object."""
        stack = [from_id]
        visited = set()
        
        while stack:
            obj_id = stack.pop()
            if obj_id in visited:
                continue
            visited.add(obj_id)
            
            if obj_id not in self._objects:
                continue
            
            gc_obj = self._objects[obj_id]
            
            for ref_id in gc_obj.references:
                if ref_id in self._objects:
                    ref_obj = self._objects[ref_id]
                    
                    # Only mark young objects
                    if ref_obj.generation == Generation.YOUNG:
                        if ref_id not in marked:
                            marked.add(ref_id)
                            stack.append(ref_id)
    
    def _mark_all_reachable(self, from_id: int, marked: Set[int]):
        """Mark all objects reachable from given object."""
        stack = [from_id]
        
        while stack:
            obj_id = stack.pop()
            if obj_id in marked:
                continue
            
            if obj_id not in self._objects:
                continue
            
            marked.add(obj_id)
            gc_obj = self._objects[obj_id]
            
            for ref_id in gc_obj.references:
                if ref_id not in marked:
                    stack.append(ref_id)
    
    def _promote_to_old(self, obj_id: int):
        """Promote object from young to old generation."""
        if obj_id not in self._objects:
            return
        
        gc_obj = self._objects[obj_id]
        gc_obj.generation = Generation.OLD
        gc_obj.survived_collections = 0
        
        # Move between sets
        self._young.discard(obj_id)
        self._old.add(obj_id)
        
        self._stats.young_objects -= 1
        self._stats.old_objects += 1
    
    # ========================================
    # INCREMENTAL GC
    # ========================================
    
    def start_incremental(self):
        """Start incremental GC cycle."""
        with self._lock:
            if self._incremental_active:
                return
            
            self._incremental_active = True
            self._incremental_phase = 'mark'
            self._mark_all_white()
            self._incremental_work_remaining = len(self._objects)
            self._stats.incremental_steps = 0
    
    def step_incremental(self, max_time_ms: Optional[float] = None) -> bool:
        """
        Perform one incremental GC step.
        
        Args:
            max_time_ms: Maximum time for this step (default: INCREMENTAL_TIME_BUDGET_MS)
            
        Returns:
            done: True if GC cycle is complete
        """
        with self._lock:
            if not self._incremental_active:
                return True
            
            start_time = time.time()
            max_time_ms = max_time_ms or self.INCREMENTAL_TIME_BUDGET_MS
            max_time_s = max_time_ms / 1000.0
            
            steps = 0
            while steps < self.INCREMENTAL_STEP_SIZE:
                if time.time() - start_time > max_time_s:
                    break
                
                if self._incremental_phase == 'mark':
                    if self._gray_set:
                        obj_id = self._gray_set.pop()
                        self._incremental_mark(obj_id)
                    else:
                        # Mark phase complete
                        self._incremental_phase = 'sweep'
                
                elif self._incremental_phase == 'sweep':
                    if self._white_set:
                        obj_id = self._white_set.pop()
                        gc_obj = self._objects.get(obj_id)
                        if gc_obj and gc_obj.refcount <= 0:
                            self._collect_object(obj_id)
                    else:
                        # Sweep complete
                        self._incremental_phase = 'none'
                        self._incremental_active = False
                        return True
                
                steps += 1
            
            self._stats.incremental_steps += 1
            self._stats.incremental_work += steps
            
            return False
    
    def _incremental_mark(self, obj_id: int):
        """Mark single object during incremental GC."""
        if obj_id not in self._objects:
            return
        
        gc_obj = self._objects[obj_id]
        
        if gc_obj.color == GCColor.BLACK:
            return
        
        # Mark as BLACK
        gc_obj.color = GCColor.BLACK
        self._black_set.add(obj_id)
        self._white_set.discard(obj_id)
        
        # Add children to gray set
        for ref_id in gc_obj.references:
            if ref_id in self._objects:
                child = self._objects[ref_id]
                if child.color == GCColor.WHITE:
                    child.color = GCColor.GRAY
                    self._gray_set.add(ref_id)
    
    # ========================================
    # FINALIZERS
    # ========================================
    
    def register_finalizer(self, obj_id: int, callback: Callable[[Any], None],
                           priority: int = 0):
        """
        Register a finalizer for an object.
        
        Finalizers are called before the object is collected.
        
        Args:
            obj_id: Object ID
            callback: Cleanup function
            priority: Higher priority = run first
        """
        with self._lock:
            if obj_id in self._objects:
                finalizer = Finalizer(callback=callback, priority=priority)
                self._objects[obj_id].finalizer = finalizer
                self._finalizers[obj_id] = finalizer
    
    def run_finalizers(self, obj_ids: Optional[Set[int]] = None):
        """
        Run pending finalizers.
        
        Args:
            obj_ids: Specific objects to finalize (None = all pending)
        """
        with self._lock:
            to_run = []
            
            if obj_ids:
                # Run finalizers for specific objects
                for obj_id in obj_ids:
                    if obj_id in self._finalizers:
                        to_run.append((obj_id, self._finalizers[obj_id]))
            else:
                # Run all pending finalizers
                to_run = list(self._finalizers.items())
            
            # Sort by priority (higher first)
            to_run.sort(key=lambda x: x[1].priority, reverse=True)
            
            for obj_id, finalizer in to_run:
                if obj_id in self._objects:
                    obj = self._objects[obj_id]
                    finalizer(obj.value)
                    self._stats.finalizers_run += 1
                
                del self._finalizers[obj_id]
    
    # ========================================
    # WRITE BARRIER
    # ========================================
    
    def _write_barrier(self, from_id: int, to_id: int):
        """
        Write barrier for generational GC.
        
        Tracks when an old object references a young object.
        This ensures young collection can find all live young objects.
        
        Args:
            from_id: Source object (writer)
            to_id: Target object (written reference)
        """
        if from_id not in self._objects or to_id not in self._objects:
            return
        
        from_obj = self._objects[from_id]
        to_obj = self._objects[to_id]
        
        # Check for old->young reference
        if (from_obj.generation == Generation.OLD and 
            to_obj.generation == Generation.YOUNG):
            self._remembered_set.add(from_id)
            from_obj.write_barrier_triggered = True
    
    # ========================================
    # COLLECTION HELPERS
    # ========================================
    
    def _queue_for_collection(self, obj_id: int):
        """Queue object for collection."""
        gc_obj = self._objects.get(obj_id)
        if not gc_obj:
            return
        
        # Run finalizer if exists
        if gc_obj.finalizer:
            self._finalizer_queue.append(obj_id)
        
        # Actually collect
        self._collect_object(obj_id)
    
    def _collect_object(self, obj_id: int) -> bool:
        """
        Collect a single object.
        
        Returns:
            success: True if object was collected
        """
        if obj_id not in self._objects:
            return False
        
        gc_obj = self._objects[obj_id]
        
        # Don't collect permanent objects or roots
        if gc_obj.generation == Generation.PERMANENT:
            return False
        
        # Don't collect roots (objects explicitly marked as always reachable)
        if obj_id in self._roots:
            return False
        
        # Don't collect if still referenced (safety check)
        if gc_obj.refcount > 0:
            return False
        
        # Run finalizer
        if gc_obj.finalizer:
            try:
                gc_obj.finalizer(gc_obj.value)
                self._stats.finalizers_run += 1
            except Exception:
                pass  # Don't crash on finalizer errors
        
        # Update stats
        self._stats.total_objects -= 1
        self._stats.total_bytes -= gc_obj.size_bytes
        
        if gc_obj.generation == Generation.YOUNG:
            self._stats.young_objects -= 1
            self._young.discard(obj_id)
        elif gc_obj.generation == Generation.OLD:
            self._stats.old_objects -= 1
            self._old.discard(obj_id)
        
        # Remove from tracking
        del self._objects[obj_id]
        
        # Clean up reference tracking in other objects
        for ref_by_id in gc_obj.referenced_by:
            if ref_by_id in self._objects:
                self._objects[ref_by_id].references.discard(obj_id)
        
        for ref_id in gc_obj.references:
            if ref_id in self._objects:
                self._objects[ref_id].referenced_by.discard(obj_id)
        
        # Remove from finalizers
        if obj_id in self._finalizers:
            del self._finalizers[obj_id]
        
        # Remove from ID map (only if it was hashable and stored)
        try:
            if gc_obj.value in self._id_map:
                del self._id_map[gc_obj.value]
        except TypeError:
            pass  # Unhashable type was never stored
        
        return True
    
    def _maybe_trigger_collection(self):
        """Check if collection should be triggered."""
        if not self._enabled:
            return
        
        # Check memory pressure
        if self._stats.total_bytes > self._max_memory_bytes * self.MEMORY_PRESSURE_THRESHOLD:
            self.collect_full()
            return
        
        # Check young generation size
        if len(self._young) > self.YOUNG_COLLECTION_THRESHOLD:
            self.collect_young()
            return
        
        # Check old generation size
        if len(self._old) > self.OLD_COLLECTION_THRESHOLD:
            self.collect_old()
            return
    
    # ========================================
    # REFERENCE TRACKING
    # ========================================
    
    def _track_references(self, gc_obj: GCObject):
        """Track references contained within an object."""
        value = gc_obj.value
        
        # Handle different container types
        if isinstance(value, dict):
            for k, v in value.items():
                self._track_single_reference(gc_obj, k)
                self._track_single_reference(gc_obj, v)
        
        elif isinstance(value, (list, tuple, set, frozenset)):
            for item in value:
                self._track_single_reference(gc_obj, item)
        
        # Add special handling for custom objects if needed
        elif hasattr(value, '__dict__'):
            for attr_name, attr_val in value.__dict__.items():
                self._track_single_reference(gc_obj, attr_val)
    
    def _track_single_reference(self, gc_obj: GCObject, value: Any):
        """
        Track a single reference within an object.
        
        NOTE: This method includes a write barrier to track old->young
        references. This is critical for correct generational GC - without it,
        young objects referenced by old objects could be collected prematurely.
        """
        value_id = id(value)
        
        # Check if value is a GC-tracked object
        if value_id in self._objects:
            gc_obj.references.add(value_id)
            self._objects[value_id].referenced_by.add(gc_obj.id)
            
            # WRITE BARRIER: Track old->young references
            # This ensures young collection can find all live young objects
            # that are referenced from the old generation.
            self._write_barrier(gc_obj.id, value_id)
    
    def _compute_size(self, value: Any) -> int:
        """Compute size of value in bytes."""
        try:
            # Try numpy first
            if hasattr(value, 'nbytes'):
                return value.nbytes
            
            # Strings
            if isinstance(value, str):
                return len(value.encode('utf-8'))
            
            # Containers
            if isinstance(value, (list, tuple, set)):
                return sum(self._compute_size(v) for v in value) + len(value) * 8
            
            if isinstance(value, dict):
                return sum(self._compute_size(k) + self._compute_size(v) 
                          for k, v in value.items()) + len(value) * 16
            
            # Use pickle as fallback
            import pickle
            return len(pickle.dumps(value))
        
        except Exception:
            return 64  # Default estimate
    
    # ========================================
    # ROOT MANAGEMENT
    # ========================================
    
    def add_root(self, obj_id: int):
        """Add object to root set (never collected)."""
        if obj_id is None:
            return
        with self._lock:
            if obj_id not in self._objects:
                return
            self._roots.add(obj_id)
    
    def remove_root(self, obj_id: int):
        """Remove object from root set."""
        if obj_id is None:
            return
        with self._lock:
            if obj_id not in self._objects:
                return
            self._roots.discard(obj_id)
    
    def get_roots(self) -> Set[int]:
        """Get current root set."""
        with self._lock:
            return self._roots.copy()
    
    # ========================================
    # PUBLIC API
    # ========================================
    
    def enable(self):
        """Enable garbage collection."""
        self._enabled = True
    
    def disable(self):
        """Disable garbage collection."""
        self._enabled = False
    
    def is_enabled(self) -> bool:
        """Check if GC is enabled."""
        return self._enabled
    
    def collect(self, generation: str = 'auto') -> int:
        """
        Trigger garbage collection.
        
        Args:
            generation: 'young', 'old', 'full', or 'auto'
            
        Returns:
            collected: Number of objects freed
        """
        if generation == 'young':
            return self.collect_young()
        elif generation == 'old':
            return self.collect_old()
        elif generation == 'full':
            return self.collect_full()
        else:
            # Auto: collect based on thresholds
            collected = 0
            
            if len(self._young) > self.YOUNG_COLLECTION_THRESHOLD // 2:
                collected += self.collect_young()
            
            if len(self._old) > self.OLD_COLLECTION_THRESHOLD // 2:
                collected += self.collect_old()
            
            # Periodic cycle collection
            if self._stats.collections_full % 10 == 0:
                collected += self.collect_cycles()
            
            return collected
    
    def get_object(self, obj_id: int) -> Optional[Any]:
        """Get object value by ID."""
        with self._lock:
            if obj_id in self._objects:
                gc_obj = self._objects[obj_id]
                gc_obj.last_access = time.time()
                return gc_obj.value
            return None
    
    def get_stats(self) -> GCStats:
        """Get garbage collector statistics."""
        with self._lock:
            return self._stats
    
    def print_stats(self):
        """Print formatted GC statistics."""
        stats = self._stats
        
        print("\n" + "="*60)
        print("NOODLE GC STATISTICS")
        print("="*60)
        
        print(f"\nObjects:")
        print(f"  Total: {stats.total_objects} ({stats.total_bytes / (1024*1024):.2f} MB)")
        print(f"  Young: {stats.young_objects}")
        print(f"  Old: {stats.old_objects}")
        print(f"  Permanent: {stats.permanent_objects}")
        
        print(f"\nCollections:")
        print(f"  Young: {stats.collections_young}")
        print(f"  Old: {stats.collections_old}")
        print(f"  Full: {stats.collections_full}")
        
        print(f"\nResults:")
        print(f"  Objects freed: {stats.objects_freed}")
        print(f"  Bytes freed: {stats.bytes_freed / (1024*1024):.2f} MB")
        print(f"  Cycles found: {stats.cycles_found}")
        
        print(f"\nFinalizers:")
        print(f"  Run: {stats.finalizers_run}")
        print(f"  Pending: {stats.finalizers_pending}")
        
        print(f"\nPerformance:")
        print(f"  Time in GC: {stats.time_in_gc:.3f}s")
        print(f"  Time in mark: {stats.time_in_mark:.3f}s")
        print(f"  Time in sweep: {stats.time_in_sweep:.3f}s")
        
        if stats.incremental_steps > 0:
            print(f"\nIncremental GC:")
            print(f"  Steps: {stats.incremental_steps}")
            print(f"  Work: {stats.incremental_work}")
        
        print("="*60 + "\n")
    
    def get_debug_info(self, obj_id: int) -> Optional[Dict[str, Any]]:
        """Get detailed debug info for an object."""
        with self._lock:
            if obj_id not in self._objects:
                return None
            
            gc_obj = self._objects[obj_id]
            
            return {
                'id': obj_id,
                'refcount': gc_obj.refcount,
                'generation': gc_obj.generation.name,
                'color': gc_obj.color.name,
                'size_bytes': gc_obj.size_bytes,
                'references': len(gc_obj.references),
                'referenced_by': len(gc_obj.referenced_by),
                'survived_collections': gc_obj.survived_collections,
                'write_barrier_triggered': gc_obj.write_barrier_triggered,
                'has_finalizer': gc_obj.finalizer is not None,
                'created_at': gc_obj.created_at,
                'last_access': gc_obj.last_access,
            }
    
    # ========================================
    # INTEGRATION HELPERS
    # ========================================
    
    def integrate_with_gvt(self, gvt):
        """
        Integrate with Global Value Table.
        
        This method connects the GC with the existing GVT system
        to provide unified memory management.
        
        Args:
            gvt: GlobalValueTable instance
        """
        # Register GVT values as GC objects
        for value_hash, entry in gvt.values.items():
            obj_id = self.allocate(
                entry.value,
                permanent=entry.immutable
            )
            
            # Sync refcounts
            if obj_id in self._objects:
                self._objects[obj_id].refcount = entry.refcount
    
    def integrate_with_vm(self, vm):
        """
        Integrate with NBC VM V3.
        
        Registers VM stacks and globals as GC roots.
        
        Args:
            vm: NBCVMV3 instance
        """
        # Add VM globals as roots
        for name, value in vm.globals.items():
            value_id = id(value)
            if value_id in self._objects:
                self.add_root(value_id)
        
        # Add VM stack values as temporary roots
        for value in vm.value_stack:
            value_id = id(value)
            if value_id in self._objects:
                self.add_root(value_id)


# ========================================
# CONVENIENCE FUNCTIONS
# ========================================

def create_gc(max_memory_mb: int = 1024) -> NoodleGC:
    """Create a new Noodle GC instance."""
    return NoodleGC(max_memory_mb=max_memory_mb)


def track_object(gc: NoodleGC, value: Any, 
                 finalizer: Optional[Callable[[Any], None]] = None) -> int:
    """Track an object with the GC."""
    return gc.allocate(value, finalizer=finalizer)


def get_object(gc: NoodleGC, obj_id: int) -> Optional[Any]:
    """Get an object from the GC."""
    return gc.get_object(obj_id)


def add_ref(gc: NoodleGC, obj_id: int, from_id: Optional[int] = None):
    """Add a reference to an object."""
    gc.add_reference(obj_id, from_id)


def release_ref(gc: NoodleGC, obj_id: int, from_id: Optional[int] = None) -> int:
    """Release a reference to an object."""
    return gc.release_reference(obj_id, from_id)


def collect(gc: NoodleGC, generation: str = 'auto') -> int:
    """Trigger garbage collection."""
    return gc.collect(generation)


# ========================================
# CONTEXT MANAGER FOR GC DISABLE
# ========================================

class GCDisabled:
    """Context manager to temporarily disable GC."""
    
    def __init__(self, gc: NoodleGC):
        self.gc = gc
        self.was_enabled = False
    
    def __enter__(self):
        self.was_enabled = self.gc.is_enabled()
        self.gc.disable()
        return self
    
    def __exit__(self, exc_type, exc_val, exc_tb):
        if self.was_enabled:
            self.gc.enable()
        return False


# ========================================
# EXAMPLE USAGE
# ========================================

if __name__ == '__main__':  # pragma: no cover
    # Create GC
    gc = NoodleGC(max_memory_mb=512)
    
    # Allocate some objects
    obj1_id = gc.allocate([1, 2, 3])
    obj2_id = gc.allocate({'name': 'test', 'value': 42})
    
    # Create a reference
    gc.add_reference(obj1_id, from_obj_id=obj2_id)
    
    # Print stats
    gc.print_stats()
    
    # Trigger collection
    collected = gc.collect('young')
    print(f"Collected {collected} objects")
    
    # Detect cycles
    cycles = gc.detect_cycles()
    print(f"Found {len(cycles)} cycles")
    
    # Get debug info
    info = gc.get_debug_info(obj1_id)
    if info:
        print(f"Object {obj1_id}: refcount={info['refcount']}, gen={info['generation']}")
    
    # Use context manager
    with GCDisabled(gc):
        # GC is disabled here
        obj3_id = gc.allocate([4, 5, 6])
    # GC re-enabled here
    
    # Final stats
    gc.print_stats()