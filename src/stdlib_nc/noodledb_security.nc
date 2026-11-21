// noodledb_security.nc — intern: Security (encryption, RBAC, RLS, audit)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// NC-native security layer voor NDB. Volgt het CDC-patroon: int64 handles
// i.p.v. cross-module struct pointers, raw primitives via extern fn.
//
// Features (fase 1):
//   1. RBAC — users met password hash (PBKDF2-SHA256 via C shim),
//      roles (admin/operator/readonly), per-table permissions
//      (SELECT/INSERT/UPDATE/DELETE bitflags)
//   2. AUTH — ndb_sec_login(user, pass) -> session token;
//      ndb_sec_set_current_user(id) voor de executor gates
//   3. RLS — row-level security policies per tabel:
//      tenant_id column moet == current tenant
//   4. AUDIT — ring buffer met login/denied/write events
//   5. PRAGMA security = 0|1 — master switch (default UIT, net als
//      jit/gpu: opt-in)
//
// SQL syntax (intern fase 2 — SEC dispatcher in de executor):
//   PRAGMA security = 1
//   SEC CREATE USER name PASS 'pass' ROLE admin|operator|readonly
//   SEC LOGIN name PASS 'pass'  /  SEC LOGOUT  /  SEC WHOAMI
//   SEC GRANT SELECT[(col,col)]|INSERT|UPDATE|DELETE|ALL ON table TO user
//   SEC REVOKE perm ON table FROM user
//   SEC CREATE RLS POLICY ON table COLUMN col EQUALS n [OF [ROLE] r]
//   SEC DROP RLS POLICY ON table [OF [ROLE] r]
//   SEC CREATE MASK ON table COLUMN col [FOR role] MODE null|redact|hash
//   SEC DROP MASK ON table COLUMN col [FOR role]
//
// Design notes:
//   - Default = permissive: als security uit staat of geen user ingelogd,
//     zijn alle queries toegestaan (bestaande tests breken niet).
//   - Executor gates: ndb_sec_can_read(table), ndb_sec_can_write(table),
//     ndb_sec_can_ddl() — 1 call per statement, O(1) als security uit is.
//   - RLS filter: ndb_sec_rls_allows(table, row) — alleen gecalled als
//     security aanstaat EN er een RLS-policy bestaat voor de tabel.
//   - Audit events: zelfde ring-structuur als CDC (evict oudste).
//   - Crypto primitives: ndb_sec.c C-shim (CommonCrypto, libSystem).

extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn string_dup_len(src: *int8, len: int64) -> *int8
extern fn string_n_equals(a: *int8, b: *int8, len: int64) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> int64
extern fn nc_strlen(s: *int8) -> int64

// C shim (ndb_security.c — CommonCrypto)
extern fn ndb_sec_pbkdf2_sha256(pw: int64, pw_len: int64,
                                salt: int64, salt_len: int64,
                                iterations: int64, out32: int64) -> int64
extern fn ndb_sec_sha256(data: int64, data_len: int64, out32: int64) -> int64
extern fn ndb_sec_aes_encrypt(key: int64, iv: int64, data: int64, data_len: int64,
                              out: int64, out_cap: int64) -> int64
extern fn ndb_sec_aes_decrypt(key: int64, iv: int64, data: int64, data_len: int64,
                              out: int64, out_cap: int64) -> int64
extern fn ndb_sec_random_bytes(buf: int64, n: int64) -> int64

// ========================================
// CONSTANTS
// ========================================

// Permission bits
let SEC_PERM_SELECT: int64 = 1
let SEC_PERM_INSERT: int64 = 2
let SEC_PERM_UPDATE: int64 = 4
let SEC_PERM_DELETE: int64 = 8
let SEC_PERM_ALL: int64 = 15

// Role ids
let SEC_ROLE_NONE: int64 = 0
let SEC_ROLE_READONLY: int64 = 1
let SEC_ROLE_OPERATOR: int64 = 2
let SEC_ROLE_ADMIN: int64 = 3

// Audit event types
let SEC_AUDIT_LOGIN_OK: int64 = 1
let SEC_AUDIT_LOGIN_FAIL: int64 = 2
let SEC_AUDIT_DENIED: int64 =  3
let SEC_AUDIT_WRITE: int64 =   4
let SEC_AUDIT_DDL: int64 =     5
let SEC_AUDIT_LOGOUT: int64 =  6

let SEC_MAX_USERS: int64 = 32
let SEC_MAX_TABLE_PERMS: int64 = 128
let SEC_MAX_RLS_POLICIES: int64 = 64
let SEC_AUDIT_RING_SIZE: int64 = 256
let SEC_MAX_COL_MASKS: int64 = 64
let SEC_MAX_COL_SCOPE: int64 = 16

// intern fase 2: mask modes
let SEC_MASK_NULL: int64 = 1
let SEC_MASK_REDACT: int64 = 2
let SEC_MASK_HASH: int64 = 3

// PBKDF2 iterations (production-waarde; tests gebruiken lagere via arg)
let SEC_PBKDF2_ITER: int64 = 100000

// ========================================
// DATA STRUCTURES
// ========================================

type SecUser = struct {
    id: int64,
    name: *int8,          // owned
    name_len: int64,
    pw_salt: *int8,       // owned, 16 bytes
    pw_hash: *int8,       // owned, 32 bytes PBKDF2 output
    pw_iter: int64,       // iterations gebruikt bij hash (login moet matchen)
    role: int64,          // SEC_ROLE_*
    active: int64,
}

type SecTablePerm = struct {
    table: *int8,         // owned
    table_len: int64,
    user_id: int64,
    perms: int64,         // SEC_PERM_* bitmask
    // intern fase 2: column-scope bij SELECT-grants.
    // col_scope_ptr = int64-array met column-name pointers (module-owned
    // dups), col_scope_len = aantal, col_scope_owned = 1 als de array
    // zelf gealloc'd is. cols_all = 1 -> volledige tabel (default; alleen
    // expliciet ingevuld bij SEC GRANT SELECT(...) om geheugen te sparen).
    col_scope_ptr: int64,
    col_scope_len: int64,
    col_scope_owned: int64,
    cols_all: int64,
}

type SecRlsPolicy = struct {
    table: *int8,         // owned
    table_len: int64,
    column: *int8,        // owned
    column_len: int64,
    role: int64,          // policy geldt voor deze role (SEC_ROLE_NONE = alle)
    tenant_val: int64,    // vereiste kolomwaarde
}

type SecAuditEvent = struct {
    event_type: int64,
    user_id: int64,
    detail: *int8,        // owned (bv. table naam of user naam)
    detail_len: int64,
    seq: int64,
}

// intern fase 2: column-level mask. Geldt voor role (SEC_ROLE_NONE = alle
// niet-admin rollen). Admin ziet nooit masks. Modes:
//   1 = null    -> waarde wordt SQL NULL (0)
//   2 = redact  -> waarde wordt static "***" string
//   3 = hash    -> waarde wordt decimal SHA-256(collumn) hash-code (int64)
type SecColMask = struct {
    table: *int8,        // owned
    table_len: int64,
    column: *int8,       // owned
    column_len: int64,
    role: int64,         // SEC_ROLE_NONE = alle niet-admin
    mode: int64,         // SEC_MASK_*
}

// ========================================
// GLOBAL STATE
// ========================================

let g_sec_enabled: int64 = 0
let g_sec_users: *SecUser = null_ptr()
let g_sec_num_users: int64 = 0
let g_sec_next_user_id: int64 = 1

let g_sec_perms: *SecTablePerm = null_ptr()
let g_sec_num_perms: int64 = 0

let g_sec_rls: *SecRlsPolicy = null_ptr()
let g_sec_num_rls: int64 = 0

// intern fase 2: column masks
let g_sec_masks: *SecColMask = null_ptr()
let g_sec_num_masks: int64 = 0

// intern fix: generatie-teller. Elke security-state mutatie (login/logout/
// grant/revoke/rls add-remove/reset/enable) verhoogt deze. De executor
// RLS-cache (exec_rls_check) neemt hem op in de cache-key zodat verlopen
// entries nooit hergebruikt worden over sessie-/policy-wissels heen.
let g_sec_generation: int64 = 0

let g_sec_audit: *SecAuditEvent = null_ptr()
let g_sec_audit_head: int64 = 0
let g_sec_audit_count: int64 = 0
let g_sec_audit_seq: int64 = 0

// Current session
let g_sec_current_user_id: int64 = 0   // 0 = superuser/anonymous (permissive)
let g_sec_current_role: int64 = SEC_ROLE_ADMIN  // anonymous erft admin (permissive)
let g_sec_login_count: int64 = 0
let g_sec_denied_count: int64 = 0

// intern: PBKDF2-key-cache — herderivatie van dezelfde passphrase (100k
// iter = ~40ms) skippen bij herhaalde save/load. Cache-key = SHA-256 van
// passphrase; bewaart salt + derived key (32B). Cache-invalidatie: reset
// of andere passphrase. De key blijft ALLEEN in memory (nooit op schijf).
let g_sec_kc_valid: int64 = 0
let g_sec_kc_salt: int64 = 0       // 16 bytes alloc'd
let g_sec_kc_key: int64 = 0        // 32 bytes alloc'd
let g_sec_kc_hash: int64 = 0       // 32 bytes SHA-256(passphrase)

