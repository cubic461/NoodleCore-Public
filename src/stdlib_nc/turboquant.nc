// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// ============================================================
// turboquant.nc — TurboQuant Vector Search voor NoodleDB
// ============================================================
//
// Implementeert TurboQuant technieken (geport vanuit TurboVec POC):
// 1. Random rotatie → uniforme Gaussische distributie per dimensie
// 2. Lloyd-Max quantisatie (4-bit default, 2/3-bit mogelijk)
// 3. Blocked memory layout (32 vectors per block)
// 4. LUT-based scoring (decompressie-vrij dot product)
//
// Integratie: nieuwe VectorSearch query type voor NoodleDB.
// Backends: kan als TensorBackend extension fungeren.
//
// Gebaseerd op: github.com/RyanCodrai/turbovec
// POC resultaten (bouwmachine Pro, AVX-512): 4-bit = 8× compressie, 83% recall, 6× sneller
// ============================================================

import math_ext
import stdlib

// ============================================================
// Constants
// ============================================================

const BLOCK_SIZE: int = 32       // Vectors per block (SIMD-vriendelijk)
const DEFAULT_BITS: int = 4      // 4-bit = 16 levels, beste recall/compressie ratio
const DEFAULT_SEED: int = 42     // Reproduceerbare rotatie matrix

// ============================================================
// TurboQuantConfig — configuratie voor de index
// ============================================================

struct TurboQuantConfig {
    dim: int           // Vector dimensionaliteit (bijv. 768 of 1536)
    bits: int          // Bits per dimensie (2, 3, of 4)
    block_size: int    // Vectors per block
    seed: int          // Random seed voor rotatie matrix
}

// ============================================================
// TurboQuantIndex — hoofdstructuur
// ============================================================

class TurboQuantIndex {
    // Configuratie
    dim: int
    bits: int
    n_levels: int       // 2^bits (16 voor 4-bit)
    block_size: int

    // Rotatie matrix (dim x dim)
    rotation: List[List[float]]

    // Lloyd-Max grenzen per dimensie (n_levels - 1 boundaries per dim)
    // Opgeslagen als flat array: dim * (n_levels - 1)
    bounds: List[float]

    // Gequantiseerde codes — blocked layout
    // codes[block_idx][dim_idx][vec_in_block] = quantization level (0..15)
    // Opgeslagen als flat array voor cache locality
    codes: List[int]    // Elke entry = quantization level (0..15)

    // Vector norms (opgeslagen vóór normalisatie)
    norms: List[float]

    // Aantal opgeslagen vectors
    n_vectors: int

    // Aantal blocks
    n_blocks: int

    // Logger
    verbose: bool

    // ========================================================
    // Init
    // ========================================================

    fn init(self, dim: int, bits: int = 4, verbose: bool = false) {
        self.dim = dim
        self.bits = bits
        self.n_levels = 1
        for i = 0; i < bits; i = i + 1 {
            self.n_levels = self.n_levels * 2
        }
        self.block_size = BLOCK_SIZE
        self.n_vectors = 0
        self.n_blocks = 0
        self.verbose = verbose
        self.norms = []
        self.codes = []

        // Genereer rotatie matrix (seeded random, dan orthogonaliseer)
        self.rotation = self.gen_rotation(dim, DEFAULT_SEED)

        // Lloyd-Max bounds — init leeg, wordt gevuld bij eerste add()
        self.bounds = []

        if self.verbose {
            print("TurboQuantIndex: dim=" + to_string(dim) + " bits=" + to_string(bits) +
                  " n_levels=" + to_string(self.n_levels))
        }
    }

    // ========================================================
    // Random rotatie matrix generatie
    // ========================================================
    // Genereer een dim x dim random matrix, orthogonaliseer via
    // Gram-Schmidt. Dit forceert uniforme Gaussische distributie
    // na rotatie, wat Lloyd-Max quantisatie effectief maakt.

