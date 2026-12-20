# NoodleCore op Windows installeren

Deze handleiding installeert NoodleCore op Windows en test de installatie
met een echt programma. Getest op Windows met MSYS2/MinGW-w64 (16 nov 2026).

## Vooraf

Je hebt nodig:
- **Python 3.11 of nieuwer** ([download](https://www.python.org/downloads/))
- **Git voor Windows** (om de repo te clonen)
- **MSYS2 met MinGW-w64 gcc** (C compiler)

## Stap 1: MSYS2 + gcc installeren

1. Download MSYS2 van https://www.msys2.org/ en installeer naar `C:\msys64`
2. Open de **MSYS2 UCRT64** terminal en voer uit:
   ```bash
   pacman -S mingw-w64-ucrt-x86_64-gcc
   ```
3. Voeg de compiler-map toe aan het Windows PATH:
   - Instellingen -> Systeem -> Over -> Geavanceerde systeeminstellingen
   - Omgevingsvariabelen -> Path -> Bewerken
   - Voeg toe: `C:\msys64\ucrt64\bin`
4. Controleer in een nieuwe PowerShell:
   ```powershell
   gcc --version
   ```

## Stap 2: NoodleCore installeren

**Optie A — release-zip (geen MSYS2-pakketten nodig voor de install zelf):**
download `NoodleCore-1.1.0-windows-x64.zip` van de
[v1.1.0 release](https://github.com/cubic461/NoodleCore-Public/releases/tag/v1.1.0),
unzip hem en draai in PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

De installer zoekt zelf een Python 3.11+, installeert en draait een
self-test (compileert en draait `hello.nc`). Je hebt wél nog een
C compiler nodig (Stap 1) om NC-programma's te compileren.

**Optie B — vanuit de repo-bron:**

```powershell
git clone https://github.com/cubic461/NoodleCore-Public.git
cd NoodleCore
./install.sh --test
```

`install.sh` maakt zijn eigen virtuele Python-omgeving (hij kiest zelf de
nieuwste Python 3.11+ die hij vindt), installeert de compiler en draait
meteen een self-test: hij compileert en draait `examples/hello.nc`.

Draai je liever binnen MSYS2 zelf, gebruik dan dezelfde twee commando's in
de UCRT64-shell.

## Stap 3: Eerste programma

Maak `hello_win.nc`:

```
fn main() {
    print("Hallo vanaf Windows")
}
```

Draaien:

```powershell
noodle run hello_win.nc
```

De runner detecteert zelf de C compiler (cc > gcc > clang) en print welk
compiler hij gebruikt.

## Probleemoplossing

### "geen C compiler gevonden" / nette exit 1

De compiler-map staat niet in PATH. Controleer:

```powershell
where.exe gcc
```

Vindt dit niets, herhaal Stap 1 en open daarna een nieuw terminal-venster
(PATH-wijzigingen gelden alleen voor nieuwe processen).

### Windows-specifieke runes (16 nov 2026-port)

De Windows-port (commit 2271fcb) heeft utf-8-encoding op alle
bestands-toegangen en shims voor arc4random/HMAC/sleep/getppid in de
runtime-headers. Compileer-fouten op die namen betekenen een oude checkout:
`git pull` en opnieuw installeren.

## Volgende stappen

- [getting-started.md](getting-started.md) voor de volledige rondleiding
- [STATUS.md](STATUS.md) voor wat bewezen werkt
- `noodle update` om een nieuwere versie te installeren (met rollback)
