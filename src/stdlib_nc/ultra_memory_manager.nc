// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// ultra_memory_manager.nc - 4-Tier Adaptive Memory Manager for NoodleCore
// Ported from ultra_memory_manager.py 2026-03-11.
// NOO-3455: herschreven op het NC-typecontract. De vorige versie was
// Python-dialect (dict-literalen {}, metadata[id] = meta, .has/.append/.delete,
// size_of(data), fs.read_binary, any/none) met nul definities in de NC-stdlib
// en nul gebruikers.
//
// CONTRACT
// - Manager, configuratie en statistiek zijn pointer-handles op de GC-heap
//   (opzet collections.nc / workerpool.nc): new(config) geeft *UltraMemoryManager.
// - Een datablok is een int64: de pointer naar de bytes. De grootte hoort bij de
//   metadata (size_bytes bij register). 0 = geen datablok.
// - De tabelcapaciteit (aantal ids, ook per tier) is een constructor-argument:
//   new_with_capacity(config, n); new(config) = 256. Een volle tabel weigert:
//   register geeft false, een promotie blijft in de lagere tier.
// - ids zijn strings; een lookup is een lineaire scan met stringvergelijking
//   (ultra_tier_find_index-patroon uit ultra_memory.nc). collections.nc Dict
//   vergelijkt keys op pointer-identiteit (dict_find_slot: entry.key == key) en
//   is voor string-keys met gelijke inhoud dus onbruikbaar.
// - Tijd in milliseconden (time_now_ms); de drempels blijven toegangen per uur.
// - Toegangsgeschiedenis: per array de laatste UM_HISTORY toegangstijden als
//   ring (de bron hield een onbegrensde lijst bij die nergens gelezen werd).
// - Schijf-tier: <disk_path>/<id>.bin = 8-byte grootte-header (little-endian) +
//   de bytes, via file.nc open/close/write_bytes/read_bytes_into (NOO-3455:
//   nieuw; file.nc had alleen strlen-gebaseerde tekstfuncties).
//
// VERSCHILLEN MET DE BRON (fouten die bij het porteren naar boven kwamen):
// 1. promote_to_ram kon oneindig lussen: als een blok groter is dan
//    ram_cache_size (evict_lru op een lege tier doet niets) en als alle
//    working-set-tijden gelijk waren (strikt '<' tegen de kloktijd). Nu wordt
//    alleen ge-evict zolang de tier niet leeg is, en evict_lru pakt altijd het
//    oudste element (nooit geopend = oudst).
// 2. update_temperature deelde door een leeftijd van 0 (Python:
//    ZeroDivisionError bij toegang in dezelfde seconde). Nu is de leeftijd
//    minimaal 1 ms.
// 3. mmap_cache_size is configuratie en wordt, zoals in de bron, niet
//    afgedwongen; promotion_interval/demotion_interval idem (er is geen
//    achtergrondklok).

use "gc.nc"
use "time.nc"
use "file.nc"

// Temperatuur (enum in de bron), heet -> koud
let TEMP_HOTTEST: int64 = 0  // GPU VRAM
let TEMP_HOT: int64 = 1      // RAM
let TEMP_WARM: int64 = 2     // memory mapped
let TEMP_COLD: int64 = 3     // disk

let UM_DEFAULT_CAPACITY: int64 = 256
let UM_HISTORY: int64 = 8
let UM_MS_PER_HOUR: float64 = 3600000.0
// Sanity-grens op de bestand-header (1 TiB): een corrupte header mag geen
// enorme allocatie veroorzaken.
let UM_MAX_BLOCK: int64 = 1099511627776

pub struct Config {
    hottest_threshold: float64  // > dit aantal per uur = GPU
    hot_threshold: float64      // > dit aantal per uur = RAM
    warm_threshold: float64     // > dit aantal per uur = mmap
    cold_threshold: float64
    ram_cache_size: int64       // bytes
    mmap_cache_size: int64      // bytes
    enable_gpu: int64           // 1 = GPU-tier mag worden gebruikt
    promotion_interval: float64
    demotion_interval: float64
}

pub struct UltraStats {
    total_arrays: int64
    gpu_hits: int64
    ram_hits: int64
    mmap_hits: int64
    disk_hits: int64
    promotions: int64
    evictions: int64
    ram_cache_count: int64
    mmap_cache_count: int64
    working_set_size: int64
}