// Deriveer AES-key met cache, SAVE-pad: cache-hit op passphrase-hash is
// voldoende — salt mag hergebruikt worden want elke save trekt een verse
// CSPRNG-IV. Kopieert salt+key naar CALLER-gebufferde alloc's (caller
// blijft eigenaar en free't zoals voorheen). Return 0 = OK, negatief = fout.
fn ndb_sec_derive_cached(pass: int64, pass_len: int64,
                         out_salt: int64, out_key: int64) -> int64 {
    // Passphrase-hash als cache-key
    let ph: int64 = noodle_alloc(32)
    if ndb_sec_sha256(pass, pass_len, ph) != 0 {
        noodle_free(ph)
        return 0 - 1
    }
    // Cache-hit?
    if g_sec_kc_valid == 1 {
        let hit: int64 = 1
        let i: int64 = 0
        while i < 32 {
            if ndb_byte_get(ph, i) != ndb_byte_get(g_sec_kc_hash, i) { hit = 0 }
            i = i + 1
        }
        if hit == 1 {
            let j: int64 = 0
            while j < 16 {
                ndb_byte_set(out_salt, j, ndb_byte_get(g_sec_kc_salt, j))
                j = j + 1
            }
            let k: int64 = 0
            while k < 32 {
                ndb_byte_set(out_key, k, ndb_byte_get(g_sec_kc_key, k))
                k = k + 1
            }
            noodle_free(ph)
            return 0
        }
        // Andere passphrase: cache wissen (incl. oude key-wipe)
        ndb_sec_wipe(g_sec_kc_key, 32)
        noodle_free(g_sec_kc_key)
        noodle_free(g_sec_kc_salt)
        noodle_free(g_sec_kc_hash)
        g_sec_kc_valid = 0
    }
    // Cache-miss: nieuwe salt + derivatie, resultaat naar caller + cache
    if ndb_sec_random_bytes(out_salt, 16) != 0 {
        noodle_free(ph)
        return 0 - 2
    }
    if ndb_sec_pbkdf2_sha256(pass, pass_len, out_salt, 16, 100000, out_key) != 0 {
        noodle_free(ph)
        return 0 - 3
    }
    // Cache vullen met kopieën (cache is eigenaar van zijn buffers)
    let c_salt: int64 = noodle_alloc(16)
    let c_key: int64 = noodle_alloc(32)
    let a: int64 = 0
    while a < 16 {
        ndb_byte_set(c_salt, a, ndb_byte_get(out_salt, a))
        a = a + 1
    }
    let b: int64 = 0
    while b < 32 {
        ndb_byte_set(c_key, b, ndb_byte_get(out_key, b))
        b = b + 1
    }
    g_sec_kc_salt = c_salt
    g_sec_kc_key = c_key
    g_sec_kc_hash = ph
    g_sec_kc_valid = 1
    return 0
}

// Cache vrijgeven (key-wipe) — door ndb_sec_reset.
fn ndb_sec_keycache_free() -> void {
    if g_sec_kc_valid == 1 {
        ndb_sec_wipe(g_sec_kc_key, 32)
        noodle_free(g_sec_kc_key)
        noodle_free(g_sec_kc_salt)
        noodle_free(g_sec_kc_hash)
        g_sec_kc_key = 0
        g_sec_kc_salt = 0
        g_sec_kc_hash = 0
    }
    g_sec_kc_valid = 0
}

// Deriveer AES-key met cache, LOAD-pad: salt komt uit de NDB2-header.
// Cache-hit alléén bij passphrase-hash EN salt-match (file uit een andere
// process-sessie kan een andere salt hebben -> volledige herderivatie).
// Kopieert de key naar de CALLER-buffer (caller blijft eigenaar).
fn ndb_sec_derive_for_salt(pass: int64, pass_len: int64, salt: int64,
                           out_key: int64) -> int64 {
    let ph: int64 = noodle_alloc(32)
    if ndb_sec_sha256(pass, pass_len, ph) != 0 {
        noodle_free(ph)
        return 0 - 1
    }
    if g_sec_kc_valid == 1 {
        let hit: int64 = 1
        let i: int64 = 0
        while i < 32 {
            if ndb_byte_get(ph, i) != ndb_byte_get(g_sec_kc_hash, i) { hit = 0 }
            i = i + 1
        }
        if hit == 1 {
            let j: int64 = 0
            while j < 16 {
                if ndb_byte_get(salt, j) != ndb_byte_get(g_sec_kc_salt, j) { hit = 0 }
                j = j + 1
            }
        }
        if hit == 1 {
            let k: int64 = 0
            while k < 32 {
                ndb_byte_set(out_key, k, ndb_byte_get(g_sec_kc_key, k))
                k = k + 1
            }
            noodle_free(ph)
            return 0
        }
        // pass of salt wijkt af: cache verversen met deze combinatie
        ndb_sec_wipe(g_sec_kc_key, 32)
        noodle_free(g_sec_kc_key)
        noodle_free(g_sec_kc_salt)
        noodle_free(g_sec_kc_hash)
        g_sec_kc_valid = 0
    }
    if ndb_sec_pbkdf2_sha256(pass, pass_len, salt, 16, 100000, out_key) != 0 {
        noodle_free(ph)
        return 0 - 2
    }
    // Cache vullen: kopieer de file-salt zodat volgende loads met zelfde
    // pass+salt direct raken.
    let c_salt: int64 = noodle_alloc(16)
    let c_key: int64 = noodle_alloc(32)
    let a: int64 = 0
    while a < 16 {
        ndb_byte_set(c_salt, a, ndb_byte_get(salt, a))
        a = a + 1
    }
    let b: int64 = 0
    while b < 32 {
        ndb_byte_set(c_key, b, ndb_byte_get(out_key, b))
        b = b + 1
    }
    g_sec_kc_salt = c_salt
    g_sec_kc_key = c_key
    g_sec_kc_hash = ph
    g_sec_kc_valid = 1
    return 0
}

// ========================================
// HELPERS (byte-offset patroon — geen codegen GEP)
// ========================================

fn sec_arr_get(arr: *int64, idx: int64) -> int64 {
    let p: *int64 = ndb_ptr_add_bytes(arr as int64, idx * 8) as *int64
    return p[0]
}

fn sec_arr_set(arr: *int64, idx: int64, val: int64) -> void {
    let p: *int64 = ndb_ptr_add_bytes(arr as int64, idx * 8) as *int64
    p[0] = val
}

// Byte-array compare (niet gebruikt in hot path)
fn sec_byten_eq(a: int64, b: int64, len: int64) -> int64 {
    let i: int64 = 0
    let diff: int64 = 0
    while i < len {
        let x: int64 = ndb_byte_get(a, i)
        let y: int64 = ndb_byte_get(b, i)
        if x != y { diff = 1 }
        i = i + 1
    }
    if diff == 0 { return 1 }
    return 0
}

// Constant-time-ish compare (geen early exit op mismatch)
fn sec_consteq(a: int64, b: int64, len: int64) -> int64 {
    let i: int64 = 0
    let diff: int64 = 0
    while i < len {
        let x: int64 = ndb_byte_get(a, i)
        let y: int64 = ndb_byte_get(b, i)
        if x != y { diff = diff + 1 }
        i = i + 1
    }
    if diff == 0 { return 1 }
    return 0
}

// hex helpers: byte -> 2 hex chars
fn sec_hex_lo(b: int64) -> int64 {
    let n: int64 = b & 15
    if n < 10 { return 48 + n }
    return 87 + n
}

fn sec_hex_hi(b: int64) -> int64 {
    let n: int64 = (b >> 4) & 15
    if n < 10 { return 48 + n }
    return 87 + n
}

fn sec_hex_val(c: int64) -> int64 {
    if c >= 48 && c <= 57 { return c - 48 }
    if c >= 97 && c <= 102 { return c - 87 }
    if c >= 65 && c <= 70 { return c - 55 }
    return -1
}

// ========================================
// LIFECYCLE
// ========================================

pub fn ndb_sec_enable() -> void {
    g_sec_enabled = 1
    g_sec_generation = g_sec_generation + 1
    if g_sec_users == null_ptr() {
        g_sec_users = noodle_alloc(SEC_MAX_USERS * sizeof(SecUser)) as *SecUser
    }
    if g_sec_perms == null_ptr() {
        g_sec_perms = noodle_alloc(SEC_MAX_TABLE_PERMS * sizeof(SecTablePerm)) as *SecTablePerm
    }
    if g_sec_rls == null_ptr() {
        g_sec_rls = noodle_alloc(SEC_MAX_RLS_POLICIES * sizeof(SecRlsPolicy)) as *SecRlsPolicy
    }
    if g_sec_masks == null_ptr() {
        g_sec_masks = noodle_alloc(SEC_MAX_COL_MASKS * sizeof(SecColMask)) as *SecColMask
    }
    if g_sec_audit == null_ptr() {
        g_sec_audit = noodle_alloc(SEC_AUDIT_RING_SIZE * sizeof(SecAuditEvent)) as *SecAuditEvent
    }
}

pub fn ndb_sec_disable() -> void {
    g_sec_enabled = 0
    g_sec_generation = g_sec_generation + 1
}

pub fn ndb_sec_is_enabled() -> int64 {
    return g_sec_enabled
}

