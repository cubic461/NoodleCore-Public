# NoodleCore Windows-installer (internal-ref) - draait uit de zip op de doelmachine.
# Gebruik:  powershell -ExecutionPolicy Bypass -File .\install.ps1 [-InstallDir "C:\NoodleCore"] [-NoSelfTest]
#
# Stappen:
#   1. Zoekt de nieuwste Python 3.11+ (py-launcher per versie, dan PATH-python).
#      Geen enkele gevonden -> opent python.org en stopt met uitleg.
#   2. Kopieert lib\ (pure-python payload) + examples\ naar InstallDir.
#   3. Schrijft noodle_cli.py / noolec_cli.py + noodle.bat / noolec.bat
#      (het geresolveerde python-pad wordt IN de .bat gebakken; her-install
#      na een Python-upgrade: install.ps1 opnieuw draaien).
#   4. Voegt InstallDir toe aan de USER-PATH (geen systeem-PATH-aanraking).
#   5. Zelftest: noodle --version + noodle run examples\hello.nc.
#
# Uninstall: uninstall.ps1 (verwijdert map + PATH-entry).
# PowerShell 5.1 compatible (ingebouwd in Windows 10/11), geen externe modules.

param(
    [string]$InstallDir = "C:\NoodleCore",
    [switch]$NoSelfTest
)

$ErrorActionPreference = "Stop"

function Find-PythonExe {
    # nieuwste python >= 3.11 (zelfde beleid als install.sh: geen oude zooi)
    $pyLauncher = Get-Command "py" -ErrorAction SilentlyContinue
    if ($pyLauncher) {
        foreach ($v in @("3.15", "3.14", "3.13", "3.12", "3.11")) {
            # py -3.X zonder die runtime print naar stderr; met EAP=Stop maakt
            # PS 5.1 daar een fatale NativeCommandError van -> tijdelijk Continue.
            # Resolve direct naar het absolute python.exe-pad (sys.executable):
            # dat gaan we ook in de launchers bakken.
            $ErrorActionPreference = "Continue"
            $exe = & py "-$v" -c "import sys; print(sys.executable)" 2>$null
            $rc = $LASTEXITCODE
            $ErrorActionPreference = "Stop"
            if ($rc -eq 0 -and $exe -and (Test-Path $exe)) { return $exe }
        }
    }
    $found = Get-Command "python" -ErrorAction SilentlyContinue
    if ($found) {
        $ErrorActionPreference = "Continue"
        $ok = & python -c "import sys; sys.exit(0 if sys.version_info >= (3,11) else 1)" 2>$null
        $rc = $LASTEXITCODE
        $ErrorActionPreference = "Stop"
        if ($rc -eq 0) { return $found.Source }
    }
    return $null
}

# --- 0. payload aanwezig? ---
$PayloadLib = Join-Path $PSScriptRoot "lib"
if (-not (Test-Path (Join-Path $PayloadLib "noodlecore"))) {
    Write-Host "FOUT: lib\noodlecore niet gevonden naast install.ps1 - zip incompleet?" -ForegroundColor Red
    exit 1
}

# --- 1. python >= 3.11 ---
$pyCmd = Find-PythonExe
if (-not $pyCmd) {
    Write-Host "Geen Python 3.11 of nieuwer gevonden." -ForegroundColor Yellow
    Write-Host "1) Installeer de nieuwste Python van https://www.python.org/downloads/"
    Write-Host "   (vink 'Add python.exe to PATH' aan in de installer)"
    Write-Host "2) Draai dit script opnieuw."
    Start-Process "https://www.python.org/downloads/"
    exit 1
}
& $pyCmd -c "import sys; print('[install] Python: ' + sys.version.split()[0] + ' (' + sys.executable + ')')"

# --- 2. payload + examples kopieren ---
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$destLib = Join-Path $InstallDir "lib"
if (Test-Path $destLib) { Remove-Item -Recurse -Force $destLib }
Copy-Item -Path $PayloadLib -Destination $destLib -Recurse
Write-Host "[install] payload -> $destLib"

$srcExamples = Join-Path $PSScriptRoot "examples"
if (Test-Path $srcExamples) {
    Copy-Item -Path $srcExamples -Destination (Join-Path $InstallDir "examples") -Recurse -Force
    Write-Host "[install] examples -> $InstallDir\examples"
}

# --- 3. cli-wrappers + bat-launchers ---
$noodleCli = @'
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
from noodlecore.public_runner import main
if __name__ == "__main__":
    sys.exit(main() if callable(main) else 0)
'@
$noodlecCli = @'
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
from noodle_lang.compiler import main
if __name__ == "__main__":
    sys.exit(main() if callable(main) else 0)
'@
Set-Content -Path (Join-Path $InstallDir "noodle_cli.py") -Value $noodleCli -Encoding UTF8
Set-Content -Path (Join-Path $InstallDir "noodlec_cli.py") -Value $noodlecCli -Encoding UTF8

$batNoodle = "@echo off`r`n$pyCmd `"%~dp0noodle_cli.py`" %*"
$batNoodlec = "@echo off`r`n$pyCmd `"%~dp0noodlec_cli.py`" %*"
Set-Content -Path (Join-Path $InstallDir "noodle.bat")  -Value $batNoodle  -Encoding ASCII
Set-Content -Path (Join-Path $InstallDir "noodlec.bat") -Value $batNoodlec -Encoding ASCII
Write-Host "[install] launchers -> $InstallDir\noodle.bat, noolec.bat"

# --- 4. USER-PATH ---
$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
if ($userPath -notlike "*$InstallDir*") {
    [Environment]::SetEnvironmentVariable("Path", "$userPath;$InstallDir", "User")
    Write-Host "[install] USER-PATH uitgebreid met $InstallDir (nieuwe terminal pakt dit op)"
} else {
    Write-Host "[install] $InstallDir staat al in USER-PATH"
}

# --- 5. zelftest ---
if (-not $NoSelfTest) {
    Write-Host "[install] zelftest: noodle --version"
    & (Join-Path $InstallDir "noodle.bat") --version
    if ($LASTEXITCODE -ne 0) { Write-Host "FOUT: noodle --version faalde" -ForegroundColor Red; exit 1 }

    $hello = Join-Path $InstallDir "examples\hello.nc"
    if (Test-Path $hello) {
        Write-Host "[install] zelftest: noodle run examples\hello.nc"
        & (Join-Path $InstallDir "noodle.bat") run $hello
        if ($LASTEXITCODE -ne 0) {
            Write-Host "FOUT: hello.nc compileerde/draaide niet (C-compiler in PATH? zie README: MinGW-w64)" -ForegroundColor Red
            exit 1
        }
    } else {
        Write-Host "[install] geen examples\hello.nc in de zip - compile-test overgeslagen" -ForegroundColor Yellow
    }
    Write-Host "[install] zelftest PASS" -ForegroundColor Green
}

Write-Host ""
Write-Host "KLAAR. Start een NIEUWE terminal en begin met:  noodle run $InstallDir\examples\hello.nc"