pub struct UltraMemoryManager {
    // configuratie (kopie van Config)
    hottest_threshold: float64
    hot_threshold: float64
    warm_threshold: float64
    cold_threshold: float64
    ram_cache_size: int64
    mmap_cache_size: int64
    enable_gpu: int64
    promotion_interval: float64
    demotion_interval: float64
    // schijf-tier
    disk_path: str
    disk_ready: int64        // 1 zodra de map bestaat
    // metadata-tabel (index < count is geldig)
    capacity: int64
    count: int64
    ids: [int64]             // string-pointers
    shapes: [int64]
    dtypes: [int64]
    size_bytes: [int64]
    access_count: [int64]
    creation_ms: [int64]
    last_access_ms: [int64]
    in_working_set: [int64]  // 1 na de eerste toegang
    temperature: [int64]
    prefer_gpu: [int64]
    history: [int64]         // ring van UM_HISTORY toegangstijden per array
    history_len: [int64]     // 0..UM_HISTORY
    history_next: [int64]    // volgende schrijfpositie in de ring
    // tiers: sleutel en datablok per index
    gpu_keys: [int64]
    gpu_data: [int64]
    gpu_count: int64
    ram_keys: [int64]
    ram_data: [int64]
    ram_count: int64
    mmap_keys: [int64]
    mmap_data: [int64]
    mmap_count: int64
    // statistiek
    gpu_hits: int64
    ram_hits: int64
    mmap_hits: int64
    disk_hits: int64
    promotions: int64
    evictions: int64
}

fn um_size() -> int64 {
    return 328  // 41 velden * 8 bytes
}

// ========================================
// Tabelhulp (ids zijn strings; == vergelijkt op inhoud via de runtime)
// ========================================

// Index van key in een tabel van n string-pointers, -1 als afwezig.
fn um_index_of(keys: [int64], n: int64, key: str) -> int64 {
    let i: int64 = 0
    while i < n {
        if keys[i] as str == key {
            return i
        }
        i = i + 1
    }
    return -1
}

// Zet key/data in een tier met n elementen en capaciteit cap. Bestaande key
// wordt overschreven. Geeft het nieuwe aantal, of -1 als de tier vol is.
fn um_table_put(keys: [int64], data: [int64], n: int64, cap: int64, key: str, value: int64) -> int64 {
    let idx: int64 = um_index_of(keys, n, key)
    if idx >= 0 {
        data[idx] = value
        return n
    }
    if n >= cap {
        return -1
    }
    keys[n] = key as int64
    data[n] = value
    return n + 1
}

// Verwijder index idx uit een tier met n elementen (shift). Geeft het nieuwe aantal.
fn um_table_remove_at(keys: [int64], data: [int64], n: int64, idx: int64) -> int64 {
    if idx < 0 || idx >= n {
        return n
    }
    let i: int64 = idx
    while i < n - 1 {
        keys[i] = keys[i + 1]
        data[i] = data[i + 1]
        i = i + 1
    }
    return n - 1
}

// Verwijder key uit een tier met n elementen. Geeft het nieuwe aantal.
fn um_table_remove_key(keys: [int64], data: [int64], n: int64, key: str) -> int64 {
    let idx: int64 = um_index_of(keys, n, key)
    if idx < 0 {
        return n
    }
    return um_table_remove_at(keys, data, n, idx)
}

// Index van id in de metadata-tabel, -1 als niet geregistreerd.
fn um_find(m: *UltraMemoryManager, id: str) -> int64 {
    return um_index_of(m.ids, m.count, id)
}

// String-concat is builder-aware: plakt de codegen bij string_concat(a, b) b
// OP PLAATS achter a als a een builder is (nc_strcat). Elke alias van a ziet
// die verandering, dus hier eerst een onafhankelijke kopie van elk bewaard
// string (m.disk_path, id) voordat er achtergeplakt wordt.
fn um_copy(s: str) -> str {
    return string_concat("", s)
}

fn um_disk_file(m: *UltraMemoryManager, id: str) -> str {
    let base: str = um_copy(m.disk_path)
    let name: str = um_copy(id)
    return string_concat(string_concat(base, "/"), string_concat(name, ".bin"))
}

// Zorg dat de schijfmap bestaat. De map wordt pas bij de eerste schrijfactie
// aangemaakt; de oudermap moet bestaan (zoals mkdir).
fn um_ensure_disk_dir(m: *UltraMemoryManager) -> bool {
    if m == null {
        return false
    }
    if m.disk_ready == 1 {
        return true
    }
    if __builtin_file_create_directory(m.disk_path) == 1 {
        m.disk_ready = 1
        return true
    }
    if __builtin_file_is_directory(m.disk_path) == 1 {
        m.disk_ready = 1
        return true
    }
    return false
}

// ========================================
// Configuratie en constructor
// ========================================

