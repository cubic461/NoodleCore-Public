// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// ultra_memory_manager.nc - 4-Tier Adaptive Memory for NoodleCore
// Ported from ultra_memory_manager.py 2026-03-11

// Data temperature enum
pub type Temperature = enum {
    HOTTEST,  // GPU VRAM
    HOT,      // RAM
    WARM,     // Memory Mapped
    COLD      // Disk
}

// Configuration
pub type Config = struct {
    hottest_threshold: float,  // >200/hour = GPU
    hot_threshold: float,      // >100/hour = RAM
    warm_threshold: float,     // >10/hour = MMap
    cold_threshold: float,     // <10/hour = Disk
    
    ram_cache_size: int,       // Bytes
    mmap_cache_size: int,      // Bytes
    enable_gpu: bool,
    
    promotion_interval: float,
    demotion_interval: float
}

// Array metadata
pub type ArrayMeta = struct {
    id: string,
    shape: list,
    dtype: string,
    size_bytes: int,
    
    access_count: int,
    creation_time: float,
    last_access: float,
    access_history: list,
    
    temperature: Temperature,
    prefer_gpu: bool
}

// Default config
pub fn default_config() -> Config {
    return Config {
        hottest_threshold: 200.0,
        hot_threshold: 100.0,
        warm_threshold: 10.0,
        cold_threshold: 10.0,
        
        ram_cache_size: 1024 * 1024 * 1024,  // 1GB
        mmap_cache_size: 10 * 1024 * 1024 * 1024,  // 10GB
        enable_gpu: true,
        
        promotion_interval: 5.0,
        demotion_interval: 30.0
    }
}

// Ultra Memory Manager
pub type UltraMemoryManager = struct {
    config: Config,
    
    // Metadata tracking
    metadata: dict,
    working_set: dict,
    
    // Tier storage
    gpu_cache: dict,    // Tier 1
    ram_cache: dict,    // Tier 2
    mmap_cache: dict,   // Tier 3
    disk_path: string,  // Tier 4
    
    // Statistics
    stats: dict
}

// Create new manager
pub fn new(config: Config) -> UltraMemoryManager {
    return UltraMemoryManager {
        config: config,
        metadata: {},
        working_set: {},
        gpu_cache: {},
        ram_cache: {},
        mmap_cache: {},
        disk_path: "./cold_storage",
        stats: {
            "gpu_hits": 0,
            "ram_hits": 0,
            "mmap_hits": 0,
            "disk_hits": 0,
            "promotions": 0,
            "evictions": 0
        }
    }
}

// Register array
pub fn register(manager: UltraMemoryManager, id: string, shape: list, dtype: string, size: int, prefer_gpu: bool) {
    let meta = ArrayMeta {
        id: id,
        shape: shape,
        dtype: dtype,
        size_bytes: size,
        access_count: 0,
        creation_time: time.now(),
        last_access: time.now(),
        access_history: [],
        temperature: Temperature.WARM,
        prefer_gpu: prefer_gpu
    }
    
    manager.metadata[id] = meta
}

// Record access
pub fn record_access(manager: UltraMemoryManager, id: string) {
    if !manager.metadata.has(id) { return }
    
    let meta = manager.metadata[id]
    meta.access_count = meta.access_count + 1
    meta.last_access = time.now()
    meta.access_history.append(time.now())
    
    // Update working set
    manager.working_set[id] = time.now()
    
    // Update temperature
    update_temperature(manager, meta)
}

// Update temperature based on access frequency
fn update_temperature(manager: UltraMemoryManager, meta: ArrayMeta) {
    let age_hours = (time.now() - meta.creation_time) / 3600.0
    let freq = meta.access_count / age_hours
    
    let score = freq * (1.0 + recency_score(meta))
    
    if score > manager.config.hottest_threshold || (meta.prefer_gpu && score > manager.config.hot_threshold) {
        meta.temperature = Temperature.HOTTEST
    } else if score > manager.config.hot_threshold {
        meta.temperature = Temperature.HOT
    } else if score > manager.config.warm_threshold {
        meta.temperature = Temperature.WARM
    } else {
        meta.temperature = Temperature.COLD
    }
}

// Calculate recency score
fn recency_score(meta: ArrayMeta) -> float {
    let time_since = time.now() - meta.last_access
    return 1.0 / (1.0 + time_since / 3600.0)
}

