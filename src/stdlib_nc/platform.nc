// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// platform.nc - Platform detection module for Noodle stdlib
// Provides runtime platform, OS, and architecture detection

module stdlib.platform;

/// Current platform type
public enum Platform {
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
public enum Architecture {
    Unknown,
    X86,
    X64,
    ARM,
    ARM64,
    RISCV,
    WASM
}

/// Endianness
public enum Endianness {
    Unknown,
    Little,
    Big
}

/// Platform info structure
public struct PlatformInfo {
    public platform: Platform;
    public architecture: Architecture;
    public endianness: Endianness;
    public os_version: string;
    public hostname: string;
}

/// Get current platform
public fn current() -> Platform {
    // Detection via environment
    if env::exists("WASM") {
        return Platform::Web;
    }
    
    let os = __env_get("OS", "");
    if os == "Windows_NT" {
        return Platform::Windows;
    }
    
    let uname = sys::exec("uname", "-s");
    if uname != "" {
        if string::contains(uname, "Darwin") {
            return Platform::MacOS;
        }
        if string::contains(uname, "Linux") {
            if env::exists("ANDROID_ROOT") {
                return Platform::Android;
            }
            return Platform::Linux;
        }
        if string::contains(uname, "FreeBSD") {
            return Platform::FreeBSD;
        }
    }
    
    return Platform::Unknown;
}

/// Get current architecture
public fn architecture() -> Architecture {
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
    
    let uname_m = sys::exec("uname", "-m");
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
public fn endianness() -> Endianness {
    // Check via byte order of integer
    let test: i32 = 1;
    let bytes = bytes::from_i32_le(test);
    if bytes[0] == 1 {
        return Endianness::Little;
    }
    return Endianness::Big;
}

/// Get full platform info
public fn info() -> PlatformInfo {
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
public fn os_version() -> string {
    let plat = current();
    
    if plat == Platform::Windows {
        return __env_get("OS", "Windows");
    }
    
    if plat == Platform::MacOS {
        return sys::exec("sw_vers", "-productVersion");
    }
    
    if plat == Platform::Linux {
        if fs::exists("/etc/os-release") {
            let content = fs::read_text("/etc/os-release");
            for line in string::lines(content) {
                if nc___starts_with(line, "PRETTY_NAME=") {
                    return string::trim(string::slice(line, 12), "\"");
                }
            }
        }
        return sys::exec("uname", "-r");
    }
    
    return "Unknown";
}

/// Get hostname
public fn hostname() -> string {
    let plat = current();
    
    if plat == Platform::Windows {
        return __env_get("COMPUTERNAME", "unknown");
    }
    
    return sys::exec("hostname", "");
}

/// Check if running on Windows
public fn is_windows() -> bool {
    return current() == Platform::Windows;
}

/// Check if running on macOS
public fn is_macos() -> bool {
    return current() == Platform::MacOS;
}

/// Check if running on Linux
public fn is_linux() -> bool {
    return current() == Platform::Linux;
}

/// Check if running on Unix-like system
public fn is_unix() -> bool {
    let plat = current();
    return plat == Platform::MacOS 
        || plat == Platform::Linux 
        || plat == Platform::FreeBSD
        || plat == Platform::Android
        || plat == Platform::IOS;
}

/// Check if running on mobile
public fn is_mobile() -> bool {
    let plat = current();
    return plat == Platform::Android || plat == Platform::IOS;
}

/// Check if running in browser (WASM)
public fn is_web() -> bool {
    return current() == Platform::Web;
}

/// Check if 64-bit
public fn is_64bit() -> bool {
    let arch = architecture();
    return arch == Architecture::X64 
        || arch == Architecture::ARM64 
        || arch == Architecture::RISCV;
}

/// Get platform-specific line ending
public fn line_ending() -> string {
    if is_windows() {
        return "\r\n";
    }
    return "\n";
}

/// Get platform-specific path separator
public fn path_separator() -> string {
    if is_windows() {
        return "\\";
    }
    return "/";
}

/// Get platform-specific path delimiter (for PATH env var)
public fn path_delimiter() -> string {
    if is_windows() {
        return ";";
    }
    return ":";
}

/// Get home directory
public fn home_dir() -> string {
    if is_windows() {
        return __env_get("USERPROFILE", "");
    }
    return __env_get("HOME", "");
}

/// Get temp directory
public fn temp_dir() -> string {
    if is_windows() {
        return __env_get("TEMP", __env_get("TMP", "C:\\Temp"));
    }
    return "/tmp";
}

/// Get config directory for application
public fn config_dir(app_name: string) -> string {
    let home = home_dir();
    if is_windows() {
        return __path_join(__env_get("APPDATA", home), app_name);
    }
    if is_macos() {
        return __path_join(home, "Library/Application Support", app_name);
    }
    // Linux/Unix - XDG Base Directory
    let xdg = __env_get("XDG_CONFIG_HOME", "");
    if xdg != "" {
        return __path_join(xdg, app_name);
    }
    return __path_join(home, ".config", app_name);
}

/// Get data directory for application
public fn data_dir(app_name: string) -> string {
    let home = home_dir();
    if is_windows() {
        return __path_join(__env_get("LOCALAPPDATA", home), app_name);
    }
    if is_macos() {
        return __path_join(home, "Library/Application Support", app_name);
    }
    // Linux/Unix - XDG Base Directory
    let xdg = __env_get("XDG_DATA_HOME", "");
    if xdg != "" {
        return __path_join(xdg, app_name);
    }
    return __path_join(home, ".local/share", app_name);
}

/// Get cache directory for application
public fn cache_dir(app_name: string) -> string {
    let home = home_dir();
    if is_windows() {
        return __path_join(__env_get("LOCALAPPDATA", home), app_name, "Cache");
    }
    if is_macos() {
        return __path_join(home, "Library/Caches", app_name);
    }
    // Linux/Unix - XDG Base Directory
    let xdg = __env_get("XDG_CACHE_HOME", "");
    if xdg != "" {
        return __path_join(xdg, app_name);
    }
    return __path_join(home, ".cache", app_name);
}