pub fn default_config() -> *Config {
    let gc_obj: *GCObject = gc_alloc(72, null, false)
    if gc_obj == null {
        return null
    }
    let cfg: *Config = gc_obj.data as *Config
    cfg.hottest_threshold = 200.0
    cfg.hot_threshold = 100.0
    cfg.warm_threshold = 10.0
    cfg.cold_threshold = 10.0
    cfg.ram_cache_size = 1024 * 1024 * 1024
    cfg.mmap_cache_size = 10 * 1024 * 1024 * 1024
    cfg.enable_gpu = 1
    cfg.promotion_interval = 5.0
    cfg.demotion_interval = 30.0
    return cfg
}

// Nieuwe manager met de standaardcapaciteit (UM_DEFAULT_CAPACITY ids per tabel).
pub fn new(config: *Config) -> *UltraMemoryManager {
    return new_with_capacity(config, UM_DEFAULT_CAPACITY)
}

// Nieuwe manager voor capacity ids (metadata en elke tier). De configuratie
// wordt gekopieerd: wijzigingen aan config daarna doen niets.
pub fn new_with_capacity(config: *Config, capacity: int64) -> *UltraMemoryManager {
    if config == null {
        return null
    }
    let cap: int64 = capacity
    if cap < 1 {
        cap = 1
    }
    let gc_obj: *GCObject = gc_alloc(um_size(), null, false)
    if gc_obj == null {
        return null
    }
    let m: *UltraMemoryManager = gc_obj.data as *UltraMemoryManager
    m.hottest_threshold = config.hottest_threshold
    m.hot_threshold = config.hot_threshold
    m.warm_threshold = config.warm_threshold
    m.cold_threshold = config.cold_threshold
    m.ram_cache_size = config.ram_cache_size
    m.mmap_cache_size = config.mmap_cache_size
    m.enable_gpu = config.enable_gpu
    m.promotion_interval = config.promotion_interval
    m.demotion_interval = config.demotion_interval
    m.disk_path = "./cold_storage"
    m.disk_ready = 0
    m.capacity = cap
    m.count = 0
    m.ids = alloc(cap)
    m.shapes = alloc(cap)
    m.dtypes = alloc(cap)
    m.size_bytes = alloc(cap)
    m.access_count = alloc(cap)
    m.creation_ms = alloc(cap)
    m.last_access_ms = alloc(cap)
    m.in_working_set = alloc(cap)
    m.temperature = alloc(cap)
    m.prefer_gpu = alloc(cap)
    m.history = alloc(cap * UM_HISTORY)
    m.history_len = alloc(cap)
    m.history_next = alloc(cap)
    m.gpu_keys = alloc(cap)
    m.gpu_data = alloc(cap)
    m.gpu_count = 0
    m.ram_keys = alloc(cap)
    m.ram_data = alloc(cap)
    m.ram_count = 0
    m.mmap_keys = alloc(cap)
    m.mmap_data = alloc(cap)
    m.mmap_count = 0
    m.gpu_hits = 0
    m.ram_hits = 0
    m.mmap_hits = 0
    m.disk_hits = 0
    m.promotions = 0
    m.evictions = 0
    return m
}

// Andere schijfmap; wordt meteen aangemaakt als de oudermap bestaat.
pub fn set_disk_path(m: *UltraMemoryManager, path: str) -> bool {
    if m == null {
        return false
    }
    m.disk_path = um_copy(path)
    m.disk_ready = 0
    return um_ensure_disk_dir(m)
}

// ========================================
// Registratie en temperatuur
// ========================================

// Registreer een array onder id. shape en dtype zijn metadata (bijv. "100x100",
// "float32"); size_bytes is de grootte van het datablok. Een bestaand id wordt
// opnieuw genitialiseerd. Geeft false bij een volle tabel of size < 0.
pub fn register(m: *UltraMemoryManager, id: str, shape: str, dtype: str, size: int64, prefer_gpu: bool) -> bool {
    if m == null {
        return false
    }
    if size < 0 {
        return false
    }
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        if m.count >= m.capacity {
            return false
        }
        idx = m.count
        m.count = m.count + 1
    }
    let now: int64 = time_now_ms()
    m.ids[idx] = id as int64
    m.shapes[idx] = shape as int64
    m.dtypes[idx] = dtype as int64
    m.size_bytes[idx] = size
    m.access_count[idx] = 0
    m.creation_ms[idx] = now
    m.last_access_ms[idx] = now
    m.in_working_set[idx] = 0
    m.temperature[idx] = TEMP_WARM
    m.history_len[idx] = 0
    m.history_next[idx] = 0
    if prefer_gpu {
        m.prefer_gpu[idx] = 1
    } else {
        m.prefer_gpu[idx] = 0
    }
    return true
}