// Full reset (tests): geef alles vrij
pub fn ndb_sec_reset() -> void {
    let i: int64 = 0
    while i < g_sec_num_users {
        let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, i * sizeof(SecUser)) as *SecUser
        if u.name != null_ptr() {
            noodle_free(u.name as int64)
            u.name = null_ptr()
        }
        if u.pw_salt != null_ptr() {
            noodle_free(u.pw_salt as int64)
            u.pw_salt = null_ptr()
        }
        if u.pw_hash != null_ptr() {
            noodle_free(u.pw_hash as int64)
            u.pw_hash = null_ptr()
        }
        i = i + 1
    }
    g_sec_num_users = 0

    let j: int64 = 0
    while j < g_sec_num_perms {
        let p: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, j * sizeof(SecTablePerm)) as *SecTablePerm
        if p.table != null_ptr() {
            noodle_free(p.table as int64)
            p.table = null_ptr()
        }
        // intern fase 2: column-scope strings vrijgeven
        if p.col_scope_owned == 1 {
            if p.col_scope_ptr != 0 {
                let ci: int64 = 0
                while ci < p.col_scope_len {
                    let cp: *int64 = ndb_ptr_add_bytes(p.col_scope_ptr, ci * 8)
                    if cp[0] != 0 { noodle_free(cp[0]) }
                    ci = ci + 1
                }
                noodle_free(p.col_scope_ptr)
            }
        }
        p.col_scope_ptr = 0
        p.col_scope_len = 0
        p.col_scope_owned = 0
        p.cols_all = 0
        j = j + 1
    }
    g_sec_num_perms = 0

    let k: int64 = 0
    while k < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, k * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table != null_ptr() {
            noodle_free(r.table as int64)
            r.table = null_ptr()
        }
        if r.column != null_ptr() {
            noodle_free(r.column as int64)
            r.column = null_ptr()
        }
        k = k + 1
    }
    g_sec_num_rls = 0

    // intern fase 2: masks vrijgeven
    let m: int64 = 0
    while m < g_sec_num_masks {
        let mk: *SecColMask = ndb_ptr_add_bytes(g_sec_masks as int64, m * sizeof(SecColMask)) as *SecColMask
        if mk.table != null_ptr() {
            noodle_free(mk.table as int64)
            mk.table = null_ptr()
        }
        if mk.column != null_ptr() {
            noodle_free(mk.column as int64)
            mk.column = null_ptr()
        }
        m = m + 1
    }
    g_sec_num_masks = 0

    // audit ring free
    let a: int64 = 0
    while a < g_sec_audit_count {
        let ev: *SecAuditEvent = ndb_ptr_add_bytes(g_sec_audit as int64, ((g_sec_audit_head + a) % SEC_AUDIT_RING_SIZE) * sizeof(SecAuditEvent)) as *SecAuditEvent
        if ev.detail != null_ptr() {
            noodle_free(ev.detail as int64)
            ev.detail = null_ptr()
        }
        a = a + 1
    }
    g_sec_audit_head = 0
    g_sec_audit_count = 0

    g_sec_enabled = 0
    g_sec_current_user_id = 0
    g_sec_current_role = SEC_ROLE_ADMIN
    g_sec_login_count = 0
    g_sec_denied_count = 0
    g_sec_next_user_id = 1
    g_sec_generation = g_sec_generation + 1
    // intern: PBKDF2-key-cache wissen (key-wipe)
    ndb_sec_keycache_free()
}

// ========================================
// AUDIT RING
// ========================================

fn sec_audit_push(event_type: int64, user_id: int64, detail: *int8, detail_len: int64) -> void {
    if g_sec_audit == null_ptr() { return }
    if g_sec_audit_count == SEC_AUDIT_RING_SIZE {
        let old: *SecAuditEvent = ndb_ptr_add_bytes(g_sec_audit as int64, g_sec_audit_head * sizeof(SecAuditEvent)) as *SecAuditEvent
        if old.detail != null_ptr() {
            noodle_free(old.detail as int64)
            old.detail = null_ptr()
        }
        g_sec_audit_head = (g_sec_audit_head + 1) % SEC_AUDIT_RING_SIZE
        g_sec_audit_count = g_sec_audit_count - 1
    }
    let slot: int64 = (g_sec_audit_head + g_sec_audit_count) % SEC_AUDIT_RING_SIZE
    let ev: *SecAuditEvent = ndb_ptr_add_bytes(g_sec_audit as int64, slot * sizeof(SecAuditEvent)) as *SecAuditEvent
    g_sec_audit_seq = g_sec_audit_seq + 1
    ev.event_type = event_type
    ev.user_id = user_id
    ev.seq = g_sec_audit_seq
    if detail != null_ptr() && detail_len > 0 {
        ev.detail = string_dup_len(detail, detail_len)
        ev.detail_len = detail_len
    } else {
        ev.detail = null_ptr()
        ev.detail_len = 0
    }
    g_sec_audit_count = g_sec_audit_count + 1
}

pub fn ndb_sec_audit_count() -> int64 {
    return g_sec_audit_count
}

pub fn ndb_sec_audit_total() -> int64 {
    return g_sec_audit_seq
}

// Lees event op logical index (0 = oudste). Return event_type, schrijft
// user_id/seq naar out params.
fn ndb_sec_audit_get(idx: int64, out_user: *int64, out_seq: *int64) -> int64 {
    if idx < 0 || idx >= g_sec_audit_count { return 0 }
    let slot: int64 = (g_sec_audit_head + idx) % SEC_AUDIT_RING_SIZE
    let ev: *SecAuditEvent = ndb_ptr_add_bytes(g_sec_audit as int64, slot * sizeof(SecAuditEvent)) as *SecAuditEvent
    if out_user != null_ptr() { out_user[0] = ev.user_id }
    if out_seq != null_ptr() { out_seq[0] = ev.seq }
    return ev.event_type
}

// ========================================
// USERS + AUTH
// ========================================

// Zoek user op naam. Return index of -1.
fn sec_find_user(name: *int8, name_len: int64) -> int64 {
    let i: int64 = 0
    while i < g_sec_num_users {
        let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, i * sizeof(SecUser)) as *SecUser
        if u.name_len == name_len {
            if string_n_equals(u.name, name, name_len) != 0 {
                return i
            }
        }
        i = i + 1
    }
    return -1
}

// Maak user met PBKDF2 hash. Return user_id (>0) of negatief.
pub fn ndb_sec_create_user(name: *int8, name_len: int64,
                       password: *int8, pw_len: int64,
                       iterations: int64, role: int64) -> int64 {
    if g_sec_users == null_ptr() {
        g_sec_users = noodle_alloc(SEC_MAX_USERS * sizeof(SecUser)) as *SecUser
    }
    if name_len <= 0 || pw_len <= 0 { return -1 }
    if g_sec_num_users >= SEC_MAX_USERS { return -2 }
    if sec_find_user(name, name_len) >= 0 { return -3 }  // bestaat al
    if SEC_ROLE_READONLY > role || role > SEC_ROLE_ADMIN { return -4 }

    let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, g_sec_num_users * sizeof(SecUser)) as *SecUser
    u.name = string_dup_len(name, name_len)
    u.name_len = name_len
    u.pw_salt = noodle_alloc(16) as *int8
    u.pw_hash = noodle_alloc(32) as *int8
    if ndb_sec_random_bytes(u.pw_salt as int64, 16) != 0 { return -5 }
    if ndb_sec_pbkdf2_sha256(password as int64, pw_len, u.pw_salt as int64, 16,
                             iterations, u.pw_hash as int64) != 0 { return -6 }
    u.pw_iter = iterations
    u.role = role
    u.active = 1
    u.id = g_sec_next_user_id
    g_sec_next_user_id = g_sec_next_user_id + 1
    g_sec_num_users = g_sec_num_users + 1
    return u.id
}

// Login: verifieer password tegen PBKDF2 hash. Return 1 = OK, 0 = fail.
pub fn ndb_sec_login(name: *int8, name_len: int64, password: *int8, pw_len: int64) -> int64 {
    let idx: int64 = sec_find_user(name, name_len)
    if idx < 0 {
        // intern fix: gefaalde login beëindigt de vorige sessie — een
        // mislukte authenticatie mag nooit de oude sessie laten staan.
        g_sec_current_user_id = 0
        g_sec_current_role = SEC_ROLE_NONE
        g_sec_generation = g_sec_generation + 1
        sec_audit_push(SEC_AUDIT_LOGIN_FAIL, 0, name, name_len)
        return 0
    }
    let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, idx * sizeof(SecUser)) as *SecUser
    if u.active == 0 {
        g_sec_current_user_id = 0
        g_sec_current_role = SEC_ROLE_NONE
        g_sec_generation = g_sec_generation + 1
        sec_audit_push(SEC_AUDIT_LOGIN_FAIL, u.id, name, name_len)
        return 0
    }
    // Verifieer: PBKDF2(password, salt) == stored hash (constant-time cmp)
    let verify: *int8 = noodle_alloc(32) as *int8
    let rc: int64 = ndb_sec_pbkdf2_sha256(password as int64, pw_len, u.pw_salt as int64, 16,
                                          u.pw_iter, verify as int64)
    if rc != 0 {
        noodle_free(verify as int64)
        g_sec_current_user_id = 0
        g_sec_current_role = SEC_ROLE_NONE
        g_sec_generation = g_sec_generation + 1
        sec_audit_push(SEC_AUDIT_LOGIN_FAIL, u.id, name, name_len)
        return 0
    }
    let ok: int64 = sec_consteq(verify as int64, u.pw_hash as int64, 32)
    noodle_free(verify as int64)
    if ok == 1 {
        g_sec_current_user_id = u.id
        g_sec_current_role = u.role
        g_sec_generation = g_sec_generation + 1
        g_sec_login_count = g_sec_login_count + 1
        sec_audit_push(SEC_AUDIT_LOGIN_OK, u.id, name, name_len)
        return 1
    }
    // intern fix: ook bij hash-mismatch de oude sessie clearen.
    g_sec_current_user_id = 0
    g_sec_current_role = SEC_ROLE_NONE
    g_sec_generation = g_sec_generation + 1
    sec_audit_push(SEC_AUDIT_LOGIN_FAIL, u.id, name, name_len)
    return 0
}

