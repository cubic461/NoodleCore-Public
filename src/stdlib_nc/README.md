# stdlib_nc/ - NoodleCore Standard Library

## Implementatie Strategie

NoodleCore volgt de visie: *"Diverse talen laten draaien, dan in .NC nabouwen en verbeteren."*

Daarom hebben sommige modules **twee implementaties**:

| Type | Beschrijving | Naamgeving |
|------|--------------|------------|
| **Native** | Pure .NC, compileert naar native binary | `module.nc` |
| **FFI** | Wrapper naar externe library/Python | `module_ffi.nc` |

## SIMD (TICKET-252)

| Bestand | Implementatie | Backend | Gebruik |
|---------|---------------|---------|---------|
| `simd.nc` | Native .NC | LLVM auto-vectorization | Native compilatie, portable |
| `simd_ffi.nc` | FFI wrapper | simd.dll (AVX2) | Interpreter, directe hardware access |

**Aanbeveling:**
- Native compilatie → `use "simd.nc"`
- Python interpreter → `use "simd_ffi.nc"`

## Threading (TICKET-253)

| Bestand | Implementatie | Backend | Gebruik |
|---------|---------------|---------|---------|
| `thread.nc` | Native .NC | pthread/Win32 threads | Native compilatie, portable |
| `thread_ffi.nc` | FFI wrapper | Python threading | Interpreter, Python ecosystem |

**Aanbeveling:**
- Native compilatie → `use "thread.nc"`
- Python interpreter → `use "thread_ffi.nc"`

## Module Index

### Core
- `types.nc` - Core types
- `memory.nc` - Memory management
- `gc.nc` - Garbage collector
- `ffi.nc` - Foreign function interface
- `errors.nc` - Error handling

### Collections
- `array.nc` - Dynamic arrays
- `map.nc` - Hash maps
- `set.nc` - Sets
- `string.nc` - String operations

### I/O
- `io.nc` - Input/output
- `file.nc` - File operations
- `network.nc` - Networking

### Math
- `math.nc` - Mathematical functions
- `simd.nc` - SIMD vectors (native)
- `simd_ffi.nc` - SIMD vectors (FFI)

### Concurrency
- `thread.nc` - Threading (native)
- `thread_ffi.nc` - Threading (FFI)
- `async.nc` - Async/await

### Data
- `json.nc` - JSON parsing
- `gql.nc` - GraphQL
- `redis.nc` - Redis client
- `mqtt.nc` - MQTT client

### Database
- `noodledb.nc` - NoodleDB native database

## Status

| Module | Native | FFI | Status |
|--------|--------|-----|--------|
| SIMD | ✅ `simd.nc` | ✅ `simd_ffi.nc` | DONE (TICKET-252) |
| Threading | ✅ `thread.nc` | ✅ `thread_ffi.nc` | DONE (TICKET-253) |
| GC | ✅ `gc.nc` | - | DONE |
| FFI | ✅ `ffi.nc` | - | DONE |
| Async | ✅ `async.nc` | - | DONE |

---

*Laatst bijgewerkt: 2026-03-08 17:37*