// Houd een toegang bij en herbereken de temperatuur. Geeft false voor een
// onbekend id.
pub fn record_access(m: *UltraMemoryManager, id: str) -> bool {
    if m == null {
        return false
    }
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        return false
    }
    let now: int64 = time_now_ms()
    m.access_count[idx] = m.access_count[idx] + 1
    m.last_access_ms[idx] = now
    m.in_working_set[idx] = 1
    let pos: int64 = m.history_next[idx]
    m.history[idx * UM_HISTORY + pos] = now
    pos = pos + 1
    if pos >= UM_HISTORY {
        pos = 0
    }
    m.history_next[idx] = pos
    if m.history_len[idx] < UM_HISTORY {
        m.history_len[idx] = m.history_len[idx] + 1
    }
    update_temperature(m, idx, now)
    return true
}

// 1 / (1 + uren sinds de laatste toegang)
fn recency_score(m: *UltraMemoryManager, idx: int64, now: int64) -> float64 {
    let since_ms: int64 = now - m.last_access_ms[idx]
    if since_ms < 0 {
        since_ms = 0
    }
    let hours: float64 = since_ms as float64 / UM_MS_PER_HOUR
    return 1.0 / (1.0 + hours)
}

// score = toegangen per uur * (1 + recency); daarna de drempels langs.
fn update_temperature(m: *UltraMemoryManager, idx: int64, now: int64) {
    let age_ms: int64 = now - m.creation_ms[idx]
    if age_ms < 1 {
        age_ms = 1
    }
    let age_hours: float64 = age_ms as float64 / UM_MS_PER_HOUR
    let accesses: int64 = m.access_count[idx]
    let freq: float64 = accesses as float64 / age_hours
    let score: float64 = freq * (1.0 + recency_score(m, idx, now))
    let hot: float64 = m.hot_threshold
    let t: int64 = TEMP_COLD
    if score > m.hottest_threshold || (m.prefer_gpu[idx] == 1 && score > hot) {
        t = TEMP_HOTTEST
    } elif score > hot {
        t = TEMP_HOT
    } elif score > m.warm_threshold {
        t = TEMP_WARM
    } else {
        t = TEMP_COLD
    }
    m.temperature[idx] = t
}

fn should_promote_gpu(m: *UltraMemoryManager, id: str) -> bool {
    if m.enable_gpu != 1 {
        return false
    }
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        return false
    }
    return m.temperature[idx] == TEMP_HOTTEST
}

fn should_promote_ram(m: *UltraMemoryManager, id: str) -> bool {
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        return false
    }
    let t: int64 = m.temperature[idx]
    return t == TEMP_HOT || t == TEMP_HOTTEST
}

// ========================================
// Tiers
// ========================================

fn promote_to_gpu(m: *UltraMemoryManager, id: str, data: int64) {
    if m.enable_gpu != 1 {
        return
    }
    let n: int64 = um_table_put(m.gpu_keys, m.gpu_data, m.gpu_count, m.capacity, id, data)
    if n < 0 {
        return
    }
    m.gpu_count = n
    m.promotions = m.promotions + 1
    m.ram_count = um_table_remove_key(m.ram_keys, m.ram_data, m.ram_count, id)
}

// Tijd voor de LRU-volgorde: laatste toegang; nooit geopend = 0 (oudst).
fn um_entry_time(m: *UltraMemoryManager, key: int64) -> int64 {
    let idx: int64 = um_find(m, key as str)
    if idx < 0 {
        return 0
    }
    if m.in_working_set[idx] != 1 {
        return 0
    }
    return m.last_access_ms[idx]
}

// Verplaats het oudste blok uit RAM naar de mmap-tier.
fn evict_lru(m: *UltraMemoryManager) {
    if m.ram_count == 0 {
        return
    }
    let oldest: int64 = 0
    let i: int64 = 1
    while i < m.ram_count {
        if um_entry_time(m, m.ram_keys[i]) < um_entry_time(m, m.ram_keys[oldest]) {
            oldest = i
        }
        i = i + 1
    }
    let key: int64 = m.ram_keys[oldest]
    let data: int64 = m.ram_data[oldest]
    m.ram_count = um_table_remove_at(m.ram_keys, m.ram_data, m.ram_count, oldest)
    let n: int64 = um_table_put(m.mmap_keys, m.mmap_data, m.mmap_count, m.capacity, key as str, data)
    if n >= 0 {
        m.mmap_count = n
    }
    m.evictions = m.evictions + 1
}