// Logout: terug naar permissive anonymous
pub fn ndb_sec_logout() -> void {
    if g_sec_current_user_id != 0 {
        sec_audit_push(SEC_AUDIT_LOGOUT, g_sec_current_user_id, null_ptr(), 0)
    }
    g_sec_current_user_id = 0
    // Anonymous = legacy superuser-pad (zelfde als vóór eerste login): de
    // executor gates laten user_id 0 overal door, en rls_active behandelde
    // ADMIN als "geen policy". Behoud die semantiek na logout.
    g_sec_current_role = SEC_ROLE_ADMIN
    g_sec_generation = g_sec_generation + 1
}

pub fn ndb_sec_current_user_id() -> int64 {
    return g_sec_current_user_id
}

// intern fix: generatie-teller voor de executor RLS-cache-key.
pub fn ndb_sec_generation() -> int64 {
    return g_sec_generation
}

pub fn ndb_sec_current_role() -> int64 {
    return g_sec_current_role
}

pub fn ndb_sec_num_users() -> int64 {
    return g_sec_num_users
}

// User info op index (voor tests/introspectie)
pub fn ndb_sec_user_role_at(idx: int64) -> int64 {
    if idx < 0 || idx >= g_sec_num_users { return -1 }
    let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, idx * sizeof(SecUser)) as *SecUser
    return u.role
}

pub fn ndb_sec_user_id_at(idx: int64) -> int64 {
    if idx < 0 || idx >= g_sec_num_users { return -1 }
    let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, idx * sizeof(SecUser)) as *SecUser
    return u.id
}

// intern fase 2: user-id opzoeken op naam. Return user_id of -1.
pub fn ndb_sec_find_user_id(name: *int8, name_len: int64) -> int64 {
    let idx: int64 = sec_find_user(name, name_len)
    if idx < 0 { return -1 }
    let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, idx * sizeof(SecUser)) as *SecUser
    return u.id
}

// intern fase 2: naam van user-id (module-owned; niet vrijgeven).
// Return 1 = gevonden (out ptr/len gevuld), 0 = niet gevonden.
pub fn ndb_sec_user_name_by_id(user_id: int64, out_name: *int64, out_len: *int64) -> int64 {
    let i: int64 = 0
    while i < g_sec_num_users {
        let u: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, i * sizeof(SecUser)) as *SecUser
        if u.id == user_id {
            if out_name != null_ptr() { out_name[0] = u.name as int64 }
            if out_len != null_ptr() { out_len[0] = u.name_len }
            return 1
        }
        i = i + 1
    }
    return 0
}

// ========================================
// TABLE PERMISSIONS (RBAC)
// ========================================

// Grant perms op tabel aan user. MERGE (OR) als er al een entry is.
// Return 0 = OK.
pub fn ndb_sec_grant(user_id: int64, table: *int8, table_len: int64, perms: int64) -> int64 {
    if g_sec_perms == null_ptr() {
        g_sec_perms = noodle_alloc(SEC_MAX_TABLE_PERMS * sizeof(SecTablePerm)) as *SecTablePerm
    }
    // Admin mag alles (impliciet); grant alleen extra
    let i: int64 = 0
    while i < g_sec_num_perms {
        let p: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, i * sizeof(SecTablePerm)) as *SecTablePerm
        if p.user_id == user_id && p.table_len == table_len {
            if string_n_equals(p.table, table, table_len) != 0 {
                p.perms = p.perms | perms
                g_sec_generation = g_sec_generation + 1
                return 0
            }
        }
        i = i + 1
    }
    if g_sec_num_perms >= SEC_MAX_TABLE_PERMS { return -1 }
    let np: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, g_sec_num_perms * sizeof(SecTablePerm)) as *SecTablePerm
    np.table = string_dup_len(table, table_len)
    np.table_len = table_len
    np.user_id = user_id
    np.perms = perms
    g_sec_num_perms = g_sec_num_perms + 1
    g_sec_generation = g_sec_generation + 1
 return 0
}

// Revoke perms (AND ~mask). Verwijdert entry als perms 0 wordt.
pub fn ndb_sec_revoke(user_id: int64, table: *int8, table_len: int64, perms: int64) -> int64 {
    let i: int64 = 0
    while i < g_sec_num_perms {
        let p: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, i * sizeof(SecTablePerm)) as *SecTablePerm
        if p.user_id == user_id && p.table_len == table_len {
            if string_n_equals(p.table, table, table_len) != 0 {
                p.perms = p.perms & (~perms)
                if p.perms == 0 {
                    // swap-delete met laatste entry
                    if p.table != null_ptr() {
                        noodle_free(p.table as int64)
                    }
                    let last: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, (g_sec_num_perms - 1) * sizeof(SecTablePerm)) as *SecTablePerm
                    p.table = last.table
                    p.table_len = last.table_len
                    p.user_id = last.user_id
                    p.perms = last.perms
                    g_sec_num_perms = g_sec_num_perms - 1
                }
                g_sec_generation = g_sec_generation + 1
                return 0
            }
        }
        i = i + 1
    }
    return -1  // geen entry
}

// ========================================
// intern FASE 2: COLUMN-SCOPE SELECT GRANTS
// ========================================

// Grant SELECT beperkt tot specifieke kolommen. cols = int64-array van
// column-name pointers (worden gecopieerd naar module-owned dups),
// num_cols = aantal. Andere perms dan SEC_PERM_SELECT worden normaal
// toegevoegd (volledige tabel). Bestaande colscope wordt vervangen.
// Return 0 = OK, -1 = table/user bestaat niet, -2 = te veel kolommen.
pub fn ndb_sec_grant_cols(user_id: int64, table: *int8, table_len: int64,
                      cols: *int64, col_lens: *int64, num_cols: int64) -> int64 {
    if g_sec_perms == null_ptr() {
        g_sec_perms = noodle_alloc(SEC_MAX_TABLE_PERMS * sizeof(SecTablePerm)) as *SecTablePerm
    }
    // valideer dat user_id bestaat
    let user_ok: int64 = 0
    let ui: int64 = 0
    while ui < g_sec_num_users {
        let uu: *SecUser = ndb_ptr_add_bytes(g_sec_users as int64, ui * sizeof(SecUser)) as *SecUser
        if uu.id == user_id { user_ok = 1 }
        ui = ui + 1
    }
    if user_ok == 0 { return -1 }
    if num_cols <= 0 || num_cols > SEC_MAX_COL_SCOPE { return -2 }

    // bestaande entry zoeken (user+table)
    let found_idx: int64 = -1
    let i: int64 = 0
    while i < g_sec_num_perms {
        let p: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, i * sizeof(SecTablePerm)) as *SecTablePerm
        if p.user_id == user_id && p.table_len == table_len {
            if string_n_equals(p.table, table, table_len) != 0 {
                found_idx = i
            }
        }
        i = i + 1
    }
    if found_idx == -1 {
        if g_sec_num_perms >= SEC_MAX_TABLE_PERMS { return -3 }
        found_idx = g_sec_num_perms
        let np: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, found_idx * sizeof(SecTablePerm)) as *SecTablePerm
        np.table = string_dup_len(table, table_len)
        np.table_len = table_len
        np.user_id = user_id
        np.perms = 0
        np.col_scope_ptr = 0
        np.col_scope_len = 0
        np.col_scope_owned = 0
        np.cols_all = 0
        g_sec_num_perms = g_sec_num_perms + 1
    }
    let tp: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, found_idx * sizeof(SecTablePerm)) as *SecTablePerm
    // oude scope vrijgeven
    if tp.col_scope_owned == 1 && tp.col_scope_ptr != 0 {
        let oi: int64 = 0
        while oi < tp.col_scope_len {
            let op: *int64 = ndb_ptr_add_bytes(tp.col_scope_ptr, oi * 8)
            if op[0] != 0 { noodle_free(op[0]) }
            oi = oi + 1
        }
        noodle_free(tp.col_scope_ptr)
    }
    tp.col_scope_ptr = 0
    tp.col_scope_len = 0
    tp.col_scope_owned = 0
    tp.cols_all = 0
    // nieuwe scope opbouwen (module-owned dups)
    let arr: int64 = noodle_alloc(num_cols * 8)
    let ci: int64 = 0
    while ci < num_cols {
        let src: *int64 = ndb_ptr_add_bytes(cols, ci * 8)
        let srclen: *int64 = ndb_ptr_add_bytes(col_lens, ci * 8)
        // intern fix: token-text is NIET null-terminated — dup met expliciete
        // len uit de parser (nc_strlen op token-pointers leest de hele SQL-
        // string door).
        let dup: *int8 = string_dup_len(src[0] as *int8, srclen[0])
        let dst: *int64 = ndb_ptr_add_bytes(arr, ci * 8)
        dst[0] = dup as int64
        ci = ci + 1
    }
    tp.col_scope_ptr = arr
    tp.col_scope_len = num_cols
    tp.col_scope_owned = 1
    tp.cols_all = 0
    // colscope-grant impliceert SELECT-perm
    tp.perms = tp.perms | SEC_PERM_SELECT
    g_sec_generation = g_sec_generation + 1
    return 0
}