    fn gen_rotation(self, dim: int, seed: int): List[List[float]] {
        // Seeded random number generator (LCG)
        let state: int = seed
        let rng_max: int = 2147483647
        let rng_a: int = 16807

        // Genereer random matrix
        let matrix: List[List[float]] = []
        for i = 0; i < dim; i = i + 1 {
            let row: List[float] = []
            for j = 0; j < dim; j = j + 1 {
                state = (state * rng_a) % rng_max
                let val: float = to_float(state) / to_float(rng_max) - 0.5
                row = push(row, val * 2.0)  // Range [-1, 1]
            }
            matrix = push(matrix, row)
        }

        // Gram-Schmidt orthogonalisatie
        // Voor elke rij: trek projectie op alle vorige rijen af, normaliseer
        for i = 0; i < dim; i = i + 1 {
            // Trek projecties af
            for j = 0; j < i; j = j + 1 {
                let dot: float = 0.0
                for k = 0; k < dim; k = k + 1 {
                    dot = dot + matrix[i][k] * matrix[j][k]
                }
                for k = 0; k < dim; k = k + 1 {
                    matrix[i][k] = matrix[i][k] - dot * matrix[j][k]
                }
            }
            // Normaliseer
            let norm: float = 0.0
            for k = 0; k < dim; k = k + 1 {
                norm = norm + matrix[i][k] * matrix[i][k]
            }
            norm = sqrt(norm)
            if norm > 0.0001 {
                for k = 0; k < dim; k = k + 1 {
                    matrix[i][k] = matrix[i][k] / norm
                }
            }
        }

        return matrix
    }

    // ========================================================
    // Vector rotatie toepassen
    // ========================================================