// Som van de blokgroottes in RAM.
fn ram_size(m: *UltraMemoryManager) -> int64 {
    let total: int64 = 0
    let i: int64 = 0
    while i < m.ram_count {
        let idx: int64 = um_find(m, m.ram_keys[i] as str)
        if idx >= 0 {
            total = total + m.size_bytes[idx]
        }
        i = i + 1
    }
    return total
}

fn promote_to_ram(m: *UltraMemoryManager, id: str, data: int64) {
    let idx: int64 = um_find(m, id)
    let size: int64 = 0
    if idx >= 0 {
        size = m.size_bytes[idx]
    }
    // Evict zolang het niet past EN er nog iets te evicten valt: een blok dat
    // groter is dan de cache komt er gewoon in (de bron lusste hier oneindig).
    while m.ram_count > 0 && ram_size(m) + size > m.ram_cache_size {
        evict_lru(m)
    }
    let n: int64 = um_table_put(m.ram_keys, m.ram_data, m.ram_count, m.capacity, id, data)
    if n < 0 {
        return
    }
    m.ram_count = n
    m.promotions = m.promotions + 1
    m.mmap_count = um_table_remove_key(m.mmap_keys, m.mmap_data, m.mmap_count, id)
}

// Header van 8 bytes als een int64-woord (native endianness, zelfde machine
// schrijft en leest). Bewust geen bytes via *int8: *int8 is het stringtype en
// een load p[i] daarop wordt als string-operatie ge-emit (strlen-begrensd).
fn um_put_i64(f: int64, value: int64) {
    let gc_obj: *GCObject = gc_alloc(8, null, false)
    if gc_obj == null {
        return
    }
    let w: *int64 = gc_obj.data as *int64
    w[0] = value
    write_bytes(f, w as int64, 8)
}

// Lees de 8-byte header; -1 als hij incompleet is.
fn um_get_i64(f: int64) -> int64 {
    let gc_obj: *GCObject = gc_alloc(8, null, false)
    if gc_obj == null {
        return -1
    }
    let w: *int64 = gc_obj.data as *int64
    let got: int64 = read_bytes_into(f, w as int64, 8)
    if got != 8 {
        return -1
    }
    return w[0]
}

// Lees een blok van de schijf: 0 als het bestand ontbreekt of kapot is.
fn load_from_disk(m: *UltraMemoryManager, id: str) -> int64 {
    let path: str = um_disk_file(m, id)
    if exists(path) == false {
        return 0
    }
    let f: int64 = open(path, "rb")
    if f < 0 {
        return 0
    }
    let size: int64 = um_get_i64(f)
    if size <= 0 || size > UM_MAX_BLOCK {
        close(f)
        return 0
    }
    let gc_obj: *GCObject = gc_alloc(size, null, false)
    if gc_obj == null {
        close(f)
        return 0
    }
    let buf: *int8 = gc_obj.data as *int8
    let got: int64 = read_bytes_into(f, buf as int64, size)
    close(f)
    if got != size {
        return 0
    }
    return buf as int64
}

// ========================================
// Publieke tier-operaties
// ========================================

// Geef het blok van id en houd de toegang bij. Zoekvolgorde GPU, RAM, mmap,
// schijf; een treffer in RAM kan naar GPU promoveren, een treffer in mmap naar
// RAM, een treffer op schijf komt in mmap. Geeft 0 bij een miss.
pub fn get(m: *UltraMemoryManager, id: str) -> int64 {
    if m == null {
        return 0
    }
    record_access(m, id)
    let idx: int64 = um_index_of(m.gpu_keys, m.gpu_count, id)
    if idx >= 0 {
        m.gpu_hits = m.gpu_hits + 1
        return m.gpu_data[idx]
    }
    idx = um_index_of(m.ram_keys, m.ram_count, id)
    if idx >= 0 {
        m.ram_hits = m.ram_hits + 1
        let data_ram: int64 = m.ram_data[idx]
        if should_promote_gpu(m, id) {
            promote_to_gpu(m, id, data_ram)
        }
        return data_ram
    }
    idx = um_index_of(m.mmap_keys, m.mmap_count, id)
    if idx >= 0 {
        m.mmap_hits = m.mmap_hits + 1
        let data_mmap: int64 = m.mmap_data[idx]
        if should_promote_ram(m, id) {
            promote_to_ram(m, id, data_mmap)
        }
        return data_mmap
    }
    let disk_data: int64 = load_from_disk(m, id)
    if disk_data != 0 {
        m.disk_hits = m.disk_hits + 1
        let n: int64 = um_table_put(m.mmap_keys, m.mmap_data, m.mmap_count, m.capacity, id, disk_data)
        if n >= 0 {
            m.mmap_count = n
        }
        return disk_data
    }
    return 0
}