// Heeft de huidige sessie een beperkte kolom-scope op deze tabel?
// Return 1 = ja (out_ptr/out_len worden gevuld met module-owned array),
// 0 = nee (volledige tabel toegankelijk).
pub fn ndb_sec_col_scope_get(table: *int8, table_len: int64,
                         out_arr: *int64, out_len: *int64) -> int64 {
    if g_sec_enabled == 0 { return 0 }
    if g_sec_current_user_id == 0 { return 0 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 0 }
    let i: int64 = 0
    while i < g_sec_num_perms {
        let p: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, i * sizeof(SecTablePerm)) as *SecTablePerm
        if p.user_id == g_sec_current_user_id && p.table_len == table_len {
            if string_n_equals(p.table, table, table_len) != 0 {
                if p.cols_all == 1 { return 0 }
                if p.col_scope_len > 0 {
                    if out_arr != null_ptr() { out_arr[0] = p.col_scope_ptr }
                    if out_len != null_ptr() { out_len[0] = p.col_scope_len }
                    return 1
                }
            }
        }
        i = i + 1
    }
    return 0
}

// Mag de huidige sessie deze specifieke kolom lezen (scope-check)?
// 1 = ja, 0 = nee.
pub fn ndb_sec_col_allowed(table: *int8, table_len: int64,
                       col: *int8, col_len: int64) -> int64 {
    if g_sec_enabled == 0 { return 1 }
    if g_sec_current_user_id == 0 { return 1 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 1 }
    let i: int64 = 0
    while i < g_sec_num_perms {
        let p: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, i * sizeof(SecTablePerm)) as *SecTablePerm
        if p.user_id == g_sec_current_user_id && p.table_len == table_len {
            if string_n_equals(p.table, table, table_len) != 0 {
                if p.cols_all == 1 { return 1 }
                if p.col_scope_len > 0 {
                    let c: int64 = 0
                    while c < p.col_scope_len {
                        let cp: *int64 = ndb_ptr_add_bytes(p.col_scope_ptr, c * 8)
                        let cn: *int8 = cp[0] as *int8
                        let cnl: int64 = nc_strlen(cn)
                        if cnl == col_len {
                            if string_n_equals(cn, col, col_len) != 0 { return 1 }
                        }
                        c = c + 1
                    }
                    return 0
                }
                // geen scope, geen cols_all: legacy entry (via SEC GRANT
                // zonder colscope) -> volledige tabel
                return 1
            }
        }
        i = i + 1
    }
    // geen expliciete entry: role-default (readonly SELECT overal) geldt
    // als volledige tabel
    return 1
}

// GATE: mag huidige user deze actie op deze tabel uitvoeren?
// O(1) fast path: security uit of anonymous -> toegestaan.
fn ndb_sec_can(user_id_arg: int64, table: *int8, table_len: int64, perm: int64) -> int64 {
    if g_sec_enabled == 0 { return 1 }         // security uit: permissive
    if user_id_arg != g_sec_current_user_id { return 0 }  // niet de sessie-user
    if g_sec_current_user_id == 0 { return 1 } // anonymous superuser (legacy pad)
    if g_sec_current_role == SEC_ROLE_ADMIN { return 1 }  // admin mag alles

    // Lookup: expliciete grant
    let allowed: int64 = 0
    let i: int64 = 0
    while i < g_sec_num_perms {
        let p: *SecTablePerm = ndb_ptr_add_bytes(g_sec_perms as int64, i * sizeof(SecTablePerm)) as *SecTablePerm
        if p.user_id == g_sec_current_user_id && p.table_len == table_len {
            if string_n_equals(p.table, table, table_len) != 0 {
                if (p.perms & perm) != 0 { allowed = 1 }
            }
        }
        i = i + 1
    }
    // Role default: readonly mag SELECT overal
    if allowed == 0 {
        if g_sec_current_role == SEC_ROLE_READONLY && perm == SEC_PERM_SELECT { allowed = 1 }
    }
    if allowed == 0 {
        g_sec_denied_count = g_sec_denied_count + 1
        sec_audit_push(SEC_AUDIT_DENIED, g_sec_current_user_id, table, table_len)
    }
    return allowed
}

// Executor gates (table pointer komt uit executor)
pub fn ndb_sec_can_read(table: *int8, table_len: int64) -> int64 {
    return ndb_sec_can(g_sec_current_user_id, table, table_len, SEC_PERM_SELECT)
}

pub fn ndb_sec_can_write(table: *int8, table_len: int64) -> int64 {
    return ndb_sec_can(g_sec_current_user_id, table, table_len,
                       SEC_PERM_INSERT | SEC_PERM_UPDATE | SEC_PERM_DELETE)
}

pub fn ndb_sec_can_ddl() -> int64 {
    if g_sec_enabled == 0 { return 1 }
    if g_sec_current_user_id == 0 { return 1 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 1 }
    return 0
}

// intern fix: per-statement write gates. can_write() gebruikte ANY-semantiek
// (INSERT|UPDATE|DELETE) — een INSERT werd doorgelaten zolang de user één
// van de drie rechten had. De executor heeft exacte per-statement checks nodig.
pub fn ndb_sec_can_insert(table: *int8, table_len: int64) -> int64 {
    return ndb_sec_can(g_sec_current_user_id, table, table_len, SEC_PERM_INSERT)
}

pub fn ndb_sec_can_update(table: *int8, table_len: int64) -> int64 {
    return ndb_sec_can(g_sec_current_user_id, table, table_len, SEC_PERM_UPDATE)
}

pub fn ndb_sec_can_delete(table: *int8, table_len: int64) -> int64 {
    return ndb_sec_can(g_sec_current_user_id, table, table_len, SEC_PERM_DELETE)
}

// ========================================
// ROW-LEVEL SECURITY (RLS)
// ========================================

// Registreer RLS policy: kolom `column` van `table` moet == tenant_val
// voor role (SEC_ROLE_NONE = geldt voor alle niet-admin rollen).
// Admin bypass't RLS altijd.
pub fn ndb_sec_rls_add(table: *int8, table_len: int64,
                   column: *int8, column_len: int64,
                   role: int64, tenant_val: int64) -> int64 {
    if g_sec_rls == null_ptr() {
        g_sec_rls = noodle_alloc(SEC_MAX_RLS_POLICIES * sizeof(SecRlsPolicy)) as *SecRlsPolicy
    }
    if g_sec_num_rls >= SEC_MAX_RLS_POLICIES { return -1 }
    // intern fase 2: uniek op table+role+COLUMN — meerdere policies per
    // tabel mogelijk (executor past ze met AND-semantiek toe).
    let i: int64 = 0
    while i < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, i * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table_len == table_len && r.role == role && r.column_len == column_len {
            if string_n_equals(r.table, table, table_len) != 0 {
                if string_n_equals(r.column, column, column_len) != 0 {
                    // update tenant
                    r.tenant_val = tenant_val
                    return 0
                }
            }
        }
        i = i + 1
    }
    let np: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, g_sec_num_rls * sizeof(SecRlsPolicy)) as *SecRlsPolicy
    np.table = string_dup_len(table, table_len)
    np.table_len = table_len
    np.column = string_dup_len(column, column_len)
    np.column_len = column_len
    np.role = role
    np.tenant_val = tenant_val
    g_sec_num_rls = g_sec_num_rls + 1
    g_sec_generation = g_sec_generation + 1
    return 0
}

pub fn ndb_sec_rls_count() -> int64 {
    return g_sec_num_rls
}

// intern fase 2: verwijder RLS policies (table + role) — ALLE policies
// voor die combinatie (multi-RLS). Return 0 = minstens één verwijderd,
// -1 = niet gevonden.
pub fn ndb_sec_rls_drop(table: *int8, table_len: int64, role: int64) -> int64 {
    let removed: int64 = 0
    let i: int64 = 0
    while i < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, i * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table_len == table_len && r.role == role {
            if string_n_equals(r.table, table, table_len) != 0 {
                if r.table != null_ptr() { noodle_free(r.table as int64) }
                if r.column != null_ptr() { noodle_free(r.column as int64) }
                let last: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, (g_sec_num_rls - 1) * sizeof(SecRlsPolicy)) as *SecRlsPolicy
                r.table = last.table
                r.table_len = last.table_len
                r.column = last.column
                r.column_len = last.column_len
                r.role = last.role
                r.tenant_val = last.tenant_val
                g_sec_num_rls = g_sec_num_rls - 1
                removed = 1
                // geen i+1: swap-tail kan op deze positie ook matchen
                continue
            }
        }
        i = i + 1
    }
    if removed == 1 {
        g_sec_generation = g_sec_generation + 1
        return 0
    }
    return -1
}

