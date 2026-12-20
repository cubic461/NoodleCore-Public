# NoodleCore Windows-uninstaller (internal-ref).
# Gebruik:  powershell -ExecutionPolicy Bypass -File .\uninstall.ps1 [-InstallDir "C:\NoodleCore"]

param(
    [string]$InstallDir = "C:\NoodleCore"
)
$ErrorActionPreference = "Stop"

Write-Host "[uninstall] NoodleCore verwijderen uit $InstallDir"

# 1. map verwijderen
if (Test-Path $InstallDir) {
    Remove-Item -Recurse -Force $InstallDir
    Write-Host "[uninstall] map verwijderd: $InstallDir"
} else {
    Write-Host "[uninstall] map niet gevonden: $InstallDir"
}

# 2. USER-PATH-entry verwijderen
$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
$parts = $userPath -split ";" | Where-Object { $_ -ne "" -and $_ -notlike "*$InstallDir*" }
$newPath = $parts -join ";"
if ($newPath -ne $userPath) {
    [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
    Write-Host "[uninstall] USER-PATH-entry verwijderd"
} else {
    Write-Host "[uninstall] geen PATH-entry gevonden"
}

Write-Host "[uninstall] KLAAR (Python zelf en eventuele MinGW-installatie blijven onaangetast)"