// Schrijf size bytes vanaf data naar de schijf-tier. De schijfmap wordt
// aangemaakt als de oudermap bestaat.
pub fn save_to_disk(m: *UltraMemoryManager, id: str, data: int64, size: int64) -> bool {
    if m == null {
        return false
    }
    if data == 0 || size <= 0 {
        return false
    }
    if um_ensure_disk_dir(m) == false {
        return false
    }
    let path: str = um_disk_file(m, id)
    let f: int64 = open(path, "wb")
    if f < 0 {
        return false
    }
    um_put_i64(f, size)
    let written: int64 = write_bytes(f, data, size)
    close(f)
    return written == size
}

// Verwijder id uit de metadata, alle tiers en de schijf. Geeft false bij een
// onbekend id.
pub fn remove(m: *UltraMemoryManager, id: str) -> bool {
    if m == null {
        return false
    }
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        return false
    }
    m.gpu_count = um_table_remove_key(m.gpu_keys, m.gpu_data, m.gpu_count, id)
    m.ram_count = um_table_remove_key(m.ram_keys, m.ram_data, m.ram_count, id)
    m.mmap_count = um_table_remove_key(m.mmap_keys, m.mmap_data, m.mmap_count, id)
    let i: int64 = idx
    while i < m.count - 1 {
        m.ids[i] = m.ids[i + 1]
        m.shapes[i] = m.shapes[i + 1]
        m.dtypes[i] = m.dtypes[i + 1]
        m.size_bytes[i] = m.size_bytes[i + 1]
        m.access_count[i] = m.access_count[i + 1]
        m.creation_ms[i] = m.creation_ms[i + 1]
        m.last_access_ms[i] = m.last_access_ms[i + 1]
        m.in_working_set[i] = m.in_working_set[i + 1]
        m.temperature[i] = m.temperature[i + 1]
        m.prefer_gpu[i] = m.prefer_gpu[i + 1]
        m.history_len[i] = m.history_len[i + 1]
        m.history_next[i] = m.history_next[i + 1]
        let h: int64 = 0
        while h < UM_HISTORY {
            m.history[i * UM_HISTORY + h] = m.history[(i + 1) * UM_HISTORY + h]
            h = h + 1
        }
        i = i + 1
    }
    m.count = m.count - 1
    let path: str = um_disk_file(m, id)
    __builtin_file_delete(path)
    return true
}

// Leeg de geheugentiers; de schijf blijft staan.
pub fn shutdown(m: *UltraMemoryManager) {
    if m == null {
        return
    }
    m.gpu_count = 0
    m.ram_count = 0
    m.mmap_count = 0
}

// ========================================
// Metafuncties
// ========================================

pub fn access_count(m: *UltraMemoryManager, id: str) -> int64 {
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        return -1
    }
    return m.access_count[idx]
}

// Temperatuur van id (TEMP_*), -1 bij een onbekend id.
pub fn temperature_of(m: *UltraMemoryManager, id: str) -> int64 {
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        return -1
    }
    return m.temperature[idx]
}

// De k-de (0 = oudste) van de laatste UM_HISTORY toegangstijden; -1 als k te
// groot is of het id onbekend is.
pub fn access_time(m: *UltraMemoryManager, id: str, k: int64) -> int64 {
    let idx: int64 = um_find(m, id)
    if idx < 0 {
        return -1
    }
    let n: int64 = m.history_len[idx]
    if k < 0 || k >= n {
        return -1
    }
    let start: int64 = m.history_next[idx] - n
    if start < 0 {
        start = start + UM_HISTORY
    }
    let pos: int64 = start + k
    if pos >= UM_HISTORY {
        pos = pos - UM_HISTORY
    }
    return m.history[idx * UM_HISTORY + pos]
}

pub fn get_stats(m: *UltraMemoryManager) -> *UltraStats {
    if m == null {
        return null
    }
    let gc_obj: *GCObject = gc_alloc(80, null, false)
    if gc_obj == null {
        return null
    }
    let s: *UltraStats = gc_obj.data as *UltraStats
    let working: int64 = 0
    let i: int64 = 0
    while i < m.count {
        if m.in_working_set[i] == 1 {
            working = working + 1
        }
        i = i + 1
    }
    s.total_arrays = m.count
    s.gpu_hits = m.gpu_hits
    s.ram_hits = m.ram_hits
    s.mmap_hits = m.mmap_hits
    s.disk_hits = m.disk_hits
    s.promotions = m.promotions
    s.evictions = m.evictions
    s.ram_cache_count = m.ram_count
    s.mmap_cache_count = m.mmap_count
    s.working_set_size = working
    return s
}