// Heeft deze tabel een RLS policy (voor een niet-admin rol)?
pub fn ndb_sec_rls_active(table: *int8, table_len: int64) -> int64 {
    if g_sec_enabled == 0 { return 0 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 0 }
    let i: int64 = 0
    while i < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, i * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table_len == table_len {
            if string_n_equals(r.table, table, table_len) != 0 {
                if r.role == SEC_ROLE_NONE || r.role == g_sec_current_role {
                    return 1
                }
            }
        }
        i = i + 1
    }
    return 0
}

// Haal actieve policy info op voor tabel (voor de huidige rol).
// Return 1 = policy gevonden; schrijft col name ptr (module-owned, niet
// vrijgeven!), col len en tenant waarde naar out params. Raw int64 outs
// (CDC-patroon, cross-module veilig).
pub fn ndb_sec_rls_get(table: *int8, table_len: int64,
                   out_col: *int64, out_col_len: *int64,
                   out_tenant: *int64) -> int64 {
    if g_sec_enabled == 0 { return 0 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 0 }
    let i: int64 = 0
    while i < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, i * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table_len == table_len {
            if string_n_equals(r.table, table, table_len) != 0 {
                if r.role == SEC_ROLE_NONE || r.role == g_sec_current_role {
                    if out_col != null_ptr() { out_col[0] = r.column as int64 }
                    if out_col_len != null_ptr() { out_col_len[0] = r.column_len }
                    if out_tenant != null_ptr() { out_tenant[0] = r.tenant_val }
                    return 1
                }
            }
        }
        i = i + 1
    }
    return 0
}

// intern fase 2: multi-RLS accessors. count_for = aantal actieve
// policies (table match + role NONE of huidige rol + security aan +
// niet-admin). get_at = idx'de actieve policy (module-owned column ptr).
pub fn ndb_sec_rls_count_for(table: *int8, table_len: int64) -> int64 {
    if g_sec_enabled == 0 { return 0 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 0 }
    let n: int64 = 0
    let i: int64 = 0
    while i < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, i * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table_len == table_len {
            if string_n_equals(r.table, table, table_len) != 0 {
                if r.role == SEC_ROLE_NONE || r.role == g_sec_current_role {
                    n = n + 1
                }
            }
        }
        i = i + 1
    }
    return n
}

// idx'de actieve policy voor table (0-based). Return 1 = gevonden;
// out params: col ptr (module-owned), col len, tenant val.
pub fn ndb_sec_rls_get_at(table: *int8, table_len: int64, idx: int64,
                      out_col: *int64, out_col_len: *int64,
                      out_tenant: *int64) -> int64 {
    if g_sec_enabled == 0 { return 0 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 0 }
    let n: int64 = 0
    let i: int64 = 0
    while i < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, i * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table_len == table_len {
            if string_n_equals(r.table, table, table_len) != 0 {
                if r.role == SEC_ROLE_NONE || r.role == g_sec_current_role {
                    if n == idx {
                        if out_col != null_ptr() { out_col[0] = r.column as int64 }
                        if out_col_len != null_ptr() { out_col_len[0] = r.column_len }
                        if out_tenant != null_ptr() { out_tenant[0] = r.tenant_val }
                        return 1
                    }
                    n = n + 1
                }
            }
        }
        i = i + 1
    }
    return 0
}

// RLS row filter: mag deze RIJ gezien/geraakt worden?
// row_data = pointer naar de int64 data-array van de SqlRow.
// Lookup column index moet door caller gebeuren (kolom-resolutie is
// executor-context). Daarom neemt deze functie de directe kolomwaarde.
pub fn ndb_sec_rls_allows(table: *int8, table_len: int64, row_col_value: int64) -> int64 {
    if g_sec_enabled == 0 { return 1 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 1 }
    let i: int64 = 0
    while i < g_sec_num_rls {
        let r: *SecRlsPolicy = ndb_ptr_add_bytes(g_sec_rls as int64, i * sizeof(SecRlsPolicy)) as *SecRlsPolicy
        if r.table_len == table_len {
            if string_n_equals(r.table, table, table_len) != 0 {
                if r.role == SEC_ROLE_NONE || r.role == g_sec_current_role {
                    if row_col_value == r.tenant_val { return 1 }
                    return 0
                }
            }
        }
        i = i + 1
    }
    return 1  // geen policy: toegestaan
}

// ========================================
// intern FASE 2: COLUMN-LEVEL MASKS
// ========================================

// Registreer kolom-mask. Bestaande mask (table+column+role) wordt vervangen.
// mode: SEC_MASK_NULL / SEC_MASK_REDACT / SEC_MASK_HASH.
// Return 0 = OK, -1 = vol, -2 = ongeldige mode.
pub fn ndb_sec_mask_add(table: *int8, table_len: int64,
                    column: *int8, column_len: int64,
                    role: int64, mode: int64) -> int64 {
    if g_sec_masks == null_ptr() {
        g_sec_masks = noodle_alloc(SEC_MAX_COL_MASKS * sizeof(SecColMask)) as *SecColMask
    }
    if mode < 1 || mode > 3 { return -2 }
    // bestaande (table+column+role) vervangen
    let i: int64 = 0
    while i < g_sec_num_masks {
        let mk: *SecColMask = ndb_ptr_add_bytes(g_sec_masks as int64, i * sizeof(SecColMask)) as *SecColMask
        if mk.table_len == table_len && mk.column_len == column_len && mk.role == role {
            if string_n_equals(mk.table, table, table_len) != 0 {
                if string_n_equals(mk.column, column, column_len) != 0 {
                    mk.mode = mode
                    g_sec_generation = g_sec_generation + 1
                    return 0
                }
            }
        }
        i = i + 1
    }
    if g_sec_num_masks >= SEC_MAX_COL_MASKS { return -1 }
    let nm: *SecColMask = ndb_ptr_add_bytes(g_sec_masks as int64, g_sec_num_masks * sizeof(SecColMask)) as *SecColMask
    nm.table = string_dup_len(table, table_len)
    nm.table_len = table_len
    nm.column = string_dup_len(column, column_len)
    nm.column_len = column_len
    nm.role = role
    nm.mode = mode
    g_sec_num_masks = g_sec_num_masks + 1
    g_sec_generation = g_sec_generation + 1
    return 0
}

// Verwijder mask (table+column+role). Return 0 = OK, -1 = niet gevonden.
pub fn ndb_sec_mask_drop(table: *int8, table_len: int64,
                     column: *int8, column_len: int64, role: int64) -> int64 {
    let i: int64 = 0
    while i < g_sec_num_masks {
        let mk: *SecColMask = ndb_ptr_add_bytes(g_sec_masks as int64, i * sizeof(SecColMask)) as *SecColMask
        if mk.table_len == table_len && mk.column_len == column_len && mk.role == role {
            if string_n_equals(mk.table, table, table_len) != 0 {
                if string_n_equals(mk.column, column, column_len) != 0 {
                    // swap-delete met laatste
                    if mk.table != null_ptr() { noodle_free(mk.table as int64) }
                    if mk.column != null_ptr() { noodle_free(mk.column as int64) }
                    let last: *SecColMask = ndb_ptr_add_bytes(g_sec_masks as int64, (g_sec_num_masks - 1) * sizeof(SecColMask)) as *SecColMask
                    mk.table = last.table
                    mk.table_len = last.table_len
                    mk.column = last.column
                    mk.column_len = last.column_len
                    mk.role = last.role
                    mk.mode = last.mode
                    g_sec_num_masks = g_sec_num_masks - 1
                    g_sec_generation = g_sec_generation + 1
                    return 0
                }
            }
        }
        i = i + 1
    }
    return -1
}

pub fn ndb_sec_mask_count() -> int64 {
    return g_sec_num_masks
}

// Geldt er een mask voor deze kolom voor de huidige sessie?
// Role-specific masks (role != NONE) gaan vóór generieke (role == NONE).
// Return 0 = geen mask; anders SEC_MASK_* mode.
pub fn ndb_sec_mask_mode(table: *int8, table_len: int64,
                     column: *int8, column_len: int64) -> int64 {
    if g_sec_enabled == 0 { return 0 }
    if g_sec_current_role == SEC_ROLE_ADMIN { return 0 }
    if g_sec_current_user_id == 0 { return 0 }
    // pass 1: role-specific
    let i: int64 = 0
    while i < g_sec_num_masks {
        let mk: *SecColMask = ndb_ptr_add_bytes(g_sec_masks as int64, i * sizeof(SecColMask)) as *SecColMask
        if mk.role == g_sec_current_role {
            if mk.table_len == table_len && mk.column_len == column_len {
                if string_n_equals(mk.table, table, table_len) != 0 {
                    if string_n_equals(mk.column, column, column_len) != 0 {
                        return mk.mode
                    }
                }
            }
        }
        i = i + 1
    }
    // pass 2: generiek (alle niet-admin rollen)
    let j: int64 = 0
    while j < g_sec_num_masks {
        let mk2: *SecColMask = ndb_ptr_add_bytes(g_sec_masks as int64, j * sizeof(SecColMask)) as *SecColMask
        if mk2.role == SEC_ROLE_NONE {
            if mk2.table_len == table_len && mk2.column_len == column_len {
                if string_n_equals(mk2.table, table, table_len) != 0 {
                    if string_n_equals(mk2.column, column, column_len) != 0 {
                        return mk2.mode
                    }
                }
            }
        }
        j = j + 1
    }
    return 0
}