    fn rotate(self, vec: List[float]): List[float]] {
        let result: List[float] = []
        for i = 0; i < self.dim; i = i + 1 {
            let sum: float = 0.0
            for j = 0; j < self.dim; j = j + 1 {
                sum = sum + self.rotation[i][j] * vec[j]
            }
            result = push(result, sum)
        }
        return result
    }

    // ========================================================
    // Lloyd-Max calibratie
    // ========================================================
    // Calibreer quantisatie grenzen op een batch rotated vectors.
    // Voor 4-bit: 15 grenzen per dimensie, verdeeld over [min, max].
    // Dit is de "data-aware" calibratie stap.

    fn calibrate(self, vectors: List[List[float]]) {
        if len(vectors) == 0 {
            return
        }

        // Roteer alle vectors
        let rotated: List[List[float]] = []
        for i = 0; i < len(vectors); i = i + 1 {
            let r: List[float] = self.rotate(vectors[i])
            rotated = push(rotated, r)
        }

        // Per dimensie: vind min en max
        let mins: List[float] = []
        let maxs: List[float] = []
        for d = 0; d < self.dim; d = d + 1 {
            let mn: float = rotated[0][d]
            let mx: float = rotated[0][d]
            for i = 1; i < len(rotated); i = i + 1 {
                if rotated[i][d] < mn {
                    mn = rotated[i][d]
                }
                if rotated[i][d] > mx {
                    mx = rotated[i][d]
                }
            }
            mins = push(mins, mn)
            maxs = push(maxs, mx)
        }

        // Bereken uniforme grenzen (n_levels - 1 per dimensie)
        // Echte Lloyd-Max zou iteratief optimale grenzen zoeken,
        // maar uniforme grenzen op [min, max] zijn een goede start
        // en geen trainingsdata nodig voor iteratie.
        self.bounds = []
        for d = 0; d < self.dim; d = d + 1 {
            let range: float = maxs[d] - mins[d]
            if range < 0.0001 {
                range = 1.0  // Vermijd deling door nul
            }
            let step: float = range / to_float(self.n_levels)
            for b = 1; b < self.n_levels; b = b + 1 {
                self.bounds = push(self.bounds, mins[d] + step * to_float(b))
            }
        }

        if self.verbose {
            print("Lloyd-Max calibrated: " + to_string(len(self.bounds)) + " bounds")
        }
    }

    // ========================================================
    // Enkele vector quantiseren
    // ========================================================

    fn quantize(self, vec: List[float]): List[int] {
        // Roteer
        let rotated: List[float] = self.rotate(vec)

        // Quantiseer elke dimensie
        let codes: List[int] = []
        for d = 0; d < self.dim; d = d + 1 {
            let level: int = 0
            let bound_base: int = d * (self.n_levels - 1)
            for b = 0; b < self.n_levels - 1; b = b + 1 {
                if rotated[d] >= self.bounds[bound_base + b] {
                    level = b + 1
                }
            }
            codes = push(codes, level)
        }
        return codes
    }

    // ========================================================
    // Add — vectors toevoegen aan de index
    // ========================================================

    fn add(self, vectors: List[List[float]]) {
        // Als bounds nog leeg zijn, calibreer dan nu
        if len(self.bounds) == 0 {
            self.calibrate(vectors)
        }

        // Quantiseer elke vector en voeg toe
        for i = 0; i < len(vectors); i = i + 1 {
            // Bereken en sla norm op
            let norm: float = 0.0
            for d = 0; d < self.dim; d = d + 1 {
                norm = norm + vectors[i][d] * vectors[i][d]
            }
            norm = sqrt(norm)
            self.norms = push(self.norms, norm)

            // Normaliseer
            let normalized: List[float] = []
            if norm > 0.0001 {
                for d = 0; d < self.dim; d = d + 1 {
                    normalized = push(normalized, vectors[i][d] / norm)
                }
            } else {
                normalized = vectors[i]
            }

            // Quantiseer
            let q: List[int] = self.quantize(normalized)

            // Voeg codes toe aan flat array (blocked layout komt later)
            for d = 0; d < self.dim; d = d + 1 {
                self.codes = push(self.codes, q[d])
            }

            self.n_vectors = self.n_vectors + 1
        }

        // Herbereken blocks
        self.n_blocks = (self.n_vectors + self.block_size - 1) / self.block_size

        if self.verbose {
            print("Added " + to_string(len(vectors)) + " vectors, total: " + to_string(self.n_vectors))
        }
    }

    // ========================================================
    // Prepare — warm up caches, optimaliseer layout
    // ========================================================

    fn prepare(self) {
        // In een vollere implementatie zou dit de blocked layout
        // optimaliseren (codes herschikken per block van 32).
        // Voor nu zijn codes al in volgorde opgeslagen.
        if self.verbose {
            print("Prepared: " + to_string(self.n_vectors) + " vectors in " +
                  to_string(self.n_blocks) + " blocks")
        }
    }

    // ========================================================
    // Search — top-k search met LUT-based scoring
    // ========================================================
    // Dit is de kern van TurboQuant. In plaats van elke vector
    // te decomprimeren naar float en dan dot product te doen,
    // bouwen we een lookup table per query:
    //
    // Voor elke dimensie d en quantization level l:
    //   lut[d][l] = rotated_query[d] * dequant(l)
    //
    // Dan is score(vec_i) = sum over d of lut[d][codes[i][d]]
    //
    // Dit is een simpele array index operatie die LLVM autovec
    // (OPT-004) kan optimaliseren.

    fn search(self, query: List[float], k: int): List[int] {
        if self.n_vectors == 0 {
            return []
        }

        // Normaliseer query
        let qnorm: float = 0.0
        for d = 0; d < self.dim; d = d + 1 {
            qnorm = qnorm + query[d] * query[d]
        }
        qnorm = sqrt(qnorm)
        let q: List[float] = []
        if qnorm > 0.0001 {
            for d = 0; d < self.dim; d = d + 1 {
                q = push(q, query[d] / qnorm)
            }
        } else {
            q = query
        }

        // Roteer query
        let rq: List[float] = self.rotate(q)

        // Bouw LUT: voor elke dimensie, voor elk level, de contribution
        // lut[d * n_levels + level] = rq[d] * dequant(level, d)
        let lut: List[float] = []
        for d = 0; d < self.dim; d = d + 1 {
            // Dequantize function: bepaal de float waarde van elk level
            let bound_base: int = d * (self.n_levels - 1)
            for level = 0; level < self.n_levels; level = level + 1 {
                // Dequant: midden van elk level interval
                let lower: float = 0.0
                let upper: float = 0.0
                if level == 0 {
                    lower = -100.0  // Practische lower bound
                    upper = self.bounds[bound_base]
                } else if level == self.n_levels - 1 {
                    lower = self.bounds[bound_base + level - 1]
                    upper = 100.0
                } else {
                    lower = self.bounds[bound_base + level - 1]
                    upper = self.bounds[bound_base + level]
                }
                let midpoint: float = (lower + upper) / 2.0
                let contribution: float = rq[d] * midpoint
                lut = push(lut, contribution)
            }
        }

        // Score alle vectors
        let scores: List[float] = []
        for i = 0; i < self.n_vectors; i = i + 1 {
            let score: float = 0.0
            let code_base: int = i * self.dim
            for d = 0; d < self.dim; d = d + 1 {
                let level: int = self.codes[code_base + d]
                score = score + lut[d * self.n_levels + level]
            }
            // Vermenigvuldig met opgeslagen norm
            score = score * self.norms[i]
            scores = push(scores, score)
        }

        // Top-k selectie (simple selection sort)
        let result_ids: List[int] = []
        let used: List[bool] = []
        for i = 0; i < self.n_vectors; i = i + 1 {
            used = push(used, false)
        }

        let actual_k: int = k
        if actual_k > self.n_vectors {
            actual_k = self.n_vectors
        }

        for rank = 0; rank < actual_k; rank = rank + 1 {
            let best_idx: int = -1
            let best_score: float = -1e30
            for i = 0; i < self.n_vectors; i = i + 1 {
                if not used[i] and scores[i] > best_score {
                    best_score = scores[i]
                    best_idx = i
                }
            }
            if best_idx >= 0 {
                result_ids = push(result_ids, best_idx)
                used[best_idx] = true
            }
        }

        return result_ids
    }

    // ========================================================
    // Memory usage schatten
    // ========================================================

    fn memory_usage_bytes(self): int {
        // Codes: n_vectors * dim entries, elke 1 byte (praktisch)
        let codes_bytes: int = self.n_vectors * self.dim
        // Norms: n_vectors * 4 bytes (float32)
        let norms_bytes: int = self.n_vectors * 4
        // Bounds: dim * (n_levels - 1) * 4 bytes
        let bounds_bytes: int = self.dim * (self.n_levels - 1) * 4
        // Rotation: dim * dim * 4 bytes
        let rotation_bytes: int = self.dim * self.dim * 4
        return codes_bytes + norms_bytes + bounds_bytes + rotation_bytes
    }

    // ========================================================
    // Stats print
    // ========================================================

    fn print_stats(self) {
        print("=== TurboQuantIndex Stats ===")
        print("Dimensions: " + to_string(self.dim))
        print("Bits: " + to_string(self.bits) + " (" + to_string(self.n_levels) + " levels)")
        print("Vectors: " + to_string(self.n_vectors))
        print("Blocks: " + to_string(self.n_blocks))
        print("Memory: " + to_string(self.memory_usage_bytes()) + " bytes")
        let f32_bytes: int = self.n_vectors * self.dim * 4
        if f32_bytes > 0 {
            let ratio: float = to_float(f32_bytes) / to_float(self.memory_usage_bytes())
            print("F32 equivalent: " + to_string(f32_bytes) + " bytes")
            print("Compression ratio: " + to_string(ratio) + "x")
        }
    }
}

// ============================================================
// Helper: push (voeg toe aan list, return nieuwe list)
// ============================================================
// NC heeft List.append() maar we gebruiken een helper voor
// functionele stijl die goed compileert.

pub fn push(list: List[int], val: int): List[int] {
    list.append(val)
    return list
}

fn push(list: List[float], val: float): List[float] {
    list.append(val)
    return list
}

fn push(list: List[bool], val: bool): List[bool] {
    list.append(val)
    return list
}

fn push(list: List[List[float]], val: List[float]): List[List[float]] {
    list.append(val)
    return list
}

fn push(list: List[int], val_id: int): List[int] {
    list.append(val_id)
    return list
}