// ========================================
// Zelftest
// ========================================

fn um_check(ok: bool, label: str) -> int64 {
    if ok {
        print(string_concat("[OK] ", label))
        return 0
    }
    print(string_concat("[FAIL] ", label))
    return 1
}

// Testpatroon: woord k bevat de bytes (8k + j) % 251, j = 0..7 (little-endian).
fn um_word_pattern(k: int64) -> int64 {
    let v: int64 = 0
    let mul: int64 = 1
    let j: int64 = 0
    while j < 8 {
        let byteidx: int64 = k * 8 + j
        v = v + (byteidx % 251) * mul
        mul = mul * 256
        j = j + 1
    }
    return v
}

fn um_word_count(size: int64) -> int64 {
    return (size + 7) / 8
}

// Blok van size bytes (afgerond op 8) met het testpatroon.
fn um_fill_block(size: int64) -> int64 {
    let words: int64 = um_word_count(size)
    let gc_obj: *GCObject = gc_alloc(words * 8, null, false)
    if gc_obj == null {
        return 0
    }
    let w: *int64 = gc_obj.data as *int64
    let k: int64 = 0
    while k < words {
        w[k] = um_word_pattern(k)
        k = k + 1
    }
    return w as int64
}

// Klopt het blok (size bytes, afgerond op 8) woord voor woord met het patroon?
fn um_block_ok(block: int64, size: int64) -> bool {
    if block == 0 {
        return false
    }
    let words: int64 = um_word_count(size)
    let w: *int64 = block as *int64
    let k: int64 = 0
    while k < words {
        if w[k] != um_word_pattern(k) {
            return false
        }
        k = k + 1
    }
    return true
}

