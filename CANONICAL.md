# CANONICAL.md - waar woont wat (ene bron van waarheid)

Datum: 17 nov 2026. Onderhoud: bij elke structurele wijziging dit bestand
mee-updaten. Doel: nooit meer gokken welke kopie levend is (les internal-ref:
17 compiler-kopieen over 8 mappen; een verse agent moet binnen 5 minuten
de juiste module vinden).

Regel: als een bestand niet in dit overzicht staat en niet door de
levende tooling wordt geimporteerd, is het dood -- niet gebruiken,
niet "herstellen" vanuit een kopie.

## Compiler (levende route)

| Component | Canonieke locatie | Bewijs |
|---|---|---|
| Parser (NC bron -> AST) | `src/noodle_lang/parser_new.py` (`parse_source_new`) | aangeroepen door `public_runner.py` + `nir/cli.py`; parse-probe 17nov OK |
| Lexer (tokens) | `src/noodle_lang/lexer.py` | geimporteerd door de levende parser |
| AST -> NIR | `src/noodlecore/nir/nc_to_nir.py` (`NCToNIRConverter`) | aangeroepen door public_runner + cli |
| NIR -> C | `src/noodlecore/nir/nc_to_c.py` (`CCodeGenerator`) | idem |
| NIR -> LLVM | `src/noodlecore/nir/llvm_generator.py`, `nir_to_llvm.py` | `--backend llvm` in `nir/cli.py` |
| CLI (intern) | `src/noodlecore/nir/cli.py` (`noodle compile/build/run`) | entrypoints zie pyproject |
| CLI (publiek) | `src/noodlecore/public_runner.py` (`noodle` script, incl. `update`) | pyproject [project.scripts] |

Let op naamgevingsval: `src/noodle_lang/lexer.py` (levend, Python) verwijst NIET
naar hetzelfde onderdeel als de .nc-lexer-onderwerpen hieronder -- zelfde naam, andere rol.

## Stdlib (NC modules)

| Component | Canonieke locatie | Bewijs |
|---|---|---|
| Stdlib .nc modules (279) | `src/stdlib_nc/*.nc` | include-resolutie van compiler; parse-probe 17nov: lexer/parser/nir_converter/llvm_generator.nc 4/4 PARSE-OK |
| Stdlib usage-gidsen | `src/stdlib_nc/docs/SIMD_USAGE.md`, `THREADING_USAGE.md` | bijbehorende simd.nc/thread.nc aanwezig |

De vier .nc-bestanden in `src/stdlib_nc/` (lexer.nc 806L, parser.nc,
nir_converter.nc, llvm_generator.nc) zijn de NC-taal-herschrijving van de
compiler-onderdelen (self-hosting-lijn). Ze compileren mee als stdlib-modules
maar vormen op dit moment NIET de actieve compileerroute: de route van
vandaag is de Python-toolchain hierboven.

## Runtime

| Component | Canonieke locatie | Bewijs |
|---|---|---|
| C-runtime (minimaal) | `src/noodlecore/runtime/nc_runtime_min.c` | gelinkt door `noodle build/run` (cli.py) |
| Runtime-prims/strings | `src/noodlecore/runtime/nc_runtime_prims.c`, `nc_runtime_strings.c` | idem |
| Builtins-header | `src/noodlecore/nir/nc_runtime_builtins.h` | geincludeerd door gegenereerde C |
| Entry-wrapper | `src/noodlecore/runtime/_noodle_entry.c` | main()-wrapper |

## Installer / update

| Component | Canonieke locatie | Bewijs |
|---|---|---|
| Installer | `install.sh` (repo-root) | bewezen van-nul op Rocky-9.8 VM (internal-ref fase 1, 15nov) |
| Update + rollback | `noodle update` in `public_runner.py` | bewezen 1.1.0 -> 1.2.0 + rollback (fase 2) |
| Versie | `NOODLE_VERSION` in `public_runner.py` (== pyproject == RELEASE_NOTES) | consistentie-check 15nov |

## Docs (na consolidatie 17nov)

| Doc | Rol |
|---|---|
| `README.md` | front page + quick start |
| `docs/getting-started.md` | installatie + eerste stappen (engels) |
| `docs/STATUS.md` | project-status, alleen bewezen claims met datum |
| `docs/CHANGELOG.md` | versie-geschiedenis |
| `docs/windows-install.md` | Windows/MSYS2-installatie |
| `docs/grammar/language_specification.md` | taal-specificatie (status-marker bovenaan) |
| `docs/grammar/phase2_language_extensions.md` | extensie-ontwerpen (status-marker bovenaan; async fn + await geimplementeerd 3dec, async with/actor niet) |
| `docs/grammar/*_IMPLEMENTATION_REPORT.md` | historische implementatie-verslagen (pattern-matching, collections, generics, io) |
| `RELEASE_NOTES.md` | release-notes per versie |

Verwijderde docs (17nov, internal-ref-lijn): interne TICKET-verslagen,
UltraMemory-benchmarks, JIT-research, NBC-strategie, async-gidsen en
async-implementatieverslag (niet geimplementeerde syntax), oude
quickstarts, SPECIFICATION-stub (wees naar dode mappen) en
AI-infra-designs. Inhoud staat in de git-historie van deze repo en in
de prive-hoofdrepo.