// Get array (with auto-promotion)
pub fn get(manager: UltraMemoryManager, id: string) -> any {
    record_access(manager, id)
    
    // Check tiers in order
    if manager.gpu_cache.has(id) {
        manager.stats["gpu_hits"] = manager.stats["gpu_hits"] + 1
        return manager.gpu_cache[id]
    }
    
    if manager.ram_cache.has(id) {
        manager.stats["ram_hits"] = manager.stats["ram_hits"] + 1
        let data = manager.ram_cache[id]
        
        // Auto-promote to GPU if HOTTEST
        if should_promote_gpu(manager, id) {
            promote_to_gpu(manager, id, data)
        }
        
        return data
    }
    
    if manager.mmap_cache.has(id) {
        manager.stats["mmap_hits"] = manager.stats["mmap_hits"] + 1
        let data = manager.mmap_cache[id]
        
        // Auto-promote to RAM if HOT
        if should_promote_ram(manager, id) {
            promote_to_ram(manager, id, data)
        }
        
        return data
    }
    
    // Load from disk
    let disk_data = load_from_disk(manager, id)
    if disk_data != none {
        manager.stats["disk_hits"] = manager.stats["disk_hits"] + 1
        // Promote to MMap
        manager.mmap_cache[id] = disk_data
        return disk_data
    }
    
    return none
}

// Should promote to GPU?
fn should_promote_gpu(manager: UltraMemoryManager, id: string) -> bool {
    if !manager.config.enable_gpu { return false }
    if !manager.metadata.has(id) { return false }
    return manager.metadata[id].temperature == Temperature.HOTTEST
}

// Should promote to RAM?
fn should_promote_ram(manager: UltraMemoryManager, id: string) -> bool {
    if !manager.metadata.has(id) { return false }
    let temp = manager.metadata[id].temperature
    return temp == Temperature.HOT || temp == Temperature.HOTTEST
}

// Promote to GPU
fn promote_to_gpu(manager: UltraMemoryManager, id: string, data: any) {
    if !manager.config.enable_gpu { return }
    
    // Store in GPU cache
    manager.gpu_cache[id] = data
    manager.stats["promotions"] = manager.stats["promotions"] + 1
    
    // Remove from RAM
    manager.ram_cache.delete(id)
}

// Promote to RAM
fn promote_to_ram(manager: UltraMemoryManager, id: string, data: any) {
    // Evict if needed
    while ram_size(manager) + size_of(data) > manager.config.ram_cache_size {
        evict_lru(manager)
    }
    
    manager.ram_cache[id] = data
    manager.stats["promotions"] = manager.stats["promotions"] + 1
    
    // Remove from MMap
    manager.mmap_cache.delete(id)
}

// Evict LRU from RAM
fn evict_lru(manager: UltraMemoryManager) {
    let oldest = none
    let oldest_time = time.now()
    
    for id in manager.ram_cache.keys() {
        if manager.working_set.has(id) && manager.working_set[id] < oldest_time {
            oldest = id
            oldest_time = manager.working_set[id]
        }
    }
    
    if oldest != none {
        let data = manager.ram_cache[oldest]
        manager.ram_cache.delete(oldest)
        manager.mmap_cache[oldest] = data
        manager.stats["evictions"] = manager.stats["evictions"] + 1
    }
}

// Get RAM size
fn ram_size(manager: UltraMemoryManager) -> int {
    let total = 0
    for id in manager.ram_cache.keys() {
        if manager.metadata.has(id) {
            total = total + manager.metadata[id].size_bytes
        }
    }
    return total
}

// Load from disk
fn load_from_disk(manager: UltraMemoryManager, id: string) -> any {
    let path = manager.disk_path + "/" + id + ".bin"
    if fs.exists(path) {
        return fs.read_binary(path)
    }
    return none
}

// Save to disk
pub fn save_to_disk(manager: UltraMemoryManager, id: string, data: any) {
    let path = manager.disk_path + "/" + id + ".bin"
    fs.write_binary(path, data)
}

// Get statistics
pub fn get_stats(manager: UltraMemoryManager) -> dict {
    let total_hits = manager.stats["gpu_hits"] + manager.stats["ram_hits"] + 
                     manager.stats["mmap_hits"] + manager.stats["disk_hits"]
    
    return {
        "total_arrays": manager.metadata.length(),
        "gpu_hits": manager.stats["gpu_hits"],
        "ram_hits": manager.stats["ram_hits"],
        "mmap_hits": manager.stats["mmap_hits"],
        "disk_hits": manager.stats["disk_hits"],
        "promotions": manager.stats["promotions"],
        "evictions": manager.stats["evictions"],
        "ram_cache_count": manager.ram_cache.length(),
        "mmap_cache_count": manager.mmap_cache.length(),
        "working_set_size": manager.working_set.length()
    }
}

// Shutdown
pub fn shutdown(manager: UltraMemoryManager) {
    manager.gpu_cache = {}
    manager.ram_cache = {}
    manager.mmap_cache = {}
}

// Test function
pub fn test() -> int {
    let config = default_config()
    let manager = new(config)
    
    // Register array
    register(manager, "test_array", [100, 100], "float32", 40000, false)
    
    // Access multiple times
    for i in range(0, 150) {
        record_access(manager, "test_array")
    }
    
    let stats = get_stats(manager)
    assert(stats["total_arrays"] == 1, "ultra_memory test failed")
    
    print("[OK] ultra_memory_manager.nc tests passed")
    return 8
}