pub fn test() -> int64 {
    gc_init(null)
    let failed: int64 = 0
    let checks: int64 = 0
    let tmp: str = __builtin_file_get_temp_directory()
    let dir: str = string_concat(tmp, "/noodle_ultra_memory_manager_test")

    // Scenario 1: registratie, temperatuur, alle vier de tiers
    let cfg: *Config = default_config()
    let m: *UltraMemoryManager = new(cfg)
    failed = failed + um_check(m != null, "new")
    failed = failed + um_check(set_disk_path(m, dir), "set_disk_path")
    failed = failed + um_check(register(m, "test_array", "100x100", "float32", 40000, false), "register")
    failed = failed + um_check(register(m, "test_array", "100x100", "float32", 40000, false), "register bestaand id")
    checks = 4
    let st: *UltraStats = get_stats(m)
    failed = failed + um_check(st.total_arrays == 1, "total_arrays na register")
    checks = checks + 1
    let i: int64 = 0
    while i < 150 {
        record_access(m, "test_array")
        i = i + 1
    }
    failed = failed + um_check(access_count(m, "test_array") == 150, "access_count 150")
    failed = failed + um_check(temperature_of(m, "test_array") == TEMP_HOTTEST, "temperatuur HOTTEST na 150 toegangen")
    st = get_stats(m)
    failed = failed + um_check(st.working_set_size == 1, "working_set_size 1")
    failed = failed + um_check(access_time(m, "test_array", 7) > 0 && access_time(m, "test_array", 8) == -1, "toegangsgeschiedenis ring van 8")
    checks = checks + 4
    failed = failed + um_check(get(m, "nope") == 0, "get onbekend id = 0")
    failed = failed + um_check(record_access(m, "nope") == false, "record_access onbekend id = false")
    failed = failed + um_check(get(m, "test_array") == 0, "get zonder blok op schijf = 0")
    checks = checks + 3

    let src: int64 = um_fill_block(4096)
    failed = failed + um_check(save_to_disk(m, "test_array", src, 4096), "save_to_disk")
    checks = checks + 1
    let d1: int64 = get(m, "test_array")
    failed = failed + um_check(um_block_ok(d1, 4096), "get leest blok van schijf")
    st = get_stats(m)
    failed = failed + um_check(st.disk_hits == 1 && st.mmap_cache_count == 1, "schijftreffer komt in mmap")
    checks = checks + 2
    let d2: int64 = get(m, "test_array")
    st = get_stats(m)
    failed = failed + um_check(d2 == d1 && st.mmap_hits == 1 && st.ram_cache_count == 1 && st.mmap_cache_count == 0, "mmap naar RAM gepromoot")
    checks = checks + 1
    let d3: int64 = get(m, "test_array")
    st = get_stats(m)
    failed = failed + um_check(d3 == d1 && st.ram_hits == 1 && st.gpu_hits == 0, "RAM-treffer")
    failed = failed + um_check(st.promotions == 2, "promoties na RAM naar GPU (1 naar RAM + 1 naar GPU)")
    checks = checks + 2
    let d4: int64 = get(m, "test_array")
    st = get_stats(m)
    failed = failed + um_check(d4 == d1 && st.gpu_hits == 1, "GPU-treffer")
    checks = checks + 1
    shutdown(m)
    st = get_stats(m)
    failed = failed + um_check(st.gpu_hits == 1 && st.ram_cache_count == 0 && st.mmap_cache_count == 0 && st.total_arrays == 1, "shutdown leegt geheugentiers")
    failed = failed + um_check(remove(m, "test_array"), "remove")
    st = get_stats(m)
    failed = failed + um_check(st.total_arrays == 0, "total_arrays na remove")
    failed = failed + um_check(get(m, "test_array") == 0, "get na remove = 0")
    checks = checks + 4

    // Scenario 2: LRU-evictie in RAM (twee blokken van 40000 in een cache van 50000)
    let cfg2: *Config = default_config()
    cfg2.ram_cache_size = 50000
    cfg2.enable_gpu = 0
    let m2: *UltraMemoryManager = new_with_capacity(cfg2, 16)
    failed = failed + um_check(set_disk_path(m2, dir), "set_disk_path manager 2")
    failed = failed + um_check(register(m2, "a", "200x200", "u8", 40000, false) && register(m2, "b", "200x200", "u8", 40000, false), "register a en b")
    checks = checks + 2
    let pa: int64 = um_fill_block(40000)
    let pb: int64 = um_fill_block(40000)
    failed = failed + um_check(save_to_disk(m2, "a", pa, 40000) && save_to_disk(m2, "b", pb, 40000), "save a en b")
    checks = checks + 1
    let ra: int64 = get(m2, "a")
    let rb: int64 = get(m2, "b")
    failed = failed + um_check(um_block_ok(ra, 40000) && um_block_ok(rb, 40000), "a en b van schijf in mmap")
    checks = checks + 1
    let k: int64 = 0
    while k < 150 {
        record_access(m2, "a")
        k = k + 1
    }
    sleep_ms(5)
    k = 0
    while k < 150 {
        record_access(m2, "b")
        k = k + 1
    }
    let x1: int64 = get(m2, "a")
    sleep_ms(5)
    let x2: int64 = get(m2, "b")
    st = get_stats(m2)
    failed = failed + um_check(um_block_ok(x1, 40000) && um_block_ok(x2, 40000), "get a en b na opwarmen")
    failed = failed + um_check(st.evictions == 1 && st.ram_cache_count == 1 && st.mmap_cache_count == 1, "a ge-evict naar mmap toen b naar RAM ging")
    failed = failed + um_check(st.promotions == 2, "twee promoties naar RAM")
    checks = checks + 3
    remove(m2, "a")
    remove(m2, "b")

    // Scenario 3: een blok groter dan de RAM-cache (de bron lusste hier oneindig)
    let cfg3: *Config = default_config()
    cfg3.ram_cache_size = 100
    cfg3.enable_gpu = 0
    let m3: *UltraMemoryManager = new(cfg3)
    failed = failed + um_check(set_disk_path(m3, dir), "set_disk_path manager 3")
    failed = failed + um_check(register(m3, "big", "1", "u8", 40000, false), "register big")
    checks = checks + 2
    let pbig: int64 = um_fill_block(40000)
    save_to_disk(m3, "big", pbig, 40000)
    k = 0
    while k < 150 {
        record_access(m3, "big")
        k = k + 1
    }
    let y1: int64 = get(m3, "big")
    let y2: int64 = get(m3, "big")
    st = get_stats(m3)
    failed = failed + um_check(um_block_ok(y1, 40000) && y2 == y1 && st.ram_cache_count == 1 && st.evictions == 0, "blok groter dan de cache komt in RAM zonder lus")
    checks = checks + 1
    remove(m3, "big")

    // Scenario 4: volle tabel
    let m4: *UltraMemoryManager = new_with_capacity(cfg3, 1)
    failed = failed + um_check(register(m4, "x", "1", "u8", 8, false) && register(m4, "y", "1", "u8", 8, false) == false, "volle tabel weigert")
    failed = failed + um_check(register(m4, "z", "1", "u8", -1, false) == false, "negatieve grootte geweigerd")
    checks = checks + 2

    __builtin_file_delete_directory(dir)
    print("ultra_memory_manager.nc: checks ")
    print(checks)
    print("ultra_memory_manager.nc: gefaald ")
    print(failed)
    if failed == 0 {
        print("[OK] ultra_memory_manager.nc tests passed")
    }
    return checks
}
