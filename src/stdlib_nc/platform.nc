// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// platform.nc - Platform detection module for Noodle stdlib
// Provides runtime platform, OS, and architecture detection

module platform;

use "file.nc"
/// Current platform type
pub enum Platform {
    Unknown,
    Windows,
    MacOS,
    Linux,
    FreeBSD,
    Android,
    IOS,
    Web
}

/// Architecture type
pub enum Architecture {
    Unknown,
    X86,
    X64,
    ARM,
    ARM64,
    RISCV,
    WASM
}

/// Endianness
pub enum Endianness {
    Unknown,
    Little,
    Big
}

/// Platform info structure
pub struct PlatformInfo {
    pub platform: Platform;
    pub architecture: Architecture;
    pub endianness: Endianness;
    pub os_version: string;
    pub hostname: string;
}

/// Get current platform
pub fn current() -> Platform {
    // Detection via environment
    if __env_get("WASM", "") != "" {
        return Platform::Web;
    }

    let os = __env_get("OS", "");
    if os == "Windows_NT" {
        return Platform::Windows;
    }

    let uname = __builtin_exec(concat("uname", "-s"));
    if uname != "" {
        if uname.contains("Darwin") {
            return Platform::MacOS;
        }
        if uname.contains("Linux") {
            if __env_get("ANDROID_ROOT", "") != "" {
                return Platform::Android;
            }
            return Platform::Linux;
        }
        if uname.contains("FreeBSD") {
            return Platform::FreeBSD;
        }
    }

    return Platform::Unknown;
}

/// Get current architecture
pub fn architecture() -> Architecture {
    let arch = __env_get("PROCESSOR_ARCHITECTURE", "");
    if arch != "" {
        if arch == "AMD64" || arch == "x64" {
            return Architecture::X64;
        }
        if arch == "x86" {
            return Architecture::X86;
        }
        if arch == "ARM64" {
            return Architecture::ARM64;
        }
        if arch == "ARM" {
            return Architecture::ARM;
        }
    }

    let uname_m = __builtin_exec(concat("uname", "-m"));
    if uname_m != "" {
        if uname_m == "x86_64" || uname_m == "amd64" {
            return Architecture::X64;
        }
        if uname_m == "i386" || uname_m == "i686" {
            return Architecture::X86;
        }
        if uname_m == "aarch64" || uname_m == "arm64" {
            return Architecture::ARM64;
        }
        if nc___starts_with(uname_m, "arm") {
            return Architecture::ARM;
        }
        if nc___starts_with(uname_m, "riscv") {
            return Architecture::RISCV;
        }
    }

    return Architecture::Unknown;
}

/// Detect endianness
pub fn endianness() -> Endianness {
    // Check via byte order of integer
    let test: i32 = 1;
    let bytes = bytes::from_i32_le(test);
    if bytes[0] == 1 {
        return Endianness::Little;
    }
    return Endianness::Big;
}

/// Get full platform info
pub fn info() -> PlatformInfo {
    let mut info = PlatformInfo {
        platform: current(),
        architecture: architecture(),
        endianness: endianness(),
        os_version: os_version(),
        hostname: hostname()
    };
    return info;
}

/// Get OS version string
pub fn os_version() -> string {
    let plat = current();

    if plat == Platform::Windows {
        return __env_get("OS", "Windows");
    }

    if plat == Platform::MacOS {
        return __builtin_exec(concat("sw_vers", "-productVersion"));
    }

    if plat == Platform::Linux {
        if __builtin_file_exists("/etc/os-release") != 0 {
            let content = __builtin_file_read_all("/etc/os-release");
            for line in content.lines() {
                if nc___starts_with(line, "PRETTY_NAME=") {
                    let v: string = substring(line, 12, line.length());
                    return v.trim();
                }
            }
        }
        return __builtin_exec(concat("uname", "-r"));
    }

    return "Unknown";
}

/// Get hostname
pub fn hostname() -> string {
    let plat = current();

    if plat == Platform::Windows {
        return __env_get("COMPUTERNAME", "unknown");
    }

    return __builtin_exec(concat("hostname", ""));
}

/// Check if running on Windows
pub fn is_windows() -> bool {
    return current() == Platform::Windows;
}

/// Check if running on macOS
pub fn is_macos() -> bool {
    return current() == Platform::MacOS;
}

/// Check if running on Linux
pub fn is_linux() -> bool {
    return current() == Platform::Linux;
}

/// Check if running on Unix-like system
pub fn is_unix() -> bool {
    let plat = current();
    return plat == Platform::MacOS
        || plat == Platform::Linux
        || plat == Platform::FreeBSD
        || plat == Platform::Android
        || plat == Platform::IOS;
}

/// Check if running on mobile
pub fn is_mobile() -> bool {
    let plat = current();
    return plat == Platform::Android || plat == Platform::IOS;
}

/// Check if running in browser (WASM)
pub fn is_web() -> bool {
    return current() == Platform::Web;
}

/// Check if 64-bit
pub fn is_64bit() -> bool {
    let arch = architecture();
    return arch == Architecture::X64
        || arch == Architecture::ARM64
        || arch == Architecture::RISCV;
}

/// Get platform-specific line ending
pub fn line_ending() -> string {
    if is_windows() {
        return "\r\n";
    }
    return "\n";
}

/// Get platform-specific path separator
pub fn path_separator() -> string {
    if is_windows() {
        return "\\";
    }
    return "/";
}

/// Get platform-specific path delimiter (for PATH env var)
pub fn path_delimiter() -> string {
    if is_windows() {
        return ";";
    }
    return ":";
}

/// Get home directory
pub fn home_dir() -> string {
    if is_windows() {
        return __env_get("USERPROFILE", "");
    }
    return __env_get("HOME", "");
}

/// Get temp directory
pub fn temp_dir() -> string {
    if is_windows() {
        return __env_get("TEMP", __env_get("TMP", "C:\\Temp"));
    }
    return "/tmp";
}

/// Get config directory for application
pub fn config_dir(app_name: string) -> string {
    let home = home_dir();
    if is_windows() {
        return join_path(__env_get("APPDATA", home), app_name);
    }
    if is_macos() {
        return join_path(join_path(home, "Library/Application Support"), app_name);
    }
    // Linux/Unix - XDG Base Directory
    let xdg = __env_get("XDG_CONFIG_HOME", "");
    if xdg != "" {
        return join_path(xdg, app_name);
    }
    return join_path(join_path(home, ".config"), app_name);
}

/// Get data directory for application
pub fn data_dir(app_name: string) -> string {
    let home = home_dir();
    if is_windows() {
        return join_path(__env_get("LOCALAPPDATA", home), app_name);
    }
    if is_macos() {
        return join_path(join_path(home, "Library/Application Support"), app_name);
    }
    // Linux/Unix - XDG Base Directory
    let xdg = __env_get("XDG_DATA_HOME", "");
    if xdg != "" {
        return join_path(xdg, app_name);
    }
    return join_path(join_path(home, ".local/share"), app_name);
}

/// Get cache directory for application
pub fn cache_dir(app_name: string) -> string {
    let home = home_dir();
    if is_windows() {
        return join_path(join_path(__env_get("LOCALAPPDATA", home), app_name), "Cache");
    }
    if is_macos() {
        return join_path(join_path(home, "Library/Caches"), app_name);
    }
    // Linux/Unix - XDG Base Directory
    let xdg = __env_get("XDG_CACHE_HOME", "");
    if xdg != "" {
        return join_path(xdg, app_name);
    }
    return join_path(join_path(home, ".cache"), app_name);
}
