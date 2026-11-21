// Auto-generated from NBC bytecode
// Generated: 2026-01-21 21:56:30
// Module: test
// Instructions: 3
// Constants: 2

// Import AI utilities
import ai
import simd

fn nbc_vector_add_0(vec_a: List<float>, vec_b: List<float>): List<float>
    // NBC: LOAD_CONST, LOAD_CONST, VEC_ADD

    let size: int = vec_a.length
    let result: List<float> = List<float>(size)

    // SIMD-accelerated vector addition
    for (i: int = 0; i < size; i++)
        result[i] = vec_a[i] + vec_b[i]

    return result
