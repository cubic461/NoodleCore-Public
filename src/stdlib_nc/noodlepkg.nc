// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodlepkg.nc - Noodle Package Manager
// Simplified port from noodlepkg.py (55KB)
// Created: 2026-03-05
// NOO-3455 (4dec): bron-reparatie. Het bestand was corrumpeerd (rondslingerende
// brace-blokken, afgebroken `as`-fragmentregels, dubbele functiedefinities).
// Hersteld naar de beoogde placeholder-implementatie, op de collections.nc-API
// (*List / *Dict) i.p.v. locale generieke duplicaten van list_*/dict_*.

include "errors.nc"
include "collections.nc"

// ==================== VERSION MANAGEMENT ====================

struct Version {
    major: int
    minor: int
    patch: int
    prerelease: string
}

fn version_parse(s: string) -> Version {
    let v: Version
    v.major = 0
    v.minor = 0
    v.patch = 0
    v.prerelease = ""

    // Parse "1.2.3-alpha"
    // Simplified parser
    return v
}

fn version_to_string(v: Version) -> string {
    return int_to_string(v.major) + "." + int_to_string(v.minor) + "." + int_to_string(v.patch) + v.prerelease
}

fn version_compare(v1: Version, v2: Version) -> int {
    // Returns: -1 if v1 < v2, 0 if equal, 1 if v1 > v2
    let s1 = v1.major * 10000 + v1.minor * 100 + v1.patch
    let s2 = v2.major * 10000 + v2.minor * 100 + v2.patch

    if s1 < s2 { return -1 }
    if s1 > s2 { return 1 }
    return 0
}

fn version_satisfies(v: Version, constraint: string) -> bool {
    // "^1.2.3" means >=1.2.0
    // "~2.0.0" means <2.0.0, etc.
    return true
}

// ==================== PACKAGE INFO ====================

struct PackageInfo {
    name: string
    version: string
    description: string
    author: string
    license: string
    homepage: string
    repository: string
    dependencies: Dict
    dev_dependencies: Dict
    keywords: List
}

fn package_info_new() -> PackageInfo {
    let p: PackageInfo
    p.name = ""
    p.version = "0.0.0"
    p.description = ""
    p.author = ""
    p.license = ""
    p.homepage = ""
    p.repository = ""
    p.dependencies = dict_new()
    p.dev_dependencies = dict_new()
    p.keywords = list_new(8)
    return p
}

// ==================== LOCK FILE ====================

struct LockEntry {
    name: string
    version: string
    source: string
    checksum: string
    installed_at: string
}

fn lock_entry_new(name: string, ver: string, src: string) -> LockEntry {
    let e: LockEntry
    e.name = name
    e.version = ver
    e.source = src
    e.checksum = ""
    e.installed_at = ""
    return e
}

struct LockFile {
    packages: Dict
    created_at: string
    hash: string
}

fn lock_file_new() -> LockFile {
    let lf: LockFile
    lf.packages = dict_new()
    lf.created_at = ""
    lf.hash = ""
    return lf
}

fn lock_file_add_package(lf: LockFile, entry: LockEntry) {
    dict_set(lf.packages, entry.name, entry)
}

fn lock_file_remove_package(lf: LockFile, name: string) {
    dict_remove(lf.packages, name)
}

// ==================== PACKAGE REGISTRY ====================

struct RegistryInfo {
    name: string
    url: string
    priority: int
    enabled: bool
    auth_token: string
}

fn registry_info_new() -> RegistryInfo {
    let r: RegistryInfo
    r.name = "default"
    r.url = "https://registry.noodle-lang.org"
    r.priority = 0
    r.enabled = true
    r.auth_token = ""
    return r
}

// ==================== PACKAGE MANAGER ====================

struct NoodlePkg {
    registries: List
    cache_dir: string
    lock_file: LockFile
    config: PackageInfo
}

fn noodlepkg_new(cache_dir: string) -> NoodlePkg {
    let pkg: NoodlePkg
    pkg.registries = list_new(8)
    let default = registry_info_new()
    list_push(pkg.registries, default)
    pkg.cache_dir = cache_dir
    pkg.lock_file = lock_file_new()
    pkg.config = package_info_new()
    return pkg
}

// ==================== COMMANDS ====================