// Static redact-string (module-owned; niet vrijgeven). Wordt direct als
// ResultSet cel-waarde geschreven — ResultSet's vrijgeven cel-waarden
// niet, dus geen per-rij allocs.
pub fn ndb_sec_mask_redact_str() -> *int8 {
    return "***"
}

// ========================================
// ENCRYPTION HELPERS (at rest, via AES-256-CBC)
// ========================================

// Utility: AES roundtrip test / encrypt buffer helper voor persist-laag.
// out = caller buffer (data_len + 16). Return output len of negatief.
pub fn ndb_sec_encrypt_buf(key32: *int8, iv16: *int8, data: *int8, data_len: int64,
                       out: *int8, out_cap: int64) -> int64 {
    return ndb_sec_aes_encrypt(key32 as int64, iv16 as int64, data as int64, data_len,
                               out as int64, out_cap)
}

pub fn ndb_sec_decrypt_buf(key32: *int8, iv16: *int8, data: *int8, data_len: int64,
                       out: *int8, out_cap: int64) -> int64 {
    return ndb_sec_aes_decrypt(key32 as int64, iv16 as int64, data as int64, data_len,
                               out as int64, out_cap)
}

// Derive een AES-256 key van password via PBKDF2 (64k iter, 16-byte salt).
pub fn ndb_sec_derive_key(password: *int8, pw_len: int64, salt: *int8, out32: *int8) -> int64 {
    return ndb_sec_pbkdf2_sha256(password as int64, pw_len, salt as int64, 16,
                                 65536, out32 as int64)
}

// SHA-256 wrapper
pub fn ndb_sec_hash_sha256(data: *int8, data_len: int64, out32: *int8) -> int64 {
    return ndb_sec_sha256(data as int64, data_len, out32 as int64)
}

// intern fase 2: hash-mask helper — stable int64 hash-code van bytes.
// Eerste 8 bytes van SHA-256 als little-endian int64. Zelfde input =
// zelfde output (deterministisch, voor gelijkheidsvergelijking zonder
// de waarde zelf te onthullen).
pub fn ndb_sec_hash_int64(data: *int8, data_len: int64) -> int64 {
    if data_len <= 0 { return 0 }
    let hbuf: *int8 = noodle_alloc(32) as *int8
    if ndb_sec_sha256(data as int64, data_len, hbuf as int64) != 0 {
        noodle_free(hbuf as int64)
        return 0
    }
    let v: int64 = 0
    let b0: int64 = hbuf[0]
    let b1: int64 = hbuf[1]
    let b2: int64 = hbuf[2]
    let b3: int64 = hbuf[3]
    let b4: int64 = hbuf[4]
    let b5: int64 = hbuf[5]
    let b6: int64 = hbuf[6]
    let b7: int64 = hbuf[7]
    v = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    v = v | (b4 << 32) | (b5 << 40) | (b6 << 48) | (b7 << 56)
    noodle_free(hbuf as int64)
    return v
}

// ========================================
// STATS (voor PRAGMA security_stats)
// ========================================

pub fn ndb_sec_stats(out_users: *int64, out_perms: *int64, out_rls: *int64,
                 out_audit: *int64, out_denied: *int64) -> void {
    if out_users != null_ptr() { out_users[0] = g_sec_num_users }
    if out_perms != null_ptr() { out_perms[0] = g_sec_num_perms }
    if out_rls != null_ptr() { out_rls[0] = g_sec_num_rls }
    if out_audit != null_ptr() { out_audit[0] = g_sec_audit_count }
    if out_denied != null_ptr() { out_denied[0] = g_sec_denied_count }
}

// ========================================
// ENCRYPTION AT REST (intern fase 2) — NDB2 container
// ========================================
// Whole-file encryptie van een persist-image:
//   [0..3]   magic "NDB2"
//   [4..19]  salt (16 bytes, CSPRNG)
//   [20..35] iv (16 bytes, CSPRNG)
//   [36..43] ct_len (int64 LE, ciphertext lengte)
//   [44..75] verifier (32 bytes AES(salt)) — vroege wrong-passphrase detectie
//   [76..]   ciphertext = AES-256-CBC(PBKDF2(passphrase, salt), iv, image)
// De plaintext image is exact het NDB1-formaat wat ndb_persist_save_nc
// schrijft; NDB1-files blijven leesbaar (load detecteert magic).

extern fn ndb_persist_save_nc(db: int64, path: int64) -> int64
extern fn ndb_persist_load_nc(path: int64) -> int64
extern fn ndb_file_open(path: int64, mode: int64) -> int64
extern fn ndb_file_close(handle: int64) -> int64
extern fn ndb_file_write_bytes(handle: int64, data: int64, len: int64) -> int64
extern fn ndb_file_read_bytes(handle: int64, buf: int64, len: int64) -> int64
extern fn ndb_file_write_i64(handle: int64, val: int64) -> int64
extern fn ndb_file_read_i64(handle: int64) -> int64
extern fn ndb_file_seek(handle: int64, offset: int64) -> int64
extern fn ndb_file_seek_end(handle: int64) -> int64
extern fn ndb_file_sync(handle: int64) -> int64
extern fn ndb_file_delete(path: int64) -> int64

// Helper: temp pad naast doel (path + ".tmp"). Caller freet.
fn ndb_sec_temp_path(path: *int8) -> *int8 {
    let plen: int64 = nc_strlen(path)
    let t: *int8 = noodle_alloc(plen + 5) as *int8
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(t as int64, i, ndb_byte_get(path as int64, i))
        i = i + 1
    }
    // ".tmp" = 46 116 109 112
    ndb_byte_set(t as int64, plen, 46)
    ndb_byte_set(t as int64, plen + 1, 116)
    ndb_byte_set(t as int64, plen + 2, 109)
    ndb_byte_set(t as int64, plen + 3, 112)
    ndb_byte_set(t as int64, plen + 4, 0)
    return t
}

// Versleutel database naar NDB2-container. Slaat eerst plaintext naar
// path+".tmp" (bestaande serializer), leest in, versleutelt, schrijft
// container naar path, verwijdert temp. Return 0 = OK, negatief = fout.
pub fn ndb_sec_encrypt_save(db: int64, path: *int8, pass: *int8, pass_len: int64) -> int64 {
    let tmp: *int8 = ndb_sec_temp_path(path)
    let rc0: int64 = ndb_persist_save_nc(db, tmp as int64)
    if rc0 != 0 {
        noodle_free(tmp as int64)
        return 0 - 1
    }
    // Temp volledig inlezen
    let f: int64 = ndb_file_open(tmp as int64, 1)  // "rb"
    if f == 0 {
        ndb_file_delete(tmp as int64)
        noodle_free(tmp as int64)
        return 0 - 2
    }
    let img_len: int64 = ndb_file_seek_end(f)
    if img_len <= 0 {
        ndb_file_close(f)
        ndb_file_delete(tmp as int64)
        noodle_free(tmp as int64)
        return 0 - 3
    }
    let img: int64 = noodle_alloc(img_len)
    ndb_file_seek(f, 0)
    let got: int64 = ndb_file_read_bytes(f, img, img_len)
    ndb_file_close(f)
    if got != img_len {
        ndb_sec_wipe(img, img_len); noodle_free(img)
        ndb_file_delete(tmp as int64)
        noodle_free(tmp as int64)
        return 0 - 4
    }
    // Key derivatie (intern: met PBKDF2-key-cache — herhaalde saves met
    // dezelfde passphrase skippen de 100k-iter derivatie)
    let salt: int64 = noodle_alloc(16)
    let iv: int64 = noodle_alloc(16)
    let key: int64 = noodle_alloc(32)
    if ndb_sec_derive_cached(pass as int64, pass_len, salt, key) != 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(img, img_len); noodle_free(img)
        ndb_file_delete(tmp as int64); noodle_free(tmp as int64)
        return 0 - 5
    }
    if ndb_sec_random_bytes(iv, 16) != 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(img, img_len); noodle_free(img)
        ndb_file_delete(tmp as int64); noodle_free(tmp as int64)
        return 0 - 6
    }
    // Verifier: AES(key, iv2, salt) — aparte iv (salt als plaintext is
    // toch publiek in de header, gaat om wrong-passphrase detectie).
    let iv2: int64 = noodle_alloc(16)
    let j: int64 = 0
    while j < 16 {
        ndb_byte_set(iv2, j, ndb_byte_get(iv, (j + 1) % 16))
        j = j + 1
    }
    let verifier: int64 = noodle_alloc(32)
    let vlen: int64 = ndb_sec_aes_encrypt(key, iv2, salt, 16, verifier, 32)
    if vlen != 32 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(img, img_len); noodle_free(img)
        ndb_file_delete(tmp as int64); noodle_free(tmp as int64)
        return 0 - 8
    }
    // Ciphertext
    let ct_cap: int64 = img_len + 32
    let ct: int64 = noodle_alloc(ct_cap)
    let ct_len: int64 = ndb_sec_aes_encrypt(key, iv, img, img_len, ct, ct_cap)
    if ct_len < 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(img, img_len); noodle_free(img); ndb_sec_wipe(ct, ct_cap); noodle_free(ct)
        ndb_file_delete(tmp as int64); noodle_free(tmp as int64)
        return 0 - 9
    }
    // Container schrijven
    let out: int64 = ndb_file_open(path as int64, 2)  // "wb"
    if out == 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(img, img_len); noodle_free(img); ndb_sec_wipe(ct, ct_cap); noodle_free(ct)
        ndb_file_delete(tmp as int64); noodle_free(tmp as int64)
        return 0 - 10
    }
    let hdrbuf: int64 = noodle_alloc(4)
    ndb_byte_set(hdrbuf, 0, 78)  // N
    ndb_byte_set(hdrbuf, 1, 68)  // D
    ndb_byte_set(hdrbuf, 2, 66)  // B
    ndb_byte_set(hdrbuf, 3, 50)  // 2
    ndb_file_write_bytes(out, hdrbuf, 4)
    noodle_free(hdrbuf)
    ndb_file_write_bytes(out, salt, 16)
    ndb_file_write_bytes(out, iv, 16)
    ndb_file_write_i64(out, ct_len)
    ndb_file_write_bytes(out, verifier, 32)
    ndb_file_write_bytes(out, ct, ct_len)
    ndb_file_sync(out)
    ndb_file_close(out)
    ndb_file_delete(tmp as int64)
    noodle_free(tmp as int64)
    ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2)
    ndb_sec_wipe(key, 32); noodle_free(key); ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(img, img_len); noodle_free(img); ndb_sec_wipe(ct, ct_cap); noodle_free(ct)
    return 0
}

