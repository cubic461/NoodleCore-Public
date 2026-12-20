# NoodleCore RPM spec (internal-ref).
# Bouwt vanaf een payload-tarball (pure python, gebouwd met pip install --target).
# Bron-tarball layout:  noodlecore-payload-<versie>/lib/...  (noodlecore/, noodle_lang/, ...)
#
# Doel: /usr/lib/noodlecore/lib + /usr/bin/{noodle,noodlec} + voorbeelden.
# Launcher kiest zelf de nieuwste python >= 3.11 (zelfde beleid als install.sh),
# daarom Requires: rich dep (python3 >= 3.11 of python3.11) — werkt op Rocky/RHEL 9
# én Fedora (waar python3 nieuwer is).

Name:           noodlecore
Version:        1.1.0
Release:        1%{?dist}
Summary:        NoodleCore toolchain - easy as Python, fast as C
License:        PolyForm Noncommercial License 1.0.0
URL:            https://noodlecore.io
Source0:        noodlecore-payload-%{version}.tar.gz
BuildArch:      noarch
Requires:       (python3 >= 3.11 or python3.11)
Recommends:     gcc
Provides:       noodlecore = %{version}-%{release}

%description
Compiler en runtime voor de NoodleCore-taal: NC broncode naar
geoptimaliseerde native C. Bevat noodle/noodlec launchers, stdlib
en voorbeelden. Zelftest na installatie:
  noodle --version && noodle run /usr/share/noodlecore/examples/hello.nc

%prep
%setup -q -n noodlecore-payload-%{version}

%build
# pure python: niets te compileren

%install
rm -rf "$RPM_BUILD_ROOT"
mkdir -p "$RPM_BUILD_ROOT"/usr/lib/noodlecore/lib
mkdir -p "$RPM_BUILD_ROOT"/usr/bin
mkdir -p "$RPM_BUILD_ROOT"/usr/share/noodlecore/examples
cp -R lib/. "$RPM_BUILD_ROOT"/usr/lib/noodlecore/lib/
cp examples/*.nc "$RPM_BUILD_ROOT"/usr/share/noodlecore/examples/ 2>/dev/null || true
find "$RPM_BUILD_ROOT" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
find "$RPM_BUILD_ROOT" -name '*.pyc' -delete 2>/dev/null || true

# launchers: nieuwste python >= 3.11 kiezen (sh, geen bash-afhankelijkheid)
cat >"$RPM_BUILD_ROOT"/usr/bin/noodle <<'EOF'
#!/bin/sh
# NoodleCore launcher: kiest de nieuwste python3 >= 3.11 uit PATH.
best=""; bestmaj=0; bestmin=0
# Opzoeken één-na-één: dash `command -v a b c` stopt na de eerste hit.
for name in python3.15 python3.14 python3.13 python3.12 python3.11 python3; do
    cand=$(command -v "$name" 2>/dev/null) || continue
    v=$("$cand" -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null) || continue
    maj=${v%%.*}; min=${v#*.}
    [ "$maj" -eq 3 ] 2>/dev/null || continue
    [ "$min" -ge 11 ] 2>/dev/null || continue
    if [ "$min" -gt "$bestmin" ] || [ "$bestmaj" -eq 0 ]; then best="$cand"; bestmaj=$maj; bestmin=$min; fi
done
[ -n "$best" ] || { echo "noodle: geen python3 >= 3.11 gevonden. Installeer python3.11+ (dnf install python3.11)" >&2; exit 1; }
exec "$best" -c 'import sys; sys.path.insert(0, "/usr/lib/noodlecore/lib"); from noodlecore.public_runner import main; sys.argv[0]="noodle"; sys.exit(main())' "$@"
EOF
sed 's|noodlecore.public_runner|noodle_lang.compiler|; s|sys.argv\[0\]="noodle"|sys.argv[0]="noodlec"|' \
    "$RPM_BUILD_ROOT"/usr/bin/noodle >"$RPM_BUILD_ROOT"/usr/bin/noodlec
chmod 755 "$RPM_BUILD_ROOT"/usr/bin/noodle "$RPM_BUILD_ROOT"/usr/bin/noodlec

%files
%defattr(-,root,root,-)
%attr(755,root,root) /usr/bin/noodle
%attr(755,root,root) /usr/bin/noodlec
/usr/lib/noodlecore/lib
/usr/share/noodlecore/examples

%postun
# python schrijft __pycache__ tijdens gebruik (zelftest/gebruiker) — die
# mappen zijn niet in de %files-lijst en blijven anders na remove liggen
if [ "$1" = "0" ]; then
    rm -rf /usr/lib/noodlecore /usr/share/noodlecore
fi
exit 0

%post
echo "NoodleCore geinstalleerd. Zelftest: noodle --version && noodle run /usr/share/noodlecore/examples/hello.nc"

%changelog
* Sat Nov 21 2026 Michael van Erp <michael@noodle-lang.org> - 1.1.0-1
- Eerste pakket (internal-ref): payload-based, python3 >= 3.11, gcc als Recommends.