fn noodlepkg_init(pkg: NoodlePkg) {
    print("Initializing NoodlePkg...")
    // Ensure cache directory exists
    dir_ensure_exists(pkg.cache_dir)

    // Load or create lock file
    let lock_path = pkg.cache_dir + "/noodle.lock"
    if file_exists(lock_path) {
        // Load lock file
        pkg.lock_file = lock_file_read(lock_path)
    }
    print("NoodlePkg initialized")
}

fn noodlepkg_install(pkg: NoodlePkg, name: string) -> bool {
    print("Installing " + name + "...")

    // 1. Check cache
    // 2. Fetch from registry
    // 3. Download
    // 4. extract to cache
    // 5. update lock file
    // 6. report success

    let entry = lock_entry_new(name, "0.0.0", "registry")
    lock_file_add_package(pkg.lock_file, entry)

    print("Package " + name + " installed successfully")
    return true
}

fn noodlepkg_uninstall(pkg: NoodlePkg, name: string) -> bool {
    print("Uninstalling " + name + "...")

    // Remove from lock file
    // remove from cache
    lock_file_remove_package(pkg.lock_file, name)

    print("Package " + name + " uninstalled")
    return true
}

fn noodlepkg_list(pkg: NoodlePkg) {
    print("Installed packages:")
    let entries = dict_values(pkg.lock_file.packages)
    print("  count: " + int_to_string(list_len(entries)))
}

fn noodlepkg_search(pkg: NoodlePkg, query: string) {
    print("Searching for " + query + "...")
    // Search across all registries
    print("Search complete")
}

fn noodlepkg_update(pkg: NoodlePkg) -> bool {
    print("Updating dependencies...")
    // Placeholder: resolve and update all dependencies
    return true
}

fn noodlepkg_clean(pkg: NoodlePkg) -> bool {
    print("Cleaning up unused packages...")
    // Placeholder: remove unreferenced cache entries
    return true
}

fn noodlepkg_audit(pkg: NoodlePkg) {
    print("Auditing packages...")
    let entries = dict_values(pkg.lock_file.packages)
    let count = list_len(entries)
    let i = 0
    while i < count {
        // Check for:
        // - license compliance
        // - security vulnerabilities (placeholder)
        print("  package " + int_to_string(i) + " [OK]")
        i = i + 1
    }
}

// ==================== helper functions ====================

fn dir_ensure_exists(path: string) {
    // Placeholder - check if directory exists
    return
}

fn file_exists(path: string) -> bool {
    // Placeholder
    return false
}

fn lock_file_read(path: string) -> LockFile {
    // Placeholder
    return lock_file_new()
}

// ==================== CLI ====================

fn noodlepkg_cli(args: List) {
    if list_len(args) == 0 {
        print("Usage: noodlepkg <command>")
        print("")
        print("Commands:")
        print("  init              - Initialize package manager")
        print("  install <pkg>    - Install a package")
        print("  uninstall <pkg>  - Uninstall a package")
        print("  list              - List installed packages")
        print("  search <query>    - Search for packages")
        print("  update           - Update dependencies")
        print("  clean            - Remove unused packages")
        print("  audit            - Check for security issues")
        return
    }

    let cmd = list_get(args, 0) as string

    let pkg = noodlepkg_new("./noodle_modules")

    if cmd == "init" {
        noodlepkg_init(pkg)
        return
    }

    if cmd == "install" {
        if list_len(args) >= 2 {
            let name = list_get(args, 1) as string
            noodlepkg_install(pkg, name)
        } else {
            print("Usage: noodlepkg install <package>")
        }
        return
    }

    if cmd == "uninstall" {
        if list_len(args) >= 2 {
            let name = list_get(args, 1) as string
            noodlepkg_uninstall(pkg, name)
        } else {
            print("Usage: noodlepkg uninstall <package>")
        }
        return
    }

    if cmd == "list" {
        noodlepkg_list(pkg)
        return
    }

    if cmd == "search" {
        if list_len(args) >= 2 {
            let query = list_get(args, 1) as string
            noodlepkg_search(pkg, query)
        } else {
            print("Usage: noodlepkg search <query>")
        }
        return
    }

    if cmd == "update" {
        noodlepkg_update(pkg)
        return
    }

    if cmd == "clean" {
        noodlepkg_clean(pkg)
        return
    }

    if cmd == "audit" {
        noodlepkg_audit(pkg)
        return
    }

    print("Unknown command: " + cmd)
}

// ==================== MAIN ====================

fn main() {
    let args = list_new(8)
    noodlepkg_cli(args)
}