// Laad NDB2-container: decrypt naar temp image, parse, opruimen.
// Return db handle (niet-0) of 0 bij fout (inclusief verkeerde passphrase).
pub fn ndb_sec_decrypt_load(path: *int8, pass: *int8, pass_len: int64) -> int64 {
    let f: int64 = ndb_file_open(path as int64, 1)  // "rb"
    if f == 0 { return 0 }
    let hdr: int64 = noodle_alloc(4)
    let hg: int64 = ndb_file_read_bytes(f, hdr, 4)
    if hg != 4 { ndb_file_close(f); noodle_free(hdr); return 0 }
    if ndb_byte_get(hdr, 0) != 78 || ndb_byte_get(hdr, 1) != 68 {
        ndb_file_close(f); noodle_free(hdr); return 0
    }
    if ndb_byte_get(hdr, 2) != 66 || ndb_byte_get(hdr, 3) != 50 {
        ndb_file_close(f); noodle_free(hdr); return 0
    }
    noodle_free(hdr)
    let salt: int64 = noodle_alloc(16)
    let iv: int64 = noodle_alloc(16)
    if ndb_file_read_bytes(f, salt, 16) != 16 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); return 0
    }
    if ndb_file_read_bytes(f, iv, 16) != 16 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); return 0
    }
    let ct_len: int64 = ndb_file_read_i64(f)
    if ct_len <= 0 || ct_len > 1073741824 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); return 0
    }
    let verifier: int64 = noodle_alloc(32)
    if ndb_file_read_bytes(f, verifier, 32) != 32 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); return 0
    }
    let ct: int64 = noodle_alloc(ct_len)
    if ndb_file_read_bytes(f, ct, ct_len) != ct_len {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(ct, ct_len); noodle_free(ct); return 0
    }
    ndb_file_close(f)
    // Key + verifier check (intern: PBKDF2-key-cache — herhaalde loads
    // met zelfde pass+salt skippen de derivatie)
    let key: int64 = noodle_alloc(32)
    if ndb_sec_derive_for_salt(pass as int64, pass_len, salt, key) != 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(verifier, 32); noodle_free(verifier)
        ndb_sec_wipe(ct, ct_len); noodle_free(ct); ndb_sec_wipe(key, 32); noodle_free(key); return 0
    }
    let iv2: int64 = noodle_alloc(16)
    let j: int64 = 0
    while j < 16 {
        ndb_byte_set(iv2, j, ndb_byte_get(iv, (j + 1) % 16))
        j = j + 1
    }
    let vbuf: int64 = noodle_alloc(32)
    let vlen: int64 = ndb_sec_aes_decrypt(key, iv2, verifier, 32, vbuf, 32)
    if vlen != 16 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(ct, ct_len); noodle_free(ct); ndb_sec_wipe(vbuf, 32); noodle_free(vbuf); return 0
    }
    let vok: int64 = 1
    let k: int64 = 0
    while k < 16 {
        if ndb_byte_get(vbuf, k) != ndb_byte_get(salt, k) { vok = 0 }
        k = k + 1
    }
    if vok == 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(ct, ct_len); noodle_free(ct); ndb_sec_wipe(vbuf, 32); noodle_free(vbuf); return 0
    }
    // Decrypt image
    let img_cap: int64 = ct_len + 32
    let img: int64 = noodle_alloc(img_cap)
    let img_len: int64 = ndb_sec_aes_decrypt(key, iv, ct, ct_len, img, img_cap)
    if img_len <= 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(ct, ct_len); noodle_free(ct); ndb_sec_wipe(vbuf, 32); noodle_free(vbuf)
        ndb_sec_wipe(img, img_cap); noodle_free(img); return 0
    }
    // Image naar temp file, dan bestaande parser
    let tmp: *int8 = ndb_sec_temp_path(path)
    let tf: int64 = ndb_file_open(tmp as int64, 2)
    if tf == 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(ct, ct_len); noodle_free(ct); ndb_sec_wipe(vbuf, 32); noodle_free(vbuf)
        ndb_sec_wipe(img, img_cap); noodle_free(img); noodle_free(tmp as int64); return 0
    }
    ndb_file_write_bytes(tf, img, img_len)
    ndb_file_sync(tf)
    ndb_file_close(tf)
    let db: int64 = ndb_persist_load_nc(tmp as int64)
    ndb_file_delete(tmp as int64)
    noodle_free(tmp as int64)
    ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv); ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(key, 32); noodle_free(key)
    ndb_sec_wipe(verifier, 32); noodle_free(verifier); ndb_sec_wipe(ct, ct_len); noodle_free(ct); ndb_sec_wipe(vbuf, 32); noodle_free(vbuf); ndb_sec_wipe(img, img_cap); noodle_free(img)
    return db
}

// intern fase 2: verify alléén (geen decrypt) — PRAGMA decrypt = 'pass'.
// Return 1 = correcte passphrase, 0 = fout/geen NDB2-container.
pub fn ndb_sec_check_passphrase(path: *int8, pass: *int8, pass_len: int64) -> int64 {
    let f: int64 = ndb_file_open(path as int64, 1)
    if f == 0 { return 0 }
    let hdr: int64 = noodle_alloc(4)
    if ndb_file_read_bytes(f, hdr, 4) != 4 {
        ndb_file_close(f); noodle_free(hdr); return 0
    }
    if ndb_byte_get(hdr, 0) != 78 || ndb_byte_get(hdr, 1) != 68 {
        ndb_file_close(f); noodle_free(hdr); return 0
    }
    if ndb_byte_get(hdr, 2) != 66 || ndb_byte_get(hdr, 3) != 50 {
        ndb_file_close(f); noodle_free(hdr); return 0
    }
    noodle_free(hdr)
    let salt: int64 = noodle_alloc(16)
    let iv: int64 = noodle_alloc(16)
    if ndb_file_read_bytes(f, salt, 16) != 16 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt)
        ndb_sec_wipe(iv, 16); noodle_free(iv); return 0
    }
    if ndb_file_read_bytes(f, iv, 16) != 16 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt)
        ndb_sec_wipe(iv, 16); noodle_free(iv); return 0
    }
    let ct_len: int64 = ndb_file_read_i64(f)
    if ct_len <= 0 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt)
        ndb_sec_wipe(iv, 16); noodle_free(iv); return 0
    }
    let verifier: int64 = noodle_alloc(32)
    if ndb_file_read_bytes(f, verifier, 32) != 32 {
        ndb_file_close(f); ndb_sec_wipe(salt, 16); noodle_free(salt)
        ndb_sec_wipe(iv, 16); noodle_free(iv)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier); return 0
    }
    ndb_file_close(f)
    let key: int64 = noodle_alloc(32)
    if ndb_sec_pbkdf2_sha256(pass as int64, pass_len, salt, 16, 100000, key) != 0 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv)
        ndb_sec_wipe(verifier, 32); noodle_free(verifier)
        ndb_sec_wipe(key, 32); noodle_free(key); return 0
    }
    let iv2: int64 = noodle_alloc(16)
    let j: int64 = 0
    while j < 16 {
        ndb_byte_set(iv2, j, ndb_byte_get(iv, (j + 1) % 16))
        j = j + 1
    }
    let vbuf: int64 = noodle_alloc(32)
    let vlen: int64 = ndb_sec_aes_decrypt(key, iv2, verifier, 32, vbuf, 32)
    if vlen != 16 {
        ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv)
        ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(verifier, 32); noodle_free(verifier)
        ndb_sec_wipe(vbuf, 32); noodle_free(vbuf)
        ndb_sec_wipe(key, 32); noodle_free(key); return 0
    }
    let vok: int64 = 1
    let k: int64 = 0
    while k < 16 {
        if ndb_byte_get(vbuf, k) != ndb_byte_get(salt, k) { vok = 0 }
        k = k + 1
    }
    ndb_sec_wipe(salt, 16); noodle_free(salt); ndb_sec_wipe(iv, 16); noodle_free(iv)
    ndb_sec_wipe(iv2, 16); noodle_free(iv2); ndb_sec_wipe(verifier, 32); noodle_free(verifier)
    ndb_sec_wipe(vbuf, 32); noodle_free(vbuf)
    ndb_sec_wipe(key, 32); noodle_free(key)
    return vok
}
